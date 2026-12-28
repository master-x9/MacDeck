"""Host-only file and program bindings. No command text is accepted from a phone or a profile."""
import asyncio
import json
import os
import subprocess
import uuid

from deck_tools import ActionError, interactive_desktop
from page_store import write_json_atomically


def valid(task):
    if not isinstance(task, dict) or set(task) != {"mode", "path", "directory", "arguments"}:
        return False
    if not all(isinstance(field, str) and "\0" not in field and len(field) <= 8192 for field in task.values()):
        return False
    path = task["path"]
    folder = task["directory"]
    if not os.path.isabs(path) or path.startswith(("\\\\", "//")) or not os.path.exists(path):
        return False
    if task["mode"] == "open":
        return True
    return (task["mode"] == "run" and path.casefold().endswith(".exe") and os.path.isfile(path)
            and len(task["arguments"].splitlines()) <= 64 and (not folder or (
                os.path.isabs(folder) and not folder.startswith(("\\\\", "//")) and os.path.isdir(folder))))


def store(root, task):
    if not valid(task):
        raise ValueError("Choose a local file or an executable .exe and a working folder.")
    target = str(uuid.uuid4())
    directory = os.path.join(root, "LocalTasks")
    os.makedirs(directory, exist_ok=True)
    write_json_atomically(os.path.join(directory, target + ".json"), task)
    return dict(kind="developer", target=target, option=task["mode"])


def load(root, action):
    try:
        ref = str(uuid.UUID(action["target"]))
        with open(os.path.join(root, "LocalTasks", ref + ".json"), encoding="utf-8") as file:
            task = json.load(file)
        if task["mode"] == action["option"]:
            return task
    except (OSError, KeyError, ValueError, TypeError):
        pass
    return None


def launch(root, action):
    task = load(root, action)
    if not valid(task) or not interactive_desktop():
        raise ActionError("Check this task’s local program and working folder on the PC.")
    if task["mode"] == "open":
        os.startfile(task["path"])
        return
    command = [task["path"]] + [arg for arg in task["arguments"].splitlines() if arg]
    return subprocess.Popen(command, cwd=task["directory"] or os.path.dirname(task["path"]),
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), shell=False)


async def execute(root, action):
    process = await asyncio.to_thread(launch, root, action)
    if process is None:
        return
    # Cancellation stops waiting for the program without killing it or holding a worker thread.
    while (status := process.poll()) is None:
        await asyncio.sleep(0.2)
    if status:
        raise ActionError(f"Local task exited with status {status}.")
