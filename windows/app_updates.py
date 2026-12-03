"""Update installed WinDeck releases without blocking the dashboard or phone connection."""
import ctypes
import logging
import threading
import sys
from pathlib import Path

import velopack

REPOSITORY = "https://github.com/master-x9/MacDeck"


def monitor_updates(stop: threading.Event, requested: threading.Event, host):
    declined = None
    manual = False
    launch_notes_checked = False
    while not stop.is_set():
        try:
            manager = velopack.UpdateManager(velopack.GithubSource(REPOSITORY))
            host.app_version = str(manager.get_current_version())
            if not launch_notes_checked:
                show_release_notes(host)
                launch_notes_checked = True
            if "-" in host.app_version:
                manager = velopack.UpdateManager(velopack.GithubSource(REPOSITORY, prerelease=True))
            update = manager.check_for_updates()
            if update and not stop.is_set():
                release = update.TargetFullRelease
                if manual or release.Version != declined:
                    message = f"WinDeck {release.Version} is available.\n\n{release.NotesMarkdown or ''}\n\nDownload the update and restart WinDeck?"
                    if ctypes.windll.user32.MessageBoxW(None, message, "WinDeck update", 0x10024) == 6:
                        try:
                            manager.download_updates(update)
                            if not stop.is_set():
                                manager.apply_updates_and_restart(update)
                        except Exception as error:
                            ctypes.windll.user32.MessageBoxW(None, str(error), "WinDeck update failed", 0x10)
                    else:
                        declined = release.Version
            elif manual and not stop.is_set():
                ctypes.windll.user32.MessageBoxW(None, f"WinDeck {host.app_version} is up to date.", "WinDeck updates", 0x10040)
        except Exception as error:
            if manual and not stop.is_set():
                ctypes.windll.user32.MessageBoxW(None, str(error), "Could not check for updates", 0x10010)
            logging.getLogger("WinDeck").info("Update check unavailable: %s", error)
        manual = requested.wait(4 * 60 * 60)
        requested.clear()


def show_release_notes(host):
    marker = Path(host.page_store.storage_dir, "release-notes-version.txt")
    try:
        previous = marker.read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        previous = None
    if previous == host.app_version:
        return

    if previous or host.existing_installation:
        notes_path = Path(sys._MEIPASS, "release-notes", "notes.txt")
        try:
            notes = notes_path.read_text(encoding="utf-8-sig")
        except FileNotFoundError:
            notes = ("Choose a phone from Devices and pair with a code. "
                     "Tile commands are now encrypted. Update the Android app before pairing again.")
        ctypes.windll.user32.MessageBoxW(None, notes, f"What’s new in WinDeck {host.app_version}", 0x10040)
    marker.write_text(host.app_version, encoding="utf-8")
