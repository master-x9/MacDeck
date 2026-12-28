"""Window placement on the local interactive desktop. Profiles never launch apps."""
import math
import os
import sys
if __package__:
    from .deck_tools import ActionError, interactive_desktop
else:
    from deck_tools import ActionError, interactive_desktop

POSITIONS = ("Left half", "Right half", "Top half", "Bottom half", "Top left", "Top right",
             "Bottom left", "Bottom right", "Center", "Fill screen", "Next display")


def valid_workspace(items):
    if not isinstance(items, list) or not 1 <= len(items) <= 12:
        return False
    seen = set()
    for item in items:
        if not isinstance(item, dict) or not all(
            isinstance(item.get(key), str) and 0 < len(item[key]) <= 255 for key in ("app", "display")
        ):
            return False
        if item["app"] in seen:
            return False
        seen.add(item["app"])
        values = [item.get(k) for k in ("x", "y", "width", "height")]
        if not all(type(v) in (int, float) and 0 <= v <= 1 and math.isfinite(v) for v in values):
            return False
        x, y, width, height = values
        if min(width, height) == 0 or x + width > 1.00001 or y + height > 1.00001:
            return False
    return True


def relative(frame, work):
    x, y, right, bottom = frame
    left, top, end, base = work
    w, h = end - left, base - top
    width, height = min(1, (right - x) / w), min(1, (bottom - y) / h)
    return dict(x=min(1 - width, max(0, (x - left) / w)), y=min(1 - height, max(0, (y - top) / h)),
                width=width, height=height)


def placement(position, frame, work):
    x, y, right, bottom = work
    w, h = right - x, bottom - y
    if isinstance(position, dict):
        return (x + round(w * position["x"]), y + round(h * position["y"]),
                max(1, round(w * position["width"])), max(1, round(h * position["height"])))
    if position in ("Center", "Next display"):
        width, height = min(w, frame[2] - frame[0]), min(h, frame[3] - frame[1])
        return x + (w - width) // 2, y + (h - height) // 2, width, height
    if position == "Fill screen":
        return x, y, w, h
    labels = position.lower().split()
    width = w // 2 if "left" in labels or "right" in labels else w
    height = h // 2 if "top" in labels or "bottom" in labels else h
    return right - width if "right" in labels else x, bottom - height if "bottom" in labels else y, width, height


def screens():
    import win32api
    screens = [win32api.GetMonitorInfo(item[0]) for item in win32api.EnumDisplayMonitors()]
    return sorted(screens, key=lambda item: not (item["Flags"] & 1))


def visible():
    import psutil
    import win32api
    import win32gui
    import win32process
    windows = {}

    def collect(hwnd, _):
        if not win32gui.IsWindowVisible(hwnd) or win32gui.IsIconic(hwnd) or not win32gui.GetWindowTextLength(hwnd):
            return True
        try:
            pid = win32process.GetWindowThreadProcessId(hwnd)[1]
            if pid == os.getpid() or win32gui.GetClassName(hwnd) in ("Progman", "WorkerW", "Shell_TrayWnd"):
                return True
            app = psutil.Process(pid).name().casefold()
            if app not in windows:
                screen = win32api.GetMonitorInfo(win32api.MonitorFromWindow(hwnd, 2))
                windows[app] = (hwnd, win32gui.GetWindowRect(hwnd), screen)
        except (OSError, psutil.Error, win32gui.error):
            pass
        return True

    win32gui.EnumWindows(collect, None)
    return windows


def capture():
    if sys.platform != "win32" or not interactive_desktop():
        raise ActionError("Capture requires an unlocked Windows desktop.")
    items = [dict(app=app, display=screen["Device"], **relative(frame, screen["Work"]))
             for app, (_, frame, screen) in visible().items() if frame[2] > frame[0] and frame[3] > frame[1]][:12]
    if not items:
        raise ActionError("Open some app windows first.")
    return items


def apply(action, previous):
    import win32con
    import win32gui
    import win32process
    displays = screens()
    windows = visible()

    def move(hwnd, rect):
        if win32gui.GetWindowPlacement(hwnd)[1] == win32con.SW_SHOWMAXIMIZED:
            win32gui.ShowWindow(hwnd, win32con.SW_RESTORE)
        win32gui.SetWindowPos(hwnd, 0, *rect, win32con.SWP_NOZORDER | win32con.SWP_NOACTIVATE)

    if action["kind"] == "window":
        foreground = win32gui.GetForegroundWindow()
        if foreground and win32process.GetWindowThreadProcessId(foreground)[1] == os.getpid():
            foreground = previous
        position = action["option"]
        for hwnd, frame, current in windows.values():
            if hwnd != foreground:
                continue
            if position == "Next display":
                if len(displays) < 2:
                    raise ActionError("Connect another display first.")
                index = next((i for i, info in enumerate(displays) if info["Device"] == current["Device"]), 0)
                current = displays[(index + 1) % len(displays)]
            move(hwnd, placement(position, frame, current["Work"]))
            return
        raise ActionError("Focus an app window first.")
    missed = 0
    for item in action["windows"]:
        if item["app"] not in windows:
            missed += 1
            continue
        hwnd, frame, _ = windows[item["app"]]
        screen = next((d for d in displays if d["Device"] == item["display"]), displays[0])
        try:
            move(hwnd, placement(item, frame, screen["Work"]))
        except win32gui.error:
            missed += 1
    if missed:
        raise ActionError(f"Couldn’t place {missed} windows. Open those apps and exit full screen first.")
