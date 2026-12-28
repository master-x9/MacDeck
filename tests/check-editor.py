"""Run the real Elgato plugin against a local SDK WebSocket and an isolated Swift host."""
import asyncio
import json
import os
from pathlib import Path
import sys
import tempfile
from websockets import serve


async def check(home):
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    host = await asyncio.create_subprocess_exec(sys.argv[1], "--editor-host", env=env)
    plugin = None
    result = asyncio.get_running_loop().create_future()

    async def handle(ws):
        thumbnails = {}

        async def emit(event, context, col=0, row=0, key=None):
            await ws.send(json.dumps(dict(event=event, action="com.jk.macdeck.phone", device="editor",
                context=context, payload=dict(coordinates=dict(column=col, row=row), settings=dict(keyID=key)))))

        async def catalog():
            while True:
                msg = json.loads(await ws.recv())
                if msg["event"] == "setImage" and msg["payload"]["image"]:
                    image = msg["payload"]["image"]
                    assert image.startswith("data:image/png;base64,iVBOR")
                    thumbnails[msg["context"]] = image
                if msg["event"] == "sendToPropertyInspector" and msg["payload"]["keys"] is not None:
                    assert msg["context"] == "slot"
                    return msg["payload"]["keys"]

        try:
            assert json.loads(await ws.recv()) == dict(event="registerPlugin", uuid="test")
            await emit("willAppear", "slot", 2, 1)
            await emit("sendToPlugin", "slot")
            keys = await catalog()
            assert [k["label"] for k in keys] == ["Child", "Copy", "Keyboard shortcut"]
            assert all(set(k) == {"id", "page", "label", "slot"} and k["page"] == "Work" for k in keys)
            assert "private" not in str(keys) and "MACRO|" not in str(keys)
            await emit("didReceiveSettings", "slot", 2, 1, keys[0]["id"])
            await emit("willAppear", "wide", 5, 0, keys[1]["id"])
            await emit("willAppear", "tall", 0, 2, keys[1]["id"])
            await emit("willAppear", "stale", 8, 5, "00000000-0000-0000-0000-000000000000")
            await emit("keyDown", "slot")
            while await catalog():
                pass  # On lock the host withdraws all choices.
            assert thumbnails["slot"] != thumbnails["wide"] == thumbnails["tall"] and "stale" not in thumbnails
            assert await catalog() == keys
            assert (await catalog())[0]["id"] != keys[0]["id"]
            for context in ("slot", "wide", "tall", "stale"):
                await emit("willDisappear", context)
            async with asyncio.timeout(4):
                while not (home / "removed").exists():
                    await asyncio.sleep(.02)
            result.set_result(True)
        except Exception as error:
            result.set_exception(error)

    try:
        async with asyncio.timeout(12), serve(handle, "127.0.0.1", 0) as server:
            port = server.sockets[0].getsockname()[1]
            plugin = await asyncio.create_subprocess_exec("node", "plugins/com.jk.macdeck.sdPlugin/plugin.js",
                "-port", str(port), "-registerEvent", "registerPlugin", "-pluginUUID", "test", env=env)
            await result
            assert await host.wait() == 0
            assert await plugin.wait() == 0
    finally:
        for process in (host, plugin):
            if process and process.returncode is None:
                process.kill()
                await process.wait()
    print("Stream Deck plugin registration, saved key picker, layout, tap, lock, replacement and disconnect passed")


with tempfile.TemporaryDirectory(dir="/tmp") as directory:
    asyncio.run(check(Path(directory)))
