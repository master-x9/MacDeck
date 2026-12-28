"""Use only the hosted runner's temporary editor window, clipboard and pointer."""
import os
from pathlib import Path
import subprocess
import sys
import time

import win32api
import win32con as con
import win32gui as gui
import win32process

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))
from action_engine import ActionEngine
from models import TileType
import window_layout

sample = "MacDeck – Ω\nSecond line"


def editor():
    window = gui.CreateWindow("STATIC", "MacDeck test editor", con.WS_OVERLAPPEDWINDOW | con.WS_VISIBLE,
                              40, 40, 480, 270, 0, 0, 0, None)
    field = gui.CreateWindow("EDIT", "", con.WS_CHILD | con.WS_VISIBLE | con.ES_MULTILINE,
                             0, 0, 380, 180, window, 0, 0, None)
    if gui.GetForegroundWindow() != window:
        gui.SetForegroundWindow(window)
    gui.SetFocus(field)
    print(window, flush=True)
    end = time.monotonic() + 30
    printed = False
    while time.monotonic() < end:
        gui.PumpWaitingMessages()
        if not printed and gui.GetWindowText(field) == sample.replace("\n", "\r\n"):
            print("pasted", flush=True)
            printed = True
        time.sleep(0.01)


def check(process):
    window = int(process.stdout.readline())
    assert gui.GetForegroundWindow() == window
    assert win32process.GetWindowThreadProcessId(window)[1] == process.pid
    engine = ActionEngine()
    engine.execute(TileType("tool", action=dict(kind="text", target=sample, option="paste")))
    assert process.stdout.readline().strip() == "pasted"
    print("Native Windows multiline paste passed.", flush=True)

    app = next(name for name, (hwnd, _, _) in window_layout.visible().items() if hwnd == window)
    saved = next(item for item in window_layout.capture() if item["app"] == app)
    before = gui.GetWindowRect(window)
    work = win32api.GetMonitorInfo(win32api.MonitorFromWindow(window, 2))["Work"]
    for position in ("Left half", "Bottom right", "Fill screen"):
        assert gui.GetForegroundWindow() == window
        expected = window_layout.placement(position, gui.GetWindowRect(window), work)
        engine.execute(TileType("tool", action=dict(kind="window", target="front", option=position)))
        x, y, right, bottom = gui.GetWindowRect(window)
        assert (x, y, right - x, bottom - y) == expected, position
    assert window_layout.visible()[app][0] == window
    engine.execute(TileType("tool", action=dict(kind="workspace", target="saved", option="restore", windows=[saved])))
    assert gui.GetWindowRect(window) == before
    print("Native Windows placement and workspace restore passed.", flush=True)

    x, y = before[0] + 60, before[1] + 60
    win32api.SetCursorPos((x, y))
    assert engine.pointer(dict(kind="move", dx=8, dy=12))
    assert win32api.GetCursorPos() == (x + 8, y + 12)
    assert gui.GetForegroundWindow() == window
    assert win32process.GetWindowThreadProcessId(gui.WindowFromPoint((x + 8, y + 12)))[1] == process.pid
    assert engine.pointer(dict(kind="click", dx=0, dy=0))
    print("Native Windows pointer movement and click passed.", flush=True)


if __name__ == "__main__":
    if os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or os.getenv("RUNNER_OS") != "Windows":
        raise SystemExit("Use an isolated GitHub-hosted Windows runner")
    if "--editor" in sys.argv:
        editor()
    else:
        with subprocess.Popen([sys.executable, "-B", __file__, "--editor"], stdout=subprocess.PIPE, text=True) as child:
            try:
                check(child)
            finally:
                if child.poll() is None:
                    child.terminate()
