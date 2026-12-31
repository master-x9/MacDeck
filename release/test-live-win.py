"""Check the release feed using a disposable Windows profile and a real installed 1.4.1 host."""
import runpy
from pathlib import Path
import asyncio, sys, time, os, subprocess, tempfile, json
from pywinauto import Desktop
from websockets import connect

h = runpy.run_path(str(Path(__file__).with_name("test-packaged-windows.py")))
dashboard = h["dashboard"]
desktop = Desktop(backend="win32")
data = Path(tempfile.mkdtemp())
store = data/"WinDeck"
p = subprocess.Popen([sys.argv[1],"--headless"], env=dict(os.environ,APPDATA=str(data)),cwd=data)

def wait_version(v):
    for _ in range(150):
        try:
            if dashboard()["appVersion"] == v:
                print("Running",v)
                return
        except OSError:
            pass
        for w in desktop.windows(title_re=".*[Ww]in[Dd]eck.*"):
            if "failed" in w.window_text().lower():
                raise RuntimeError([x.window_text() for x in w.children()])
        time.sleep(1)
    raise RuntimeError("Expected "+v)

wait_version("1.4.1")
asyncio.run(h["test_phone"]())
dashboard("grid_rows",{"rows":4})
saved = json.loads((store/"TrustedDevices.json").read_text())
client = saved["devices"][0]
host = (store/"host_id.txt").read_bytes()
dialog = desktop.window(title="WinDeck update",class_name="#32770")
if not dialog.exists(timeout=12):
    dashboard("check_updates",{})
dialog.wait("visible",timeout=45)
assert any("1.4.7" in i.window_text() for i in dialog.children())
dialog.child_window(control_id=6).click()
print("Accepted 1.4.7 through the installed updater")
wait_version("1.4.7")
assert host == (store/"host_id.txt").read_bytes()
assert saved == json.loads((store/"TrustedDevices.json").read_text())
assert dashboard()["gridRows"] == 4
async def reconnect():
    async with asyncio.timeout(25), connect("ws://127.0.0.1:62233",max_size=64<<20) as sock:
        phone=h["PhoneClient"](sock,client["clientID"])
        await phone.join(reports_page=True,compare=True)
        await phone.authenticate(client["secret"])
        assert (await phone.recv())["type"]=="pairingApproved"
        layout=await phone.recv()
        assert layout["dockSuffix"]==saved["dockSuffix"]
        assert any(page["name"]=="Desk Monitor" for page in (await phone.recv())["page"])
        for online in (True,False):
            await phone.send(command="PAGE_VISIBLE",dockOnline=online)
            while dashboard()["dockAddress"]!=("127.0.0.1" if online else None):
                await asyncio.sleep(.1)
asyncio.run(reconnect())
print("Host identity, grid, saved page, trusted reconnect and Stream Deck status passed")
