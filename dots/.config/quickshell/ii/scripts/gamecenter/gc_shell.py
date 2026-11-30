"""Small hooks into the ii shell: download progress in the island (the shell's
org.kde.JobViewServer at /ProgressServer), desktop notifications, and a ping that makes the
shell rescan what is running. All of it is best effort: with no shell, or another desktop,
nothing happens and nothing fails.
"""

import atexit
import os
import shutil
import subprocess
import time

_DEST = ["--session", "--dest", "org.kde.JobViewServer", "--object-path", "/ProgressServer"]


def _spawn(argv):
    try:
        return subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                start_new_session=True)
    except OSError:
        return None


_open = set()


@atexit.register
def _close_open_jobs():
    """A helper that exits mid-download (the window closed) takes its rings with it."""
    for job in list(_open):
        job.close()


class ShellJob:
    """One download shown in the island's progress activity. Updates go out at most once a
    second; closing always removes the job, even after an error."""

    def __init__(self, job_id, title):
        self.id = "ii-gamecenter-%s" % job_id
        self.title = title
        self.last = 0.0
        self.pct = 0
        self.pending = None  # the last update's gdbus, which must land before the job is closed
        self.on = bool(shutil.which("gdbus"))

    def update(self, percent=None, text=""):
        if not self.on:
            return
        if percent is not None:
            self.pct = max(0, min(99, int(percent)))
        now = time.time()
        if now - self.last < 1.0:
            return
        self.last = now
        msg = "%s: %s" % (self.title, text) if text else self.title
        self.pending = _spawn(["gdbus", "call"] + _DEST + ["--method", "org.kde.JobViewServer.UpdateProgress",
                                                           self.id, "Games", "input-gaming", str(self.pct), msg[:160]])
        _open.add(self)

    def close(self):
        """Removes the job once the last update has landed (the server creates a job on any
        update, so an update arriving after the terminate would leave a ring behind)."""
        _open.discard(self)
        if not self.on:
            return
        if self.pending is not None:
            try:
                self.pending.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
        _spawn(["gdbus", "call"] + _DEST + ["--method", "org.kde.JobViewServer.TerminateProgress", self.id])

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        self.close()
        return False


def notify(summary, body="", icon="input-gaming"):
    if shutil.which("notify-send"):
        _spawn(["notify-send", "-a", "Games", "-i", icon, summary, body])


def window_open(proc="/proc"):
    """Whether the Games window is running, to know if it can report something itself."""
    for pid in os.listdir(proc):
        if not pid.isdigit():
            continue
        try:
            with open(os.path.join(proc, pid, "cmdline"), "rb") as f:
                argv = f.read().split(b"\0")
        except OSError:
            continue
        # "qs -p …/gamecenter.qml ipc call …" talks to the window; it is not one
        if b"ipc" not in argv and any(a.endswith(b"/apps/gamecenter.qml") for a in argv):
            return True
    return False


def ping_running():
    """Tells the shell that a game started or stopped, so "Now playing" updates at once."""
    if shutil.which("qs"):
        _spawn(["qs", "-c", "ii", "ipc", "call", "gamecenter", "runningChanged"])


def duration_text(seconds):
    seconds = int(seconds)
    h, m = seconds // 3600, (seconds % 3600) // 60
    if h:
        return "%d h %d min" % (h, m) if m else "%d h" % h
    return "%d min" % max(1, m)
