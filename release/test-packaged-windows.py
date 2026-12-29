"""Run a frozen WinDeck in an isolated profile on a disposable Windows runner."""
import asyncio
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from urllib.request import Request, urlopen

from websockets import connect

windows = Path(__file__).resolve().parents[1] / "windows"
sys.path[:0] = [str(windows), str(windows / 'tests')]
from phone_client import PhoneClient


def dashboard(action="state", data=None):
    body = None if data is None else json.dumps(data).encode()
    request = Request("http://127.0.0.1:62234/api/" + action, data=body, headers={"Content-Type": "application/json"})
    with urlopen(request, timeout=8) as response:
        payload = json.load(response)
    if action != "state":
        assert payload.get("success"), action
    return payload


async def test_phone():
    packs = dashboard("marketplace", {})["packs"]
    assert len(packs) >= 6
    page = next(item for item in packs if item["name"] == "Desk Monitor")
    dashboard("install_plugin", page)
    async with asyncio.timeout(25), connect("ws://127.0.0.1:62233", max_size=64 << 20) as socket:
        phone = PhoneClient(socket)
        await phone.join("Candidate phone", rows=3, reuse_icons=True, reports_page=True, compare=True)
        entry = next(item for item in dashboard()["availablePhones"] if item["name"] == "Candidate phone")
        dashboard("select_phone", {"id": entry["id"]})
        digits = await phone.compare()
        while not dashboard()["pairing"].get("digits"):
            await asyncio.sleep(.05)
        dashboard("confirm_pairing", {"id": entry["id"], "digits": digits})
        await phone.confirm()
        assert (await phone.recv())["type"] == "pairingApproved"
        layout = await phone.recv()
        assert layout["type"] == "gridLayout" and len(layout["dockSuffix"]) == 10
        pages = (await phone.recv())["page"]
        monitor = next(p for p in pages if p["name"] == page["name"])
        assert len(monitor["tiles"]) == 15
        await phone.send(command="PAGE_VISIBLE", pageID=monitor["id"])
        while True:
            response = await phone.recv()
            if response["type"] == "pageSync":
                current = next((p for p in response["page"] if p["id"] == monitor["id"]), None)
                if current and "%" in current["tiles"][0].get("detail", ""):
                    break
        for online in (True, False):
            await phone.send(command="PAGE_VISIBLE", dockOnline=online)
            while dashboard()["dockAddress"] != ("127.0.0.1" if online else None):
                await asyncio.sleep(.05)
        assert dashboard()["connectedClientID"] == phone.client_id
    print("Packaged dashboard, catalog install, six-digit pairing, Stream Deck status and encrypted CPU updates passed.")


if __name__ == "__main__":
    executable = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        process = subprocess.Popen([str(executable), "--headless"], env=dict(os.environ, APPDATA=tmp), cwd=tmp)
        try:
            for _ in range(90):
                assert process.poll() is None, f"WinDeck exited with {process.returncode}"
                if (Path(tmp) / "WinDeck/host_id.txt").exists():
                    try:
                        if dashboard()["status"] == "waiting":
                            break
                    except OSError:
                        pass
                time.sleep(0.5)
            else:
                raise RuntimeError("The packaged WinDeck host did not start")
            asyncio.run(test_phone())
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(10)
