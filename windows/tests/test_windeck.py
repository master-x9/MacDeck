"""
Automated Unit Tests for WinDeck
Verifies models, icons, action engine, page store, and network protocol.
"""

import os
import sys
import json
import base64
import unittest
import unittest.mock
import asyncio

current_dir = os.path.dirname(os.path.abspath(__file__))
parent_dir = os.path.dirname(current_dir)
if parent_dir not in sys.path:
    sys.path.insert(0, parent_dir)

from models import (
    DeckPage, DeckTile, TileType, ServerMessage, ClientCommand,
    SystemControlAction, BrowserControlAction
)
from icons import get_icon, ICONS
from action_engine import ActionEngine
from page_store import PageStore, BrowserPageProvider, LOCKED_PAGE_ID, RUNNING_APPS_PAGE_ID
from network import NetworkManager


class TestWinDeck(unittest.TestCase):

    def test_models_serialization(self):
        tile_type = TileType(type="systemControl", action="volumeUp")
        tile = DeckTile(slotIndex=0, tileType=tile_type, customLabel="Vol+")
        page = DeckPage(name="Test Page", pageNumber=1, tiles=[tile] + [None] * 9)

        d = page.to_dict()
        self.assertEqual(d["name"], "Test Page")
        self.assertEqual(len(d["tiles"]), 10)
        self.assertIsNotNone(d["tiles"][0])
        self.assertIsNone(d["tiles"][1])

        # Test from_dict
        restored = DeckPage.from_dict(d)
        self.assertEqual(restored.name, "Test Page")
        self.assertEqual(restored.tiles[0].label, "Vol+")
        self.assertEqual(restored.tiles[0].tileType.action, "volumeUp")

    def test_client_command_parsing(self):
        raw = json.dumps({
            "command": "TRIGGER_SLOT",
            "pageID": LOCKED_PAGE_ID,
            "slotIndex": 4
        })
        cmd = ClientCommand.parse(raw)
        self.assertEqual(cmd.command, "TRIGGER_SLOT")
        self.assertEqual(cmd.pageID, LOCKED_PAGE_ID)
        self.assertEqual(cmd.slotIndex, 4)

        hello_raw = json.dumps({
            "command": "HELLO",
            "clientID": "test-client-123",
            "deviceName": "Pixel 8 Pro",
            "protocolVersion": 1
        })
        hello_cmd = ClientCommand.parse(hello_raw)
        self.assertEqual(hello_cmd.command, "HELLO")
        self.assertEqual(hello_cmd.clientID, "test-client-123")
        self.assertEqual(hello_cmd.deviceName, "Pixel 8 Pro")

    def test_server_messages(self):
        page = DeckPage(name="Main", pageNumber=1)
        sync_msg = ServerMessage.page_sync([page])
        parsed = json.loads(sync_msg)
        self.assertEqual(parsed["type"], "pageSync")
        self.assertIn("page", parsed)

        pong_msg = ServerMessage.pong()
        self.assertEqual(json.loads(pong_msg)["type"], "pong")


    def test_icons_validity(self):
        self.assertGreater(len(ICONS), 15)
        # Verify icons decode to valid PNG headers (bytes 1..4 = PNG)
        for name in ["volumeUp", "playPause", "desktop", "keepAwake", "screenshot"]:
            icon_b64 = get_icon(name)
            self.assertIsNotNone(icon_b64, f"Icon for {name} should exist")
            raw_bytes = base64.b64decode(icon_b64)
            self.assertTrue(raw_bytes.startswith(b"\x89PNG\r\n\x1a\n"), f"Icon {name} is not valid PNG")

    @unittest.mock.patch("action_engine.IS_WINDOWS", False)
    def test_action_engine(self):
        engine = ActionEngine()
        # Test safe execution on any platform
        engine.execute(TileType(type="systemControl", action="volumeUp"))
        engine.execute(TileType(type="browserControl", action="newTab"))
        engine.execute(TileType(type="shortcut", name="CTRL+SHIFT+ESC"))
        
        # Test keep awake toggle
        state1 = engine.toggle_keep_awake()
        self.assertTrue(state1)
        state2 = engine.toggle_keep_awake()
        self.assertFalse(state2)

    def test_page_store_operations(self):
        import tempfile
        temp_dir = tempfile.mkdtemp()
        store = PageStore(storage_dir=temp_dir)
        initial_count = len(store.pages)

        # Add page
        new_page = store.add_page("Gaming Deck")
        self.assertEqual(len(store.pages), initial_count + 1)
        self.assertEqual(store.selected_page_id, new_page.id)

        # Set tile
        store.set_tile(new_page.id, 0, DeckTile(
            slotIndex=0,
            tileType=TileType(type="systemControl", action="mute"),
            customLabel="Silent"
        ))
        self.assertEqual(new_page.tiles[0].label, "Silent")

        # Swap tiles
        store.swap_tiles(new_page.id, 0, 1)
        self.assertIsNone(new_page.tiles[0])
        self.assertEqual(new_page.tiles[1].label, "Silent")

        # Clear tile
        store.clear_tile(new_page.id, 1)
        self.assertIsNone(new_page.tiles[1])

        # Delete page
        store.delete_page(new_page.id)
        self.assertEqual(len(store.pages), initial_count)

    def test_legacy_windows_pages_omit_mac_controls(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            page = DeckPage(name="Saved", pageNumber=1)
            for slot, action in enumerate(["lockScreen", "unlockMac", "kbBrightnessUp", "dnd", "volumeUp"]):
                page.tiles[slot] = DeckTile(slot, TileType("systemControl", action=action))
            with open(os.path.join(directory, "pages.json"), "w") as file:
                json.dump([page.to_dict()], file)
            store = PageStore(storage_dir=directory)
            self.assertEqual([store.pages[0].tiles[i] for i in (0, 1, 3)], [None] * 3)
            self.assertEqual(store.pages[0].tiles[2].tileType.action, "kbBrightnessUp")
            self.assertEqual(store.pages[0].tiles[4].tileType.action, "volumeUp")
            self.assertNotIn(LOCKED_PAGE_ID, [p.id for p in store.all_pages])

    def test_network_handshake_and_trigger(self):
        import tempfile
        from websockets import connect, serve
        from websockets.exceptions import ConnectionClosed
        from phone_client import PhoneClient

        async def scenario(directory):
            engine = unittest.mock.Mock()
            store = PageStore(storage_dir=directory)
            net = NetworkManager(store, engine)
            page_id = store.pages[0].id
            trigger = {"command": "TRIGGER_SLOT", "pageID": page_id, "slotIndex": 0}
            async with serve(net._handle_client, "127.0.0.1", 0) as host:
                url = f"ws://127.0.0.1:{host.sockets[0].getsockname()[1]}"
                async with connect(url) as old:
                    await old.send('{"command":"HELLO","protocolVersion":1}')
                    self.assertEqual(json.loads(await old.recv()), {"type": "versionMismatch", "requiredVersion": 2})
                async with connect(url) as first, connect(url) as second:
                    phone = PhoneClient(first)
                    other = PhoneClient(second)
                    await phone.join()
                    await other.join("Other phone", rows=4)
                    self.assertEqual(len(net.available_phones), 2)
                    self.assertEqual(store.grid_rows, 2)

                    identity = next(p["id"] for p in net.available_phones if p["name"] == "Android")
                    await net.select_phone(identity)
                    code = net.pairing["code"]
                    await phone.authenticate(code)
                    self.assertEqual((await phone.recv())["type"], "pairingApproved")
                    self.assertEqual((await phone.recv())["type"], "pageSync")

                    # A third connection claiming the trusted ID cannot send actions.
                    async with connect(url) as untrusted:
                        await PhoneClient(untrusted, phone.client_id).join("Wrong phone")
                        impostor_id = next(p["id"] for p in net.available_phones if p["name"] == "Wrong phone")
                        await net.select_phone(impostor_id)
                        await untrusted.recv()
                        await untrusted.send(json.dumps(trigger))
                        with self.assertRaises(ConnectionClosed):
                            await untrusted.recv()
                    engine.execute.assert_not_called()
                    self.assertEqual(net.connected_client_id, phone.client_id)

                    # A valid frame is accepted once. Replaying it closes the session.
                    frame = phone.session.seal(json.dumps(trigger).encode())
                    await first.send(frame)
                    await phone.send(command="PING")
                    self.assertEqual((await phone.recv())["type"], "pong")
                    engine.execute.assert_called_once()
                    await first.send(frame)
                    with self.assertRaises(ConnectionClosed):
                        await first.recv()
                    engine.execute.assert_called_once()

                    # Remembered devices prove possession again with fresh nonces.
                    async with connect(url) as retry:
                        remembered = PhoneClient(retry, phone.client_id)
                        await remembered.join()
                        await remembered.authenticate(code)
                        self.assertEqual((await remembered.recv())["type"], "pairingApproved")
                        self.assertEqual((await remembered.recv())["type"], "pageSync")
                        other_id = next(p["id"] for p in net.available_phones if p["name"] == "Other phone")
                        await net.select_phone(other_id)
                        await other.authenticate(net.pairing["code"])
                        self.assertEqual((await other.recv())["type"], "pairingApproved")
                        self.assertEqual(store.grid_rows, 4)
                        self.assertEqual(net.connected_client_id, other.client_id)
                        await net.forget_device(other.client_id)
                        self.assertIsNone(store.trusted_devices.secret(other.client_id))

        with tempfile.TemporaryDirectory() as directory:
            asyncio.run(asyncio.wait_for(scenario(directory), timeout=12))

    def test_pairing_addresses_follow_the_active_local_network(self):
        import socket
        from types import SimpleNamespace
        def addr(value):
            return SimpleNamespace(family=socket.AF_INET, address=value)
        addresses = {"Lan": [addr("192.168.0.2"), addr("169.254.4.5"), addr("127.0.0.1"), addr("8.8.8.8")],
                     "Off": [addr("10.0.2.3")]}
        status = {"Lan": SimpleNamespace(isup=True), "Off": SimpleNamespace(isup=False)}
        with unittest.mock.patch("psutil.net_if_addrs", return_value=addresses), \
             unittest.mock.patch("psutil.net_if_stats", return_value=status):
            self.assertEqual(NetworkManager.local_addresses(), ["169.254.4.5", "192.168.0.2"])

    def test_dashboard_with_idle_browser_connection(self):
        import http.client
        import socket
        import threading
        from windeck import WinDeckHttpServer

        with WinDeckHttpServer(("127.0.0.1", 0), None) as server:
            server.state_etag = lambda: '"v1"'
            server.get_state = lambda *_: {"status": "waiting"}
            thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
            thread.start()
            try:
                # WebViews can pre-open a socket before sending a request on another one.
                with socket.create_connection(server.server_address), unittest.mock.patch("windeck.HTTP_PORT", server.server_port):
                    client = http.client.HTTPConnection(*server.server_address, timeout=2)
                    self.addCleanup(client.close)
                    client.request("GET", "/api/state")
                    reply = client.getresponse()
                    self.assertEqual(json.load(reply)["status"], "waiting")
                    client.request("GET", "/api/state", headers={"If-None-Match": reply.getheader("ETag")})
                    self.assertEqual(client.getresponse().status, 304)
                    client.request("POST", "/api/sync", "{}", {"Origin": "https://example.org", "Content-Type": "application/json"})
                    self.assertEqual(client.getresponse().status, 403)
            finally:
                server.shutdown()
                thread.join(2)

    def test_windeck_http_api(self):
        import tempfile
        from windeck import WinDeckApp, WinDeckHttpServer

        temp_dir = tempfile.mkdtemp()
        app = WinDeckApp(storage_dir=temp_dir)
        self.addCleanup(app.loop.close)

        # Create mock server instance with app context (without binding port)
        server = WinDeckHttpServer.__new__(WinDeckHttpServer)
        server.ctx = app

        # Test initial state
        state = server.get_state()
        self.assertIn("pages", state)
        self.assertIn("controlsLibrary", state)
        self.assertIn("status", state)
        self.assertIn("volumeUp", {act["action"] for act in state["controlsLibrary"]})
        self.assertNotIn("lockScreen", {act["action"] for act in state["controlsLibrary"]})

        # Test API add_page
        res = server.handle_api("/api/add_page", {"name": "Streaming"})
        self.assertTrue(res["success"])
        page_id = res["state"]["pages"][-1]["id"]
        self.assertEqual(res["state"]["pages"][-1]["name"], "Streaming")

        # Test API set_tile
        res = server.handle_api("/api/set_tile", {
            "pageId": page_id,
            "slotIndex": 2,
            "tileType": {"type": "systemControl", "action": "screenshot"}
        })
        self.assertTrue(res["success"])
        tile = res["state"]["pages"][-1]["tiles"][2]
        self.assertIsNotNone(tile)
        self.assertEqual(tile["tileType"]["action"], "screenshot")

        # Test API rename_page
        res = server.handle_api("/api/rename_page", {"pageId": page_id, "name": "OBS Studio"})
        self.assertEqual(res["state"]["pages"][-1]["name"], "OBS Studio")

        # Test API clear_tile
        res = server.handle_api("/api/clear_tile", {"pageId": page_id, "slotIndex": 2})
        self.assertIsNone(res["state"]["pages"][-1]["tiles"][2])

        # Test API set_toggles
        res = server.handle_api("/api/set_toggles", {"showRunningApps": False, "showBrowserControl": False})
        self.assertFalse(res["state"]["showRunningApps"])
        self.assertFalse(res["state"]["showBrowserControl"])


if __name__ == "__main__":
    unittest.main()
