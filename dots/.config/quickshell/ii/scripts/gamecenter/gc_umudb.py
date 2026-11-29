"""Game fixes for Windows games run with umu.

Protonfixes (in GE-Proton and UMU-Proton) picks a game's fixes by its umu id. The umu database
maps a store's own game id to that id; a game added by hand is matched by its exact title. The
whole list is downloaded once a week, so nothing about the library is sent anywhere.
"""

import csv
import io
import os
import re
import time
import urllib.request

import gc_common as C

URL = "https://raw.githubusercontent.com/Open-Wine-Components/umu-database/main/umu-database.csv"
WEEK = 7 * 86400
# Our source name -> the database's store name
STORES = {"epic": "egs", "gog": "gog", "amazon": "amazon"}
NONE = "umu-0"

_parsed = (None, [])  # ((path, mtime), rows)


def cache_path():
    return os.path.join(C.CACHE_DIR, "umu-database.csv")


def refresh(timeout=10):
    """Downloads the list when the copy is missing or a week old. Failures keep the old copy."""
    path = cache_path()
    try:
        if time.time() - os.path.getmtime(path) < WEEK:
            return
    except OSError:
        pass
    try:
        req = urllib.request.Request(URL, headers={"User-Agent": "ii-gamecenter/1.0"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            text = r.read().decode("utf-8")
        if not text.startswith("TITLE,STORE,CODENAME,UMU_ID"):
            return
        os.makedirs(C.CACHE_DIR, exist_ok=True)
        tmp = "%s.%d" % (path, os.getpid())
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, path)
    except (OSError, ValueError):
        pass


def rows():
    global _parsed
    path = cache_path()
    try:
        key = (path, os.path.getmtime(path))
        if _parsed[0] != key:
            with open(path, encoding="utf-8") as f:
                _parsed = (key, list(csv.DictReader(io.StringIO(f.read()))))
    except (OSError, ValueError, csv.Error):
        return []
    return _parsed[1]


def _norm(title):
    return re.sub(r"[\W_]+", "", (title or "").lower().replace("&", "and"))


def lookup(game):
    """{"id", "title"} for the game in the downloaded list, or None."""
    source = game.get("source")
    if source in STORES:
        key = str(game.get("appName") or str(game.get("id", "")).partition(":")[2]).lower()
        found = [r for r in rows() if r.get("STORE") == STORES[source] and (r.get("CODENAME") or "").lower() == key]
    elif source == "windows":
        title = _norm(game.get("title"))
        found = [r for r in rows() if title and _norm(r.get("TITLE")) == title]
    else:
        return None
    ids = {r.get("UMU_ID") for r in found if str(r.get("UMU_ID") or "").startswith("umu-")}
    # Two ids under one title: no telling which game this is
    return {"id": ids.pop(), "title": found[0].get("TITLE") or ""} if len(ids) == 1 else None


def game_id(game):
    """The GAMEID to run a game with: its own, else the database's, else none. The per-game
    option `umuFixes` = "off" turns a wrong match off."""
    if (game.get("options") or {}).get("umuFixes") == "off":
        return NONE
    if game.get("umuId"):
        return str(game["umuId"])
    found = lookup(game)
    return found["id"] if found else NONE
