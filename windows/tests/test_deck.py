"""Exercise saved decks, key playback and transport with an isolated host."""
import asyncio
import base64
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from websockets import connect, serve

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from action_engine import ActionEngine
from integrations import tile, OBS_ID
from models import DeckPage, DeckTile, TileType, ServerMessage
from network import NetworkManager
from page_store import PageStore, supported
from phone_client import PhoneClient
from windeck import WinDeckApp, WinDeckHttpServer


def step(action, delay=0):
    return dict(action=dict(type="systemControl", action=action), label=action, delayMs=delay)


class DeckTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = WinDeckApp(temp.name)
        self.store = self.app.page_store
        self.addCleanup(self.app.loop.close)
        self.server = WinDeckHttpServer.__new__(WinDeckHttpServer)
        self.server.ctx = self.app
        self.main = self.store.pages[0]

    def call(self, path, **kwargs):
        result = self.server.handle_api("/api/" + path, kwargs)
        self.assertTrue(result["success"], result.get("error"))

    @unittest.skipUnless(shutil.which("node"), "Node required for the editor grid test")
    def test_editor_grid(self):
        subprocess.run(["node", Path(__file__).with_name("grid.cjs")], check=True, timeout=10)

    def test_editing_never_navigates_the_phone(self):
        net = self.app.network
        net.set_status("connected", "Android")
        net.visible_page = self.main.id
        with patch.object(net, "switch_to_page") as show:
            self.call("add_page", name="Draft")
            draft = self.store.active_page
            self.assertFalse(self.server.get_state()["hasPhoneKeys"])
            self.assertFalse(self.server.handle_api("/api/sync", {})["success"])
            self.call("select_page", pageId=self.main.id)
            self.call("duplicate_page", pageId=self.main.id)
            copy = self.store.active_page
            self.call("delete_page", pageId=draft.id)
            self.assertEqual(self.server.get_state()["phonePageId"], self.main.id)
            show.assert_not_called()
            self.call("sync")
            show.assert_called_once_with(copy.id, force=True)

    def test_native_controls_preserve_custom_artwork(self):
        self.main.tiles[0].customIcon = True
        keys = json.loads(ServerMessage.page_sync([self.main]))["page"][0]["tiles"]
        self.assertTrue(keys[0]["hasCustomIcon"])
        self.assertEqual(keys[0]["iconData"], self.main.tiles[0].iconData)
        self.assertFalse(keys[1]["hasCustomIcon"])

    def test_folder_links_names_and_copies_survive_reload(self):
        before = Path(self.store.pages_file).read_bytes()
        self.call("create_folder", pageId=self.main.id, slotIndex=8, name="Audio")
        child = self.store.active_page
        self.assertEqual(child.tiles[0].tileType.pageID, self.main.id)
        self.assertEqual(child.tiles[0].label, "Back")
        self.call("rename_page", pageId=child.id, name="Studio")
        self.assertEqual(self.main.tiles[8].label, "Studio")
        self.call("copy_tile", sourcePageId=self.main.id, sourceSlotIndex=1, sourceTileId=self.main.tiles[1].id,
                  pageId=child.id, slotIndex=19)
        self.call("edit_tile", pageId=child.id, slotIndex=19, keyColor="amber")
        child.triggerApps = ["music.exe"]
        self.call("duplicate_page", pageId=child.id)
        saved = PageStore(storage_dir=self.store.storage_dir)
        self.assertEqual(before, Path(self.store.storage_dir, "pages-before-workflows.json").read_bytes())
        copied = saved.active_page
        self.assertEqual(copied.tiles[19].keyColor, "amber")
        self.assertEqual(copied.triggerApps, [])
        self.assertNotEqual(child.tiles[19].id, copied.tiles[19].id)
        self.assertNotEqual(self.main.tiles[1].id, child.tiles[19].id)
        saved.delete_page(child.id)
        self.assertIsNone(saved.pages[0].tiles[8])
        self.assertEqual([1, 2], [p.pageNumber for p in saved.pages])

    def test_legacy_rows_and_corrupt_file(self):
        original = self.main.to_dict()
        original["tiles"] = original["tiles"][:10]
        original["tiles"][2]["slotIndex"] = 9
        path = Path(self.store.pages_file)
        path.write_text(json.dumps([original]))
        page = PageStore(storage_dir=self.store.storage_dir).pages[0]
        self.assertEqual(len(page.tiles), 20)
        self.assertEqual(page.tiles[2].slotIndex, 2)
        path.write_text("incomplete")
        PageStore(storage_dir=self.store.storage_dir)
        self.assertEqual(next(path.parent.glob("pages.json.*.bak")).read_text(), "incomplete")

    def test_validation_is_atomic(self):
        good = step("playPause")
        for bad in [step("unknown"), step("sleepMac"), step("emptyTrash"), step("quitFrontmostApp"),
                    step("playPause", -1), step("volumeUp", True), step("mute", 60001),
                    dict(good, action={"type": "multiAction", "steps": [good, good]}),
                    dict(good, action={"type": "shortcut", "name": "CMD+L"}),
                    dict(good, action={"type": "pageLink", "pageID": self.main.id}), None]:
            self.assertFalse(supported(TileType("multiAction", steps=[good, bad])))
        for data in [dict(tileType=dict(type="multiAction", steps=[good])),
                     dict(tileType=dict(type="multiAction", steps=[good] * 17)),
                     dict(tileType=dict(type="systemControl", action=[])),
                     dict(tileType=dict(type="pageLink", pageID=self.main.id)),
                     dict(tileType=dict(type="pageLink", pageID="missing")),
                     dict(tileType=good["action"], keyColor="unknown"),
                     dict(tileType=good["action"], expectedTileId="outdated")]:
            before = self.main.tiles[0].to_dict()
            result = self.server.handle_api("/api/set_tile", dict(data, pageId=self.main.id, slotIndex=0))
            self.assertFalse(result["success"])
            self.assertEqual(self.main.tiles[0].to_dict(), before)

    def test_failed_save_warns_until_a_full_retry_succeeds(self):
        path = Path(self.store.pages_file)
        original = path.read_bytes()
        with patch("page_store.write_json_atomically", side_effect=OSError("Disk full")):
            self.call("rename_page", pageId=self.main.id, name="Music")
            self.assertTrue(self.server.get_state()["saveError"])
            self.assertEqual(original, path.read_bytes())
        tag = self.server.state_etag()
        self.store.save(settings_only=True)
        self.assertNotEqual(tag, self.server.state_etag())
        self.assertFalse(self.server.get_state()["saveError"])
        self.assertEqual("Music", json.loads(path.read_text())[0]["name"])

    def test_legacy_actions_supply_required_phone_fields(self):
        self.main.tiles[0] = DeckTile(0, TileType("website", url="https://example.com"))
        self.main.tiles[1] = DeckTile(1, TileType("app", name="Editor"))
        self.main.tiles[2] = DeckTile(2, TileType("app", bundleIdentifier="editor.exe"))
        faces = json.loads(ServerMessage.page_sync([self.main]))["page"][0]["tiles"]
        self.assertEqual("https://example.com", faces[0]["tileType"]["name"])
        self.assertEqual("Editor", faces[1]["tileType"]["bundleIdentifier"])
        self.assertEqual("App", faces[2]["tileType"]["name"])

    def test_late_website_icon_follows_moves_and_respects_replacements(self):
        target = dict(pageId=self.main.id, slotIndex=8)
        with patch.object(self.app.loop, "call_soon_threadsafe") as schedule, \
                patch("windeck.fetch_favicon", return_value="bmV3") as fetch:
            self.call("set_tile", **target, tileType=dict(type="website", name="Site", url="https://example.org"))
            key = self.main.tiles[8]
            self.assertTrue(key.iconData)
            fetch.assert_not_called()
            load = schedule.call_args.args[-1]
            self.store.swap_tiles(self.main.id, 8, 7)
            load()
            self.assertEqual("bmV3", self.main.tiles[7].iconData)
            key.iconData, key.customIcon = "custom", True
            load()
            self.assertEqual("custom", key.iconData)
            self.call("edit_tile", pageId=self.main.id, slotIndex=7, customIcon=None)
            self.call("set_tile", pageId=self.main.id, slotIndex=7, tileType=step("mute")["action"])
            before = self.store.revision
            schedule.call_args.args[-1]()
            self.assertEqual(before, self.store.revision)
            self.assertNotEqual("bmV3", self.main.tiles[7].iconData)

    def test_idle_dashboard_and_live_updates(self):
        tag = self.server.state_etag()
        self.assertEqual(tag, self.server.state_etag())
        self.call("edit_tile", pageId=self.main.id, slotIndex=2, keyColor="teal")
        self.assertNotEqual(tag, self.server.state_etag())
        self.store.save = Mock()
        self.store.set_browser_active(True)
        self.store.save.assert_not_called()
        before = tile(OBS_ID, 0, "obsControl", "StartRecord", "Start")
        after = tile(OBS_ID, 0, "obsControl", "StopRecord", "Stop")
        self.assertNotEqual(before.id, after.id)

    def test_failed_marketplace_save_does_not_add_a_page(self):
        pack = self.server.handle_api("/api/marketplace", {})["packs"][0]
        before = self.store.profile()
        with patch("page_store.write_json_atomically", side_effect=OSError()):
            result = self.server.handle_api("/api/install_plugin", pack)
        self.assertFalse(result["success"])
        self.assertEqual(self.store.profile(), before)

    def test_dashboard_reuses_the_library_until_artwork_changes(self):
        icon = base64.b64encode(b"x" * 16384).decode()
        self.app.installed_apps = [dict(name=f"App {i}", path=f"{i}.exe", iconData=icon) for i in range(100)]
        first = self.server.get_state()
        version = first["libraryVersion"]
        update = self.server.handle_api("/api/rename_page", dict(pageId=self.main.id, name="Mix"), version)["state"]
        self.assertFalse(update.keys() & {"controlsLibrary", "installedApps", "websitesLibrary"})
        self.assertEqual("Mix", update["pages"][-1]["name"])
        self.assertEqual({**first, **update}, self.server.get_state())
        full, reused = len(json.dumps(self.server.get_state())), len(json.dumps(update))
        self.assertLess(reused, full // 10)
        print(f"Dashboard with 100 apps, one rename. Full {full} bytes, reused {reused} bytes")
        self.app.network.update_live(levels={"system":dict(detail="53%", level=53)})
        meter = self.server.get_state(version, update["layoutVersion"])
        self.assertNotIn("pages", meter)
        self.assertEqual(meter["keyStates"][self.main.tiles[4].id]["detail"], "53%")
        self.assertNotIn("iconData", json.dumps(meter))
        self.assertEqual({**first, **update, **meter}, self.server.get_state())
        self.assertLess(len(json.dumps(meter)), reused // 4)
        print(f"Dashboard meter update {len(json.dumps(meter))} bytes")
        with patch("windeck.get_app_icon", return_value="bmV3"), patch("windeck.fetch_favicon", return_value=None):
            self.app.refresh_artwork()
        updated = self.server.get_state(version)
        self.assertNotEqual(version, updated["libraryVersion"])
        self.assertEqual("bmV3", updated["installedApps"][0]["iconData"])

    def test_shortcuts_dispatch_only_valid_chords_and_release_keys(self):
        engine = ActionEngine()
        engine.press_key, engine.release_key = Mock(), Mock()
        engine.press_key.side_effect = [None, OSError()]
        with self.assertRaises(OSError):
            engine.execute_macro("Ctrl+S")
        engine.release_key.assert_called_once_with(0x11)
        for name in ("CTRL", "notAKey", "WIN+L", "F99", "CTRL+S+Z"):
            self.assertIsNone(engine.parse_macro(name))

    def test_static_artwork_reconstructs_full_deck(self):
        icon = base64.b64encode(bytes(range(256)) * 64).decode()
        page = DeckPage("Artwork", 1)
        page.tiles = [DeckTile(i, TileType("systemControl", action="mute"), iconData=icon) for i in range(20)]
        cache = {}
        before = json.loads(ServerMessage.page_sync([page], previous_icons=cache))["page"][0]
        page.tiles[2].customLabel = "Muted"
        full = ServerMessage.page_sync([page])
        diff = ServerMessage.page_sync([page], previous_icons=cache)
        self.assertLess(len(diff), len(full) // 100)
        print(f"20 × 16 KiB icons, one label changed. Full {len(full)} bytes, reused {len(diff)} bytes")
        rebuilt = json.loads(diff)
        for i, key in enumerate(rebuilt["page"][0]["tiles"]):
            self.assertTrue(key.pop("reuseIcon"))
            key["iconData"] = before["tiles"][i]["iconData"]
        self.assertEqual(rebuilt, json.loads(full))
        page.tiles[2].iconData = None
        removed = json.loads(ServerMessage.page_sync([page], previous_icons=cache))
        self.assertNotIn("reuseIcon", removed["page"][0]["tiles"][2])
        self.assertNotIn((page.id, 2), cache)


class PlaybackTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = PageStore(storage_dir=temp.name)
        self.engine = Mock(is_keep_awake_active=False)
        self.net = NetworkManager(self.store, self.engine)
        self.addCleanup(self.net.actions.shutdown)
        self.page = self.store.pages[0]

    def sequence(self, delay):
        key = DeckTile(8, TileType("multiAction", steps=[step("mute"), step("playPause", delay)]),
                       customLabel="Session")
        self.store.set_tile(self.page.id, 8, key)
        return key

    async def test_order_failure_cancellation_and_replacement(self):
        key = self.sequence(5)
        await self.net.execute_slot(self.page, 8, key.id)
        await self.net.workflows[key.id][0]
        self.assertEqual([call.args[0].action for call in self.engine.execute.call_args_list], ["mute", "playPause"])
        self.engine.execute.reset_mock()
        self.engine.execute.side_effect = RuntimeError()
        await self.net.execute_slot(self.page, 8, key.id)
        await self.net.workflows[key.id][0]
        self.engine.execute.assert_called_once()
        self.engine.execute.side_effect = None
        self.assertIsNotNone(self.net.action_error)
        for cancel in (True, False):
            self.engine.execute.reset_mock()
            started = asyncio.Event()
            loop = asyncio.get_running_loop()
            self.engine.execute.side_effect = lambda _: loop.call_soon_threadsafe(started.set)
            key = self.sequence(150)
            await self.net.execute_slot(self.page, 8, key.id)
            task = self.net.workflows[key.id][0]
            self.assertTrue(self.net.is_active(key))
            await asyncio.wait_for(started.wait(), 2)
            if cancel:
                await self.net.execute_slot(self.page, 8, key.id)
            else:
                self.store.clear_tile(self.page.id, 8)
            await asyncio.gather(task, return_exceptions=True)
            self.engine.execute.assert_called_once()
            self.assertFalse(self.net.is_active(key))

    async def test_compare_and_resize(self):
        self.net.loop = asyncio.get_running_loop()
        self.store.show_running_apps_page = False
        async with asyncio.timeout(8), serve(self.net._handle_client, "127.0.0.1", 0) as host:
            address = f"ws://127.0.0.1:{host.sockets[0].getsockname()[1]}"
            async with connect(address) as socket:
                client = PhoneClient(socket)
                await client.join(compare=True)
                phone = self.net.available_phones[0]["id"]
                await self.net.select_phone(phone)
                digits = await client.compare()
                while not self.net.pairing.get("digits"):
                    await asyncio.sleep(.01)
                self.assertFalse(await self.net.confirm_pairing(phone, "wrong"))
                self.assertTrue(await self.net.confirm_pairing(phone, digits))
                self.assertIsNone(self.store.trusted_devices.secret(client.client_id))
                await client.confirm()
                self.assertEqual((await client.recv())["type"], "pairingApproved")
                suffix = hashlib.md5(client.client_id.encode(), usedforsecurity=False).hexdigest()[:10].upper()
                for rows in [2, 4, 3]:
                    if rows == 4:
                        await self.net.set_grid_rows(rows)
                    elif rows == 3:
                        await client.send(command="SET_GRID", gridRows=rows)
                    self.assertEqual(await client.recv(), dict(type="gridLayout", gridRows=rows, dockSuffix=suffix))
                    self.assertEqual(len((await client.recv())["page"][0]["tiles"]), rows * 5)
                self.assertFalse(await self.net.set_grid_rows(5))
                saved = PageStore(storage_dir=self.store.storage_dir)
                self.assertEqual(saved.grid_rows, 3)
                saved.trusted_devices.trust("tablet", "Tablet", b"T" * 16)
                self.assertEqual(saved.trusted_devices.dock_suffix, suffix)
                self.assertNotEqual(saved.trusted_devices.secret(client.client_id), saved.trusted_devices.secret("tablet"))

    async def test_encrypted_drafts_and_reconnect(self):
        self.net.loop = asyncio.get_running_loop()
        self.store.show_running_apps_page = False
        async with asyncio.timeout(8), serve(self.net._handle_client, "127.0.0.1", 0) as host:
            address = f"ws://127.0.0.1:{host.sockets[0].getsockname()[1]}"
            async with connect(address) as socket:
                client = PhoneClient(socket)
                await client.join(reports_page=True)
                await self.net.select_phone(self.net.available_phones[0]["id"])
                code = self.net.pairing["code"]
                await client.authenticate(code)
                self.assertEqual((await client.recv())["type"], "pairingApproved")
                self.assertEqual([p["id"] for p in (await client.recv())["page"]], [self.page.id])
                await client.send(command="PAGE_VISIBLE", pageID=self.page.id)
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
                draft = self.store.add_page("Draft")
                self.store.set_tile(draft.id, 19, DeckTile(19, TileType("systemControl", action="mute")))
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
                self.store.set_tile(draft.id, 1, DeckTile(1, TileType("systemControl", action="mute")))
                ids = [p["id"] for p in (await client.recv())["page"]]
                self.assertEqual(ids, [self.page.id, draft.id])
                self.assertEqual(self.net.visible_page, self.page.id)
                self.net.switch_to_page(draft.id, force=True)
                self.assertEqual((await client.recv())["type"], "pageSync")
                self.assertEqual(await client.recv(), dict(type="switchToPage", pageID=draft.id))
                await client.send(command="PAGE_VISIBLE", pageID=draft.id)
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
            self.store.selected_page_id = self.page.id
            async with connect(address) as stale, connect(address) as socket:
                # The next HELLO can arrive before the previous challenge's close frame.
                await PhoneClient(stale, client.client_id).join()
                self.assertEqual(json.loads(await stale.recv())["type"], "secureChallenge")
                again = PhoneClient(socket, client.client_id)
                await again.join(reports_page=True)
                await stale.close()
                await again.authenticate(code)
                self.assertEqual((await again.recv())["type"], "pairingApproved")
                self.assertEqual((await again.recv())["type"], "pageSync")
                self.assertEqual(await again.recv(), dict(type="switchToPage", pageID=draft.id))
                self.store.clear_tile(draft.id, 1)
                self.assertEqual([p["id"] for p in (await again.recv())["page"]], [self.page.id])
                async with connect(address) as retry:
                    fresh = PhoneClient(retry, client.client_id)
                    await fresh.join()
                    self.assertIsNone(self.net.pairing)
                    await socket.close()
                    await fresh.authenticate(code)
                    self.assertEqual((await fresh.recv())["type"], "pairingApproved")
                    async with connect(address) as waiting:
                        await PhoneClient(waiting, client.client_id).join()
                        await self.net.disconnect_device(client.client_id)
                        self.assertIsNone(self.net.pairing)
                        self.assertIsNone(self.net.preferred_phone)

    async def test_encrypted_phone_page_links_stale_keys_sync_and_disconnect(self):
        self.net.loop = asyncio.get_running_loop()
        self.store.clear_tile(self.page.id, 7)
        child = self.store.add_page("Studio", parent=self.page, slot=7)
        self.store.selected_page_id = self.page.id
        widget = TileType("tool", action=dict(kind="widget", target="CPU", option="readout"))
        self.assertTrue(self.store.set_tile(child.id, 1, DeckTile(1, widget)))
        key = self.sequence(1000)
        self.store.set_tile(self.page.id, 19, DeckTile(19, TileType("systemControl", action="mute")))
        async with serve(self.net._handle_client, "127.0.0.1", 0) as host:
            async with connect(f"ws://127.0.0.1:{host.sockets[0].getsockname()[1]}") as socket:
                client = PhoneClient(socket)
                await client.join(reuse_icons=True, reports_page=True)
                await self.net.select_phone(self.net.available_phones[0]["id"])
                await client.authenticate(self.net.pairing["code"])
                self.assertEqual((await client.recv())["type"], "pairingApproved")
                main = (await client.recv())["page"][-2]
                self.assertEqual(len(main["tiles"]), 10)
                self.assertFalse(list(self.net.observed_keys()))
                await client.send(command="PAGE_VISIBLE", pageID=self.page.id)
                self.assertNotIn("steps", str(main["tiles"][8]))
                for slot in (0, 19):
                    await client.send(command="TRIGGER_SLOT", pageID=self.page.id, slotIndex=slot, tileID="old")
                await client.send(command="TRIGGER_SLOT", pageID=self.page.id, slotIndex=19)
                await client.send(command="PING")
                self.assertEqual((await client.recv())["type"], "pong")
                self.engine.execute.assert_not_called()
                self.net.update_live(readings={"CPU": {"detail": "31%", "samples": [31]}})
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
                await client.send(command="PAGE_VISIBLE", pageID=child.id)
                patch = await client.recv()
                self.assertTrue(patch["partial"])
                self.assertEqual([p["id"] for p in patch["page"]], [child.id])
                self.assertEqual(patch["page"][0]["tiles"][1]["detail"], "31%")
                self.assertEqual(patch["page"][0]["tiles"][1]["samples"], [31])
                self.assertIn(child.tiles[1], self.net.observed_keys())
                await client.send(command="PAGE_VISIBLE", pageID=None)
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
                self.assertFalse(list(self.net.observed_keys()))
                self.net.update_live(readings={"CPU": {"detail": "60%", "samples": [60]}})
                await client.send(command="PING")
                self.assertEqual(await client.recv(), dict(type="pong"))
                await client.send(command="PAGE_VISIBLE", pageID=child.id)
                self.assertEqual((await client.recv())["page"][0]["tiles"][1]["detail"], "60%")
                await client.send(command="PAGE_VISIBLE", pageID=self.page.id)
                await client.send(command="TRIGGER_SLOT", pageID=self.page.id, slotIndex=7, tileID=self.page.tiles[7].id)
                self.assertEqual(await client.recv(), dict(type="switchToPage", pageID=child.id))
                self.assertEqual(self.store.selected_page_id, self.page.id)
                await client.send(command="TRIGGER_SLOT", pageID=child.id, slotIndex=0, tileID=child.tiles[0].id)
                self.assertEqual(await client.recv(), dict(type="switchToPage", pageID=self.page.id))
                await self.net.execute_slot(self.page, 7, self.page.tiles[7].id)
                self.assertEqual(self.store.selected_page_id, child.id)
                self.store.rename_page(child.id, "Audio")
                self.assertTrue((await client.recv())["page"][-2]["tiles"][0]["reuseIcon"])
                await client.send(command="REQUEST_SYNC")
                self.assertIn("iconData", (await client.recv())["page"][-2]["tiles"][0])
                await client.send(command="TRIGGER_SLOT", pageID=self.page.id, slotIndex=8, tileID=key.id)
                update = await client.recv()
                self.assertTrue(update["partial"])
                self.assertTrue(next(p for p in update["page"] if p["id"] == self.page.id)["tiles"][8]["isActive"])
                task = self.net.workflows[key.id][0]
        await asyncio.wait_for(asyncio.gather(task, return_exceptions=True), 0.5)
        self.assertTrue(task.cancelled())
        self.assertFalse(self.net.sent_icons)
