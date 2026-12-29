"""
WinDeck Main Application Entry Point
Starts the WebSocket server (port 62233), mDNS advertiser (_macdeck._tcp),
local UI HTTP server (port 62234), system tray icon, and desktop WebView2 window.
"""

import os
import uuid
from copy import deepcopy
import sys
import json
import socket
import asyncio
import logging
import threading
import subprocess
import webbrowser
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

if __name__ == "__main__" and sys.platform == "win32" and getattr(sys, "frozen", False):
    import velopack
    velopack.App().run()

# Support PyInstaller standalone bundle path
if getattr(sys, "frozen", False):
    current_dir = getattr(sys, "_MEIPASS", os.path.dirname(sys.executable))
else:
    current_dir = os.path.dirname(os.path.abspath(__file__))

if current_dir not in sys.path:
    sys.path.insert(0, current_dir)

from models import DeckTile, TileType, SystemControlAction
from icons import get_icon, fetch_favicon, normalize_custom_icon, ICONS
from app_icons import get_app_icon
from browser_tabs import read_browser_tabs
from action_engine import ActionEngine, BROWSERS
from home_bridge import HomeServer
from page_store import PageStore, supported, supported_options, BROWSER_PAGE_ID, KEY_COLORS, write_json_atomically
from integrations import OBS, OBS_ID, CALL_ID, discord_call, monitor
from network import NetworkManager, PORT as WS_PORT

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s"
)
logger = logging.getLogger("WinDeck")

UI_DIR = os.path.join(current_dir, "ui")
HTTP_PORT = 62234


# -----------------------------------------------------------------------------
# Local Web & API Server
# -----------------------------------------------------------------------------
class WinDeckApiHandler(SimpleHTTPRequestHandler):
    """Serves static UI files and handles JSON API calls from app.js."""

    timeout = 15

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=UI_DIR, **kwargs)

    def log_message(self, format, *args):
        # Silence routine static asset GET logs
        pass

    def do_GET(self):
        if self.headers.get("Host") not in (f"localhost:{HTTP_PORT}", f"127.0.0.1:{HTTP_PORT}"):
            self.send_error(403)
            return
        parsed = urlparse(self.path)
        if parsed.path == "/api/addresses":
            self._send_json(self.server.ctx.network.local_addresses())
        elif parsed.path == "/api/state":
            with self.server.api_lock:
                preview = self.headers.get("X-WinDeck-Preview")
                if preview in ("2", "3", "4"):
                    ctx = self.server.ctx
                    net = ctx.network
                    now = ctx.loop.time()
                    refresh = now - net.dashboard_seen >= 6 or net.dashboard_rows != int(preview)
                    net.dashboard_rows = int(preview)
                    net.dashboard_seen = now
                    if refresh:
                        ctx.loop.call_soon_threadsafe(net.home_refresh.set)
                etag = self.server.state_etag()
                data = None
                if self.headers.get("If-None-Match") != etag:
                    data = self.server.get_state(self.headers.get("X-WinDeck-Library"),
                                                 self.headers.get("X-WinDeck-Layout"))
            if data is None:
                self.send_response(304)
                self.send_header("ETag", etag)
                self.end_headers()
            else:
                self._send_json(data, etag)
        else:
            super().do_GET()

    def do_POST(self):
        # Pairing decisions and credentials come only from the local dashboard.
        host = self.headers.get("Host", "")
        if host not in (f"localhost:{HTTP_PORT}", f"127.0.0.1:{HTTP_PORT}") or self.headers.get("Origin", f"http://{host}") != f"http://{host}" or self.headers.get_content_type() != "application/json":
            self.send_error(403)
            return
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            limit = (64 if parsed.path == "/api/import_profile" else 8) * 1024 * 1024
            if parsed.path in ("/api/preview_plugin", "/api/install_plugin"):
                limit = 65_536
            if not 0 < length <= limit:
                self.send_error(413)
                return
            body = json.loads(self.rfile.read(length))
            if not isinstance(body, dict):
                raise ValueError("Expected an object")
        except (ValueError, RecursionError):
            self._send_json({"success": False, "error": "Invalid request."})
            return

        with self.server.api_lock:
            response = self.server.handle_api(parsed.path, body, self.headers.get("X-WinDeck-Library"))
        self._send_json(response)

    def _send_json(self, data, etag=None):
        payload = json.dumps(data).encode("utf-8")
        self.send_response(200)
        if etag:
            self.send_header("ETag", etag)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)


class WinDeckHttpServer(ThreadingHTTPServer):
    def __init__(self, server_address, app_context):
        super().__init__(server_address, WinDeckApiHandler)
        self.ctx = app_context
        # Serialize deck edits and snapshots without waiting on browser sockets.
        self.api_lock = threading.Lock()

    def state_etag(self):
        # Avoid rebuilding and transferring app icons while the dashboard is idle.
        ctx = self.ctx
        store, net = ctx.page_store, ctx.network
        signature = (ctx.library_id, net.live_revision, store.revision, store.selected_page_id, store.grid_rows, store.save_error,
                     net.status, net.connected_client_id, net.connected_device_name, net.visible_page, net.dock_address,
                     net.available_phones, net.pairing, tuple(net.workflows), net.action_error,
                     [(d["clientID"], d["deviceName"]) for d in store.trusted_devices.devices],
                     ctx.obs.status, ctx.action_engine.keyboard_backlight.state.copy(),
                     ctx.action_engine.is_keep_awake_active, ctx.launch_at_login, ctx.app_version)
        if signature != getattr(self, "_last_signature", None):
            self._last_signature = signature
            self._etag = f'"{uuid.uuid4().hex}"'
        return self._etag

    def get_state(self, library_version=None, layout_version=None):
        ctx = self.ctx
        lighting = ctx.action_engine.keyboard_backlight.state
        version = f"{ctx.library_id}-{int(lighting['supported'])}"
        store, net = ctx.page_store, ctx.network
        layout = f"{version}-{store.revision}"
        selected = store.user_page(store.selected_page_id) or store.active_page
        faces = {}
        if selected:
            for key in filter(None, selected.tiles):
                face = net.display(key)
                if net.is_active(key):
                    face = dict(face, isActive=True)
                if face:
                    faces[key.id] = face
        state = {
            "layoutVersion": layout,
            "keyStates": faces,
            "actionError": ctx.network.action_error,
            "homeAddress": ctx.network.home_server.address if ctx.network.home_server else "",
            "saveError": ctx.page_store.save_error,
            "gridRows": ctx.page_store.grid_rows,
            "appVersion": getattr(ctx, "app_version", None),
            "showOBS": ctx.page_store.show_obs,
            "showDiscord": ctx.page_store.show_discord,
            "obsPort": ctx.page_store.obs_port,
            "obsStatus": ctx.obs.status,
            "trustedDevices": [
                {"clientID": d["clientID"], "deviceName": d["deviceName"]}
                for d in ctx.page_store.trusted_devices.devices
            ],
            "launchAtLogin": ctx.launch_at_login,
            "selectedPageId": ctx.page_store.selected_page_id,
            "phonePageId": net.visible_page,
            "hasPhoneKeys": bool(selected and selected.has_keys(store.grid_rows)),
            "status": ctx.network.status,
            "connectedClientID": ctx.network.connected_client_id,
            "connectedDeviceName": ctx.network.connected_device_name,
            "dockAddress": ctx.network.dock_address,
            "availablePhones": ctx.network.available_phones,
            "pairing": ctx.network.pairing,
            "computerName": ctx.network.computer_name,
            "showRunningApps": ctx.page_store.show_running_apps_page,
            "showBrowserControl": ctx.page_store.show_browser_control_page,
            "keyboardBacklight": lighting,
            "libraryVersion": version,
        }
        if layout_version != layout or library_version != version:
            state["pages"] = [dict(page.to_dict(), readOnly=page.pageNumber <= 0) for page in store.all_pages]
        if library_version != version:
            state["controlsLibrary"] = [
                dict(name=act.display_name, action=act.value, badge=act.badge,
                     type="systemControl", iconData=get_icon(act.value))
                for act in SystemControlAction
                if lighting["supported"] or not act.value.startswith("kbBrightness")
            ]
            from icons import TOOL_ICONS
            state["toolIcons"] = {key: get_icon(key) for key in TOOL_ICONS}
            state["installedApps"] = [dict(app, type="app") for app in ctx.installed_apps]
            state["websitesLibrary"] = ctx.websites
        return state

    def handle_api(self, path: str, body: dict, library_version=None) -> dict:
        ctx = self.ctx
        ps = ctx.page_store

        if path in ("/api/marketplace", "/api/preview_plugin", "/api/install_plugin"):
            from plugin_sdk import catalog, plugin_page
            try:
                if path == "/api/marketplace":
                    return {"success": True, "packs": catalog()}
                plugin = plugin_page(body)
            except (ValueError, TypeError, OSError):
                return {"success": False, "error": "Invalid version 1 MacDeck plugin."}
            if path == "/api/preview_plugin":
                return {"success": True}
            if len(ps.pages) >= 256:
                return {"success": False, "error": "This deck already has 256 pages."}
            for item in plugin.tiles:
                if item:
                    item.iconData = get_icon(item.tileType.icon_name)
            plugin.pageNumber = len(ps.pages) + 1
            try:
                ps.append_pages([plugin])
            except (ValueError, OSError):
                return {"success": False, "error": "Could not save the new page."}
            return {"success": True, "state": self.get_state(library_version)}

        if path == "/api/home":
            if sys.platform != "win32":
                return {"success": False, "error": "Credential Manager requires Windows."}
            try:
                if body.get("remove") is True:
                    HomeServer.remove()
                    server = None
                else:
                    server = HomeServer(body.get("address"), body.get("token"))
                    server.save()
            except Exception:
                return {"success": False, "error": "Check the server URL, token and Credential Manager."}
            ctx.network.home_server = server
            ctx.network.home = {}
            ctx.network.live_revision += 1
            ctx.loop.call_soon_threadsafe(ctx.network.home_refresh.set)
            return {"success": True, "state": self.get_state(library_version)}

        if path == "/api/local_task":
            import local_tasks
            action = body.get("action")
            if not isinstance(action, dict) or not supported(TileType("tool", action=action)) or action["kind"] != "developer":
                return {"success": False}
            return {"success": True, "task": local_tasks.load(ps.storage_dir, action)}

        if path == "/api/mixer_apps":
            from deck_tools import mixer_apps
            try:
                return {"success": True, "apps": mixer_apps()}
            except Exception:
                return {"success": False, "error": "Could not read audio sessions. Enter an executable name."}

        if path == "/api/capture_workspace":
            from window_layout import capture
            try:
                return {"success": True, "windows": capture()}
            except Exception:
                return {"success": False, "error": "Open some windows on an unlocked Windows desktop first."}
        if path == "/api/export_profile":
            profile = ps.profile()
            if len(json.dumps(profile)) > 64 * 1024 * 1024:
                return {"success": False, "error": "Reduce artwork to fit a 64 MB profile."}
            if not ctx.window:
                return {"success": True, "profile": profile}
            try:
                import webview
                mode = webview.FileDialog.SAVE if hasattr(webview, "FileDialog") else webview.SAVE_DIALOG
                result = ctx.window.create_file_dialog(mode, save_filename="WinDeck Profile.json",
                                                       file_types=("WinDeck profile (*.json)",))
                if result:
                    destination = result if isinstance(result, str) else result[0]
                    write_json_atomically(destination, profile)
                return {"success": True}
            except Exception:
                return {"success": False, "error": "Could not save the profile."}
        if path == "/api/import_profile":
            try:
                ps.import_profile(body)
            except (TypeError, ValueError, KeyError, AttributeError, RecursionError):
                return {"success": False, "error": "Invalid WinDeck profile. Check its pages, keys and links."}
            except OSError:
                return {"success": False, "error": "Could not write the deck backup or the new pages."}
            return {"success": True, "state": self.get_state(library_version)}

        if path == "/api/check_updates":
            if sys.platform != "win32" or not getattr(sys, "frozen", False):
                return {"success": False, "error": "Install WinDeck with WinDeck-Setup.exe to use in-app updates."}
            ctx.update_requested.set()
            return {"success": True}
        if path == "/api/support":
            return {"success": webbrowser.open("https://razorpay.com/payment-button/pl_U4vUQoRiH5pQbQ/view")}
        if path == "/api/sync":
            if ctx.network.status != "connected":
                return {"success": False, "error": "Connect a phone first."}
            page = ps.active_page
            if not page or not page.has_keys(ps.grid_rows):
                return {"success": False, "error": "Add a key that fits your phone layout first."}
            ctx.network.switch_to_page(page.id, force=True)
            return {"success": True}

        page_id, slot = body.get("pageId"), body.get("slotIndex")
        page = ps.user_page(page_id)
        slot_actions = ("/api/set_tile", "/api/edit_tile", "/api/clear_tile",
                        "/api/copy_tile", "/api/create_folder")
        if path in slot_actions:
            if not page or type(slot) is not int or not 0 <= slot < len(page.tiles):
                return {"success": False, "error": "Choose a key on an editable page."}
            current_id = page.tiles[slot].id if page.tiles[slot] else None
            if "expectedTileId" in body and current_id != body["expectedTileId"]:
                return {"success": False, "error": "This key changed. Select it again."}
            if body.get("keyColor") not in KEY_COLORS:
                return {"success": False, "error": "Invalid key color."}
            if body.get("customLabel") is not None and not isinstance(body["customLabel"], str):
                return {"success": False, "error": "Enter a text label."}
        if path in ("/api/set_tile", "/api/edit_tile") and "localTask" in body:
            import local_tasks
            try:
                action = local_tasks.store(ps.storage_dir, body["localTask"])
            except (ValueError, OSError):
                return {"success": False, "error": "Choose a local file, or an .exe and a valid working folder."}
            if path == "/api/set_tile":
                body["tileType"] = {"type": "tool", "action": action}
            else:
                body["tool"] = action
        name = body.get("name", "New Page" if path == "/api/add_page" else "")
        if path in ("/api/add_page", "/api/rename_page", "/api/create_folder"):
            if not isinstance(name, str) or not name.strip():
                return {"success": False, "error": "Enter a page name."}

        if path == "/api/select_page":
            if not any(p.id == page_id for p in ps.all_pages):
                return {"success": False, "error": "Page unavailable"}
            ps.selected_page_id = page_id
            ps.save(settings_only=True)

        elif path == "/api/add_page":
            ps.add_page(name)

        elif path == "/api/create_folder":
            if page.tiles[slot]:
                return {"success": False, "error": "Choose an empty key for the folder."}
            ps.add_page(name, parent=page, slot=slot)

        elif path == "/api/duplicate_page" and page:
            ps.add_page(page.name + " Copy", duplicate=page)

        elif path == "/api/delete_page":
            if not ps.delete_page(page_id):
                return {"success": False, "error": "Keep at least one editable page."}

        elif path == "/api/rename_page" and page:
            ps.rename_page(page_id, name)

        elif path == "/api/copy_tile":
            src = ps.user_page(body.get("sourcePageId"))
            index = body.get("sourceSlotIndex")
            if (not src or type(index) is not int or not 0 <= index < len(src.tiles) or not src.tiles[index]
                    or src.tiles[index].id != body.get("sourceTileId")):
                return {"success": False, "error": "The copied key has changed."}
            copy = deepcopy(src.tiles[index])
            copy.id = str(uuid.uuid4()).upper()
            if not ps.set_tile(page_id, slot, copy):
                return {"success": False, "error": "Choose another destination."}

        elif path == "/api/set_tile":
            data = body.get("tileType")
            if not isinstance(data, dict):
                return {"success": False, "error": "Choose an action."}
            tt = TileType.from_dict(data)
            if not supported(tt) or tt.type == "obsControl":
                return {"success": False, "error": "Invalid or unsupported action."}
            if tt.type in ("website", "app"):
                tt.name = tt.name or tt.default_label
                if tt.type == "app":
                    tt.bundleIdentifier = tt.bundleIdentifier or tt.name
            if tt.icon_name.startswith("kbBrightness") and not ctx.action_engine.keyboard_backlight.state["supported"]:
                return {"success": False, "error": ctx.action_engine.keyboard_backlight.state["message"]}
            icon = get_icon(tt.icon_name)
            if tt.type == "app":
                icon = get_app_icon(tt.bundleIdentifier, tt.name or "App")

            tile = DeckTile(slot, tt, customLabel=body.get("customLabel") or None,
                            iconData=icon, keyColor=body.get("keyColor"))
            if not ps.set_tile(page_id, slot, tile):
                return {"success": False, "error": "Choose an available page or key."}
            if tt.type == "website":
                ctx.load_website_icon(page, tile)

        elif path == "/api/edit_tile":
            tile = page.tiles[slot]
            if not tile:
                return {"success": False, "error": "Choose a configured key."}
            if "steps" in body:
                kind = TileType("multiAction", steps=body["steps"], alternate=body.get("alternate"))
                if tile.tileType.type != "multiAction" or not supported(kind):
                    return {"success": False, "error": "Check the actions and delays."}
                tile = deepcopy(tile)
                tile.tileType = kind
                tile.id = str(uuid.uuid4()).upper()
            if "tool" in body:
                kind = TileType("tool", action=body["tool"])
                if (tile.tileType.type != "tool" or not supported(kind)
                        or kind.action["kind"] != tile.tileType.action["kind"]):
                    return {"success": False, "error": "Check this action’s settings."}
                tile = deepcopy(tile)
                tile.tileType = kind
                tile.id = str(uuid.uuid4()).upper()
            if "span" in body or "bindings" in body:
                tile = deepcopy(tile)
                tile.span = body.get("span", tile.span)
                bindings = body.get("bindings", tile.bindings)
                if bindings != tile.bindings:
                    tile.id = str(uuid.uuid4()).upper()
                    tile.bindings = bindings
            if not supported_options(tile):
                return {"success": False, "error": "Check the size and gestures. Dials and sliders reserve vertical swipes."}
            icon = tile.iconData
            custom = tile.customIcon
            if "customIcon" in body:
                if body["customIcon"] is None:
                    kind = tile.tileType
                    icon = get_app_icon(kind.bundleIdentifier, kind.name or "App") if kind.type == "app" else get_icon(kind.icon_name)
                    custom = False
                else:
                    try:
                        icon = normalize_custom_icon(body["customIcon"])
                        custom = True
                    except ValueError as error:
                        return {"success": False, "error": str(error)}
            with ps.save_lock:
                if "keyColor" in body:
                    tile.keyColor = body["keyColor"]
                if "customLabel" in body:
                    tile.customLabel = body["customLabel"] or None
                if "customIcon" in body:
                    tile.iconData, tile.customIcon = icon, custom
                page.tiles[slot] = tile
                ps.notify_changes()
            if "customIcon" in body and not custom and tile.tileType.type == "website":
                ctx.load_website_icon(page, tile)

        elif path == "/api/clear_tile":
            ps.clear_tile(page_id, slot)

        elif path == "/api/swap_tiles" and page:
            a, b = body.get("slotA"), body.get("slotB")
            if not all(type(i) is int and 0 <= i < len(page.tiles) for i in (a, b)):
                return {"success": False, "error": "Invalid key position."}
            if "sourceTileId" in body and (not page.tiles[a] or page.tiles[a].id != body["sourceTileId"]):
                return {"success": False, "error": "This key changed. Select it again."}
            ps.swap_tiles(page_id, a, b)

        elif path in ("/api/trigger_live_slot", "/api/trigger_slot", "/api/set_level"):
            key_id = body.get("tileId")
            if path == "/api/trigger_slot" and not key_id:
                return {"success": False, "error": "Choose a key to run."}
            if not ctx.loop.is_running():
                return {"success": False, "error": "The action service is starting."}

            async def run_key():
                current = next((p for p in ps.all_pages if p.id == page_id), None)
                if not current or (path == "/api/trigger_live_slot" and current.pageNumber > 0):
                    return False
                if path == "/api/set_level":
                    value = body.get("value")
                    return type(value) is int and await ctx.network.execute_slot(current, slot, key_id, level=value)
                return await ctx.network.execute_slot(current, slot, key_id)

            future = asyncio.run_coroutine_threadsafe(run_key(), ctx.loop)
            try:
                if not future.result(timeout=0.4):
                    return {"success": False, "error": "Key changed or unavailable. Check the deck."}
            except TimeoutError:
                pass  # Slow integrations finish on the action service and report errors via state.
            return {"success": True}

        elif path == "/api/page_triggers":
            page = next((p for p in ps.pages if p.id == body.get("pageId")), None)
            if page:
                page.triggerApps = [name.strip().casefold() for name in body.get("apps", "").split(",") if name.strip()]
                ps.notify_changes()

        elif path in ("/api/disconnect_device", "/api/forget_device", "/api/select_phone", "/api/cancel_pairing",
                       "/api/confirm_pairing", "/api/grid_rows"):
            if not ctx.loop.is_running():
                return {"success": False, "error": "The device service is starting. Try again shortly."}
            if path == "/api/disconnect_device":
                operation = ctx.network.disconnect_device(body.get("clientId"))
            elif path == "/api/forget_device":
                operation = ctx.network.forget_device(body.get("clientId"))
            elif path == "/api/confirm_pairing":
                operation = ctx.network.confirm_pairing(body.get("id"), body.get("digits"))
            elif path == "/api/grid_rows":
                operation = ctx.network.set_grid_rows(body.get("rows"))
            elif path == "/api/cancel_pairing":
                operation = ctx.network.cancel_pairing()
            else:
                operation = ctx.network.select_phone(body.get("id"), pair_again=body.get("pairAgain") is True)
            try:
                if asyncio.run_coroutine_threadsafe(operation, ctx.loop).result(timeout=4) is False:
                    return {"success": False, "error": "That phone is no longer available."}
            except Exception:
                return {"success": False, "error": "Could not reach the phone. Try again."}

        elif path == "/api/launch_at_login":
            try:
                ctx.launch_at_login = launch_setting(bool(body.get("enabled")))
            except OSError:
                return {"success": False, "error": "Windows could not update the startup setting."}

        elif path == "/api/obs_settings":
            port = body.get("port")
            if type(port) is not int or not 1 <= port <= 65535:
                return {"success": False, "error": "Enter a port between 1 and 65535."}
            password = body.get("password", "")
            if password or body.get("clearPassword"):
                try:
                    write_obs_password(password)
                except Exception:
                    return {"success": False, "error": "Could not save the OBS password in Windows Credential Manager."}
            else:
                password = ctx.obs.password
            ctx.obs.configure(port, password)
            ps.obs_port = port
            ps.notify_changes()

        elif path == "/api/set_toggles":
            if "showOBS" in body:
                ps.show_obs = bool(body["showOBS"])
            if "showDiscord" in body:
                ps.show_discord = bool(body["showDiscord"])
            if "showRunningApps" in body:
                ps.show_running_apps_page = body["showRunningApps"]
            if "showBrowserControl" in body:
                ps.show_browser_control_page = body["showBrowserControl"]
            if not any(p.id == ps.selected_page_id for p in ps.all_pages):
                ps.selected_page_id = ps.pages[0].id
            ps.notify_changes()
        else:
            return {"success": False, "error": "Unavailable action or page."}

        return {"success": True, "state": self.get_state(library_version)}


# -----------------------------------------------------------------------------
# WinDeck Application Context
# -----------------------------------------------------------------------------
def launch_setting(enabled=None):
    if sys.platform != "win32":
        return False
    import winreg
    path = r"Software\Microsoft\Windows\CurrentVersion\Run"
    with winreg.CreateKey(winreg.HKEY_CURRENT_USER, path) as key:
        if enabled:
            if getattr(sys, "frozen", False):
                args = [sys.executable]
            elif sys.argv[0].lower().endswith(".exe"):
                args = [os.path.abspath(sys.argv[0])]
            else:
                args = [os.path.join(os.path.dirname(sys.executable), "pythonw.exe"), os.path.abspath(__file__)]
            winreg.SetValueEx(key, "WinDeck", 0, winreg.REG_SZ, subprocess.list2cmdline(args + ["--tray-only"]))
        elif enabled is False:
            try:
                winreg.DeleteValue(key, "WinDeck")
            except FileNotFoundError:
                pass
        try:
            return bool(winreg.QueryValueEx(key, "WinDeck")[0])
        except FileNotFoundError:
            return False


def read_obs_password():
    if sys.platform != "win32":
        return ""
    import win32cred
    import pywintypes
    try:
        credential = win32cred.CredRead("WinDeck/OBS", win32cred.CRED_TYPE_GENERIC)
        return credential["CredentialBlob"].decode("utf-16-le")
    except pywintypes.error as exc:
        if exc.winerror != 1168:
            logger.warning("OBS credential unavailable")
        return ""


def write_obs_password(password):
    import win32cred
    win32cred.CredWrite({"Type": win32cred.CRED_TYPE_GENERIC, "TargetName": "WinDeck/OBS",
                         "CredentialBlob": password.encode("utf-16-le"),
                         "Persist": win32cred.CRED_PERSIST_LOCAL_MACHINE}, 0)


class WinDeckApp:
    def __init__(self, storage_dir=None):
        self.action_engine = ActionEngine()
        self.page_store = PageStore(action_engine=self.action_engine, storage_dir=storage_dir)
        self.existing_installation = os.path.isfile(os.path.join(self.page_store.storage_dir, "host_id.txt"))
        self.network = NetworkManager(page_store=self.page_store, action_engine=self.action_engine)
        self.launch_at_login = launch_setting()
        self.library_id = uuid.uuid4().hex
        self.installed_apps = self.action_engine.discover_installed_apps()
        self.websites = [dict(name=name, url=url, type="website", iconData=get_icon("website")) for name, url in
                         [("Google", "https://google.com"), ("YouTube", "https://youtube.com"),
                          ("GitHub", "https://github.com"), ("Instagram", "https://instagram.com"),
                          ("Reddit", "https://reddit.com")]]
        self.obs = OBS(self.page_store.obs_port, read_obs_password())
        self.network.obs = self.obs
        self.network.home_server = HomeServer.load()
        self.loop = asyncio.new_event_loop()
        self.quit = threading.Event()
        self.update_requested = threading.Event()
        self.app_version = None
        self.window = None
        self.http_server = None
        self.tray_icon = None

    def load_website_icon(self, page, tile):
        def load():
            icon = fetch_favicon(tile.tileType.url)
            if not icon:
                return
            with self.page_store.save_lock:
                if (self.page_store.user_page(page.id) is page and page.tiles[tile.slotIndex] is tile
                        and not tile.customIcon and icon != tile.iconData):
                    tile.iconData = icon
                    self.page_store.notify_changes()

        self.loop.call_soon_threadsafe(self.loop.run_in_executor, None, load)

    def refresh_artwork(self):
        for app in self.installed_apps:
            app["iconData"] = get_app_icon(app["path"], app["name"])
        for website in self.websites:
            website["iconData"] = fetch_favicon(website["url"]) or get_icon("website")
        self.library_id = uuid.uuid4().hex
        changed = False
        # Repair artwork in existing decks as well as newly assigned tiles.
        for page in list(self.page_store.pages):
            for tile in list(page.tiles):
                if not tile or tile.customIcon:
                    continue
                kind = tile.tileType
                default = get_icon(kind.icon_name)
                previous = tile.iconData
                if previous and previous != default:
                    continue
                if kind.type == "app":
                    icon = get_app_icon(kind.bundleIdentifier, kind.name or "App")
                elif kind.type == "website":
                    icon = fetch_favicon(kind.url) or default
                else:
                    icon = default
                with self.page_store.save_lock:
                    if not tile.customIcon and tile.iconData == previous and icon != previous:
                        tile.iconData = icon
                        changed = True
        self.page_store.notify_changes(save=changed)

    def start_http_server(self):
        try:
            self.http_server = WinDeckHttpServer(("127.0.0.1", HTTP_PORT), self)
            t = threading.Thread(target=self.http_server.serve_forever, daemon=True)
            t.start()
            logger.info(f"UI dashboard running at http://localhost:{HTTP_PORT}")
        except Exception as e:
            logger.error(f"Failed to start HTTP server on port {HTTP_PORT}: {e}")

    def start_system_tray(self):
        """Creates a background system tray icon with menu."""
        try:
            import pystray
            from PIL import Image, ImageDraw

            # Generate tray icon (blue squircle with grid)
            icon_img = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
            d = ImageDraw.Draw(icon_img)
            d.rounded_rectangle([4, 4, 60, 60], radius=14, fill=(10, 132, 255, 255))
            d.rounded_rectangle([14, 14, 28, 28], radius=3, fill=(255, 255, 255, 240))
            d.rounded_rectangle([36, 14, 50, 28], radius=3, fill=(255, 255, 255, 240))
            d.rounded_rectangle([14, 36, 28, 50], radius=3, fill=(255, 255, 255, 240))
            d.rounded_rectangle([36, 36, 50, 50], radius=3, fill=(255, 255, 255, 240))

            def open_ui(icon, item):
                webbrowser.open(f"http://localhost:{HTTP_PORT}")

            def on_exit(icon, item):
                icon.stop()
                self.quit.set()
                if self.window:
                    self.window.destroy()

            menu = pystray.Menu(
                pystray.MenuItem("Open WinDeck", open_ui, default=True),
                pystray.MenuItem("Check for Updates…", lambda: self.update_requested.set(), enabled=bool(getattr(sys, "frozen", False))),
                pystray.MenuItem(f"PC: {self.network.computer_name}", None, enabled=False),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("Exit", on_exit)
            )

            self.tray_icon = pystray.Icon("WinDeck", icon_img, "WinDeck Host", menu)
            t = threading.Thread(target=self.tray_icon.run, daemon=True)
            t.start()
            logger.info("System tray icon initialized")
        except Exception as e:
            logger.debug(f"System tray icon not available: {e}")

    async def serve(self):
        await self.network.start_server()
        store = self.page_store
        tasks = [asyncio.create_task(monitor(store, OBS_ID, self.obs.page, lambda: store.show_obs)),
                 asyncio.create_task(monitor(store, CALL_ID, discord_call, lambda: store.show_discord)),
                 asyncio.create_task(self.network.monitor_keys()),
                 asyncio.create_task(self.network.monitor_home()),
                 asyncio.create_task(self.network.monitor_spotify()),
                 asyncio.create_task(self.refresh_windows())]
        try:
            while not self.quit.is_set():
                await asyncio.sleep(0.25)
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            await self.network.stop()
            await asyncio.to_thread(self.obs.configure, self.obs.port, self.obs.password)

    async def refresh_windows(self):
        previous_target = None
        had_call = False
        last_keyboard_check = -30
        while True:
            if time.monotonic() - last_keyboard_check >= 30:
                await self.action_engine.keyboard_backlight.refresh()
                last_keyboard_check = time.monotonic()
            self.action_engine.remember_foreground()
            self.page_store.refresh_running_apps()
            foreground = self.action_engine.foreground_executable()
            if foreground in BROWSERS and self.page_store.show_browser_control_page:
                tabs = await asyncio.to_thread(read_browser_tabs)
                if tabs != self.page_store.browser_tabs:
                    self.page_store.browser_tabs = tabs
                    if self.page_store.browser_active:
                        self.page_store.notify_changes(save=False)
            self.page_store.set_browser_active(foreground in BROWSERS)
            target = None
            discord = self.page_store.live_pages.get(CALL_ID) if self.page_store.show_discord else None
            has_call = discord is not None and discord.name != "Discord"
            if discord and (foreground == "discord.exe" or (has_call and not had_call)):
                target = CALL_ID
            elif self.page_store.show_obs and foreground in ("obs64.exe", "obs32.exe") and OBS_ID in self.page_store.live_pages:
                target = OBS_ID
            elif self.page_store.show_browser_control_page and foreground in BROWSERS:
                target = BROWSER_PAGE_ID
            if foreground and target is None:
                target = next((p.id for p in self.page_store.pages if foreground in p.triggerApps), None)
            if target and target != previous_target and self.network.status == "connected":
                self.network.switch_to_page(target)
            had_call = has_call and self.network.status == "connected"
            previous_target = target if self.network.status == "connected" else None
            await asyncio.sleep(2)

    def run(self, headless=False):
        self.start_http_server()
        if self.http_server is None:
            return
        threading.Thread(target=self.refresh_artwork, daemon=True).start()
        thread = threading.Thread(target=self.loop.run_until_complete, args=(self.serve(),))
        thread.start()
        self.start_system_tray()
        if sys.platform == "win32" and getattr(sys, "frozen", False):
            from app_updates import monitor_updates
            threading.Thread(target=monitor_updates, args=(self.quit, self.update_requested, self), daemon=True).start()
        try:
            if not headless:
                url = f"http://localhost:{HTTP_PORT}"
                try:
                    import webview
                    self.window = webview.create_window("WinDeck", url, width=1280, height=900,
                                                        min_size=(860, 620), background_color="#191919")
                    webview.start()  # WebView2 requires the main thread.
                    self.window = None
                    if not self.tray_icon:
                        return
                except Exception:
                    webbrowser.open(url)
            self.quit.wait()
        except KeyboardInterrupt:
            pass
        finally:
            self.quit.set()
            thread.join()
            self.loop.close()
            self.http_server.shutdown()
            self.http_server.server_close()
            if self.tray_icon:
                self.tray_icon.stop()


if __name__ == "__main__":
    headless_mode = "--headless" in sys.argv or "--tray-only" in sys.argv
    app = WinDeckApp()
    app.run(headless=headless_mode)
