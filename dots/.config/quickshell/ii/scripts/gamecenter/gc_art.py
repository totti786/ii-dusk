"""Artwork: Steam's public CDN for Steam games, SteamGridDB for everything else.

Only the game's name (or Steam app id) is sent. The SteamGridDB key lives in the keyring
(secret-tool, application=ii-gamecenter service=steamgriddb), never in a file.
"""

import json
import os
import subprocess
import urllib.error
import urllib.parse
import urllib.request

import gc_common as C

SGDB = "https://www.steamgriddb.com/api/v2"
STEAM_CDN = "https://shared.steamstatic.com/store_item_assets/steam/apps/%d/%s"
UA = {"User-Agent": "ii-gamecenter/1.0"}
KINDS = ("cover", "hero", "logo", "icon")


def get_key():
    try:
        r = subprocess.run(["secret-tool", "lookup", "application", "ii-gamecenter", "service", "steamgriddb"],
                           capture_output=True, text=True, timeout=10)
        return r.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def set_key(key):
    key = (key or "").strip()
    if not key:
        subprocess.run(["secret-tool", "clear", "application", "ii-gamecenter", "service", "steamgriddb"], timeout=10)
        return True
    r = subprocess.run(["secret-tool", "store", "--label=Game Center: SteamGridDB API key",
                        "application", "ii-gamecenter", "service", "steamgriddb"],
                       input=key, text=True, capture_output=True, timeout=15)
    return r.returncode == 0


def _get(url, key=None, timeout=20):
    h = dict(UA)
    if key:
        h["Authorization"] = "Bearer " + key
    req = urllib.request.Request(url, headers=h)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def _sgdb(path, key):
    data = json.loads(_get(SGDB + path, key))
    if not data.get("success", False):
        raise RuntimeError("; ".join(data.get("errors") or ["SteamGridDB said no"]))
    return data.get("data") or []


def check_key(key):
    try:
        _sgdb("/search/autocomplete/" + urllib.parse.quote("portal"), key)
        return True, ""
    except urllib.error.HTTPError as e:
        return False, "HTTP %d" % e.code
    except (OSError, ValueError, RuntimeError) as e:
        return False, str(e)


def _dest(game_id, kind, url):
    ext = os.path.splitext(urllib.parse.urlparse(url).path)[1].lower() or ".jpg"
    if ext not in (".jpg", ".jpeg", ".png", ".webp", ".ico"):
        ext = ".png"
    d = os.path.join(C.ART_DIR, C.safe_name(game_id))
    os.makedirs(d, exist_ok=True)
    return os.path.join(d, kind + ext)


def download(game_id, kind, url):
    dest = _dest(game_id, kind, url)
    # Drop the old file of that kind (it may have another extension)
    d = os.path.dirname(dest)
    for f in os.listdir(d):
        if f.split(".")[0] == kind and os.path.join(d, f) != dest:
            try:
                os.unlink(os.path.join(d, f))
            except OSError:
                pass
    data = _get(url, None, timeout=40)
    tmp = dest + ".part"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, dest)
    return dest


def cached(game_id):
    d = os.path.join(C.ART_DIR, C.safe_name(game_id))
    out = {}
    if os.path.isdir(d):
        for f in os.listdir(d):
            kind = f.split(".")[0]
            if kind in KINDS and not f.endswith(".part"):
                out[kind] = os.path.join(d, f)
    return out


def steam_cdn(appid, game_id, missing):
    """Fills missing Steam art from the public CDN (no key needed)."""
    files = {"cover": "library_600x900_2x.jpg", "hero": "library_hero.jpg", "logo": "logo.png", "icon": "header.jpg"}
    got = {}
    for kind in missing:
        name = files.get(kind)
        if not name:
            continue
        try:
            got[kind] = download(game_id, kind, STEAM_CDN % (appid, name))
        except (OSError, urllib.error.URLError):
            pass
    return got


def search(term, key):
    return [{"id": g.get("id"), "name": g.get("name"), "year": (g.get("release_date") or 0)} for g in _sgdb("/search/autocomplete/" + urllib.parse.quote(term), key)]


_PATHS = {
    "cover": "/grids/%s/%s?dimensions=600x900,342x482,660x930&types=static",
    "hero": "/heroes/%s/%s?types=static",
    "logo": "/logos/%s/%s?types=static",
    "icon": "/icons/%s/%s?types=static",
}


def options(kind, key, sgdb_id=None, steam_appid=None):
    """Candidate images of one kind: [{url, thumb, w, h}]."""
    if steam_appid:
        path = _PATHS[kind] % ("steam", steam_appid)
    else:
        path = _PATHS[kind] % ("game", sgdb_id)
    return [{"url": i.get("url"), "thumb": i.get("thumb") or i.get("url"), "w": i.get("width"), "h": i.get("height")}
            for i in _sgdb(path, key)]


def auto_fetch(game, key, kinds, sgdb_id=None):
    """Downloads the top-rated art of each kind. Returns ({kind: path}, sgdb_id)."""
    got = {}
    steam_appid = game.get("appid") if game.get("source") == "steam" else None
    if not steam_appid and not sgdb_id:
        hits = search(game.get("title", ""), key)
        if not hits:
            return got, None
        sgdb_id = hits[0]["id"]
    for kind in kinds:
        try:
            opts = options(kind, key, sgdb_id=sgdb_id, steam_appid=steam_appid)
        except (OSError, RuntimeError, ValueError):
            continue
        if opts:
            try:
                got[kind] = download(game["id"], kind, opts[0]["url"])
            except (OSError, urllib.error.URLError):
                pass
    return got, sgdb_id
