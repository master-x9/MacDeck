"""Validated local actions. Never take action data from a phone message."""
import os
import re
import sys
from contextlib import contextmanager


class ActionError(Exception):
    """Only messages safe for display on the paired device."""


def supported_tool(action, *, in_sequence=False):
    if not isinstance(action, dict):
        return False
    fields = {"kind", "option", "target"}
    if action.get("kind") == "workspace":
        from window_layout import valid_workspace
        return (set(action) == fields | {"windows"} and action["target"] == "saved"
                and action["option"] == "restore" and valid_workspace(action["windows"]))
    if (set(action) != fields or not all(isinstance(v, str) and v and "\0" not in v for v in action.values())):
        return False
    kind, option, target = action["kind"], action["option"], action["target"]
    if kind == "trackpad":
        return not in_sequence and target == "pointer" and option == "trackpad"
    if kind == "switchApp":
        return target == "front" and option in ("previous", "next")
    if kind == "home":
        from home_bridge import valid
        return valid(target, option)
    if kind == "developer":
        import uuid
        try:
            return option in ("run", "open") and str(uuid.UUID(target)) == target
        except ValueError:
            return False
    if kind == "spotify":
        return target == "spotify" and option in ("playPause", "next", "previous", "shuffle", "repeat")
    if kind == "window":
        from window_layout import POSITIONS
        return target == "front" and option in POSITIONS
    if kind == "widget":
        return not in_sequence and option == "readout" and target in METRICS
    if kind == "sound":
        if option == "stop":
            return target == "all"
        return (option in ("toggle", "restart") and
                bool(re.fullmatch(r'[a-z]:[\\/][^:*?"<>|\x00-\x1F]+\.(wav|mp3)', target, re.I)))
    if kind == "text":
        return option in ("paste", "copy") and len(target.encode("utf-8", "surrogatepass")) <= 16_384
    if kind == "volume":
        return (option in ("mute", "dial", "slider") and (not in_sequence or option == "mute")
                and (target == "system" or bool(re.fullmatch(r'[^\\/:*?"<>|\r\n]{1,240}\.exe', target, re.I))))
    return False


def valid_pointer(data):
    if (not isinstance(data, dict) or set(data) != {"kind", "dx", "dy"}
            or any(type(data[n]) is not int or abs(data[n]) > 512 for n in ("dx", "dy"))):
        return False
    return (data["kind"] in ("move", "scroll") or
            (not data["dx"] and not data["dy"] and
             data["kind"] in ("click", "doubleClick", "rightClick", "nextApp", "previousApp")))


def interactive_desktop():
    if sys.platform != "win32":
        return True
    import ctypes
    user = ctypes.windll.user32
    user.OpenInputDesktop.restype = ctypes.c_void_p
    handle = user.OpenInputDesktop(0, False, 0x0001)  # DESKTOP_READOBJECTS
    if not handle:
        return False
    desktop = ctypes.c_void_p(handle)
    try:
        name = ctypes.create_unicode_buffer(256)
        needed = ctypes.c_ulong()
        ok = user.GetUserObjectInformationW(desktop, 2, name, ctypes.sizeof(name), ctypes.byref(needed))
        return bool(ok) and name.value.casefold() == "default"
    finally:
        user.CloseDesktop(desktop)


@contextmanager
def audio_channels(targets):
    import pythoncom
    pythoncom.CoInitialize()
    channels = {}
    try:
        import psutil
        from pycaw.pycaw import AudioUtilities
        if targets is not None and "system" in targets:
            output = AudioUtilities.GetSpeakers()
            if output:
                channels["system"] = [output.EndpointVolume]
        if targets is None or targets - {"system"}:
            for session in AudioUtilities.GetAllSessions():
                try:
                    process = session.Process
                    if process is not None:
                        exe = process.name().casefold()
                        if targets is None or exe in targets:
                            channels.setdefault(exe, []).append(session.SimpleAudioVolume)
                except (OSError, psutil.Error):
                    continue
        yield channels
    finally:
        channels.clear()
        output = session = None
        pythoncom.CoUninitialize()


def volume_state(channels, target, *, change=False, level=None):
    controls = channels.get(target)
    if not controls:
        raise ActionError("Start playback in the selected app first.")
    master = target == "system"
    if change:
        mute = not all(control.GetMute() for control in controls)
        for control in controls:
            if level is None:
                control.SetMute(mute, None)
            else:
                setter = control.SetMasterVolumeLevelScalar if master else control.SetMasterVolume
                setter(level / 100, None)
                if level > 0 and control.GetMute():
                    control.SetMute(False, None)
    value = round(100 * max(c.GetMasterVolumeLevelScalar() if master else c.GetMasterVolume() for c in controls))
    muted = all(c.GetMute() for c in controls)
    return dict(detail="Muted" if muted else f"{value}%", level=value, isActive=muted)


def mixer_apps():
    if sys.platform != "win32" or not interactive_desktop():
        return []
    with audio_channels(None) as channels:
        return sorted(name for name in channels if name.endswith(".exe"))


def mixer_snapshot(targets):
    if sys.platform != "win32" or not targets:
        return {}
    with audio_channels(targets) as channels:
        return {target: volume_state(channels, target) for target in channels}


def change_volume(action, level=None):
    if not supported_tool(action) or action["kind"] != "volume" or (
            level is not None and (action["option"] == "mute" or type(level) is not int or not 0 <= level <= 100)):
        raise ActionError("Invalid level or mixer key.")
    if sys.platform != "win32":
        raise ActionError("The mixer needs Windows audio sessions.")
    target = action["target"].casefold()
    with audio_channels({target}) as channels:
        return volume_state(channels, target, change=True, level=level)


def insert_text(action, engine):
    import time
    import win32clipboard
    import win32con
    import win32gui
    import win32process
    paste = action["option"] == "paste"
    target = win32gui.GetForegroundWindow()
    if paste and target and win32process.GetWindowThreadProcessId(target)[1] == os.getpid():
        target = engine.previous_window
        if target and win32gui.IsWindow(target):
            win32gui.SetForegroundWindow(target)
            time.sleep(0.08)
    if paste and (not target or win32gui.GetForegroundWindow() != target):
        raise ActionError("Focus an editable field first.")
    win32clipboard.OpenClipboard()
    try:
        win32clipboard.EmptyClipboard()
        text = action["target"].replace("\r\n", "\n").replace("\n", "\r\n")
        win32clipboard.SetClipboardText(text, win32con.CF_UNICODETEXT)
    finally:
        win32clipboard.CloseClipboard()
    if paste:
        # Windows can finish creating companion text formats on the first close.
        win32clipboard.OpenClipboard()
        try:
            if not win32clipboard.IsClipboardFormatAvailable(win32con.CF_UNICODETEXT) or \
                    win32clipboard.GetClipboardData(win32con.CF_UNICODETEXT) != text:
                raise ActionError("The clipboard changed before pasting.")
            revision = win32clipboard.GetClipboardSequenceNumber()
        finally:
            win32clipboard.CloseClipboard()
        if not interactive_desktop() or target != win32gui.GetForegroundWindow():
            raise ActionError("The foreground app changed before pasting.")
        if win32clipboard.GetClipboardSequenceNumber() != revision:
            raise ActionError("The clipboard changed before pasting.")
        engine.tap_combo([win32con.VK_CONTROL], ord("V"))
        time.sleep(0.10)


METRICS = ("CPU", "Memory", "Battery", "Download", "Upload", "Clock")


def rate(delta, seconds):
    if seconds <= 0:
        return "—"
    kb = max(0, delta) / 1024 / seconds
    return f"{kb / 1024:.1f} MB/s" if kb >= 1024 else f"{kb:.0f} KB/s"


class Metrics:
    traffic = None

    def read(self, names):
        import time
        import psutil
        data = {}
        if "CPU" in names:
            data["CPU"] = f"{psutil.cpu_percent():.0f}%"
        if "Memory" in names:
            data["Memory"] = f"{psutil.virtual_memory().percent:.0f}%"
        if "Battery" in names:
            battery = psutil.sensors_battery()
            data["Battery"] = (("↑ " if battery.power_plugged else "") +
                               f"{battery.percent:.0f}%") if battery else "No battery"
        if "Clock" in names:
            data["Clock"] = time.strftime("%H:%M")
        if names & {"Download", "Upload"}:
            counters = psutil.net_io_counters()
            now = time.monotonic()
            if counters and self.traffic:
                last, received, sent = self.traffic
                data["Download"] = rate(counters.bytes_recv - received, now - last)
                data["Upload"] = rate(counters.bytes_sent - sent, now - last)
            if counters:
                self.traffic = (now, counters.bytes_recv, counters.bytes_sent)
        return {name: data.get(name, "…") for name in names}


class Soundboard:
    def __init__(self):
        self.playing = {}

    @staticmethod
    def command(message):
        import ctypes
        result = ctypes.create_unicode_buffer(128)
        if ctypes.windll.winmm.mciSendStringW(message, result, len(result), None):
            raise ActionError("Couldn’t play the sound. Choose a local WAV or MP3.")
        return result.value

    def close(self, path):
        alias = self.playing.pop(path)
        self.command(f"close {alias}")

    def active(self):
        for path, alias in list(self.playing.items()):
            try:
                if self.command(f"status {alias} mode") == "playing":
                    continue
            except ActionError:
                pass
            self.close(path)
        return frozenset(self.playing)

    def press(self, action):
        import uuid
        if not supported_tool(action) or action["kind"] != "sound":
            raise ActionError("Invalid soundboard key.")
        path, option = action["target"], action["option"]
        if option == "stop":
            for name in list(self.playing):
                self.close(name)
        elif path in self.active() and option == "toggle":
            self.close(path)
        else:
            if not os.path.isfile(path) or not 0 < os.path.getsize(path) <= 100 * 1024 * 1024:
                raise ActionError("Choose a readable sound up to 100 MB.")
            if path in self.playing:
                self.close(path)
            alias = "deck" + uuid.uuid4().hex
            self.command(f'open "{path}" alias {alias}')
            self.playing[path] = alias
            try:
                self.command(f"play {alias} from 0")
            except ActionError:
                self.close(path)
                raise
        return frozenset(self.playing)
