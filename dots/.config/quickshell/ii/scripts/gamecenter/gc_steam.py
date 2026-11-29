"""Steam: libraries, installed and owned games, playtime, local artwork, Proton builds."""

import glob
import os

import gc_common as C
import gc_vdf as V

STEAM_ROOTS = [
    os.path.join(C.HOME, ".local/share/Steam"),
    os.path.join(C.HOME, ".steam/steam"),
    os.path.join(C.HOME, ".steam/root"),
    os.path.join(C.HOME, ".var/app/com.valvesoftware.Steam/.local/share/Steam"),
]

# Apps that are tools even when appinfo says otherwise
_NOT_GAMES = {228980, 1070560, 1391110, 1628350, 1826330, 1493710, 2180100, 2348590, 3658110, 4183110}


def steam_root():
    for r in STEAM_ROOTS:
        if os.path.isdir(os.path.join(r, "steamapps")):
            return os.path.realpath(r)
    return ""


def library_paths(root):
    out = []
    data = V.load_text(os.path.join(root, "steamapps/libraryfolders.vdf"))
    folders = V.get_ci(data, "libraryfolders") or {}
    for _k, v in folders.items():
        if isinstance(v, dict) and v.get("path"):
            p = os.path.realpath(v["path"])
            if p not in out and os.path.isdir(os.path.join(p, "steamapps")):
                out.append(p)
    if root not in out:
        out.insert(0, root)
    return out


def current_user(root):
    """The 32-bit account id of the most recent login (the userdata folder name)."""
    users = V.get_ci(V.load_text(os.path.join(root, "config/loginusers.vdf")), "users") or {}
    best, best_ts = None, -1
    for sid, rec in users.items():
        if not isinstance(rec, dict):
            continue
        ts = int(rec.get("Timestamp") or rec.get("timestamp") or 0)
        if str(rec.get("MostRecent") or rec.get("mostrecent") or "0") == "1":
            ts = 1 << 62
        if ts > best_ts:
            best, best_ts = sid, ts
    if best:
        try:
            return str(int(best) - 76561197960265728), users[best].get("PersonaName", "")
        except ValueError:
            pass
    dirs = [d for d in os.listdir(os.path.join(root, "userdata")) if d.isdigit() and d != "0"] if os.path.isdir(os.path.join(root, "userdata")) else []
    return (dirs[0] if dirs else ""), ""


def playtimes(root, uid):
    """appid -> (minutes, last played epoch) from localconfig.vdf."""
    out = {}
    if not uid:
        return out
    data = V.load_text(os.path.join(root, "userdata", uid, "config/localconfig.vdf"))
    apps = V.get_ci(data, "UserLocalConfigStore", "Software", "Valve", "Steam", "apps") or {}
    for aid, rec in apps.items():
        if not isinstance(rec, dict) or not aid.isdigit():
            continue
        pt = int(rec.get("Playtime") or 0)
        lp = int(rec.get("LastPlayed") or 0)
        if pt or lp:
            out[int(aid)] = (pt, lp)
    return out


def _art_for(root, appid):
    base = os.path.join(root, "appcache/librarycache", str(appid))
    found = {"cover": "", "hero": "", "logo": "", "header": "", "icon": ""}
    if not os.path.isdir(base):
        return found
    names = {
        "library_600x900.jpg": "cover", "library_600x900_2x.jpg": "cover",
        "library_hero.jpg": "hero", "logo.png": "logo",
        "library_header.jpg": "header", "header.jpg": "header",
    }
    # Newer clients keep some files in hash-named subfolders
    for dirpath, _dirs, files in os.walk(base):
        for f in files:
            kind = names.get(f)
            if kind and not found[kind]:
                found[kind] = os.path.join(dirpath, f)
            elif f.endswith(".jpg") and len(f) == 44 and not found["icon"] and dirpath == base:
                # <sha1>.jpg at the top level is the small square icon
                found["icon"] = os.path.join(dirpath, f)
    # Grid art the user set in Steam wins
    return found


def _custom_grid(root, uid, appid):
    if not uid:
        return {}
    g = os.path.join(root, "userdata", uid, "config/grid")
    out = {}
    for kind, pat in (("cover", "%sp.*"), ("hero", "%s_hero.*"), ("logo", "%s_logo.*")):
        hits = glob.glob(os.path.join(g, pat % appid))
        if hits:
            out[kind] = hits[0]
    return out


_appinfo_cache = {"mtime": 0, "data": {}}


def appinfo_names(root):
    """appid -> {name, type, os, deck} for every app Steam has info on (cached by file mtime).
    `os` is Steam's oslist ("windows,linux"), `deck` its Steam Deck category (1-3, 0 = untested)."""
    path = os.path.join(root, "appcache/appinfo.vdf")
    try:
        mt = os.path.getmtime(path)
    except OSError:
        return {}
    if _appinfo_cache["mtime"] == mt:
        return _appinfo_cache["data"]
    cache_path = os.path.join(C.CACHE_DIR, "steam-appinfo.json")
    cached = C.read_json(cache_path, {})
    if cached.get("mtime") == mt and cached.get("v") == 2:
        data = {int(k): v for k, v in cached.get("apps", {}).items()}
    else:
        data = {}
        try:
            for aid, com in V.iter_appinfo(path):
                name = com.get("name")
                if not name:
                    continue
                deck = com.get("steam_deck_compatibility")
                try:
                    deck = int((deck or {}).get("category") or 0) if isinstance(deck, dict) else 0
                except (TypeError, ValueError):
                    deck = 0
                data[aid] = {"name": str(name), "type": str(com.get("type", "")).lower(),
                             "os": str(com.get("oslist") or ""), "deck": deck}
        except (OSError, ValueError):
            data = {}
        C.write_json_atomic(cache_path, {"mtime": mt, "v": 2, "apps": {str(k): v for k, v in data.items()}})
    _appinfo_cache.update(mtime=mt, data=data)
    return data


def scan(include_uninstalled=True):
    root = steam_root()
    if not root:
        return [], {"installed": bool(C.which("steam")), "root": ""}
    uid, persona = current_user(root)
    pts = playtimes(root, uid)
    info = appinfo_names(root)
    games = {}
    for lib in library_paths(root):
        for acf in glob.glob(os.path.join(lib, "steamapps/appmanifest_*.acf")):
            st = V.get_ci(V.load_text(acf), "AppState") or {}
            try:
                aid = int(st.get("appid") or 0)
            except ValueError:
                continue
            if not aid or aid in _NOT_GAMES:
                continue
            t = info.get(aid, {}).get("type", "game")
            if t not in ("game", "demo", ""):
                continue
            name = st.get("name") or info.get(aid, {}).get("name") or str(aid)
            flags = int(st.get("StateFlags") or 0)
            installdir = os.path.join(lib, "steamapps/common", st.get("installdir", ""))
            games[aid] = {
                "name": name,
                "installed": True,
                "updating": bool(flags & 2) or bool(flags & 0x400),
                "size": int(st.get("SizeOnDisk") or 0),
                "installDir": installdir,
                "library": lib,
                "lastPlayed": int(st.get("LastPlayed") or 0),
            }
    if include_uninstalled:
        owned = set(pts.keys())
        lc = os.path.join(root, "appcache/librarycache")
        if os.path.isdir(lc):
            owned.update(int(d) for d in os.listdir(lc) if d.isdigit())
        for aid in owned:
            if aid in games or aid in _NOT_GAMES:
                continue
            meta = info.get(aid)
            if not meta or meta.get("type") != "game":
                continue
            games[aid] = {"name": meta["name"], "installed": False, "size": 0, "installDir": "", "library": "", "lastPlayed": 0}

    out = []
    for aid, g in games.items():
        pt, lp = pts.get(aid, (0, 0))
        art = _art_for(root, aid)
        art.update(_custom_grid(root, uid, aid))
        out.append({
            "id": "steam:%d" % aid,
            "source": "steam",
            "appid": aid,
            "title": g["name"],
            "installed": g["installed"],
            "updating": g.get("updating", False),
            "size": g["size"],
            "installDir": g["installDir"],
            "playtime": pt,
            "lastPlayed": max(lp, g["lastPlayed"]),
            "art": art,
            "platform": "steam",
        })
    return out, {"installed": True, "root": root, "user": persona, "uid": uid}


def proton_builds():
    """Every Proton build Steam knows about: [{name, path, source}] newest-looking first."""
    root = steam_root()
    out = []
    seen = set()
    dirs = []
    if root:
        for lib in library_paths(root):
            dirs += [(p, "steam") for p in glob.glob(os.path.join(lib, "steamapps/common/Proton*"))]
        dirs += [(p, "custom") for p in glob.glob(os.path.join(root, "compatibilitytools.d/*"))]
    dirs += [(p, "custom") for p in glob.glob("/usr/share/steam/compatibilitytools.d/*")]
    dirs += [(p, "umu") for p in glob.glob(os.path.join(C.XDG_DATA, "umu/compatibilitytools/*"))]
    for p, src in dirs:
        rp = os.path.realpath(p)
        if rp in seen or not os.path.isfile(os.path.join(p, "proton")):
            continue
        seen.add(rp)
        out.append({"name": os.path.basename(p), "path": p, "source": src})

    def key(b):
        n = b["name"]
        # Experimental first, then GE builds, then numbered Valve releases, newest first
        if "Experimental" in n:
            return (0, n)
        if n.startswith("GE-Proton"):
            return (1, "".join(c for c in n if c.isdigit()).rjust(12, "0"))
        return (2, n)

    exp = [b for b in out if key(b)[0] == 0]
    ge = sorted([b for b in out if key(b)[0] == 1], key=lambda b: key(b)[1], reverse=True)
    rest = sorted([b for b in out if key(b)[0] == 2], key=lambda b: b["name"], reverse=True)
    return exp + ge + rest


def running_appids():
    """Steam games running now, from the SteamAppId of processes (cheap /proc scan)."""
    out = set()
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/environ" % pid, "rb") as f:
                env = f.read()
        except OSError:
            continue
        i = env.find(b"SteamAppId=")
        if i < 0:
            continue
        end = env.find(b"\x00", i)
        val = env[i + 11:end if end >= 0 else None]
        if val.isdigit() and val != b"0":
            out.add(int(val))
    return out
