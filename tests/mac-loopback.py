"""Use the protocol-2 test phone from the Windows suite against the native Mac host."""
import asyncio
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
from pathlib import Path
import sys
from phone_client import PhoneClient
from home_fixture import home_server
from websockets import connect, serve


async def read(path):
    while not path.is_file():
        await asyncio.sleep(.02)
    return path.read_text()


async def run(home):
    process = await asyncio.create_subprocess_exec(home / "check", "--loopback")
    try:
        async with asyncio.timeout(20):
            port = await read(home / "port")
            url = "ws://127.0.0.1:" + port
            async with connect(url) as socket:
                phone = PhoneClient(socket)
                await phone.join(name=home.name, rows=3, reuse_icons=True, reports_page=True)
                code = await read(home / "code")
                await phone.authenticate(code)
                assert (await phone.recv())["type"] == "pairingApproved"
                assert (await phone.recv()) == {"type": "lockStateChanged", "isLocked": False}
                main, child = (await phone.recv())["page"]
                assert len(main["tiles"]) == 15
                assert await phone.recv() == dict(type="switchToPage", pageID=main["id"])
                await phone.send(command="PAGE_VISIBLE", pageID=main["id"])
                # Selecting another page and creating a draft cannot steal the phone.
                (home / "edit-pages").touch()
                draft_sync = await phone.recv()
                assert draft_sync["type"] == "pageSync" and draft_sync["page"] == [main, child]
                (home / "first-key").touch()
                added = await phone.recv()
                assert added["type"] == "pageSync" and not added.get("partial")
                assert [p["id"] for p in added["page"][:2]] == [main["id"], child["id"]]
                assert len(added["page"]) == 3 and added["page"][2]["tiles"][0]["tileType"]["action"] == "mute"
                await phone.send(command="PING")
                assert await phone.recv() == dict(type="pong"), "Adding a key switched the phone"
                (home / "last-key").touch()
                removed = await phone.recv()
                assert removed["type"] == "pageSync" and [p["id"] for p in removed["page"]] == [main["id"], child["id"]]
                await phone.send(command="PING")
                assert await phone.recv() == dict(type="pong")
                (home / "show-page").touch()
                assert (await phone.recv())["page"] == [main, child]
                assert await phone.recv() == dict(type="switchToPage", pageID=child["id"])
                await phone.send(command="PAGE_VISIBLE", pageID=child["id"])
                await phone.send(command="PAGE_VISIBLE", pageID=main["id"])
                key = main["tiles"][2]
                assert key["control"] == "trackpad" and key["gestureLabels"] == {"hold": "Chime"}
                assert "private.wav" not in str(key) and "bindings" not in key
                for identity, kind in [(child["tiles"][0]["id"], "hold"), (key["id"], "right"), (key["id"], "hold")]:
                    await phone.send(command="KEY_INPUT", pageID=main["id"], slotIndex=2, tileID=identity,
                                     input=dict(kind=kind, dx=0, dy=0))
                failure = await phone.recv()
                assert failure["type"] == "error" and "audio file" in failure["message"]
                link = main["tiles"][0]
                assert link["tileType"] == dict(type="shortcut", name="Studio")
                await phone.send(command="TRIGGER_SLOT", pageID=main["id"], slotIndex=0, tileID=child["tiles"][0]["id"])
                assert (await phone.recv())["type"] == "error"
                await phone.send(command="TRIGGER_SLOT", pageID=main["id"], slotIndex=0, tileID=link["id"])
                assert await phone.recv() == dict(type="switchToPage", pageID=child["id"])
                (home / "rename").touch()
                patch = await phone.recv()
                assert patch["partial"] and patch["reportsPage"]
                delta = patch["page"][0]["tiles"][0]
                assert delta["customLabel"] == "Audio" and delta["reuseIcon"] and "iconData" not in delta
                await phone.send(command="REQUEST_SYNC")
                assert (await phone.recv())["page"][0]["tiles"][0]["iconData"] == link["iconData"]
                await phone.send(command="TRIGGER_SLOT", pageID=child["id"], slotIndex=0)
                assert await phone.recv() == dict(type="switchToPage", pageID=main["id"])
                await phone.send(command="TRIGGER_SLOT", pageID=main["id"], slotIndex=1, tileID=main["tiles"][1]["id"])
                running = await phone.recv()
                assert running["page"][0]["tiles"][1]["detail"] == "Running"
                (home / "lock").touch()
                assert await phone.recv() == dict(type="lockStateChanged", isLocked=True)
                locked = await phone.recv()
                assert locked["type"] == "switchToPage" and locked["pageID"] not in (main["id"], child["id"])
                await phone.send(command="KEY_INPUT", pageID=main["id"], slotIndex=2, tileID=key["id"],
                                 input=dict(kind="hold", dx=0, dy=0))
                await phone.send(command="TRIGGER_SLOT", pageID=main["id"], slotIndex=0, tileID=link["id"])
                await phone.send(command="REQUEST_SYNC")
                await phone.send(command="PING")
                assert await phone.recv() == dict(type="pong")
                (home / "unlock").touch()
                assert await phone.recv() == dict(type="lockStateChanged", isLocked=False)
                restored = await phone.recv()
                assert not restored.get("partial") and len(restored["page"]) == 2
                assert restored["page"][0]["tiles"][0]["iconData"] == link["iconData"]
                assert not restored["page"][0]["tiles"][1].get("detail")
                assert await phone.recv() == dict(type="switchToPage", pageID=main["id"])
                # A connected phone has not necessarily opened a page yet.
                (home / "add-clock").touch()
                hidden = await phone.recv()
                assert hidden["page"][1]["tiles"][1]["detail"] == "…"
                await phone.send(command="PAGE_VISIBLE", pageID=main["id"])
                (home / "add-clock").touch()
                delta = await phone.recv()
                assert delta["partial"] and delta["page"][0]["id"] == child["id"]
                assert delta["page"][0]["tiles"][1]["detail"] == "…"
                await phone.send(command="PAGE_VISIBLE", pageID=None)
                (home / "add-clock").touch()
                paused = await phone.recv()
                assert not paused.get("partial") and paused["page"][1]["tiles"][1]["detail"] == "…"
                await phone.send(command="REQUEST_SYNC")
                assert (await phone.recv())["page"][1]["tiles"][1]["detail"] == "…"
                await phone.send(command="PAGE_VISIBLE", pageID=child["id"])
                visible = await phone.recv()
                assert visible["partial"] and len(visible["page"]) == 1 and visible["page"][0]["id"] == child["id"]
                assert visible["page"][0]["tiles"][1]["detail"] not in ("", "…")
                await phone.send(command="PAGE_VISIBLE", pageID=main["id"])
                await phone.send(command="PING")
                assert await phone.recv() == dict(type="pong")
            async with connect(url) as stale, connect(url) as socket:
                # Only the first phone gets manually selected by the fixture.
                await PhoneClient(stale, phone.client_id).join()
                assert json.loads(await stale.recv())["type"] == "secureChallenge"
                trusted = PhoneClient(socket, phone.client_id)
                await trusted.join()
                await stale.close()
                await trusted.authenticate(code)
                assert (await trusted.recv())["type"] == "pairingApproved"
                assert (await trusted.recv())["type"] == "lockStateChanged"
                restored = (await trusted.recv())["page"]
                assert len(restored) == 2
                assert await trusted.recv() == dict(type="switchToPage", pageID=main["id"])
                synced = restored[0]["tiles"]
                assert len(synced) == 10 and synced[0]["iconData"] == link["iconData"]
                (home / "empty-deck").touch()
                assert (await trusted.recv())["page"] == []
                await trusted.send(command="REQUEST_SYNC")
                assert (await trusted.recv())["page"] == []
                async with connect(url) as retry:
                    fresh = PhoneClient(retry, phone.client_id)
                    await fresh.join()
                    await trusted.send(command="PING")
                    assert await trusted.recv() == dict(type="pong")
                    await socket.close()
                    await fresh.authenticate(code)
                    assert (await fresh.recv())["type"] == "pairingApproved"
            async with connect(url) as socket:
                tablet = PhoneClient(socket)
                await tablet.join(name=home.name, compare=True)
                digits = await tablet.compare()
                assert len(digits) == 6 and await read(home / "digits") == digits
                await tablet.confirm()
                try:
                    await asyncio.wait_for(socket.recv(), .15)
                except TimeoutError:
                    pass
                else:
                    raise AssertionError("Phone confirmation alone must not pair")
                (home / "confirm").touch()
                assert (await tablet.recv())["type"] == "pairingApproved"
                layout = await tablet.recv()
                assert layout["type"] == "gridLayout"
                assert layout["dockSuffix"] == hashlib.md5(phone.client_id.encode()).hexdigest()[:10].upper()
                assert tablet.client_id != phone.client_id
                assert (await tablet.recv())["type"] == "lockStateChanged"
                assert (await tablet.recv())["page"] == []
                (home / "resize").touch()
                assert await tablet.recv() == dict(type="gridLayout", gridRows=4)
                assert (await tablet.recv())["page"] == []
                await tablet.send(command="SET_GRID", gridRows=3)
                assert await tablet.recv() == dict(type="gridLayout", gridRows=3)
                assert (await tablet.recv())["page"] == []
        print("Mac six-digit comparison, live layout, encrypted pairing, page links, draft visibility, lock cancellation, live visibility, reuse, manual sync and trusted reconnect passed")
    finally:
        (home / "stop").touch()
        await asyncio.wait_for(process.wait(), 5)


async def check_obs(home):
    commands = []

    async def simulator(socket):
        await socket.send(json.dumps(dict(op=0, d={})))
        assert json.loads(await socket.recv())["op"] == 1
        await socket.send(json.dumps(dict(op=2, d={})))
        async for message in socket:
            req = json.loads(message)["d"]
            action = req["requestType"]
            scene = req.get("requestData", {}).get("sceneName")
            if scene or not action.startswith("Get"):
                commands.append(scene or action)
            if scene == "Disconnected":
                return
            if scene == "Timed out":
                continue
            if scene == "Cancelled":
                await asyncio.sleep(.25)
            ok = scene not in ("Rejected", "Cancelled")
            data = dict(requestId=req["requestId"], requestStatus=dict(result=ok))
            await socket.send(json.dumps(dict(op=7, d=data)))

    async with serve(simulator, "127.0.0.1", 0) as server:
        port = str(server.sockets[0].getsockname()[1])
        process = await asyncio.create_subprocess_exec(home / "check", "--obs", port)
        assert await asyncio.wait_for(process.wait(), 20) == 0
    assert commands == ["StartRecord", "StopRecord", "Intro", "StartRecord", "Rejected", "Cancelled", "Timed out", "Disconnected"], commands
    print("Mac sequences wait for OBS and stop on rejection, cancellation, timeout or disconnect")


async def check_stream_deck(home):
    calls = []

    class StreamDeck(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_DELETE(self):
            self.send_response(204)
            self.end_headers()

        def do_POST(self):
            assert self.path == "/mcp"
            rpc = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            method = rpc["method"]
            if method == "initialize":
                result = {"protocolVersion": "2025-06-18", "serverInfo": {"name": "Elgato Stream Deck"}}
            else:
                assert self.headers["Mcp-Session-Id"] == "fixture-session"
                if method == "notifications/initialized":
                    self.send_response(202)
                    self.end_headers()
                    return
                assert method == "tools/call"
                name = rpc["params"]["name"]
                args = rpc["params"]["arguments"]
                assert name == "generation_start" or args["generation_id"] == "generation"
                calls.append(name)
                if name == "generation_start":
                    result = {"structuredContent": {"generation_id": "generation"}}
                elif name == "action_list_executable":
                    count = calls.count(name)
                    actions = [{"id": f"fixture-action-{i}", "controller": "Keypad", "title": "Camera" if i == 0 else "",
                                "type_name": "Hotkey", "row": i // 8, "col": i % 8} for i in reversed(range(32))]
                    if count == 3:
                        actions = [actions[0], dict(actions[1], controller="Encoder"), dict(actions[2], plugin_missing=True)]
                    elif count == 5:
                        actions = []
                    elif count == 6:
                        actions = [dict(actions[0], current_state=1, states=[{"index": 1, "title": "Unmute"}])]
                    elif count == 7:
                        actions = [actions[0], actions[0]]
                    result = {"structuredContent": {"actions": actions}}
                    if count == 4:
                        result = {"isError": True, "content": [{"text": "No AI device found", "type": "text"}]}
                else:
                    assert name == "action_execute"
                    assert args["id"] == ("fixture-action-0" if calls.count(name) == 1 else "fixture-action-31")
                    result = {"isError": True} if calls.count(name) == 2 else {"structuredContent": {"status": "ok"}}
            payload = json.dumps({"jsonrpc": "2.0", "id": rpc["id"], "result": result})
            sse = method != "initialize"
            data = (f": connected\n\nevent: message\ndata: {payload}\n\n" if sse else payload).encode()
            self.send_response(200)
            self.send_header("Mcp-Session-Id", "fixture-session")
            self.send_header("Content-Type", "text/event-stream" if sse else "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    with ThreadingHTTPServer(("127.0.0.1", 0), StreamDeck) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            process = await asyncio.create_subprocess_exec(home / "check", "--stream-deck", str(server.server_port))
            assert await asyncio.wait_for(process.wait(), 12) == 0
            assert calls.count("action_execute") == 2 and calls.count("generation_start") == 1
        finally:
            server.shutdown()
    print("Stream Deck 8 fixture passed for 32 keys, JSON, SSE, stale taps, rejection, missing deck and recovery")


async def main():
    home = Path(sys.argv[1])
    await run(home)
    await check_obs(home)
    await check_stream_deck(home)
    with home_server() as server:
        process = await asyncio.create_subprocess_exec(home / "check", "--home", str(server.server_port))
        assert await asyncio.wait_for(process.wait(), 10) == 0
    print("Mac Home Assistant state, service and redirect checks passed")


asyncio.run(main())
