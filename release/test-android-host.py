"""Run the Android emulator suite against a disposable, loopback-only WinDeck."""
import asyncio
from pathlib import Path
import secrets
import sys
import tempfile
from unittest.mock import Mock
import uuid

from websockets.asyncio.server import serve

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'windows'))
from network import NetworkManager
from page_store import PageStore


async def run(directory):
    store = PageStore(storage_dir=directory)
    store.show_running_apps_page = False
    main = store.pages[0]
    store.clear_tile(main.id, 0)
    store.add_page("Studio", parent=main, slot=0)
    store.selected_page_id = main.id
    client, code = str(uuid.uuid4()), secrets.token_bytes(16)
    store.trusted_devices.trust(client, "Emulator", code)
    host = NetworkManager(store, Mock(is_keep_awake_active=False))
    host.loop = asyncio.get_running_loop()
    try:
        async with serve(host._handle_client, "127.0.0.1", 0, origins=[None]) as server:
            port = server.sockets[0].getsockname()[1]
            process = await asyncio.create_subprocess_exec(
                "bash", "gradlew", ":app:connectedDebugAndroidTest",
                f"-Pandroid.testInstrumentationRunnerArguments.testHost={port},{client},{code.hex()}",
                cwd=root / "android")
            if await process.wait():
                raise SystemExit("Android device tests failed")
            assert store.grid_rows == 4, "The emulator did not complete the WinDeck test"
            print("Android authenticated, switched folders and synced a 20-key deck.")
    finally:
        await host.stop()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(run(tmp))
