"""
WinDeck Data Models
Mirrors MacDeck's DeckModels.swift 1:1 for the WebSocket wire protocol.
"""

from dataclasses import dataclass, field
from enum import Enum
from typing import Optional, List, Dict, Any
import uuid
import json


class SystemControlAction(str, Enum):
    brightnessUp = "brightnessUp"
    brightnessDown = "brightnessDown"
    kbBrightnessUp = "kbBrightnessUp"
    kbBrightnessDown = "kbBrightnessDown"
    playPause = "playPause"
    nextTrack = "nextTrack"
    previousTrack = "previousTrack"
    mute = "mute"
    volumeUp = "volumeUp"
    volumeDown = "volumeDown"
    screenshot = "screenshot"
    screenRecord = "screenRecord"
    keepAwake = "keepAwake"
    quitFrontmostApp = "quitFrontmostApp"
    sleepMac = "sleepMac"  # Wire protocol uses "sleepMac" for sleep PC
    desktop = "desktop"
    missionControl = "missionControl"  # Task View (Win+Tab)
    emptyTrash = "emptyTrash"

    @property
    def display_name(self) -> str:
        names = {
            "brightnessUp": "Bright",
            "brightnessDown": "Dim",
            "kbBrightnessUp": "KB Bright",
            "kbBrightnessDown": "KB Dim",
            "playPause": "Play",
            "nextTrack": "Next",
            "previousTrack": "Previous",
            "mute": "Mute",
            "volumeUp": "Vol +",
            "volumeDown": "Vol -",
            "screenshot": "Screenshot",
            "screenRecord": "Record",
            "keepAwake": "Caffeine",
            "quitFrontmostApp": "Quit App",
            "sleepMac": "Sleep PC",
            "desktop": "Desktop",
            "missionControl": "Task View",
            "emptyTrash": "Empty Bin",
        }
        return names.get(self.value, self.value)

    @property
    def badge(self) -> str:
        badges = {
            "brightnessDown": "F1",
            "brightnessUp": "F2",
            "missionControl": "⊞Tab",
            "previousTrack": "Prev",
            "playPause": "Play",
            "nextTrack": "Next",
            "mute": "Mute",
            "volumeDown": "Vol-",
            "volumeUp": "Vol+",
            "screenshot": "⊞⇧S",
            "screenRecord": "⊞AltR",
            "quitFrontmostApp": "Alt+F4",
            "desktop": "⊞D",
            "emptyTrash": "Bin",
            "keepAwake": "☕",
            "sleepMac": "☾",
        }
        return badges.get(self.value, "")


class BrowserControlAction(str, Enum):
    switchTab1 = "switchTab1"
    switchTab2 = "switchTab2"
    switchTab3 = "switchTab3"
    switchTab4 = "switchTab4"
    switchTab5 = "switchTab5"
    back = "back"
    forward = "forward"
    refresh = "refresh"
    newTab = "newTab"
    closeTab = "closeTab"

    @property
    def display_name(self) -> str:
        names = {
            "switchTab1": "Tab 1",
            "switchTab2": "Tab 2",
            "switchTab3": "Tab 3",
            "switchTab4": "Tab 4",
            "switchTab5": "Tab 5",
            "back": "Back",
            "forward": "Forward",
            "refresh": "Refresh",
            "newTab": "New Tab",
            "closeTab": "Close Tab",
        }
        return names.get(self.value, self.value)


@dataclass
class TileType:
    type: str
    bundleIdentifier: Optional[str] = None
    name: Optional[str] = None
    action: Optional[Any] = None
    url: Optional[str] = None
    pageID: Optional[str] = None
    steps: Optional[list] = None
    alternate: Optional[dict] = None

    @property
    def icon_name(self):
        if self.type == "tool" and self.action["kind"] == "window":
            return self.action["option"]
        return self.action["kind"] if self.type == "tool" else self.action or self.type

    @property
    def default_label(self) -> str:
        if self.type == "tool":
            return self.name or self.action["kind"].title()
        if self.type == "multiAction":
            return "Multi Action Switch" if self.alternate else "Multi Action"
        if self.type == "pageLink":
            return self.name or "Page"
        if self.type == "app":
            return self.name or "App"
        elif self.type == "website":
            return self.name or self.url or "Website"
        elif self.type == "shortcut":
            return self.name or "Macro"
        elif self.type == "systemControl" and self.action:
            try:
                return SystemControlAction(self.action).display_name
            except ValueError:
                return self.action
        elif self.type == "browserControl" and self.action:
            try:
                return BrowserControlAction(self.action).display_name
            except ValueError:
                return self.action
        elif self.type == "obsControl":
            return self.name or "OBS"
        elif self.type == "discordControl":
            return self.name or "Discord"
        return self.name or ""

    def to_dict(self) -> Dict[str, Any]:
        return {k: v for k, v in vars(self).items() if v is not None}

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "TileType":
        if not isinstance(data, dict):
            raise ValueError("Invalid action")
        return cls(
            type=data.get("type", ""),
            bundleIdentifier=data.get("bundleIdentifier"),
            name=data.get("name"),
            action=data.get("action"),
            url=data.get("url"),
            pageID=data.get("pageID"),
            steps=data.get("steps"),
            alternate=data.get("alternate"),
        )


@dataclass
class DeckTile:
    slotIndex: int
    tileType: TileType
    id: str = field(default_factory=lambda: str(uuid.uuid4()).upper())
    customLabel: Optional[str] = None
    iconData: Optional[str] = None  # Base64 encoded PNG
    customIcon: bool = False
    keyColor: Optional[str] = None
    isActive: bool = False
    span: Optional[str] = None
    bindings: Optional[dict] = None

    @property
    def label(self) -> str:
        return self.customLabel or self.tileType.default_label

    def to_dict(self) -> Dict[str, Any]:
        d = {
            "id": self.id,
            "slotIndex": self.slotIndex,
            "tileType": self.tileType.to_dict(),
        }
        if self.customLabel is not None:
            d["customLabel"] = self.customLabel
        if self.iconData is not None:
            d["iconData"] = self.iconData
        if self.customIcon:
            d["customIcon"] = True
        if self.keyColor:
            d["keyColor"] = self.keyColor
        if self.span:
            d["span"] = self.span
        if self.bindings:
            d["bindings"] = self.bindings
        if self.isActive:
            d["isActive"] = True
        return d

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "DeckTile":
        return cls(
            id=data.get("id", str(uuid.uuid4()).upper()),
            slotIndex=data.get("slotIndex", 0),
            tileType=TileType.from_dict(data.get("tileType", {})),
            customLabel=data.get("customLabel"),
            iconData=data.get("iconData"),
            customIcon=bool(data.get("customIcon", False)),
            keyColor=data.get("keyColor"),
            span=data.get("span"), bindings=data.get("bindings"),
        )


@dataclass
class DeckPage:
    name: str
    pageNumber: int
    id: str = field(default_factory=lambda: str(uuid.uuid4()).upper())
    tiles: List[Optional[DeckTile]] = field(default_factory=lambda: [None] * 20)

    triggerApps: List[str] = field(default_factory=list)

    def has_keys(self, rows: int) -> bool:
        return any(self.tiles[:rows * 5])

    def to_dict(self) -> Dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "pageNumber": self.pageNumber,
            "triggerApps": self.triggerApps,
            "tiles": [t.to_dict() if t else None for t in self.tiles],
        }

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "DeckPage":
        raw_tiles = data.get("tiles", [])
        tiles: List[Optional[DeckTile]] = []
        for t in raw_tiles:
            if t is None:
                tiles.append(None)
            elif isinstance(t, dict):
                tiles.append(DeckTile.from_dict(t))
            else:
                tiles.append(None)
        # Older installations saved ten slots.
        while len(tiles) < 20:
            tiles.append(None)
        for slot, tile in enumerate(tiles):
            if tile:
                tile.slotIndex = slot
        return cls(
            id=data.get("id", str(uuid.uuid4()).upper()),
            name=data.get("name", "Page"),
            pageNumber=data.get("pageNumber", 1),
            tiles=tiles[:20],
            triggerApps=data.get("triggerApps", []),
        )


# Server -> Client Messages
class ServerMessage:
    @staticmethod
    def page_sync(pages: List[DeckPage], rows=4, previous_icons=None, is_active=None, display=None,
                  previous_pages=None, partial=False, live_page=None) -> Optional[str]:
        faces = []
        patch = bool(partial and previous_pages and [p.id for p in pages] == list(previous_pages))
        for page in pages:
            if patch and live_page and page.id != live_page:
                continue
            tiles = []
            for slot, tile in enumerate(page.tiles[:rows * 5]):
                if not tile:
                    tiles.append(None)
                    continue
                face = tile.to_dict()
                face.pop("customIcon", None)
                if tile.tileType.type == "systemControl":
                    face["hasCustomIcon"] = tile.customIcon
                if bindings := face.pop("bindings", None):
                    face["gestureLabels"] = {kind: step["label"] for kind, step in bindings.items()}
                if tile.tileType.type == "tool" and tile.tileType.action["kind"] == "trackpad":
                    face["control"] = "trackpad"
                face["customLabel"] = tile.label
                if display:
                    face.update(display(tile))
                    face["customLabel"] = face.pop("displayLabel", tile.label)
                if is_active and is_active(tile):
                    face["isActive"] = True
                # The phone fires slots. Keep host-only commands and sequences off the wire.
                if tile.tileType.type in ("obsControl", "discordControl", "multiAction", "pageLink", "tool"):
                    face["tileType"] = {"type": "shortcut", "name": tile.label}
                elif tile.tileType.type in ("website", "app"):
                    # Older decks allowed either a name or an identifier. Android requires both.
                    face["tileType"].setdefault("name", tile.label)
                    if tile.tileType.type == "app":
                        face["tileType"].setdefault("bundleIdentifier", tile.tileType.name)
                tiles.append(face)
            faces.append(dict(id=page.id, name=page.name, pageNumber=page.pageNumber, tiles=tiles))
        current = {page["id"]: page for page in faces}
        if patch:
            faces = [page for page in faces if page != previous_pages.get(page["id"])]
            if not faces:
                return None
        if previous_pages is not None:
            if not patch:
                previous_pages.clear()
            previous_pages.update(current)
        if previous_icons is not None:
            icons = {(pid, i): key["iconData"] for pid, page in current.items()
                     for i, key in enumerate(page["tiles"]) if key and key.get("iconData")}

            def wire_key(pid, index, key):
                if not key or not key.get("iconData") or previous_icons.get((pid, index)) != key["iconData"]:
                    return key
                compact = dict(key, reuseIcon=True)
                del compact["iconData"]
                return compact

            faces = [dict(page, tiles=[wire_key(page["id"], i, key) for i, key in enumerate(page["tiles"])])
                     for page in faces]
            if patch and live_page:
                for slot in range(rows * 5):
                    previous_icons.pop((live_page, slot), None)
            else:
                previous_icons.clear()
            previous_icons.update(icons)
        message = {"type": "pageSync", "page": faces, "reportsPage": True}
        if patch:
            message["partial"] = True
        return json.dumps(message, separators=(",", ":"))

    @staticmethod
    def switch_to_page(page_id: str) -> str:
        return json.dumps({
            "type": "switchToPage",
            "pageID": page_id
        })

    @staticmethod
    def pong() -> str:
        return json.dumps({"type": "pong"})

    @staticmethod
    def error(message: str) -> str:
        return json.dumps({"type": "error", "message": message})

    @staticmethod
    def pairing_pending() -> str:
        return json.dumps({"type": "pairingPending"})

    @staticmethod
    def pairing_approved() -> str:
        return json.dumps({"type": "pairingApproved"})

    @staticmethod
    def pairing_denied() -> str:
        return json.dumps({"type": "pairingDenied"})

    @staticmethod
    def version_mismatch(required_version: int = 1) -> str:
        return json.dumps({
            "type": "versionMismatch",
            "requiredVersion": required_version
        })

# Client -> Server Commands
@dataclass
class ClientCommand:
    command: str
    pageID: Optional[str] = None
    slotIndex: Optional[int] = None
    tileID: Optional[str] = None
    clientID: Optional[str] = None
    deviceName: Optional[str] = None
    protocolVersion: int = 1
    gridRows: Optional[int] = None
    value: Optional[int] = None
    input: Optional[dict] = None
    dockOnline: Optional[bool] = None

    @classmethod
    def parse(cls, data_str: str) -> "ClientCommand":
        data = json.loads(data_str)
        return cls(
            command=data.get("command", ""),
            pageID=data.get("pageID"),
            slotIndex=data.get("slotIndex"),
            tileID=data.get("tileID"),
            clientID=data.get("clientID"),
            deviceName=data.get("deviceName"),
            protocolVersion=data.get("protocolVersion", 1),
            gridRows=data.get("gridRows"),
            value=data.get("value"),
            input=data.get("input"),
            dockOnline=data.get("dockOnline"),
        )
