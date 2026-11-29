"""Small hooks into the ii shell: download progress in the island (the shell's
org.kde.JobViewServer at /ProgressServer), desktop notifications, and a ping that makes the
shell rescan what is running. All of it is best effort: with no shell, or another desktop,
nothing happens and nothing fails.
"""

import shutil
import subprocess
import time

_DEST = ["--session", "--dest", "org.kde.JobViewServer", "--object-path", "/ProgressServer"]


def _spawn(argv):
    try:
        subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except OSError:
        pass


class ShellJob:
    """One download shown in the island's progress activity. Updates go out at most once a
    second; closing always removes the job, even after an error."""

    def __init__(self, job_id, title):
        self.id = "ii-gamecenter-%s" % job_id
        self.title = title
        self.last = 0.0
        self.pct = 0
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
        _spawn(["gdbus", "call"] + _DEST + ["--method", "org.kde.JobViewServer.UpdateProgress",
                                             self.id, "Game Center", "input-gaming", str(self.pct), msg[:160]])

    def close(self):
        if self.on:
            _spawn(["gdbus", "call"] + _DEST + ["--method", "org.kde.JobViewServer.TerminateProgress", self.id])

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        self.close()
        return False


def notify(summary, body="", icon="input-gaming"):
    if shutil.which("notify-send"):
        _spawn(["notify-send", "-a", "Game Center", "-i", icon, summary, body])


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
