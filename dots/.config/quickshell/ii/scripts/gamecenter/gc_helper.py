#!/usr/bin/env python3
"""Games helper: one long-lived process, JSON lines both ways.

Request:  {"id": 7, "op": "library", ...payload}
Replies:  {"id": 7, "event": "result", ...} | {"id": 7, "event": "error", "message": "..."}
          {"id": 7, "event": "progress", "percent": 42.0, "text": "..."} for long jobs
Unsolicited: {"event": "ready"}, {"event": "pad", ...}, {"event": "running", "games": [...]}

Payload keys never use "id" (that is the request id); games are named by "gameId".
"""

import concurrent.futures
import glob
import json
import os
import shutil
import signal
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gc_art as A  # noqa: E402
import gc_common as C  # noqa: E402
import gc_compat as CP  # noqa: E402
import gc_protondb as PDB  # noqa: E402
import gc_components as CO  # noqa: E402
import gc_gpu as G  # noqa: E402
import gc_launch as L  # noqa: E402
import gc_local as LO  # noqa: E402
import gc_pad as P  # noqa: E402
import gc_shell as SH  # noqa: E402
import gc_steam as S  # noqa: E402
import gc_stores as ST  # noqa: E402
import gc_tools as T  # noqa: E402
import gc_umudb as UDB  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
_out_lock = threading.Lock()
_games = {}  # id -> last library record
_jobs = {}  # request id -> {"proc": Popen, "cancelled": bool}
_pad = None


def emit(obj):
    line = json.dumps(obj, ensure_ascii=False)
    with _out_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def reply(rid, **kw):
    kw.update(id=rid, event="result")
    emit(kw)


def progress(rid, percent=None, text=""):
    emit({"id": rid, "event": "progress", "percent": percent, "text": text})


def detach(argv, env=None, cwd=None, log=None):
    """Starts a program outside the helper's lifetime."""
    e = dict(os.environ)
    if env:
        e.update({k: str(v) for k, v in env.items()})
    out = open(log, "a") if log else subprocess.DEVNULL
    return subprocess.Popen(argv, env=e, cwd=cwd if cwd and os.path.isdir(cwd) else None, stdin=subprocess.DEVNULL,
                            stdout=out, stderr=subprocess.STDOUT if log else subprocess.DEVNULL,
                            start_new_session=True)


# ───────────────────────────── library ─────────────────────────────

def _merge_meta(g, meta, playtime):
    m = meta.get(g["id"]) or {}
    g["favourite"] = bool(m.get("favourite"))
    g["hidden"] = bool(m.get("hidden"))
    if m.get("title"):
        g["title"] = m["title"]
    if m.get("options"):
        opts = dict(g.get("options") or {})
        opts.update(m["options"])
        g["options"] = opts
    g["sgdbId"] = m.get("sgdbId")
    if g["source"] != "steam":
        pt = playtime.get(g["id"]) or {}
        g["playtime"] = int(pt.get("minutes", 0))
        g["lastPlayed"] = int(pt.get("lastPlayed", 0))
        g["sessions"] = int(pt.get("sessions", 0))
    art = dict(g.get("art") or {})
    # Cached downloads fill gaps; art the user picked (meta.art) wins over everything
    for k, v in A.cached(g["id"]).items():
        if not art.get(k) or (m.get("art") or {}).get(k):
            art[k] = v
    g["art"] = art
    g["addedAt"] = int(m.get("addedAt") or g.get("addedAt") or 0)
    return g


def build_library():
    s = C.settings()
    lib = C.load_library()
    meta = lib["meta"]
    playtime = C.read_json(C.PLAYTIME_PATH, {}) or {}
    games = []
    steam_games, steam_info = S.scan(include_uninstalled=bool(s.get("showSteamUninstalled", True)))
    games += steam_games
    games += LO.own_games()
    if s.get("importDesktopGames", True):
        games += LO.desktop_games()
    games += LO.scan_roms(s.get("romDirs") or [])
    games += ST.games()
    out = []
    for g in games:
        g.setdefault("art", {})
        g.setdefault("playtime", 0)
        g.setdefault("lastPlayed", 0)
        out.append(_merge_meta(g, meta, playtime))
    _games.clear()
    _games.update({g["id"]: g for g in out})
    return out, steam_info


def running_games():
    out = []
    errors = []
    for f in glob.glob(os.path.join(C.RUN_DIR, "*.json")):
        rec = C.read_json(f, None)
        if not rec:
            continue
        try:
            os.kill(int(rec.get("pid", 0)), 0)
            out.append({"id": rec["id"], "start": rec.get("start", 0), "stage": rec.get("stage", ""),
                        "percent": rec.get("percent"), "ready": rec.get("ready", 0)})
        except (OSError, ValueError):
            try:
                os.unlink(f)
            except OSError:
                pass
    for f in glob.glob(os.path.join(C.RUN_DIR, "*.error")):
        rec = C.read_json(f, None)
        if rec:
            errors.append(rec)
        try:
            os.unlink(f)
        except OSError:
            pass
    for aid in S.running_appids():
        # Seen by its own process, so it is up
        out.append({"id": "steam:%d" % aid, "start": 0, "ready": 1})
    return out, errors


def game(gid):
    """The game as last listed, with its record and options re-read from library.json, since
    the window changes options between library scans."""
    g = _games.get(gid)
    if not g:
        build_library()
        g = _games.get(gid)
    if not g:
        raise RuntimeError("Unknown game: %s" % gid)
    lib = C.load_library()
    if gid in lib["games"]:
        g.update(lib["games"][gid])
    opts = dict((lib["games"].get(gid) or {}).get("options") or {})
    opts.update((lib["meta"].get(gid) or {}).get("options") or {})
    g["options"] = opts
    return g


# ───────────────────────────── ops ─────────────────────────────

_compat_busy = threading.Event()


def _steam_appinfo():
    root = S.steam_root()
    return S.appinfo_names(root) if root else {}


def op_compat(rid, p):
    """Ratings and anti-cheat status for every game, from the caches; then, in the background,
    fetches ProtonDB summaries that are missing or a week old and pushes them as `compat` events."""
    games = list(_games.values()) or build_library()[0]
    info = _steam_appinfo()
    reply(rid, compat=CP.for_games(games, info))
    if _compat_busy.is_set():
        return
    steam = {g["appid"]: g for g in games if g.get("source") == "steam"
             and "linux" not in (info.get(g["appid"]) or {}).get("os", "").split(",")}
    stale = CP.pdb_stale(list(steam))
    if not stale:
        return
    _compat_busy.set()

    def run():
        try:
            done = []
            with concurrent.futures.ThreadPoolExecutor(max_workers=3) as ex:
                for aid, res in zip(stale, ex.map(CP.pdb_fetch, stale)):
                    if res and res.get("tier"):
                        done.append(steam[aid])
                    if len(done) >= 10:
                        emit({"event": "compat", "games": CP.for_games(done, info)})
                        done = []
            if done:
                emit({"event": "compat", "games": CP.for_games(done, info)})
        finally:
            _compat_busy.clear()

    threading.Thread(target=run, daemon=True).start()


def op_protondb_reports(rid, p):
    g = game(p["gameId"])
    if g.get("source") != "steam":
        reply(rid, dump="", builtAt=0, app=None, steam=False)
        return
    reply(rid, steam=True, **PDB.for_app(g["appid"]))


def op_protondb_build(rid, p):
    """Downloads the newest ProtonDB export and indexes it for the owned Steam games. Runs in
    its own process (parsing holds the CPU for ~10 s) and relays its progress."""
    games = list(_games.values()) or build_library()[0]
    appids = sorted({str(g["appid"]) for g in games if g.get("source") == "steam"})
    proc = subprocess.Popen([sys.executable, os.path.join(HERE, "gc_protondb.py"), "build"] + appids,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, stdin=subprocess.DEVNULL,
                            start_new_session=True)
    _jobs[rid] = {"proc": proc, "cancelled": False}
    result, err = None, ""
    with SH.ShellJob("protondb", "ProtonDB reports") as job:
        for line in proc.stdout:
            try:
                m = json.loads(line)
            except ValueError:
                continue
            if m.get("event") == "progress":
                progress(rid, m.get("percent"), m.get("text", ""))
                job.update(m.get("percent"), m.get("text", ""))
            elif m.get("event") == "done":
                result = m
            elif m.get("event") == "error":
                err = m.get("message", "")
    proc.wait()
    if _jobs.pop(rid, {}).get("cancelled"):
        raise RuntimeError("Cancelled")
    if not result:
        raise RuntimeError(err or "Getting ProtonDB reports failed")
    reply(rid, dump=result.get("dump"), games=result.get("games"), parsed=result.get("parsed"))


def op_protondb_apply(rid, p):
    """A report's launch options and flags as an options patch for the window to apply;
    environment variables are added to the game's own, not put in their place."""
    g = game(p["gameId"])
    res = PDB.parse_launch_options(p.get("launchOptions") or "", p.get("flags") or [], L.display())
    if not res["ok"]:
        raise RuntimeError(res["reason"])
    patch = res["patch"]
    if "env" in patch:
        have = L._user_env(g)
        for part in shlex.split(patch["env"]):
            k, v = part.split("=", 1)
            have[k] = v
        patch["env"] = " ".join(shlex.quote("%s=%s" % kv) for kv in have.items())
    reply(rid, patch=patch, adjusted=res["adjusted"])


def op_steam_launch_options(rid, p):
    reply(rid, value=S.get_launch_options(int(p["appid"])), running=S.steam_running())


def op_steam_set_launch_options(rid, p):
    """Saves a game's launch options in Steam's config. Steam must be closed; with closeSteam
    (the user said so) it is asked to quit first."""
    if S.steam_running():
        if not p.get("closeSteam"):
            raise RuntimeError("Steam is running; it would overwrite the change when it quits")
        if not S.shutdown_steam():
            raise RuntimeError("Steam did not close; try again once it has")
    if C.which("mangohud"):
        L.mangohud_config()
    backup = S.set_launch_options(int(p["appid"]), str(p.get("value") or ""))
    reply(rid, ok=True, backup=backup)


def op_library(rid, p):
    games, steam_info = build_library()
    reply(rid, games=games, steam=steam_info, stores=ST.status())


def _steam_marker(g):
    """run/<id>.steam: a Steam launch for the shell's "Now playing". Steam starts the game, so
    there is no pid to watch; the shell follows the steam_app_<appid> window instead. Old
    markers are cleared here (the shell never deletes the app's files)."""
    now = time.time()
    for f in glob.glob(os.path.join(C.RUN_DIR, "*.steam")):
        try:
            if now - os.path.getmtime(f) > 12 * 3600:
                os.unlink(f)
        except OSError:
            pass
    C.write_json_atomic(os.path.join(C.RUN_DIR, C.safe_name(g["id"]) + ".steam"),
                        {"id": g["id"], "title": g.get("title", ""), "steamAppId": int(g["appid"]), "start": int(now),
                         "cover": (g.get("art") or {}).get("cover", ""),
                         "notify": C.settings().get("playtimeNotify", True) is not False})
    SH.ping_running()


def op_running(rid, p):
    r, errors = running_games()
    reply(rid, games=r, errors=errors)


def start_game(g):
    """Hands a game Games launches itself to its own detached launcher."""
    fd, path = tempfile.mkstemp(prefix="gc-launch-", suffix=".json", dir=C.RUN_DIR)
    with os.fdopen(fd, "w") as f:
        json.dump(g, f)
    return detach([sys.executable, os.path.join(HERE, "gc_run.py"), path])


def op_launch(rid, p):
    g = game(p["gameId"])
    if g["source"] == "steam":
        detach(["steam", "steam://rungameid/%d" % g["appid"]])
        _steam_marker(g)
        reply(rid, ok=True)
        return
    if not g.get("installed", True):
        raise RuntimeError("Install the game first")
    if g["source"] == "windows" and not g.get("exe"):
        raise RuntimeError("Choose the game's .exe first")
    start_game(g)
    reply(rid, ok=True)


def request_stop(gid):
    """Asks a game Games launched to close. Returns its session id (0 if it had not started)."""
    rec = C.read_json(os.path.join(C.RUN_DIR, C.safe_name(gid) + ".json"), None)
    if not rec:
        raise RuntimeError("The game is not running")
    sid = int(rec.get("sid", 0))
    # So the launcher does not report a stop it was asked for as a crash
    open(os.path.join(C.RUN_DIR, C.safe_name(gid) + ".stopping"), "w").close()
    if sid <= 0:
        # Not started yet (downloading Proton): the launcher itself is what to stop
        try:
            os.kill(int(rec.get("pid", 0)), signal.SIGTERM)
        except (OSError, ValueError):
            pass
        return 0
    try:
        os.killpg(sid, signal.SIGTERM)
    except OSError:
        pass
    g = _games.get(gid)
    # Not while it is still being set up: a Wine command would start that setup over
    if g and g["source"] in L.WINDOWS_SOURCES and not rec.get("stage"):
        try:
            argv, env = L.tool_command(g, "kill")
            e = dict(os.environ)
            e.update(env)
            subprocess.run(argv, env=e, timeout=20, capture_output=True)
        except (OSError, subprocess.TimeoutExpired, RuntimeError):
            pass
    return sid


def force_stop(sid):
    try:
        os.killpg(sid, signal.SIGKILL)
    except OSError:
        pass


def op_stop(rid, p):
    gid = p["gameId"]
    if gid.startswith("steam:"):
        aid = gid.split(":")[1]
        for pid in os.listdir("/proc"):
            if not pid.isdigit():
                continue
            try:
                with open("/proc/%s/environ" % pid, "rb") as f:
                    if ("SteamAppId=%s\x00" % aid).encode() in f.read():
                        os.kill(int(pid), signal.SIGTERM)
            except OSError:
                pass
        reply(rid, ok=True)
        return
    sid = request_stop(gid)
    if sid:
        def later():
            time.sleep(6)
            force_stop(sid)

        threading.Thread(target=later, daemon=True).start()
    reply(rid, ok=True)


def op_steam(rid, p):
    action = p.get("action")
    aid = int(p["appid"])
    urls = {"install": "steam://install/%d", "uninstall": "steam://uninstall/%d", "store": "steam://store/%d",
            "validate": "steam://validate/%d", "properties": "steam://gameproperties/%d", "library": "steam://nav/games/details/%d",
            "screenshots": "steam://open/screenshots/%d"}
    if action not in urls:
        raise RuntimeError("Unknown Steam action")
    detach(["steam", urls[action] % aid])
    reply(rid, ok=True)


def op_steam_open(rid, p):
    what = p.get("what", "library")
    url = {"library": "steam://open/games", "bigpicture": "steam://open/bigpicture", "downloads": "steam://open/downloads",
           "settings": "steam://open/settings", "store": "steam://store"}.get(what, "steam://open/games")
    detach(["steam", url])
    reply(rid, ok=True)


def op_add_game(rid, p):
    rec = dict(p.get("game") or {})
    src = rec.get("source") or "windows"
    if src not in ("windows", "native", "emulator"):
        raise RuntimeError("Unknown kind of game")
    gid = C.new_id("local")
    rec.update(source=src, installed=bool(rec.get("exe") or rec.get("command") or rec.get("rom")),
               platform={"windows": "windows", "native": "linux", "emulator": "emulator"}[src], addedAt=C.now())
    rec.setdefault("title", "Untitled game")
    if src == "windows" and not rec.get("prefix"):
        rec["prefix"] = os.path.join(C.PREFIX_DIR, C.slug(rec["title"]) + "-" + gid.split(":")[1][:6])

    def fn(lib):
        lib["games"][gid] = rec
        lib["meta"].setdefault(gid, {})["addedAt"] = C.now()

    C.update_library(fn)
    if src == "windows" and rec.get("exe"):
        _icon_from_exe(gid, rec["exe"])
    reply(rid, gameId=gid)


def _icon_from_exe(gid, exe):
    try:
        LO.exe_icon(exe, os.path.join(C.ART_DIR, C.safe_name(gid), "icon.png"))
    except Exception:  # noqa: BLE001
        pass


def op_update_game(rid, p):
    gid = p["gameId"]
    patch = p.get("patch") or {}

    def fn(lib):
        if gid not in lib["games"]:
            raise RuntimeError("Only games added here can be edited this way")
        g = lib["games"][gid]
        for k, v in patch.items():
            if k == "options":
                o = dict(g.get("options") or {})
                o.update(v or {})
                g["options"] = {kk: vv for kk, vv in o.items() if vv != "default"}
            else:
                g[k] = v
        if g.get("exe") or g.get("command") or g.get("rom"):
            g["installed"] = True
        return g

    g = C.update_library(fn)
    if patch.get("exe") and g.get("source") == "windows":
        _icon_from_exe(gid, patch["exe"])
    reply(rid, ok=True)


def op_set_meta(rid, p):
    gid = p["gameId"]
    patch = p.get("patch") or {}

    def fn(lib):
        m = lib["meta"].setdefault(gid, {})
        for k, v in patch.items():
            if k == "options":
                o = dict(m.get("options") or {})
                o.update(v or {})
                # "default" means: forget the override
                m["options"] = {kk: vv for kk, vv in o.items() if vv != "default"}
            elif v is None:
                m.pop(k, None)
            else:
                m[k] = v

    C.update_library(fn)
    reply(rid, ok=True)


def op_remove_game(rid, p):
    gid = p["gameId"]
    delete_prefix = bool(p.get("deletePrefix"))
    removed = {}

    def fn(lib):
        removed.update(lib["games"].pop(gid, {}) or {})
        lib["meta"].pop(gid, None)

    C.update_library(fn)
    if delete_prefix and removed.get("prefix") and os.path.realpath(removed["prefix"]).startswith(os.path.realpath(C.PREFIX_DIR) + "/"):
        shutil.rmtree(removed["prefix"], ignore_errors=True)
    shutil.rmtree(os.path.join(C.ART_DIR, C.safe_name(gid)), ignore_errors=True)
    reply(rid, ok=True)


def op_scan_exes(rid, p):
    reply(rid, exes=LO.find_exes(p.get("dir") or ""))


def _ready_runner(rid, g):
    """Before an installer or a prefix tool: the game fix list, and Proton if there is none to
    run with yet, reported on this request and in the island. Cancel stops the download."""
    job = _jobs.setdefault(rid, {"proc": None, "cancelled": False})
    UDB.refresh()
    ring = SH.ShellJob("proton", "Proton")

    def report(pct, text):
        emit({"id": rid, "event": "progress", "percent": pct, "download": True,
              "text": text if pct is None else "%s (%d%%)" % (text, pct)})
        ring.update(pct, text)

    shown = []
    try:
        return L.ensure_proton(g, C.settings(), lambda pct, text: (shown.append(1), report(pct, text)),
                               lambda: job["cancelled"])
    except BaseException:
        _jobs.pop(rid, None)
        raise
    finally:
        if shown:
            ring.close()


def op_game_fix(rid, p):
    g = game(p["gameId"])
    UDB.refresh()
    reply(rid, fix=UDB.lookup(g), off=(g.get("options") or {}).get("umuFixes") == "off")


def op_run_installer(rid, p):
    """Runs a Windows installer in a new prefix and offers the .exe files it created."""
    installer = os.path.expanduser(p["installer"])
    title = p.get("title") or os.path.splitext(os.path.basename(installer))[0]
    gid = C.new_id("local")
    prefix = os.path.join(C.PREFIX_DIR, C.slug(title) + "-" + gid.split(":")[1][:6])
    rec = {"source": "windows", "title": title, "prefix": prefix, "installed": False, "platform": "windows",
           "options": p.get("options") or {}, "addedAt": C.now()}

    def fn(lib):
        lib["games"][gid] = rec
        lib["meta"].setdefault(gid, {})["addedAt"] = C.now()

    C.update_library(fn)
    g = dict(rec, id=gid)
    note = _ready_runner(rid, g)
    before = {e["path"] for e in LO.find_exes(os.path.join(prefix, "drive_c"))} if os.path.isdir(prefix) else set()
    pre, env, runner = L.wine_env(g, C.settings())
    e = dict(os.environ)
    e.update(env)
    log = os.path.join(C.LOG_DIR, C.safe_name(gid) + "-install.log")
    progress(rid, None, "Running the installer with %s…" % runner)
    argv = pre + [installer]
    if installer.lower().endswith(".msi"):
        argv = pre + ["msiexec", "/i", installer]
    with open(log, "w") as lf:
        if note:
            lf.write(note + "\n")
            lf.flush()
        proc = subprocess.Popen(argv, env=e, cwd=os.path.dirname(installer), stdout=lf, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, start_new_session=True)
        _jobs[rid]["proc"] = proc
        proc.wait()
        # Installers often hand off to a child and exit: wait for the prefix to go quiet
        deadline = time.time() + 6 * 3600
        while time.time() < deadline and _session_alive(proc.pid):
            if _jobs.get(rid, {}).get("cancelled"):
                break
            time.sleep(2)
    _jobs.pop(rid, None)
    exes = [x for x in LO.find_exes(os.path.join(prefix, "drive_c")) if x["path"] not in before]
    reply(rid, gameId=gid, exes=exes, prefix=prefix, log=log)


def _session_alive(sid):
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % pid) as f:
                st = f.read()
            rest = st[st.rfind(")") + 2:].split()
            if int(rest[3]) == sid and rest[0] != "Z":
                return True
        except (OSError, ValueError, IndexError):
            continue
    return False


def op_prefix_tool(rid, p):
    g = game(p["gameId"])
    tool = p.get("tool", "winecfg")
    verbs = p.get("verbs") or []
    if tool == "protontricks":
        if g["source"] != "steam":
            raise RuntimeError("Protontricks is for Steam games")
        detach(["protontricks", str(g["appid"])] + (verbs or ["--gui"]))
        reply(rid, ok=True)
        return
    if tool == "folder":
        path = L.prefix_for(g) if g["source"] in L.WINDOWS_SOURCES else (g.get("installDir") or "")
        if g["source"] == "steam":
            path = g.get("installDir") or ""
        if not path:
            raise RuntimeError("No folder for this game")
        os.makedirs(path, exist_ok=True)
        detach(["xdg-open", path])
        reply(rid, ok=True)
        return
    if g["source"] in L.WINDOWS_SOURCES and tool != "kill":
        _ready_runner(rid, g)
        _jobs.pop(rid, None)
    argv, env = L.tool_command(g, [tool] + list(verbs))
    log = os.path.join(C.LOG_DIR, C.safe_name(g["id"]) + "-tools.log")
    if verbs and tool == "winetricks":
        # Unattended verbs: run as a job so the window can show when it is done
        e = dict(os.environ)
        e.update(env)
        progress(rid, None, "winetricks %s…" % " ".join(verbs))
        with open(log, "a") as lf:
            proc = subprocess.Popen(argv + ["-q"] if "-q" not in argv else argv, env=e, stdout=lf, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, start_new_session=True)
            _jobs[rid] = {"proc": proc, "cancelled": False}
            rc = proc.wait()
        _jobs.pop(rid, None)
        if rc != 0:
            raise RuntimeError("winetricks failed (exit %d). See %s" % (rc, log))
        C.update_library(lambda lib: C.add_winetricks(lib, g["id"], [v for v in verbs if not v.startswith("-")]))
        reply(rid, ok=True)
        return
    detach(argv, env, log=log)
    reply(rid, ok=True)


def op_open(rid, p):
    target = p.get("path") or p.get("url") or ""
    if not target:
        raise RuntimeError("Nothing to open")
    detach(["xdg-open", target])
    reply(rid, ok=True)


def op_log(rid, p):
    gid = p["gameId"]
    path = os.path.join(C.LOG_DIR, C.safe_name(gid) + ".log")
    text = ""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 40000))
            text = f.read()
    except OSError:
        pass
    reply(rid, path=path, text=text)


def op_command_preview(rid, p):
    g = game(p["gameId"])
    if g["source"] == "steam":
        reply(rid, argv=["steam", "steam://rungameid/%d" % g["appid"]], env={}, cwd="")
        return
    if g["source"] in L.WINDOWS_SOURCES:
        UDB.refresh()  # so the preview names the same game fix the launch will use
    try:
        argv, env, cwd = L.build(g) if g["source"] != "epic" else (["legendary", "launch", g["appName"], "…"], {}, "")
    except Exception as e:  # noqa: BLE001
        raise RuntimeError(str(e))
    runner = ""
    if g["source"] in L.WINDOWS_SOURCES and g.get("platform") != "linux":
        runner = L.pick_runner(g, C.settings())[0]
    reply(rid, argv=argv, env=env, cwd=cwd or "", runner=runner)


def op_runners(rid, p):
    wine_v = ""
    if C.which("wine"):
        try:
            wine_v = subprocess.run(["wine", "--version"], capture_output=True, text=True, timeout=10).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            pass
    screen = L.display()
    gpus = G.cards()
    reply(rid, protons=S.proton_builds(), umu=bool(C.which("umu-run")), wine=wine_v, wines=CO.installed("wine"),
          dxvk=CO.installed("dxvk"), vkd3d=CO.installed("vkd3d"), nvapi=CO.installed("nvapi"),
          gamescope=bool(C.which("gamescope")), mangohud=bool(C.which("mangohud")), gamemode=bool(C.which("gamemoderun")),
          winetricks=bool(C.which("winetricks")), protontricks=bool(C.which("protontricks")),
          display=screen, gamescopeDefault=L.gamescope_default(screen), gpus=gpus,
          gpuEnv={c: G.env_for(c, gpus) for c in ["auto", "integrated"] + [g["id"] for g in gpus]},
          mangohudConfig=L.mangohud_config(write=False) if C.which("mangohud") else "",
          mangohudOwnConfig=os.path.isfile(os.path.join(C.XDG_CONFIG, "MangoHud", "MangoHud.conf")))


def op_mangohud_config(rid, p):
    """Rewrites Games' MangoHud config after a settings change (Steam games read it
    through MANGOHUD_CONFIGFILE in their launch options, so it must be current on disk)."""
    settings = dict(C.settings(), **(p.get("settings") or {}))
    reply(rid, path=L.mangohud_config(settings) if C.which("mangohud") else "")


def op_tools(rid, p):
    reply(rid, **T.status())


def op_install_tools(rid, p):
    want = set(p.get("tools") or [])
    pkgs = [{"package": pkg, "origin": origin} for tid, _b, pkg, origin, _g, _d in T.TOOLS if tid in want]
    for cp in p.get("packages") or []:
        pkgs.append({"package": cp, "origin": "repo"})
    if not pkgs:
        raise RuntimeError("Nothing to install")
    argv, in_terminal = T.install_command(pkgs)
    if in_terminal:
        detach(argv)
        reply(rid, ok=True, terminal=True)
        return
    progress(rid, None, "Installing %s…" % " ".join(x["package"] for x in pkgs))
    proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, stdin=subprocess.DEVNULL)
    _jobs[rid] = {"proc": proc, "cancelled": False}
    tail = []
    for line in proc.stdout:
        line = line.rstrip()
        if line:
            tail = (tail + [line])[-12:]
            progress(rid, None, line[:160])
    rc = proc.wait()
    _jobs.pop(rid, None)
    if rc != 0:
        raise RuntimeError("Install failed (exit %d): %s" % (rc, " / ".join(tail[-3:])))
    reply(rid, ok=True, terminal=False)


def op_setup(rid, p):
    reply(rid, **T.windows_setup())


def op_components(rid, p):
    reply(rid, kinds=CO.status(), settings={k: C.settings().get(k) for k in ("defaultProton", "defaultWine", "dxvk", "vkd3d", "nvapiDll")})


def op_component_releases(rid, p):
    reply(rid, kind=p["kind"], releases=CO.releases(p["kind"], force=bool(p.get("force"))))


def op_component_install(rid, p):
    _jobs[rid] = {"proc": None, "cancelled": False}

    def report(pct, text):
        progress(rid, pct, text)
        job.update(pct, text)
    try:
        with SH.ShellJob("component-" + C.safe_name(p["name"]), p["name"]) as job:
            path = CO.install(p["kind"], p["url"], p["name"], report,
                              lambda: _jobs.get(rid, {}).get("cancelled", False))
    finally:
        _jobs.pop(rid, None)
    reply(rid, ok=True, path=path)


def op_component_remove(rid, p):
    CO.remove(p["kind"], p["path"])
    reply(rid, ok=True)


def op_cores(rid, p):
    reply(rid, cores=LO.cores(), emulators=LO.emulators())


# Artwork

def op_art_key(rid, p):
    if "key" in p:
        key = (p.get("key") or "").strip()
        if key:
            ok, err = A.check_key(key)
            if not ok:
                raise RuntimeError("SteamGridDB refused the key (%s)" % err)
        if not A.set_key(key):
            raise RuntimeError("Could not save the key to the keyring")
    reply(rid, hasKey=bool(A.get_key()))


def op_art_fetch(rid, p):
    """Fills missing art for the given games (all kinds unless `kinds`). Streams per-game results."""
    ids = p.get("gameIds") or []
    kinds = p.get("kinds") or list(A.KINDS)
    force = bool(p.get("force"))
    key = A.get_key()
    changed = {}
    for n, gid in enumerate(ids):
        g = _games.get(gid)
        if not g:
            continue
        have = {k: v for k, v in (g.get("art") or {}).items() if v} if not force else {}
        missing = [k for k in kinds if not have.get(k)]
        if not missing:
            continue
        got = {}
        try:
            if g["source"] == "steam":
                got.update(A.steam_cdn(g["appid"], gid, missing))
            remote = g.get("remoteArt") or {}
            for k in missing:
                if k not in got and remote.get(k):
                    try:
                        got[k] = A.download(gid, k, remote[k])
                    except OSError:
                        pass
            still = [k for k in missing if k not in got]
            if still and key:
                more, sgdb_id = A.auto_fetch(g, key, still, g.get("sgdbId"))
                got.update(more)
                if sgdb_id and sgdb_id != g.get("sgdbId"):
                    C.update_library(lambda lib, gid=gid, s=sgdb_id: lib["meta"].setdefault(gid, {}).update(sgdbId=s))
                    g["sgdbId"] = sgdb_id
        except Exception as e:  # noqa: BLE001
            progress(rid, 100.0 * (n + 1) / max(1, len(ids)), "%s: %s" % (g.get("title"), e))
            continue
        if got:
            g["art"] = dict(g.get("art") or {}, **got)
            changed[gid] = g["art"]
            emit({"id": rid, "event": "progress", "percent": 100.0 * (n + 1) / max(1, len(ids)), "gameId": gid, "art": g["art"]})
    reply(rid, art=changed, hasKey=bool(key))


def op_art_search(rid, p):
    key = A.get_key()
    if not key:
        raise RuntimeError("Add a SteamGridDB key in Settings first")
    reply(rid, results=A.search(p.get("term", ""), key))


def op_art_options(rid, p):
    key = A.get_key()
    if not key:
        raise RuntimeError("Add a SteamGridDB key in Settings first")
    g = _games.get(p.get("gameId") or "")
    sgdb_id = p.get("sgdbId") or (g or {}).get("sgdbId")
    steam_appid = (g or {}).get("appid") if g and g["source"] == "steam" and not p.get("sgdbId") else None
    if not sgdb_id and not steam_appid and g:
        hits = A.search(g["title"], key)
        sgdb_id = hits[0]["id"] if hits else None
    if not sgdb_id and not steam_appid:
        reply(rid, options=[])
        return
    reply(rid, options=A.options(p.get("kind", "cover"), key, sgdb_id=sgdb_id, steam_appid=steam_appid)[:40], sgdbId=sgdb_id)


def op_art_set(rid, p):
    gid = p["gameId"]
    kind = p["kind"]
    if kind not in A.KINDS:
        raise RuntimeError("Unknown art kind")
    if p.get("file"):
        src = os.path.expanduser(p["file"])
        ext = os.path.splitext(src)[1].lower() or ".png"
        d = os.path.join(C.ART_DIR, C.safe_name(gid))
        os.makedirs(d, exist_ok=True)
        for f in os.listdir(d):
            if f.split(".")[0] == kind:
                os.unlink(os.path.join(d, f))
        dest = os.path.join(d, kind + ext)
        shutil.copyfile(src, dest)
    else:
        dest = A.download(gid, kind, p["url"])
    if p.get("sgdbId"):
        C.update_library(lambda lib: lib["meta"].setdefault(gid, {}).update(sgdbId=p["sgdbId"]))

    def fn(lib):
        m = lib["meta"].setdefault(gid, {})
        a = dict(m.get("art") or {})
        a[kind] = True
        m["art"] = a

    C.update_library(fn)
    if gid in _games:
        _games[gid]["art"] = dict(_games[gid].get("art") or {}, **{kind: dest})
    reply(rid, path=dest)


# Stores

def op_stores(rid, p):
    reply(rid, stores=ST.status())


def op_store_login_start(rid, p):
    info = ST.login_start(p["store"])
    detach(["xdg-open", info["url"]])
    reply(rid, **info)


def op_store_login_finish(rid, p):
    st = ST.login_finish(p["store"], p.get("code", ""))
    progress(rid, None, "Fetching your games…")
    try:
        ST.sync(p["store"])
    except Exception as e:  # noqa: BLE001
        reply(rid, stores=ST.status(), warning=str(e))
        return
    reply(rid, stores=ST.status())


def op_store_logout(rid, p):
    reply(rid, stores=ST.logout(p["store"]))


def op_store_sync(rid, p):
    n = ST.sync(p["store"])
    reply(rid, count=n, stores=ST.status())


def op_store_install(rid, p):
    g = game(p["gameId"])
    store, key = g["source"], g["id"].split(":", 1)[1]
    base = os.path.expanduser(p.get("base") or os.path.join(C.settings().get("gamesDir"), {"epic": "Epic", "gog": "GOG", "amazon": "Amazon"}[store]))
    platform = p.get("platform") or "windows"
    argv = ST.install_argv(store, key, base, platform)
    log = os.path.join(C.LOG_DIR, C.safe_name(g["id"]) + "-install.log")
    progress(rid, 0, "Starting download…")
    with open(log, "w") as lf, SH.ShellJob("install-" + C.safe_name(g["id"]), g.get("title", "")) as job:
        proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, stdin=subprocess.DEVNULL,
                                start_new_session=True, bufsize=1)
        _jobs[rid] = {"proc": proc, "cancelled": False}
        last = 0
        for line in proc.stdout:
            lf.write(line)
            m = ST.PROGRESS.search(line)
            if m and time.time() - last > 0.4:
                last = time.time()
                eta = ST.ETA.search(line)
                progress(rid, float(m.group(1)), "ETA %s" % eta.group(1) if eta else "Downloading")
                job.update(float(m.group(1)), "ETA %s" % eta.group(1) if eta else "Downloading")
        rc = proc.wait()
    cancelled = _jobs.pop(rid, {}).get("cancelled")
    if cancelled:
        raise RuntimeError("Cancelled")
    if rc != 0:
        raise RuntimeError("The download failed (exit %d). See %s" % (rc, log))
    ST.after_install(store, key, base, platform)
    reply(rid, ok=True)


def op_store_uninstall(rid, p):
    g = game(p["gameId"])
    ST.uninstall(g["source"], g["id"].split(":", 1)[1])
    reply(rid, ok=True)


# Controllers

def op_pad(rid, p):
    global _pad
    if p.get("on"):
        if _pad is None:
            _pad = P.PadReader(emit)
        _pad.start()
    elif _pad:
        _pad.close()
        _pad = None
    reply(rid, pads=[n for _p, n in P.pads()])


def op_system(rid, p):
    reply(rid, **T.system_info())


def op_cancel(rid, p):
    j = _jobs.get(p.get("target"))
    if j:
        j["cancelled"] = True
        proc = j.get("proc")
        if proc and proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                proc.terminate()
    reply(rid, ok=bool(j))


OPS = {name[3:]: fn for name, fn in globals().items() if name.startswith("op_") and callable(fn)}


def handle(msg):
    rid = msg.get("id")
    op = msg.get("op")
    fn = OPS.get(op)
    if not fn:
        emit({"id": rid, "event": "error", "message": "unknown op %s" % op})
        return
    try:
        fn(rid, msg)
    except Exception as e:  # noqa: BLE001
        # RuntimeError carries a message meant for the window; anything else is a bug worth a trace
        if not isinstance(e, RuntimeError):
            sys.stderr.write(traceback.format_exc())
        emit({"id": rid, "event": "error", "message": str(e) or e.__class__.__name__})


def _on_term(_sig, _frm):
    # Killed with the window: take any download rings off the island first
    SH._close_open_jobs()
    os._exit(0)


def main():
    C.ensure_dirs()
    signal.signal(signal.SIGTERM, _on_term)
    pool = concurrent.futures.ThreadPoolExecutor(max_workers=6)
    emit({"event": "ready", "home": C.HOME, "data": C.DATA_DIR, "gamesDir": C.settings().get("gamesDir")})
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        # Cancel answers at once; everything else runs off the reading thread
        if msg.get("op") == "cancel":
            handle(msg)
        else:
            pool.submit(handle, msg)
    if _pad:
        _pad.close()
    pool.shutdown(wait=False, cancel_futures=True)


if __name__ == "__main__":
    main()
