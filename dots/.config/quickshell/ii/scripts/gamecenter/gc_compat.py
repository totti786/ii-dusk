"""How well a game runs on Linux: ProtonDB's rating, AreWeAntiCheatYet's anti-cheat status, and
what Steam itself says (native Linux build, Steam Deck rating).

ProtonDB summaries come from protondb.com's public summary endpoint (Steam games only), cached
for a week; a failed fetch is skipped and retried next time. AreWeAntiCheatYet's games.json
(MIT) is fetched once a day. Nothing about the user is sent: only Steam app ids.
"""

import json
import os
import re
import threading
import time
import urllib.error
import urllib.request

import gc_common as C

PDB_CACHE = os.path.join(C.CACHE_DIR, "protondb-summaries.json")
AWACY_CACHE = os.path.join(C.CACHE_DIR, "awacy.json")
AWACY_URL = "https://raw.githubusercontent.com/AreWeAntiCheatYet/AreWeAntiCheatYet/master/games.json"
PDB_URL = "https://www.protondb.com/api/v1/reports/summaries/%d.json"
WEEK = 7 * 86400
UA = {"User-Agent": "ii-gamecenter/1.0"}

TIERS = ["borked", "bronze", "silver", "gold", "platinum"]
DECK = {1: "unsupported", 2: "playable", 3: "verified"}

_lock = threading.Lock()


def _get(url, timeout=20):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=timeout) as r:
        return r.read()


# ───────────────────────────── ProtonDB summaries ─────────────────────────────

def pdb_cached():
    with _lock:
        return C.read_json(PDB_CACHE, {})


def pdb_stale(appids):
    """The app ids whose summary is missing or older than a week (404s are kept a week too)."""
    have = pdb_cached()
    now = time.time()
    return [a for a in appids if now - (have.get(str(a)) or {}).get("at", 0) > WEEK]


def pdb_fetch(appid):
    """One summary, stored in the cache. None for a game ProtonDB has no reports on."""
    try:
        d = json.loads(_get(PDB_URL % appid))
        s = {"tier": d.get("tier", ""), "trending": d.get("trendingTier", ""), "best": d.get("bestReportedTier", ""),
             "score": d.get("score", 0), "total": d.get("total", 0), "confidence": d.get("confidence", "")}
    except urllib.error.HTTPError as e:
        if e.code != 404:
            return None
        s = {"tier": "", "total": 0}
    except (OSError, ValueError):
        return None
    with _lock:
        cache = C.read_json(PDB_CACHE, {})
        cache[str(appid)] = dict(s, at=time.time())
        C.write_json_atomic(PDB_CACHE, cache)
    return s


# ───────────────────────────── AreWeAntiCheatYet ─────────────────────────────

def _norm(title):
    return re.sub(r"[^a-z0-9]+", "", (title or "").lower().replace("&", "and"))


def awacy(refresh=False):
    """{"steam": {appid: entry}, "epic": {namespace: entry}, "name": {normalised title: entry}}."""
    raw = C.read_json(AWACY_CACHE, {})
    if refresh or not raw or time.time() - raw.get("at", 0) > 86400:
        try:
            data = json.loads(_get(AWACY_URL, timeout=30))
            raw = {"at": time.time(), "games": [
                {"name": g.get("name"), "status": g.get("status"), "anticheats": g.get("anticheats") or [],
                 "native": bool(g.get("native")), "slug": g.get("slug"), "storeIds": g.get("storeIds") or {},
                 "notes": [n[0] if isinstance(n, list) else str(n) for n in (g.get("notes") or [])][:3],
                 "updated": (g.get("dateChanged") or "")[:10]} for g in data]}
            C.write_json_atomic(AWACY_CACHE, raw)
        except (OSError, ValueError):
            pass
    idx = {"steam": {}, "epic": {}, "name": {}}
    for g in raw.get("games", []):
        ids = g.get("storeIds") or {}
        if ids.get("steam"):
            idx["steam"][str(ids["steam"])] = g
        if isinstance(ids.get("epic"), dict) and ids["epic"].get("namespace"):
            idx["epic"][ids["epic"]["namespace"]] = g
        idx["name"].setdefault(_norm(g.get("name")), g)
    return idx


def _ac_entry(g):
    return {"status": g.get("status", ""), "anticheats": g.get("anticheats", []), "notes": g.get("notes", []),
            "url": "https://areweanticheatyet.com/game/%s" % g["slug"] if g.get("slug") else "",
            "updated": g.get("updated", "")}


# ───────────────────────────── per game ─────────────────────────────

def for_games(games, steam_info):
    """{gameId: {protondb, native, deck, anticheat}} for every game that has something to say.
    `steam_info` is appid -> {os, deck} from Steam's appinfo."""
    pdb = pdb_cached()
    ac = awacy()
    out = {}
    for g in games:
        rec = {}
        src = g.get("source")
        if src == "steam":
            aid = g.get("appid")
            info = steam_info.get(aid) or {}
            if "linux" in (info.get("os") or "").split(","):
                rec["native"] = True
            if info.get("deck"):
                rec["deck"] = DECK.get(info["deck"], "")
            s = pdb.get(str(aid))
            if s and s.get("tier"):
                rec["protondb"] = {k: v for k, v in s.items() if k != "at"}
            a = ac["steam"].get(str(aid))
        elif src == "epic" and g.get("namespace"):
            a = ac["epic"].get(g["namespace"])
        else:
            a = None
        if a is None and src not in ("emulator", "native"):
            a = ac["name"].get(_norm(g.get("title")))
        if a and a.get("anticheats"):
            rec["anticheat"] = _ac_entry(a)
        if rec:
            out[g["id"]] = rec
    return out
