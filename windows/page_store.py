"""
WinDeck PageStore & Device Trust Store
Manages user-configured pages, dynamic pages (Running Apps, Browser Control, integrations),
and device pairing persistence in %APPDATA%/WinDeck/.
"""

import os
import hashlib
import re
import shutil
from copy import deepcopy
from urllib.parse import urlsplit
import tempfile
from threading import RLock
import sys
import json
import uuid
import logging
from datetime import datetime, timezone
from typing import List, Optional, Dict, Any, Callable
try:
    from .models import (
        DeckPage, DeckTile, TileType, SystemControlAction, BrowserControlAction
    )
    from .icons import get_icon, fetch_favicon
except ImportError:
    from models import (
        DeckPage, DeckTile, TileType, SystemControlAction, BrowserControlAction
    )
    from icons import get_icon, fetch_favicon

logger = logging.getLogger("WinDeck.PageStore")

# Well-known dynamic page UUIDs (matching MacDeck exactly)
RUNNING_APPS_PAGE_ID = "00000000-0000-0000-0000-000000000001"
LOCKED_PAGE_ID = "00000000-0000-0000-0000-000000000002"
BROWSER_PAGE_ID = "00000000-0000-0000-0000-000000000003"


KEY_COLORS = (None, "blue", "teal", "violet", "amber", "red")


def supported(tile_type, *, in_sequence=False):
    kind, action = tile_type.type, tile_type.action
    if any(value is not None and not isinstance(value, str)
           for key, value in vars(tile_type).items() if key not in ("steps", "alternate", "action")):
        return False
    if kind != "tool" and action is not None and not isinstance(action, str):
        return False
    if kind == "multiAction":
        def valid(steps, minimum=1):
            return isinstance(steps, list) and minimum <= len(steps) <= 16 and all(
                isinstance(step, dict) and isinstance(step.get("label"), str)
                and isinstance(step.get("action"), dict)
                and type(step.get("delayMs")) is int and 0 <= step["delayMs"] <= 60_000
                and supported(TileType.from_dict(step["action"]), in_sequence=True) for step in steps)
        side = tile_type.alternate
        return (not in_sequence and valid(tile_type.steps, 2 if side is None else 1) and
                (side is None or (isinstance(side, dict) and isinstance(side.get("label"), str)
                                   and 0 < len(side["label"].strip()) <= 100 and valid(side.get("steps")))))
    if tile_type.steps is not None or tile_type.alternate is not None:
        return False
    if kind == "tool":
        from deck_tools import supported_tool
        return supported_tool(action, in_sequence=in_sequence)
    if kind == "pageLink":
        return not in_sequence and bool(tile_type.pageID)
    if kind == "systemControl":
        if in_sequence and action in ("sleepMac", "emptyTrash", "quitFrontmostApp"):
            return False
        return action in SystemControlAction._value2member_map_
    if kind == "browserControl":
        return action in BrowserControlAction._value2member_map_
    if kind == "obsControl":
        return action in ("StartRecord", "StopRecord", "StartStream", "StopStream", "ToggleReplayBuffer") or (
            action in ("ToggleInputMute", "SetCurrentProgramScene") and bool(tile_type.name))
    if kind == "shortcut":
        from action_engine import ActionEngine
        return ActionEngine.parse_macro(tile_type.name or "") is not None
    if kind == "website":
        url = (tile_type.url or "").strip()
        try:
            parts = urlsplit(url if "://" in url else "https://" + url)
            return parts.scheme in ("http", "https") and bool(parts.hostname) and not any(c.isspace() for c in parts.hostname)
        except ValueError:
            return False
    return kind == "app" and bool(tile_type.bundleIdentifier or tile_type.name)


def supported_options(tile):
    if tile.span not in (None, "wide", "tall", "large"):
        return False
    if tile.bindings is None:
        return True
    if not isinstance(tile.bindings, dict):
        return False
    kinds = {"hold", "double", "left", "right", "up", "down"}
    action = tile.tileType.action
    if tile.tileType.type == "tool" and action["kind"] == "volume" and action["option"] != "mute":
        kinds -= {"up", "down"}
    return all(kind in kinds and isinstance(step, dict) and set(step) == {"label", "action", "delayMs"}
               and isinstance(step["label"], str) and 0 < len(step["label"]) <= 256
               and type(step["delayMs"]) is int and step["delayMs"] == 0
               and isinstance(step["action"], dict)
               and supported(TileType.from_dict(step["action"]), in_sequence=True)
               for kind, step in tile.bindings.items())


def get_storage_dir(custom_dir: Optional[str] = None) -> str:
    """Returns the persistent storage directory for WinDeck."""
    if custom_dir:
        os.makedirs(custom_dir, exist_ok=True)
        return custom_dir
    if sys.platform == "win32":
        base = os.environ.get("APPDATA", os.path.expanduser("~\\AppData\\Roaming"))
        path = os.path.join(base, "WinDeck")
    else:
        try:
            home_path = os.path.expanduser("~/.windeck")
            os.makedirs(home_path, exist_ok=True)
            return home_path
        except (PermissionError, OSError):
            path = os.path.abspath(os.path.join(os.path.dirname(__file__), ".windeck_data"))
    os.makedirs(path, exist_ok=True)
    return path


# -----------------------------------------------------------------------------
# Browser Control Page Provider
# -----------------------------------------------------------------------------
class BrowserPageProvider:
    """Fixed browser navigation control page layout."""
    browser_page_id = BROWSER_PAGE_ID

    @classmethod
    def get_browser_page(cls, tabs=None) -> DeckPage:
        actions = [
            (0, BrowserControlAction.switchTab1),
            (1, BrowserControlAction.switchTab2),
            (2, BrowserControlAction.switchTab3),
            (3, BrowserControlAction.switchTab4),
            (4, BrowserControlAction.switchTab5),
            (5, BrowserControlAction.back),
            (6, BrowserControlAction.forward),
            (7, BrowserControlAction.refresh),
            (8, BrowserControlAction.newTab),
            (9, BrowserControlAction.closeTab),
        ]
        tiles: List[Optional[DeckTile]] = [None] * 20
        for slot, act in actions:
            tab = (tabs or [])[slot] if slot < min(5, len(tabs or [])) else {}
            tiles[slot] = DeckTile(
                id=str(uuid.uuid5(uuid.UUID(cls.browser_page_id), f"{slot}:{tab.get('title', '')}")).upper(),
                slotIndex=slot,
                tileType=TileType(type="browserControl", action=act.value),
                iconData=tab.get("iconData") or get_icon(act.value),
                customLabel=tab.get("title") or act.display_name,
            )
        return DeckPage(
            id=cls.browser_page_id,
            name="Browser Control",
            pageNumber=0,
            tiles=tiles,
        )


# -----------------------------------------------------------------------------
# Trusted Device Store
# -----------------------------------------------------------------------------
def write_json_atomically(path, data):
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", delete=False,
                                         dir=os.path.dirname(path)) as file:
            temporary = file.name
            json.dump(data, file)
        os.replace(temporary, path)
    finally:
        if temporary and os.path.exists(temporary):
            os.unlink(temporary)


class TrustedDeviceStore:
    """Remember phones that have proved possession of a pairing secret."""

    def __init__(self, storage_dir: str):
        self.file_path = os.path.join(storage_dir, "TrustedDevices.json")
        self.devices: List[Dict[str, Any]] = []
        self.preferred = None
        self.dock_suffix = None
        try:
            with open(self.file_path, encoding="utf-8") as file:
                data = json.load(file)
            if isinstance(data, dict):
                self.devices = [d for d in data.get("devices", []) if d.get("secret")]
                self.preferred = data.get("preferred")
                suffix = data.get("dockSuffix")
                if isinstance(suffix, str) and re.fullmatch("[A-F0-9]{10}", suffix):
                    self.dock_suffix = suffix
        except FileNotFoundError:
            pass
        except (OSError, ValueError, TypeError, AttributeError):
            logger.warning("Could not load trusted devices")

    def secret(self, client_id):
        entry = next((d for d in self.devices if d.get("clientID") == client_id), None)
        if not entry:
            return None
        try:
            secret = bytes.fromhex(entry["secret"])
            return secret if len(secret) == 16 else None
        except (ValueError, TypeError):
            return None

    def trust(self, client_id: str, device_name: str, secret: bytes):
        if not self.dock_suffix:
            # Match Android's UUID.nameUUIDFromBytes prefix for the existing preferred phone.
            source = self.preferred if self.secret(self.preferred) else client_id
            self.dock_suffix = hashlib.md5(source.encode(), usedforsecurity=False).hexdigest()[:10].upper()
        self.devices = [d for d in self.devices if d.get("clientID") != client_id] + [{
            "clientID": client_id,
            "deviceName": device_name,
            "lastConnected": datetime.now(timezone.utc).isoformat(),
            "secret": secret.hex(),
        }]
        self.preferred = client_id
        self.save()

    def forget(self, client_id: str):
        self.devices = [d for d in self.devices if d.get("clientID") != client_id]
        if self.preferred == client_id:
            self.preferred = None
        self.save()

    def save(self):
        try:
            write_json_atomically(self.file_path, {"devices": self.devices, "preferred": self.preferred,
                                                  "dockSuffix": self.dock_suffix})
        except OSError:
            logger.warning("Could not save trusted devices")


# -----------------------------------------------------------------------------
# Page Store
# -----------------------------------------------------------------------------
def refresh_window_icon(tile):
    if not tile.customIcon and tile.tileType.type == "tool" and tile.tileType.action["kind"] == "window":
        tile.iconData = get_icon(tile.tileType.icon_name)


class PageStore:
    """Manages all deck pages and dynamic page providers."""

    def __init__(self, action_engine=None, storage_dir=None):
        self.storage_dir = get_storage_dir(storage_dir)
        self.save_lock = RLock()
        self.save_error = False
        self.pages_file = os.path.join(self.storage_dir, "pages.json")
        self.settings_file = os.path.join(self.storage_dir, "settings.json")
        self.trusted_devices = TrustedDeviceStore(self.storage_dir)
        self.action_engine = action_engine

        self.pages: List[DeckPage] = []
        self.selected_page_id: Optional[str] = None
        self.show_running_apps_page: bool = True
        self.show_browser_control_page: bool = True

        self.browser_active = False
        self.browser_tabs = []
        self.running_apps = []
        self.live_pages = {}
        self.grid_rows = 2
        self.preferred_rows = None
        self.show_obs = True
        self.show_discord = True
        self.obs_port = 4455
        self.revision = 0
        self.on_change_callbacks: List[Callable[[], None]] = []

        self.load()
        if not self.pages:
            self.pages = [self.create_default_main_page()]
            self.save()
        if not any(page.id == self.selected_page_id for page in self.all_pages) and self.pages:
            self.selected_page_id = self.pages[0].id

    def update_live_page(self, page_id, page):
        if self.live_pages.get(page_id) == page:
            return
        pages = dict(self.live_pages)
        if page:
            pages[page_id] = page
        else:
            pages.pop(page_id, None)
            if self.selected_page_id == page_id:
                self.selected_page_id = self.pages[0].id
        self.live_pages = pages
        self.notify_changes(save=False)

    def subscribe(self, callback: Callable[[], None]):
        """Subscribes to page modifications."""
        self.on_change_callbacks.append(callback)

    def notify_changes(self, *, save=True):
        if save:
            self.save()
        self.revision += 1
        for cb in self.on_change_callbacks:
            try:
                cb()
            except Exception as e:
                logger.error(f"Callback error: {e}")

    # -------------------------------------------------------------------------
    # Dynamic Pages & All Pages
    # -------------------------------------------------------------------------
    def set_browser_active(self, active):
        if self.browser_active != active:
            self.browser_active = active
            if not active and self.selected_page_id == BROWSER_PAGE_ID:
                self.selected_page_id = self.pages[0].id
            self.notify_changes(save=False)

    def refresh_running_apps(self):
        if self.show_running_apps_page and self.action_engine:
            apps = self.action_engine.get_running_apps()
            if apps != self.running_apps:
                self.running_apps = apps
                self.notify_changes(save=False)

    def get_running_apps_page(self) -> DeckPage:
        """Constructs a running apps page from active Windows visible windows."""
        tiles: List[Optional[DeckTile]] = [None] * 20
        if self.action_engine:
            running = self.running_apps
            for idx, app in enumerate(running[:20]):
                tiles[idx] = DeckTile(
                    id=str(uuid.uuid5(uuid.UUID(RUNNING_APPS_PAGE_ID), app["bundleIdentifier"])).upper(),
                    slotIndex=idx,
                    tileType=TileType(type="app", name=app["name"], bundleIdentifier=app["bundleIdentifier"]),
                    customLabel=app["name"][:12],
                    iconData=app.get("iconData") or get_icon("app"),
                )
        return DeckPage(
            id=RUNNING_APPS_PAGE_ID,
            name="Running Apps",
            pageNumber=0,
            tiles=tiles,
        )

    @property
    def all_pages(self) -> List[DeckPage]:
        """Returns all pages: dynamic pages (if enabled) followed by user pages."""
        pages_list: List[DeckPage] = []
        if self.show_browser_control_page and self.browser_active:
            pages_list.append(BrowserPageProvider.get_browser_page(self.browser_tabs))
        if self.show_running_apps_page:
            pages_list.append(self.get_running_apps_page())
        pages_list.extend(p for p in self.live_pages.values()
                          if (p.pageNumber == -2 and self.show_obs) or (p.pageNumber == -4 and self.show_discord))
        pages_list.extend(self.pages)
        return pages_list

    @property
    def active_page(self) -> Optional[DeckPage]:
        """The currently selected page."""
        for p in self.all_pages:
            if p.id == self.selected_page_id:
                return p
        return self.pages[0] if self.pages else None

    # -------------------------------------------------------------------------
    # Page Operations
    # -------------------------------------------------------------------------
    def create_default_main_page(self) -> DeckPage:
        """Creates the initial default 2x5 page for new users."""
        actions = ["previousTrack", "playPause", "nextTrack", "mute", "volumeUp",
                   "brightnessDown", "brightnessUp", "keepAwake", None, "volumeDown"]
        page = DeckPage(name="Main", pageNumber=1)
        for slot, action in enumerate(actions):
            if action:
                page.tiles[slot] = DeckTile(slot, TileType("systemControl", action=action),
                                            iconData=get_icon(action))
        return page

    def user_page(self, page_id):
        return next((p for p in self.pages if p.id == page_id), None)

    def add_page(self, name: str = "New Page", *, parent=None, slot=None, duplicate=None) -> DeckPage:
        page = DeckPage(name=name.strip(), pageNumber=len(self.pages) + 1)
        if duplicate:
            page.tiles = deepcopy(duplicate.tiles)
            for tile in filter(None, page.tiles):
                tile.id = str(uuid.uuid4()).upper()
        if parent:
            if parent.tiles[slot]:
                raise ValueError("Choose an empty key for the folder.")
            link = TileType("pageLink", name=page.name, pageID=page.id)
            parent.tiles[slot] = DeckTile(slot, link, iconData=get_icon("pageLink"))
            back = TileType("pageLink", name=parent.name, pageID=parent.id)
            page.tiles[0] = DeckTile(0, back, customLabel="Back", iconData=get_icon("back"))
        self.pages.append(page)
        self.selected_page_id = page.id
        self.notify_changes()
        return page

    def delete_page(self, page_id: str) -> bool:
        if len(self.pages) <= 1 or not self.user_page(page_id):
            return False
        self.pages = [p for p in self.pages if p.id != page_id]
        for number, page in enumerate(self.pages, 1):
            page.pageNumber = number
            for slot, tile in enumerate(page.tiles):
                if tile and tile.tileType.type == "pageLink" and tile.tileType.pageID == page_id:
                    page.tiles[slot] = None
        if self.selected_page_id == page_id:
            self.selected_page_id = self.pages[0].id
        self.notify_changes()
        return True

    def rename_page(self, page_id: str, new_name: str):
        page = self.user_page(page_id)
        if page and new_name.strip():
            page.name = new_name.strip()
            for other in self.pages:
                for tile in filter(None, other.tiles):
                    if tile.tileType.type == "pageLink" and tile.tileType.pageID == page.id:
                        tile.tileType.name = page.name
            self.notify_changes()

    def set_tile(self, page_id: str, slot_index: int, tile: DeckTile):
        page = self.user_page(page_id)
        if (not page or type(slot_index) is not int or not 0 <= slot_index < len(page.tiles)
                or not supported(tile.tileType) or not supported_options(tile) or tile.keyColor not in KEY_COLORS):
            return False
        if tile.tileType.type == "pageLink":
            destination = self.user_page(tile.tileType.pageID)
            if not destination or destination is page:
                return False
            tile.tileType.name = destination.name
        tile.slotIndex = slot_index
        refresh_window_icon(tile)
        if not tile.iconData:
            tile.iconData = get_icon(tile.tileType.icon_name)
        page.tiles[slot_index] = tile
        self.notify_changes()
        return True

    def clear_tile(self, page_id: str, slot_index: int):
        """Clears a slot."""
        for p in self.pages:
            if p.id == page_id and type(slot_index) is int and 0 <= slot_index < len(p.tiles):
                p.tiles[slot_index] = None
                self.notify_changes()
                break

    def swap_tiles(self, page_id: str, slot_a: int, slot_b: int):
        """Swaps two slots in a page."""
        for p in self.pages:
            if p.id == page_id and all(type(i) is int and 0 <= i < len(p.tiles) for i in (slot_a, slot_b)):
                a = p.tiles[slot_a]
                b = p.tiles[slot_b]
                if a:
                    a.slotIndex = slot_b
                if b:
                    b.slotIndex = slot_a
                p.tiles[slot_a] = b
                p.tiles[slot_b] = a
                self.notify_changes()
                break

    # -------------------------------------------------------------------------
    # Persistence
    # -------------------------------------------------------------------------
    def load(self):
        if os.path.exists(self.pages_file):
            try:
                with open(self.pages_file, "r", encoding="utf-8") as f:
                    data = json.load(f)
                self.pages = [DeckPage.from_dict(p) for p in data if p.get("id") != LOCKED_PAGE_ID]
                if not isinstance(data, list) or len({p.id for p in self.pages}) != len(self.pages):
                    raise ValueError("Invalid or duplicate page")
                backed_up = False
                for page in self.pages:
                    for slot, tile in enumerate(page.tiles):
                        if tile and (not supported(tile.tileType) or not supported_options(tile)):
                            if not backed_up:
                                self.backup_pages()
                                backed_up = True
                            if supported(tile.tileType):
                                tile.bindings = tile.span = None
                            else:
                                page.tiles[slot] = None
                        elif tile:
                            refresh_window_icon(tile)
            except (ValueError, TypeError, KeyError, AttributeError) as e:
                logger.error("Failed to read pages.json (%s)", type(e).__name__)
                self.backup_pages()
                self.pages = []

        if os.path.exists(self.settings_file):
            try:
                with open(self.settings_file, "r", encoding="utf-8") as f:
                    settings = json.load(f)
                rows = settings.get("gridRows")
                if type(rows) is int and 2 <= rows <= 4:
                    self.preferred_rows = self.grid_rows = rows
                self.show_running_apps_page = settings.get("showRunningAppsPage", True)
                self.show_browser_control_page = settings.get("showBrowserControlPage", True)
                self.show_obs = settings.get("showOBS", True)
                self.show_discord = settings.get("showDiscord", True)
                self.obs_port = settings.get("obsPort", 4455)
                self.selected_page_id = settings.get("selectedPageID")
            except Exception as e:
                logger.error(f"Failed to load settings.json: {e}")

    def profile(self):
        return dict(platform="Windows", version=1, pages=[p.to_dict() for p in self.pages])

    def import_profile(self, data):
        from icons import normalize_custom_icon
        if (not isinstance(data, dict) or data.get("platform") != "Windows" or type(data.get("version")) is not int
                or data["version"] != 1 or not isinstance(data.get("pages"), list)
                or not 1 <= len(data["pages"]) <= 256 - len(self.pages)):
            raise ValueError("Choose a WinDeck profile that fits within 256 pages.")
        incoming, references = [], {}
        for raw in data["pages"]:
            if (not isinstance(raw, dict) or not isinstance(raw.get("name"), str) or not 1 <= len(raw["name"]) <= 256
                    or not isinstance(raw.get("id"), str) or not raw["id"] or raw["id"] in references
                    or not isinstance(raw.get("tiles"), list) or len(raw["tiles"]) != 20
                    or not isinstance(raw.get("triggerApps", []), list) or len(raw.get("triggerApps", [])) > 256
                    or not all(isinstance(t, str) and 1 <= len(t) <= 255 for t in raw.get("triggerApps", []))):
                raise ValueError("Invalid page in profile.")
            for i, key in enumerate(raw["tiles"]):
                if key is None:
                    continue
                if (not isinstance(key, dict) or key.get("slotIndex") != i or key.get("keyColor") not in KEY_COLORS
                        or not isinstance(key.get("customLabel", ""), str) or len(key.get("customLabel", "")) > 256):
                    raise ValueError("Invalid key in profile.")
            page = DeckPage.from_dict(raw)
            references[page.id] = (str(uuid.uuid4()).upper(), page.name)
            page.id = references[page.id][0]
            page.pageNumber = len(self.pages) + len(incoming) + 1
            incoming.append(page)

        for page in incoming:
            for key in page.tiles:
                if not key:
                    continue
                kind = key.tileType
                if not supported(kind) or not supported_options(key):
                    raise ValueError("Unsupported profile action or gesture.")
                if kind.type == "pageLink":
                    if kind.pageID not in references or references[kind.pageID][0] == page.id:
                        raise ValueError("Page link has no destination.")
                    kind.pageID, kind.name = references[kind.pageID]
                if key.iconData is not None:
                    key.iconData = normalize_custom_icon(key.iconData)
                refresh_window_icon(key)
                key.id = str(uuid.uuid4()).upper()
        self.append_pages(incoming, backup=True)

    def append_pages(self, incoming, *, backup=False):
        with self.save_lock:
            if not incoming or len(self.pages) + len(incoming) > 256:
                raise ValueError("This deck cannot contain more than 256 pages.")
            if backup:
                write_json_atomically(os.path.join(self.storage_dir, "WinDeck Before Import.json"), self.profile())
            combined = self.pages + incoming
            write_json_atomically(self.pages_file, [p.to_dict() for p in combined])
            self.pages = combined
            self.selected_page_id = incoming[0].id
            self.save(settings_only=True)
            self.notify_changes(save=False)

    def backup_pages(self):
        backup = self.pages_file + "." + uuid.uuid4().hex + ".bak"
        shutil.copyfile(self.pages_file, backup)
        logger.warning("Preserved the original deck at %s", backup)

    def save(self, *, settings_only=False):
        with self.save_lock:
            try:
                if not settings_only or self.save_error:
                    backup = os.path.join(self.storage_dir, "pages-before-workflows.json")
                    if (not os.path.exists(backup) and os.path.isfile(self.pages_file)
                            and any(key and key.tileType.type in ("pageLink", "multiAction", "tool")
                                    for page in self.pages for key in page.tiles)):
                        shutil.copyfile(self.pages_file, backup)
                    write_json_atomically(self.pages_file, [p.to_dict() for p in self.pages])
                write_json_atomically(self.settings_file, {
                    "gridRows": self.preferred_rows,
                    "showRunningAppsPage": self.show_running_apps_page,
                    "showBrowserControlPage": self.show_browser_control_page,
                    "showOBS": self.show_obs,
                    "showDiscord": self.show_discord,
                    "obsPort": self.obs_port,
                    "selectedPageID": self.selected_page_id,
                })
                self.save_error = False
            except OSError as error:
                self.save_error = True
                logger.error("Failed to save WinDeck state: %s", error)
