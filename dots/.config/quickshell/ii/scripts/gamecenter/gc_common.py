"""Paths, the library file and small shared helpers for the Games helper and launcher."""

import fcntl
import json
import os
import re
import shutil
import time
import uuid
from contextlib import contextmanager

HOME = os.path.expanduser("~")
XDG_DATA = os.environ.get("XDG_DATA_HOME") or os.path.join(HOME, ".local/share")
XDG_CACHE = os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache")
XDG_STATE = os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local/state")
XDG_CONFIG = os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config")

DATA_DIR = os.path.join(XDG_DATA, "ii-gamecenter")
CACHE_DIR = os.path.join(XDG_CACHE, "ii-gamecenter")
ART_DIR = os.path.join(CACHE_DIR, "art")
RUN_DIR = os.path.join(DATA_DIR, "run")
LOG_DIR = os.path.join(DATA_DIR, "logs")
PREFIX_DIR = os.path.join(DATA_DIR, "prefixes")
STORE_DIR = os.path.join(DATA_DIR, "stores")
LIBRARY_PATH = os.path.join(DATA_DIR, "library.json")
PLAYTIME_PATH = os.path.join(DATA_DIR, "playtime.json")
# Written by the app (apps/gamecenter.qml), read here
SETTINGS_PATH = os.path.join(XDG_STATE, "quickshell/user/apps/gamecenter.json")

DEFAULT_SETTINGS = {
    "gamesDir": os.path.join(HOME, "Games"),
    "romDirs": [],
    "defaultRunner": "auto",  # auto | umu | proton | wine
    "defaultProton": "",  # path of a Proton build; "" = automatic (one with game fixes)
    "defaultWine": "",  # path of a Wine build; "" = the system Wine
    "dxvk": "",  # for Wine runs: "" = newest installed, "none", or a version path
    "vkd3d": "",
    "nvapiDll": "none",
    "esync": True,
    "wined3d": False,
    "nvapi": False,
    "protonWayland": False,
    "protonLog": False,
    "playtimeNotify": True,
    "closeOnLaunch": True,  # the window closes once a game it started is up
    "mangohudStyle": "horizontal",  # fps | horizontal | full
    "mangohudPosition": "top-left",
    "mangohudHidden": False,  # loaded but hidden until Shift_R+F12
    "mangohud": False,
    "gamemode": True,
    "gpu": "auto",  # auto (the dedicated card) | integrated | a PCI id
    "gamescope": False,
    "gamescopeArgs": "",  # "" = fullscreen at the display's resolution
    "importDesktopGames": True,
    "showSteamUninstalled": True,
}


def ensure_dirs():
    for d in (DATA_DIR, CACHE_DIR, ART_DIR, RUN_DIR, LOG_DIR, PREFIX_DIR, STORE_DIR):
        os.makedirs(d, exist_ok=True)


def which(name):
    return shutil.which(name) or ""


def read_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json_atomic(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = "%s.%d.tmp" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def settings():
    s = dict(DEFAULT_SETTINGS)
    s.update(read_json(SETTINGS_PATH, {}) or {})
    return s


@contextmanager
def locked(path):
    """An exclusive lock beside `path`, shared by the helper and every running launcher."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".lock", "a+") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lf, fcntl.LOCK_UN)


def load_library():
    lib = read_json(LIBRARY_PATH, {}) or {}
    lib.setdefault("games", {})  # games added in Games: id -> record
    lib.setdefault("meta", {})  # per-game state for every source: id -> {favourite, hidden, options, art}
    return lib


def update_library(fn):
    """Read-modify-write of library.json under the lock. `fn(lib)` edits in place, may return a value."""
    with locked(LIBRARY_PATH):
        lib = load_library()
        out = fn(lib)
        write_json_atomic(LIBRARY_PATH, lib)
        return out


def add_winetricks(lib, game_id, verbs):
    """Remembers what winetricks installed in a game's Wine prefix (for its shared profile)."""
    m = lib["meta"].setdefault(game_id, {})
    m["winetricks"] = list(dict.fromkeys(list(m.get("winetricks") or []) + list(verbs)))


def add_session(game_id, start, end):
    """Adds one play session to playtime.json (minutes + last played)."""
    seconds = max(0, int(end - start))
    with locked(PLAYTIME_PATH):
        pt = read_json(PLAYTIME_PATH, {}) or {}
        rec = pt.get(game_id) or {"seconds": 0, "lastPlayed": 0, "sessions": 0}
        rec["seconds"] = int(rec.get("seconds", int(rec.get("minutes", 0)) * 60)) + seconds
        rec["minutes"] = rec["seconds"] // 60
        rec["lastPlayed"] = int(end)
        rec["sessions"] = int(rec.get("sessions", 0)) + 1
        pt[game_id] = rec
        write_json_atomic(PLAYTIME_PATH, pt)


def new_id(prefix="local"):
    return "%s:%s" % (prefix, uuid.uuid4().hex[:12])


def slug(text):
    s = re.sub(r"[^A-Za-z0-9]+", "-", str(text or "")).strip("-").lower()
    return s[:60] or "game"


def safe_name(game_id):
    """A file name for a game id (ids contain ':')."""
    return re.sub(r"[^A-Za-z0-9_.-]", "_", game_id)


def now():
    return int(time.time())


def dir_size(path, limit_s=2.0):
    """Size of a folder in bytes; gives up (returns -1) after limit_s seconds."""
    total = 0
    t0 = time.monotonic()
    for root, _dirs, files in os.walk(path):
        for f in files:
            try:
                total += os.lstat(os.path.join(root, f)).st_size
            except OSError:
                pass
        if time.monotonic() - t0 > limit_s:
            return -1
    return total
