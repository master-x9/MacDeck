import asyncio
import json
import tempfile
import unittest
from unittest.mock import Mock, patch
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import deck_tools
from models import ClientCommand, DeckTile, ServerMessage, TileType
from network import NetworkManager
from page_store import PageStore, supported


def tool(kind, target, option):
    return TileType("tool", action=dict(kind=kind, target=target, option=option))


def step(action, delay=0):
    return dict(action=action.to_dict(), label="Step", delayMs=delay)


class KeyTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = PageStore(storage_dir=temp.name)
        self.page = self.store.pages[0]
        self.engine = Mock()
        self.net = NetworkManager(self.store, self.engine)
        self.addCleanup(self.net.actions.shutdown)
        self.text = tool("text", "My secret\nline two", "paste")
        self.volume = tool("volume", "Spotify.exe", "dial")
        self.switch = TileType("multiAction", steps=[step(self.text)],
                               alternate=dict(label="Back", steps=[step(TileType("systemControl", action="mute"))]))

    def add(self, action, slot=8):
        tile = DeckTile(slot, action, customLabel="My key")
        self.assertTrue(self.store.set_tile(self.page.id, slot, tile))
        return tile

    def test_private_round_trip(self):
        self.add(self.text)
        self.add(self.volume, 1)
        key = self.add(self.switch, 2)
        self.net.second_side.add(key.id)
        saved = PageStore(storage_dir=self.store.storage_dir)
        self.assertEqual(saved.pages, self.store.pages)
        data = ServerMessage.page_sync([self.page], display=self.net.display)
        for value in ["secret", "alternate", "Spotify.exe", "steps"]:
            self.assertNotIn(value, data)
        self.assertEqual(json.loads(data)["page"][0]["tiles"][2]["customLabel"], "Back")

    async def test_gestures_and_pointer_are_bound_to_the_current_key(self):
        pad = self.add(tool("trackpad", "pointer", "trackpad"))
        pad.span, pad.bindings = "large", {"hold": step(self.text)}
        self.store.notify_changes()
        self.assertEqual(PageStore(storage_dir=self.store.storage_dir).pages, self.store.pages)
        wire = ServerMessage.page_sync([self.page])
        self.assertNotIn("secret", wire)
        self.assertNotIn("bindings", wire)
        face = json.loads(wire)["page"][0]["tiles"][8]
        self.assertEqual(face["gestureLabels"], {"hold": "Step"})
        self.assertEqual(face["control"], "trackpad")
        self.assertEqual(face["span"], "large")
        self.net.sent_keys[(self.page.id, 8)] = pad.id
        self.net.active_phone = Mock()

        async def fire(kind, x=0, y=0, key=pad.id):
            req = dict(command="KEY_INPUT", pageID=self.page.id, tileID=key, slotIndex=8,
                       input=dict(kind=kind, dx=x, dy=y))
            await self.net._handle_trigger_slot(ClientCommand.parse(json.dumps(req)))

        await fire("hold")
        self.engine.execute.assert_called_once_with(self.text)
        await fire("move", 5, -23)
        self.engine.pointer.assert_called_once_with(dict(kind="move", dx=5, dy=-23))
        self.engine.reset_mock()
        for value in [513, -513, True, None, "bad", 0.5]:
            await fire("move", value)
        await fire("click", 1)
        await fire("previousApp", key=None)
        await fire("hold", key="stale")
        await fire("hold", True)
        await fire("double")
        await fire(["move"])
        with patch("deck_tools.interactive_desktop", return_value=False):
            await fire("hold")
            await fire("click")
        pad.tileType = self.text
        await fire("move", 12)
        self.engine.execute.assert_not_called()
        self.engine.pointer.assert_not_called()
        for bad in [{"hold":step(self.switch)}, {"else":step(self.text)}, {"up":step(self.text, 1)}, "oops"]:
            pad.bindings = bad
            with self.assertRaises(ValueError):
                self.store.import_profile(self.store.profile())

    def test_pointer_events_are_paired_and_use_relative_motion(self):
        from action_engine import ActionEngine
        api = Mock()
        api.GetCursorPos.return_value = (100, -60)
        con = type("Con", (), dict(MOUSEEVENTF_RIGHTDOWN=8, MOUSEEVENTF_RIGHTUP=16,
                                   MOUSEEVENTF_LEFTDOWN=2, MOUSEEVENTF_LEFTUP=4, MOUSEEVENTF_WHEEL=2048))
        with patch.dict(sys.modules, {"win32api": api, "win32con": con}):
            def send(kind, x=0, y=0):
                return ActionEngine.pointer(self.engine, dict(kind=kind, dx=x, dy=y))
            self.assertTrue(send("move", 12, 7))
            api.SetCursorPos.assert_called_once_with((112, -53))
            self.assertTrue(send("rightClick"))
            self.assertTrue(send("doubleClick"))
            self.assertTrue(send("scroll", -1, -2))
            self.assertEqual([call.args[0] for call in api.mouse_event.call_args_list], [24, 6, 6, 2048, 4096])
            self.assertTrue(send("previousApp"))
            self.engine.tap_combo.assert_called_once_with([0x12, 0x10], 9)
            self.assertFalse(send("key"))

    def test_import_relinks_pages_and_is_atomic(self):
        self.add(self.switch, 1)
        self.store.add_page("Tools", parent=self.page, slot=8)
        profile = self.store.profile()
        self.store.import_profile(profile)
        old, child, new, other = self.store.pages
        self.assertEqual(new.tiles[8].tileType.pageID, other.id)
        self.assertEqual(other.tiles[0].tileType.pageID, new.id)
        self.assertNotEqual(old.tiles[1].id, new.tiles[1].id)
        self.assertEqual(PageStore(storage_dir=self.store.storage_dir).pages, self.store.pages)
        backup = Path(self.store.storage_dir) / "WinDeck Before Import.json"
        self.assertEqual(json.loads(backup.read_text()), profile)
        before = self.store.profile()
        profile["pages"][0]["tiles"][8]["tileType"]["pageID"] = "missing"
        with self.assertRaises(ValueError):
            self.store.import_profile(profile)
        self.assertEqual(self.store.profile(), before)
        with patch("page_store.write_json_atomically", side_effect=OSError()):
            with self.assertRaises(OSError):
                self.store.import_profile(before)
        self.assertEqual(self.store.profile(), before)

    def test_invalid(self):
        for invalid in [tool("text", "", "copy"), tool("text", "a\0", "paste"),
                        tool("text", "é"*8200, "paste"), tool("volume", "C:/a.exe", "dial"),
                        tool("volume", "system", "paste"), TileType("tool", action={}),
                        TileType("multiAction", steps=[step(self.text)], alternate={}),
                        TileType("multiAction", steps=[step(self.text), step(self.volume)]),
                        TileType("multiAction", steps=[step(self.switch), step(self.text)])]:
            self.assertFalse(supported(invalid))

    async def test_switch_success_failure_cancellation_and_lock(self):
        key = self.add(self.switch)

        async def run():
            await self.net.execute_slot(self.page, 8, key.id)
            await self.net.workflows[key.id][0]

        await run()
        self.assertEqual(self.net.display(key)["displayLabel"], "Back")
        self.engine.execute.side_effect = RuntimeError()
        await run()
        self.assertTrue(self.net.is_active(key))
        self.engine.execute.side_effect = None
        await run()
        self.assertFalse(self.net.is_active(key))
        self.switch.steps[0]["delayMs"] = 100
        await self.net.execute_slot(self.page, 8, key.id)
        task = self.net.workflows[key.id][0]
        await asyncio.sleep(0)
        await self.net.execute_slot(self.page, 8, key.id)
        await asyncio.gather(task, return_exceptions=True)
        self.assertFalse(self.net.is_active(key))
        with patch.object(deck_tools, "interactive_desktop", return_value=False):
            self.assertFalse(await self.net.execute_slot(self.page, 8, key.id))
        self.assertEqual(self.engine.execute.call_count, 3)

    async def test_only_current_mixer_accepts_values(self):
        key = self.add(self.volume)
        self.net.sent_keys = {(self.page.id, 8): key.id}
        def change(level, identity=key.id):
            return self.net._handle_trigger_slot(ClientCommand("SET_LEVEL", self.page.id, 8, identity, value=level))
        with patch.object(deck_tools, "change_volume", return_value=dict(detail="44%", level=44)) as apply:
            for v in [None, False, -1, 101, 25.5, "25"]:
                await change(v)
            await change(44, None)
            await change(44, "stale")
            apply.assert_not_called()
            await change(44)
            apply.assert_called_once_with(self.volume.action, 44)
            self.assertEqual(self.net.display(key), dict(detail="44%", level=44, control="dial"))
            self.add(self.text)
            await change(44)
            self.engine.execute.assert_not_called()
            self.assertEqual(1, apply.call_count)

    async def test_spotify_only_targets_its_session(self):
        from datetime import timedelta
        from types import SimpleNamespace
        from unittest.mock import AsyncMock
        from spotify_player import Spotify
        player = Spotify()
        other = Mock(source_app_user_model_id="Player.exe")
        session = Mock(source_app_user_model_id="SpotifyAB.SpotifyMusic_abc!Spotify")
        session.try_toggle_play_pause_async = AsyncMock(return_value=True)
        session.try_get_media_properties_async = AsyncMock(return_value=Mock(title="Song", artist="Artist", thumbnail=None))
        session.get_playback_info.return_value = Mock(playback_status=SimpleNamespace(name="PLAYING"),
                                                      auto_repeat_mode=None, is_shuffle_active=False)
        session.get_timeline_properties.return_value = Mock(start_time=timedelta(), position=timedelta(seconds=15),
                                                           end_time=timedelta(seconds=60), last_updated_time=None)
        player.manager = Mock()
        player.manager.get_sessions.return_value = [other, session]
        await player.press("playPause")
        session.try_toggle_play_pause_async.assert_awaited_once()
        self.assertFalse((await player.snapshot(include_track=False))["shuffle"]["isActive"])
        session.try_get_media_properties_async.assert_not_awaited()
        face = (await player.snapshot())["playPause"]
        self.assertEqual(face, dict(detail="Song · Artist", progress=25, isActive=True))
        player.manager.get_sessions.return_value = [other]
        with self.assertRaises(deck_tools.ActionError):
            await player.press("next")
        self.assertFalse(other.mock_calls)

    async def test_slow_spotify_does_not_stall_live_readings(self):
        self.add(tool("spotify", "spotify", "playPause"), 0)
        self.add(tool("widget", "CPU", "readout"), 1)
        self.net.dashboard_seen = asyncio.get_running_loop().time()
        self.net.metrics.read = Mock(return_value={"CPU": {"detail": "25%", "samples": [25]}})
        started = asyncio.Event()

        async def stalled(include_track):
            if include_track:
                started.set()
            await asyncio.Event().wait()

        self.net.spotify.snapshot = stalled
        tasks = [asyncio.create_task(self.net.monitor_keys()), asyncio.create_task(self.net.monitor_spotify())]
        try:
            async with asyncio.timeout(2):
                await started.wait()
                while not self.net.readings:
                    await asyncio.sleep(0.01)
            self.assertEqual(self.net.readings, {"CPU": {"detail": "25%", "samples": [25]}})
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    def test_live_patch_budget_and_order(self):
        from models import DeckPage
        import base64
        icon = base64.b64encode(bytes(16384)).decode()
        pages = [DeckPage(f"Page {j}", j + 1, tiles=[
            DeckTile(i, tool("widget", "CPU", "readout"), iconData=icon) for i in range(20)]) for j in range(24)]
        prior, icons = {}, {}
        def send():
            return ServerMessage.page_sync(pages, previous_icons=icons, previous_pages=prior, partial=True)
        full = send()
        self.assertIsNone(send())
        pages[8].tiles[0].customLabel = "57%"
        patch = send()
        self.assertTrue(json.loads(patch)["partial"])
        self.assertEqual([p["id"] for p in json.loads(patch)["page"]], [pages[8].id])
        self.assertLess(len(patch), len(full) / 1000)
        print(f"24 pages × 20 keys, one reading. Full {len(full)} bytes, changed page {len(patch)} bytes")
        def live(i):
            display = Mock(return_value={})
            message = ServerMessage.page_sync(pages, previous_icons=icons, previous_pages=prior,
                                              display=display, partial=True, live_page=pages[i].id)
            self.assertEqual(display.call_count, 20)
            return message
        pages[7].tiles[0].customLabel = "63%"
        self.assertIsNone(live(8))
        self.assertEqual(len(prior), 24)
        update = json.loads(live(7))["page"]
        self.assertEqual(update[0]["tiles"][0]["customLabel"], "63%")
        self.assertTrue(update[0]["tiles"][0]["reuseIcon"])
        self.assertEqual(len(icons), 24 * 20)
        self.assertIsNone(send())
        pages.reverse()
        self.assertNotIn("partial", json.loads(send()))

    def test_marketplace(self):
        from plugin_sdk import catalog, plugin_page
        packs = catalog()
        self.assertGreaterEqual(len(packs), 6)
        for pack in packs:
            page = plugin_page(pack)
            self.assertTrue(all(supported(key.tileType) for key in page.tiles if key))
            self.assertTrue(all(key.keyColor is None for key in page.tiles if key))
        for field in [dict(kind="developer"), dict(kind="website", value="file:///tmp/bad"),
                      dict(kind="system", value="emptyTrash"), dict(script="no")]:
            with self.assertRaises(ValueError):
                plugin_page(dict(packs[0], keys=[dict(packs[0]["keys"][0], **field)]))

    async def test_only_visible_keys_are_sampled(self):
        self.page = self.store.add_page("Phone")
        cpu = self.add(tool("widget", "CPU", "readout"))
        hidden = self.add(tool("home", "switch.hidden", "turn_on"), 10)
        self.page = self.store.add_page("Editor")
        desk = self.add(tool("home", "light.desk", "toggle"), 15)
        self.assertFalse(list(self.net.observed_keys()))
        self.assertFalse(self.net.has_live_display())
        self.net.active_phone = Mock(rows=2, reports_page=False)
        self.assertTrue(self.net.has_live_display())
        self.assertIn(cpu, self.net.observed_keys())
        self.net.active_phone.reports_page = True
        self.assertFalse(self.net.has_live_display())
        self.assertFalse(list(self.net.observed_keys()))
        self.net.visible_page = self.store.pages[-2].id
        self.assertTrue(self.net.has_live_display())
        self.assertEqual(list(self.net.observed_keys()), [cpu])
        self.net.dashboard_seen = asyncio.get_running_loop().time()
        self.net.dashboard_rows = 4
        self.assertEqual(list(self.net.observed_keys()), [cpu, desk])
        self.net.home_server = Mock()
        self.net.home_server.state.return_value = {"detail": "On", "isActive": True}
        self.net.metrics.read = Mock(return_value={"CPU": {"detail": "10%", "samples": [10]}})
        tasks = [asyncio.create_task(self.net.monitor_home()), asyncio.create_task(self.net.monitor_keys())]
        try:
            async with asyncio.timeout(2):
                while not self.net.home or not self.net.readings:
                    await asyncio.sleep(0.01)
            self.net.home_server.state.assert_called_once_with("light.desk")
            self.net.metrics.read.assert_called_once_with({"CPU"})
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
        self.net.dashboard_seen -= 7
        self.net.active_phone.rows = 3
        self.assertEqual(list(self.net.observed_keys()), [cpu, hidden])

    async def test_home_assistant(self):
        from home_fixture import home_server
        from home_bridge import HomeServer
        with self.assertRaises(ValueError):
            HomeServer("http://example.org", "x")
        self.assertFalse(supported(tool("home", "lock.door", "toggle")))
        self.assertFalse(supported(tool("home", "light.x/../", "turn_on")))
        self.assertFalse(supported(tool("home", "scene.entry", "toggle")))
        with home_server() as fixture:
            server = HomeServer(f"http://127.0.0.1:{fixture.server_port}", "fixture")
            server.verify()
            self.assertFalse(server.state("light.desk")["isActive"])
            self.net.home_server = server
            key = self.add(tool("home", "light.desk", "toggle"))
            self.assertTrue(await self.net.execute_slot(self.page, 8, key.id))
            self.assertTrue(server.state("light.desk")["isActive"])
            with self.assertRaises(deck_tools.ActionError):
                server.state("switch.redirect")
            self.assertNotIn("fixture", json.dumps(self.store.profile()))

    async def test_host_only_program(self):
        import local_tasks
        root = self.store.storage_dir
        exe = Path(root, "sample.exe")
        exe.touch()
        command = dict(mode="run", directory=root, path=str(exe), arguments="two words\n--flag")
        action = local_tasks.store(root, command)
        self.assertTrue(supported(TileType("tool", action=action)))
        self.assertNotIn("flag", json.dumps(action))
        with patch("local_tasks.subprocess.Popen") as run:
            run.return_value.poll.return_value = 0
            await local_tasks.execute(root, action)
            self.assertEqual(run.call_args.args[0], [str(exe), "two words", "--flag"])
            self.assertFalse(run.call_args.kwargs["shell"])
            with self.assertRaises(deck_tools.ActionError):
                await local_tasks.execute(root, dict(action, option="open"))
            with self.assertRaises(deck_tools.ActionError):
                await local_tasks.execute(root, dict(action, target="../../some/path"))
            run.assert_called_once()
            run.return_value.poll.return_value = 7
            with self.assertRaisesRegex(deck_tools.ActionError, "status 7"):
                await local_tasks.execute(root, action)
            run.return_value.poll.return_value = None
            key = self.add(TileType("tool", action=action))
            for _ in range(2):
                async with asyncio.timeout(1):
                    self.assertTrue(await self.net.execute_slot(self.page, 8, key.id))
            task = self.net.workflows[key.id][0]
            async with asyncio.timeout(2):
                while run.return_value.poll.call_count < 3:
                    await asyncio.sleep(0.01)
            self.assertEqual(run.call_count, 3)
            self.assertEqual(self.net.display(key)["detail"], "Running")
            await self.net.stop()
            self.assertTrue(task.cancelled())
            run.return_value.kill.assert_not_called()

    def test_position_presets(self):
        from icons import get_icon
        from window_layout import relative, placement, POSITIONS
        self.assertEqual(len({get_icon(tool("window", "front", p).icon_name) for p in POSITIONS}), len(POSITIONS))
        work = (-1900, 30, 0, 1030)
        frame = (-2000, 0, -1050, 500)
        saved = dict(app="a.exe", display="1", **relative(frame, work))
        self.assertEqual(placement(saved, frame, (0, 0, 800, 600)), (0, 0, 400, 300))
        for position in POSITIONS:
            self.assertTrue(supported(tool("window", "front", position)))
            x, y, w, h = placement(position, frame, work)
            self.assertTrue(x >= work[0] and x + w <= work[2] and y >= work[1] and y + h <= work[3])
        workspace = tool("workspace", "saved", "restore")
        workspace.action["windows"] = [saved]
        self.assertTrue(supported(workspace))
        saved["x"] = 2.0
        self.assertFalse(supported(workspace))

    def test_readouts_and_soundboard(self):
        names = set(deck_tools.METRICS)
        metrics = deck_tools.Metrics()
        readings = metrics.read(names)
        self.assertEqual(set(readings), names)
        self.assertNotIn("samples", readings["Clock"])
        self.assertEqual(len(readings["Memory"]["samples"]), 1)
        with patch("psutil.virtual_memory", return_value=Mock(total=16 << 30, available=4 << 30)):
            for _ in range(35):
                memory = metrics.read({"Memory"})["Memory"]
            self.assertEqual(memory, {"detail": "12.0 GB used\n4.0 GB left", "samples": [75] * 30})
        self.assertEqual(deck_tools.rate(1048576, 1), "1.0 MB/s")
        self.assertEqual(deck_tools.rate(-1, 1), "0 KB/s")
        board = deck_tools.Soundboard()
        sound = tool("sound", r"C:\Sounds\Chime.wav", "toggle")
        self.assertFalse(supported(tool("sound", 'C:/a" play b.wav', "toggle")))
        with patch("os.path.isfile", return_value=True), patch("os.path.getsize", return_value=100), \
                patch.object(board, "command", return_value="playing") as play:
            self.assertTrue(board.press(sound.action))
            self.assertFalse(board.press(sound.action))
            self.assertTrue(play.call_args.args[0].startswith("close "))
            board.press(sound.action)
            play.return_value = "stopped"
            self.assertFalse(board.active())

    def test_paste_checks_foreground_and_clipboard_before_injecting(self):
        clipboard, gui, proc = Mock(), Mock(), Mock()
        gui.GetForegroundWindow.return_value = 10
        proc.GetWindowThreadProcessId.return_value = (20, -1)
        clipboard.GetClipboardData.return_value = "My secret\r\nline two"
        clipboard.GetClipboardSequenceNumber.side_effect = [4, 5, 6, 6, 7]
        with patch.dict(sys.modules, dict(win32clipboard=clipboard, win32gui=gui, win32process=proc,
                                          win32con=Mock(CF_UNICODETEXT=13, VK_CONTROL=17))), patch("time.sleep"):
            with self.assertRaises(deck_tools.ActionError):
                deck_tools.insert_text(self.text.action, self.engine)
            self.engine.tap_combo.assert_not_called()
            self.assertEqual(clipboard.CloseClipboard.call_count, 2)
            deck_tools.insert_text(self.text.action, self.engine)
            self.engine.tap_combo.assert_called_once_with([17], ord("V"))
            clipboard.SetClipboardText.assert_called_with("My secret\r\nline two", 13)
            gui.GetForegroundWindow.side_effect = [10, 10, 12]
            with self.assertRaises(deck_tools.ActionError):
                deck_tools.insert_text(self.text.action, self.engine)
            self.engine.tap_combo.assert_called_once()
            gui.GetForegroundWindow.side_effect = None
            clipboard.GetClipboardData.return_value = "a different clipboard"
            with self.assertRaisesRegex(deck_tools.ActionError, "clipboard changed"):
                deck_tools.insert_text(self.text.action, self.engine)
            self.engine.tap_combo.assert_called_once()
            self.assertEqual(clipboard.CloseClipboard.call_count, 8)

    def test_mixer_lists_available_audio_sessions(self):
        api, pythoncom = Mock(), Mock()
        sessions = [Mock() for _ in range(4)]
        for session, name in zip(sessions, ("Music.exe", "music.EXE", "Call.exe")):
            session.Process.name.return_value = name
        sessions[-1].Process = None
        api.AudioUtilities.GetAllSessions.return_value = sessions
        with patch.dict(sys.modules, {"pythoncom": pythoncom, "pycaw.pycaw": api}), patch.object(deck_tools, "sys", platform="win32"), \
                patch.object(deck_tools, "interactive_desktop", return_value=True) as unlocked:
            self.assertEqual(deck_tools.mixer_apps(), ["call.exe", "music.exe"])
            unlocked.return_value = False
            self.assertEqual(deck_tools.mixer_apps(), [])
            api.AudioUtilities.GetAllSessions.assert_called_once_with()
            api.AudioUtilities.GetSpeakers.assert_not_called()
            pythoncom.CoUninitialize.assert_called_once_with()

    def test_audio_sessions_are_isolated(self):
        a, b, master = Mock(), Mock(), Mock()
        channels = {"a.exe": [a, b], "system": [master]}
        for control in a, b:
            control.GetMute.return_value = False
            control.GetMasterVolume.return_value = 0.28
        with self.assertRaises(deck_tools.ActionError):
            deck_tools.volume_state(channels, "missing.exe", change=True, level=10)
        state = deck_tools.volume_state(channels, "a.exe", change=True, level=28)
        self.assertEqual(state["level"], 28)
        for control in a, b:
            control.SetMasterVolume.assert_called_once_with(0.28, None)
        self.assertFalse(master.mock_calls)
