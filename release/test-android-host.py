"""Run the Android emulator suite against a disposable, loopback-only WinDeck."""
import asyncio
from pathlib import Path
import re
import secrets
import subprocess
import time
import xml.etree.ElementTree as ET
import sys
import tempfile
from unittest.mock import Mock
import uuid

from websockets.asyncio.server import serve

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'windows'))
from network import NetworkManager
from page_store import PageStore

PREVIEW = "--preview" in sys.argv
APPLICATION_ID = "com.example.macdeck.preview" if PREVIEW else "com.example.macdeck"


def shell(*args):
    return subprocess.check_output(["adb", "shell", *args], timeout=20, text=True).strip()


def screen():
    file = "/data/local/tmp/macdeck_ui.xml"
    result = shell("uiautomator", "dump", file)
    if "dumped" not in result.lower():
        return ET.Element("hierarchy")
    try:
        return ET.fromstring(shell("cat", file))
    finally:
        shell("rm", file)


def describe(ui):
    # Report labels and field lengths only. Never put the pairing code in an Actions log.
    labels = []
    for item in ui.iter("node"):
        text = item.get("text") or item.get("content-desc", "")
        if item.get("class") == "android.widget.EditText":
            text = f"input length {len(text)}"
        if text:
            labels.append(re.sub(r"[0-9a-f]{6,}", "…", text[:50], flags=re.I))
    return ui.get("rotation"), labels[:18]


def tap(label, rotation=None):
    for _ in range(8):
        ui = screen()
        if rotation is not None and ui.get("rotation") not in (("1", "3") if rotation == "landscape" else (str(rotation),)):
            time.sleep(0.3)
            continue
        for item in ui.iter("node"):
            package, text = item.get("package"), item.get("text", "")
            if item.get("enabled") != "true":
                continue
            notes = label in ("Settings", "Connect by IP") and package == APPLICATION_ID and text.lower() == "done"
            if not notes and label.casefold() != text.casefold() and label not in (item.get("content-desc"), item.get("class")):
                continue
            x, y, right, bottom = map(int, re.findall(r"\d+", item.get("bounds")))
            if x >= right or y >= bottom:
                continue
            print("Tapping", "release notes" if notes else label, x, y, right, bottom, flush=True)
            shell("input", "tap", str((x + right) // 2), str((y + bottom) // 2))
            if notes:
                break
            return
        time.sleep(0.3)
    raise AssertionError(f"Could not tap {label} at rotation {rotation}. Screen {describe(ui)}")


def enter(text):
    tap("android.widget.EditText")
    # Let the input method finish opening so it cannot swallow the first keystrokes.
    for _ in range(4):
        if any(n.get("class") == "android.widget.EditText" and n.get("focused") == "true"
               for n in screen().iter("node")):
            break
    else:
        raise AssertionError("Input did not receive focus")
    shell("input", "text", text)
    ui = screen()
    if not any(n.get("class") == "android.widget.EditText" and n.get("text") == text for n in ui.iter("node")):
        raise AssertionError(f"Input was not accepted. Screen {describe(ui)}")


async def exercise_release(host, main, folder):
    async def wait_until(test):
        async with asyncio.timeout(20):
            while not test():
                await asyncio.sleep(0.1)

    async def command(*args):
        await asyncio.to_thread(shell, *args)

    async def rotate(rotation):
        if sdk >= 35:
            await command("wm", "user-rotation", "lock", str(rotation))
        else:
            await command("settings", "put", "system", "accelerometer_rotation", "0")
            await command("settings", "put", "system", "user_rotation", str(rotation))
        # Wait for the display transition before UI automation can freeze the old rotation.
        await asyncio.sleep(0.8)

    async def submit(label):
        # On short landscape displays the keyboard can cover the dialog buttons.
        if PREVIEW:
            await command("input", "keyevent", "KEYCODE_ENTER")
        else:
            await asyncio.to_thread(tap, label)

    launch = ("am", "start", "-W", "-n", f"{APPLICATION_ID}/com.example.macdeck.MainActivity")
    sdk = int(await asyncio.to_thread(shell, "getprop", "ro.build.version.sdk"))
    start, end = (1, 0) if PREVIEW else (0, 1)
    await rotate(start)
    await command(*launch)
    if "--live" in sys.argv:
        await asyncio.to_thread(tap, "Later")
        print("1.4.1 detected the live update on launch", flush=True)
    # The deck always starts in landscape. Opt in to portrait before the rotation check.
    await asyncio.to_thread(tap, "Settings", "landscape")
    await asyncio.to_thread(tap, "Allow portrait")
    await asyncio.to_thread(tap, "Save")
    # A UIAutomator session can restore the forced landscape orientation as the user lock.
    await rotate(start)
    await asyncio.to_thread(tap, "Connect by IP", start)
    await asyncio.to_thread(enter, "10.0.2.2")
    await submit("Connect")
    await wait_until(lambda: host.available_phones)
    phone_id = host.available_phones[0]["id"]
    assert await host.select_phone(phone_id)
    await wait_until(lambda: host.pairing.get("digits"))
    digits = host.pairing["digits"]
    assert re.fullmatch(r"[0-9]{6}", digits)
    for _ in range(5):
        ui = await asyncio.to_thread(screen)
        if any(n.get("text") == digits for n in ui.iter("node")):
            break
    else:
        raise AssertionError("Phone and host did not show the same six digits")
    if PREVIEW:
        assert await host.confirm_pairing(phone_id, digits)
        assert not host.active_phone
    await asyncio.to_thread(tap, "Codes match")
    if not PREVIEW:
        await wait_until(lambda: host.peers[phone_id].phone_confirmed)
        assert not host.active_phone
        assert await host.confirm_pairing(phone_id, digits)
    await wait_until(lambda: host.visible_page == main.id)
    client = host.connected_client_id
    await asyncio.to_thread(tap, "Studio", start)
    await wait_until(lambda: host.visible_page == folder.id)
    await rotate(end)
    await asyncio.to_thread(tap, "Back", end)
    await wait_until(lambda: host.visible_page == main.id)
    upgrade = PREVIEW and "--upgrade" in sys.argv
    if "--live" in sys.argv:
        assert upgrade
        before = host.page_store.trusted_devices.secret(client)
        assert before
        async def request_update():
            for label in ("Choose page", "Settings", "Check for updates", "Download update"):
                await asyncio.to_thread(tap, label)
        await request_update()
        await asyncio.to_thread(tap, "Allow from this source")
        await command("input", "keyevent", "KEYCODE_BACK")
        for attempt in range(10):
            ui = await asyncio.to_thread(screen)
            labels = [n.get("text", "").lower() or n.get("content-desc", "") for n in ui.iter("node")]
            if "download update" in labels:
                await asyncio.to_thread(tap, "Download update")
                break
            if "Choose page" in labels:
                await request_update()
                break
        else:
            raise AssertionError("Did not return to MacDeck after allowing updates")
        await asyncio.to_thread(tap, "Install" if sdk == 29 else "Update")
        for _ in range(40):
            package = await asyncio.to_thread(shell, "dumpsys", "package", APPLICATION_ID)
            if "versionName=1.4.2" in package and "versionCode=20 " in package:
                break
            await asyncio.sleep(.5)
        else:
            raise AssertionError("System installer did not update to 1.4.2")
        print("Updated 1.4.1 to 1.4.2 via the production app and Android package installer", flush=True)
        await wait_until(lambda: host.active_phone is None)
        await asyncio.to_thread(tap, "Open")
    else:
        await command("am", "force-stop", APPLICATION_ID)
        await wait_until(lambda: host.active_phone is None)
        if upgrade:
            await asyncio.to_thread(subprocess.run, ["adb", "install", "-r", "preview.apk"], check=True, timeout=90)
        await command(*launch)
    await wait_until(lambda: host.visible_page == main.id and host.connected_client_id == client)
    if upgrade:
        if "--live" in sys.argv:
            assert host.page_store.trusted_devices.secret(client) == before and host.pairing is None
            print("Reconnected with the original client and unchanged pairing", flush=True)
        # Portrait was opted into before updating. The default would force landscape.
        await asyncio.to_thread(tap, "Switch to Elgato Stream Deck", end)
        await asyncio.to_thread(tap, "Enable")
        await wait_until(lambda: host.dock_address)
        print("Upgrade kept client, trust and portrait setting. Stream Deck listeners ready.")
    await command("am", "force-stop", APPLICATION_ID)
    print(APPLICATION_ID, "paired by IP, changed folders, rotated and reconnected without a second code.")


async def run(directory):
    store = PageStore(storage_dir=directory)
    store.show_running_apps_page = False
    main = store.pages[0]
    store.clear_tile(main.id, 0)
    folder = store.add_page("Studio", parent=main, slot=0)
    store.selected_page_id = main.id
    client, code = str(uuid.uuid4()), secrets.token_bytes(16)
    store.trusted_devices.trust(client, "Emulator", code)
    host = NetworkManager(store, Mock(is_keep_awake_active=False))
    host.loop = asyncio.get_running_loop()
    try:
        if "--installed" in sys.argv:
            if shell("getprop", "ro.kernel.qemu") != "1" and shell("getprop", "ro.boot.qemu") != "1":
                raise SystemExit("The installed app test requires a disposable emulator")
            async with serve(host._handle_client, "127.0.0.1", 62233, origins=[None]):
                try:
                    await exercise_release(host, main, folder)
                except Exception:
                    print("Visible screen", describe(screen()))
                    print("Rotation state", [line.strip() for line in shell("dumpsys", "window", "displays").splitlines()
                                              if line.strip().startswith(("mCurrentAppOrientation=", "mUserRotationMode=", "mCurrentRotation="))])
                    print("Host status", host.status, "folder selected", store.selected_page_id == folder.id,
                          "folder visible", host.visible_page == folder.id)
                    raise
            return
        async with serve(host._handle_client, "127.0.0.1", 0, origins=[None]) as server:
            port = server.sockets[0].getsockname()[1]
            usb = "--usb" in sys.argv
            if usb:
                subprocess.run(["adb", "-d", "reverse", "--no-rebind", f"tcp:{port}", f"tcp:{port}"], check=True)
            try:
                process = await asyncio.create_subprocess_exec(
                    "adb", *(["-d"] if usb else []), "shell", "am", "instrument", "-w", "-e", "usb", str(int(usb)),
                    "-e", "testHost", f"{port},{client},{host.host_id},{code.hex()}",
                    "com.example.macdeck.test/androidx.test.runner.AndroidJUnitRunner", stdout=asyncio.subprocess.PIPE)
                output, _ = await process.communicate()
            finally:
                if usb:
                    subprocess.run(["adb", "-d", "reverse", "--remove", f"tcp:{port}"], check=True)
            print(output.decode(errors="replace"))
            if process.returncode or not re.search(rb"OK \([1-9][0-9]* tests\)", output):
                raise SystemExit("Android device tests failed")
            assert store.grid_rows == 4, "The emulator did not complete the WinDeck test"
            print("Android authenticated, switched folders and synced a 20-key deck.")
    finally:
        await host.stop()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(run(tmp))
