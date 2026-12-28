"""MacDeck plugin SDK. Run python plugin_sdk.py YourPack.json to validate a pack."""
import json
from pathlib import Path
import sys
from urllib.parse import urlsplit

from deck_tools import supported_tool
from models import DeckPage, DeckTile, TileType

SHORTCUTS = {"Undo": "CTRL+Z", "Redo": "CTRL+Y", "Find": "CTRL+F", "Select all": "CTRL+A",
             "Save": "CTRL+S", "Copy": "CTRL+C", "Paste": "CTRL+V", "Bold": "CTRL+B",
             "Italic": "CTRL+I", "Underline": "CTRL+U"}
SYSTEM = {"previousTrack", "playPause", "nextTrack", "mute", "volumeDown", "volumeUp",
          "brightnessDown", "brightnessUp", "keepAwake", "missionControl", "desktop"}
COLORS = {"graphite", "blue", "teal", "violet", "amber", "red"}


def action(kind, value, title):
    if kind == "shortcut" and value in SHORTCUTS:
        return TileType("shortcut", name=SHORTCUTS[value])
    if kind == "system" and value in SYSTEM:
        return TileType("systemControl", action=value)
    if kind == "website" and value.startswith("https://"):
        parsed = urlsplit(value)
        if parsed.hostname and parsed.username is None and not any(c.isspace() for c in parsed.hostname):
            return TileType("website", url=value, name=title)
    if kind in ("widget", "window", "spotify", "volume"):
        target = {"widget": value, "window": "front", "spotify": "spotify", "volume": "system"}[kind]
        tool = dict(kind=kind, target=target, option="readout" if kind == "widget" else value)
        if supported_tool(tool):
            return TileType("tool", action=tool)
    raise ValueError(f"Unsupported {kind} action.")


def plugin_page(pack):
    def text(value, limit):
        return isinstance(value, str) and 0 < len(value) <= limit and value.strip()

    if (not isinstance(pack, dict) or set(pack) != {"name", "version", "description", "keys"}
            or type(pack["version"]) is not int or pack["version"] != 1
            or not text(pack["name"], 64) or not text(pack["description"], 200)
            or not isinstance(pack["keys"], list) or not 1 <= len(pack["keys"]) <= 20):
        raise ValueError("Expected a version 1 MacDeck plugin with 1–20 keys.")
    page = DeckPage(pack["name"], 1)
    for i, key in enumerate(pack["keys"]):
        if (not isinstance(key, dict) or set(key) != {"kind", "value", "title", "color"}
                or not text(key["title"], 48) or not text(key["kind"], 24)
                or not text(key["value"], 2048) or not key["value"].isprintable()
                or not isinstance(key["color"], str) or key["color"] not in COLORS):
            raise ValueError(f"Invalid key {i + 1}.")
        kind = action(key["kind"], key["value"], key["title"])
        color = None if key["color"] == "graphite" else key["color"]
        page.tiles[i] = DeckTile(i, kind, customLabel=key["title"], keyColor=color)
    return page


def catalog():
    directory = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parents[1] / "macDeckk"
    packs = json.loads((directory / "DeckCatalog.json").read_text(encoding="utf-8"))
    for pack in packs:
        plugin_page(pack)
    return packs


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python plugin_sdk.py path/to/plugin.json")
    try:
        file = Path(sys.argv[1])
        if file.stat().st_size > 65536:
            raise ValueError("Maximum plugin size is 64 KB.")
        source = json.loads(file.read_text(encoding="utf-8"))
        plugin_page(source)
        print(f'{source["name"]} · {len(source["keys"])} valid keys')
    except (OSError, ValueError, RecursionError) as error:
        sys.exit(f"Invalid plugin: {error}")
