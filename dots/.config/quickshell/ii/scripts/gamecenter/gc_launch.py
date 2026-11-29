"""Builds the command that runs a game, or a tool inside a game's Wine prefix.

Runner order for Windows games ("auto"): umu-run (Proton outside Steam) if installed, else a
Proton build Steam already has (`proton run`), else the system Wine. Every runner shares one
prefix folder per game: umu and Wine use it as WINEPREFIX, and for Proton it is
STEAM_COMPAT_DATA_PATH with a `pfx -> .` link, so switching runners keeps the saves.
"""

import fcntl
import json
import os
import shlex
import subprocess

import gc_common as C
import gc_components as CO
import gc_gpu as G
import gc_steam as S
import gc_umudb as UDB

WINDOWS_SOURCES = ("windows", "epic", "gog", "amazon")


def _opt(game, settings, key):
    """A per-game option, or the global default when the game says "default"/missing."""
    opts = game.get("options") or {}
    v = opts.get(key, "default")
    if v == "default" or v is None:
        return settings.get(key)
    return v


def resolve_proton(path_or_name):
    builds = S.proton_builds()
    if path_or_name:
        for b in builds:
            if b["path"] == path_or_name or b["name"] == path_or_name:
                return b["path"]
        if os.path.isfile(os.path.join(path_or_name, "proton")):
            return path_or_name
    return builds[0]["path"] if builds else ""


def pick_runner(game, settings):
    runner = _opt(game, settings, "runner") or settings.get("defaultRunner") or "auto"
    proton = resolve_proton(_opt(game, settings, "proton") or settings.get("defaultProton") or "")
    if runner == "auto":
        if C.which("umu-run"):
            runner = "umu"
        elif proton:
            runner = "proton"
        else:
            runner = "wine"
    if runner == "umu" and not C.which("umu-run"):
        runner = "proton" if proton else "wine"
    if runner == "proton" and not proton:
        runner = "umu" if C.which("umu-run") else "wine"
    return runner, proton


# Builds that carry protonfixes (per-game fixes and winetricks); Valve's own Proton does not
FIXED_PROTONS = ("GE-Proton", "UMU-Proton")


def fixed_proton():
    """The newest installed Proton that has game fixes, or ""."""
    return next((b["path"] for b in S.proton_builds() if b["name"].startswith(FIXED_PROTONS)), "")


def chosen_proton(game, settings):
    return _opt(game, settings, "proton") or settings.get("defaultProton") or ""


def umu_proton(game, settings):
    """The PROTONPATH for an umu run: the chosen build, else one with game fixes, else whatever
    is installed. "" leaves umu to download its own."""
    chosen = chosen_proton(game, settings)
    if chosen:
        return resolve_proton(chosen)
    return fixed_proton() or resolve_proton("")


def ensure_proton(game, settings=None, progress=None, cancelled=None):
    """Downloads GE-Proton before an automatic umu run when no build with game fixes is
    installed. umu would fetch one itself, but asks GitHub anonymously, which fails once the
    network's request limit is used up (the downloader here signs in through gh when it can).
    Returns a note for the log when it settled for another build."""
    settings = settings or C.settings()
    if game.get("platform") == "linux" or pick_runner(game, settings)[0] != "umu" \
            or chosen_proton(game, settings) or fixed_proton():
        return ""
    progress = progress or (lambda _percent, _text: None)
    cancelled = cancelled or (lambda: False)
    os.makedirs(C.CACHE_DIR, exist_ok=True)
    # One download at a time: a second launch waits for the first and then finds the build
    with open(os.path.join(C.CACHE_DIR, "proton.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if fixed_proton():
            return ""
        try:
            progress(None, "Looking for the latest Proton…")
            release = CO.releases("proton")[0]
            CO.install("proton", release["url"], release["name"], progress, cancelled)
            return ""
        except Exception as e:  # noqa: BLE001
            if cancelled():
                raise
            fallback = resolve_proton("")
            if fallback:
                return "Could not download GE-Proton (%s); using %s, which has no game fixes." % (e, os.path.basename(fallback))
            raise RuntimeError("Could not download Proton: %s. Check the connection, or get one on the Runners page." % e)


def prefix_for(game):
    p = game.get("prefix") or os.path.join(C.PREFIX_DIR, C.slug(game.get("title")) + "-" + game["id"].split(":")[-1][:6])
    return os.path.expanduser(p)


def _store_env(game):
    return {"epic": "egs", "gog": "gog", "amazon": "amazon"}.get(game.get("source"), "none")


# Wine would otherwise add menu entries for what is in the prefix, which take over file types
NO_MENUS = "winemenubuilder.exe=d"


def wine_env(game, settings, runner=None, proton=None):
    """(argv prefix, env) that runs a Windows program in the game's prefix."""
    if runner is None:
        runner, proton = pick_runner(game, settings)
    prefix = prefix_for(game)
    os.makedirs(prefix, exist_ok=True)
    env = {"WINEPREFIX": prefix}
    if runner == "umu":
        env["GAMEID"] = UDB.game_id(game)
        env["STORE"] = _store_env(game)
        build = umu_proton(game, settings)
        if build:
            env["PROTONPATH"] = build
        return ["umu-run"], env, runner
    if runner == "proton":
        link = os.path.join(prefix, "pfx")
        if not os.path.lexists(link):
            try:
                os.symlink(".", link)
            except OSError:
                pass
        env["STEAM_COMPAT_DATA_PATH"] = prefix
        env["STEAM_COMPAT_CLIENT_INSTALL_PATH"] = S.steam_root() or os.path.join(C.HOME, ".local/share/Steam")
        env["SteamAppId"] = "0"
        env["SteamGameId"] = "0"
        if not _opt(game, settings, "esync"):
            env["PROTON_NO_ESYNC"] = "1"
            env["PROTON_NO_FSYNC"] = "1"
        return [os.path.join(proton, "proton"), "run"], env, runner
    build = wine_build(game, settings)
    if build:
        env["PATH"] = os.path.join(build, "bin") + os.pathsep + os.environ.get("PATH", "")
        env["WINE"] = os.path.join(build, "bin", "wine")
        env["WINESERVER"] = os.path.join(build, "bin", "wineserver")
        env["WINELOADER"] = env["WINE"]
    if _opt(game, settings, "esync"):
        env["WINEESYNC"] = "1"
        env["WINEFSYNC"] = "1"
    env["WINEDLLOVERRIDES"] = NO_MENUS
    return [env.get("WINE", "wine")], env, "wine"


def wine_build(game, settings):
    """The Wine build directory chosen for a game ("" = the system Wine)."""
    v = _opt(game, settings, "wine") or settings.get("defaultWine") or ""
    if not v or v == "system":
        return ""
    for i in CO.installed("wine"):
        if i["path"] and (i["path"] == v or i["name"] == v):
            return i["path"]
    return ""


def components(game, settings):
    """(dxvk, vkd3d, nvapi) directories for a game run with Wine; "" where off."""
    out = []
    for kind, key in (("dxvk", "dxvk"), ("vkd3d", "vkd3d"), ("nvapi", "nvapiDll")):
        v = _opt(game, settings, key)
        if v is None:
            v = "none" if kind == "nvapi" else ""
        out.append(CO.resolve(kind, v) if v != "none" else "")
    return tuple(out)


def proton_flags(game, settings):
    env = {}
    if _opt(game, settings, "wined3d"):
        env["PROTON_USE_WINED3D"] = "1"
    if _opt(game, settings, "nvapi"):
        env["PROTON_ENABLE_NVAPI"] = "1"
    if _opt(game, settings, "protonWayland"):
        env["PROTON_ENABLE_WAYLAND"] = "1"
    if _opt(game, settings, "protonLog"):
        env["PROTON_LOG"] = "1"
        env["PROTON_LOG_DIR"] = C.LOG_DIR
    return env


def prepare(game, settings=None, log=None):
    """Before a Wine run: create the prefix if needed, then put DXVK/VKD3D/NVAPI in it."""
    settings = settings or C.settings()
    if game.get("source") not in WINDOWS_SOURCES or (game.get("source") == "gog" and game.get("platform") == "linux"):
        return
    runner, proton = pick_runner(game, settings)
    if runner != "wine":
        return
    pre, env, _r = wine_env(game, settings, runner, proton)
    prefix = env["WINEPREFIX"]
    if not os.path.isdir(os.path.join(prefix, "drive_c/windows/system32")):
        e = dict(os.environ)
        e.update(env)
        e["WINEDLLOVERRIDES"] = "mscoree,mshtml=;" + NO_MENUS  # no Mono/Gecko prompts on first boot
        subprocess.run(pre[:-1] + [os.path.join(os.path.dirname(pre[-1]), "wineboot") if os.path.isabs(pre[-1]) else "wineboot", "-u"],
                       env=e, stdout=log or subprocess.DEVNULL, stderr=subprocess.STDOUT, timeout=600)
        subprocess.run([env.get("WINESERVER", "wineserver"), "-w"], env=e, timeout=120,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    dxvk, vkd3d, nvapi = components(game, settings)
    CO.apply_to_prefix(prefix, dxvk, vkd3d, nvapi, CO.wine_lib_dir(env.get("WINE", "wine")))


MANGOHUD_PRESETS = {"fps": 1, "horizontal": 2, "full": 4}


def mangohud_config(settings=None, write=True):
    """Path of Games' MangoHud config, written from Settings, or "" when the user has
    their own ~/.config/MangoHud/MangoHud.conf (theirs is never touched or overridden)."""
    own = os.path.join(C.XDG_CONFIG, "MangoHud", "MangoHud.conf")
    if os.path.isfile(own):
        return ""
    path = os.path.join(C.DATA_DIR, "mangohud", "MangoHud.conf")
    if not write and os.path.isfile(path):
        return path
    settings = settings or C.settings()
    lines = ["# Written by Games from Settings > MangoHud. Create",
             "# ~/.config/MangoHud/MangoHud.conf to use your own instead; this file is then ignored.",
             "preset=%d" % MANGOHUD_PRESETS.get(settings.get("mangohudStyle"), 2),
             "position=%s" % (settings.get("mangohudPosition") or "top-left"),
             "toggle_hud=Shift_R+F12"]
    if settings.get("mangohudHidden"):
        lines.append("no_display")
    text = "\n".join(lines) + "\n"
    try:
        if open(path).read() == text:
            return path
    except OSError:
        pass
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    return path


def display():
    """{width, height, refresh} of the focused display as seen on screen, or {} if unknown."""
    try:
        monitors = json.loads(subprocess.run(["hyprctl", "monitors", "-j"], capture_output=True,
                                             text=True, timeout=5).stdout)
        m = next((m for m in monitors if m.get("focused")), monitors[0])
        width, height = int(m["width"]), int(m["height"])
        if int(m.get("transform", 0)) % 2:  # rotated by 90 or 270 degrees
            width, height = height, width
        return {"width": width, "height": height, "refresh": float(m.get("refreshRate") or 0)}
    except (OSError, subprocess.TimeoutExpired, ValueError, LookupError, TypeError, AttributeError):
        return {}


def gamescope_default(screen=None):
    """Fullscreen at the display's resolution. Without -W/-H gamescope renders at 1280x720 and
    the game follows it."""
    screen = display() if screen is None else screen
    return "-W %(width)d -H %(height)d -f" % screen if screen else "-f"


def gamescope_args(game, settings):
    """The game's options, else the global ones, else the default. "-f" was the old default and
    the options field saved it on its own, so it counts as unset."""
    for raw in ((game.get("options") or {}).get("gamescopeArgs"), settings.get("gamescopeArgs")):
        if raw and raw.strip() not in ("", "default", "-f"):
            return raw
    return gamescope_default()


def _wrappers(game, settings):
    """gamescope / gamemoderun / mangohud in front of the command."""
    pre = []
    use_gs = bool(_opt(game, settings, "gamescope")) and C.which("gamescope")
    use_mh = bool(_opt(game, settings, "mangohud")) and C.which("mangohud")
    use_gm = bool(_opt(game, settings, "gamemode")) and C.which("gamemoderun")
    if use_gs:
        pre += ["gamescope"] + shlex.split(gamescope_args(game, settings))
        if use_mh:
            # Inside gamescope MangoHud draws through mangoapp
            pre.append("--mangoapp")
        pre.append("--")
    if use_gm:
        pre.append("gamemoderun")
    if use_mh and not use_gs:
        pre.append("mangohud")
    return pre


def _mangohud_env(game, settings, env):
    if _opt(game, settings, "mangohud") and C.which("mangohud") and "MANGOHUD_CONFIGFILE" not in env:
        path = mangohud_config(settings)
        if path:
            env["MANGOHUD_CONFIGFILE"] = path


def _user_env(game):
    out = {}
    raw = (game.get("options") or {}).get("env") or ""
    for part in shlex.split(raw) if isinstance(raw, str) else []:
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    if isinstance(raw, dict):
        out.update({str(k): str(v) for k, v in raw.items()})
    return out


def _user_args(game):
    raw = (game.get("options") or {}).get("args") or game.get("args") or ""
    return shlex.split(raw) if isinstance(raw, str) else list(raw)


# ───────────────────────────── stores ─────────────────────────────

def _legendary_params(game):
    """Exe, args and cwd for an Epic game from `legendary launch --json`."""
    try:
        out = subprocess.run(["legendary", "launch", game["appName"], "--json", "--skip-version-check"],
                             capture_output=True, text=True, timeout=60).stdout
        data = json.loads(out[out.find("{"):])
    except (OSError, ValueError, subprocess.TimeoutExpired) as e:
        raise RuntimeError("legendary could not prepare the launch: %s" % e)
    exe = data.get("game_executable") or ""
    cwd = data.get("working_directory") or data.get("game_directory") or ""
    if exe and not os.path.isabs(exe):
        exe = os.path.join(data.get("game_directory", ""), exe)
    args = list(data.get("game_parameters") or []) + list(data.get("egl_parameters") or []) + list(data.get("user_parameters") or [])
    env = data.get("environment") or {}
    return exe, args, cwd, env


def _gog_params(game):
    d = game.get("installDir") or ""
    info = None
    for f in os.listdir(d) if os.path.isdir(d) else []:
        if f.startswith("goggame-") and f.endswith(".info"):
            info = C.read_json(os.path.join(d, f), None)
            if info:
                break
    if not info:
        raise RuntimeError("No goggame-*.info in %s" % d)
    tasks = info.get("playTasks") or []
    task = next((t for t in tasks if t.get("isPrimary")), tasks[0] if tasks else None)
    if not task:
        raise RuntimeError("The game has no play task")
    exe = os.path.join(d, task.get("path", "").replace("\\", "/"))
    cwd = os.path.join(d, (task.get("workingDir") or "").replace("\\", "/")) if task.get("workingDir") else os.path.dirname(exe)
    args = shlex.split(task.get("arguments") or "")
    return exe, args, cwd, {}


def _amazon_params(game):
    d = game.get("installDir") or ""
    fuel = C.read_json(os.path.join(d, "fuel.json"), None)
    if not fuel:
        raise RuntimeError("No fuel.json in %s" % d)
    main = fuel.get("Main") or {}
    exe = os.path.join(d, (main.get("Command") or "").replace("\\", "/"))
    sub = main.get("WorkingSubdirOverride")
    cwd = os.path.join(d, sub.replace("\\", "/")) if sub else os.path.dirname(exe)
    return exe, list(main.get("Args") or []), cwd, {}


# ───────────────────────────── the command ─────────────────────────────

def build(game, settings=None):
    """(argv, env, cwd) for a game that Games launches itself."""
    settings = settings or C.settings()
    src = game.get("source")
    env = G.env_for(_opt(game, settings, "gpu") or "auto", G.cards())  # the game's own env wins
    cwd = None
    _mangohud_env(game, settings, env)
    if src == "emulator":
        core = game.get("core") or ""
        rom = game.get("rom") or ""
        tmpl = (game.get("options") or {}).get("command") or ""
        if tmpl:
            argv = [a.replace("{rom}", rom) for a in shlex.split(tmpl)]
        else:
            argv = ["retroarch"] + (["-f"] if (game.get("options") or {}).get("fullscreen", True) else []) + ["-L", core, rom]
        return _wrappers(game, settings) + argv, _merge(env, _user_env(game)), os.path.dirname(rom) or None

    if src == "native":
        exe = os.path.expanduser(game.get("exe") or "")
        if game.get("command"):
            argv = shlex.split(game["command"])
        elif exe.endswith(".sh") and not os.access(exe, os.X_OK):
            argv = ["bash", exe]
        else:
            if exe.lower().endswith(".appimage") and not os.access(exe, os.X_OK):
                try:
                    os.chmod(exe, os.stat(exe).st_mode | 0o111)
                except OSError:
                    pass
            argv = [exe]
        cwd = game.get("cwd") or (os.path.dirname(exe) if exe else None)
        return _wrappers(game, settings) + argv + _user_args(game), _merge(env, _user_env(game)), cwd

    # Windows: own .exe, or a store game
    native_store = False
    if src == "epic":
        exe, args, cwd, extra = _legendary_params(game)
        env.update(extra)
    elif src == "gog":
        exe, args, cwd, extra = _gog_params(game)
        native_store = game.get("platform") == "linux"
    elif src == "amazon":
        exe, args, cwd, extra = _amazon_params(game)
    else:
        exe = os.path.expanduser(game.get("exe") or "")
        args = []
        cwd = game.get("cwd") or os.path.dirname(exe)
    if native_store:
        return _wrappers(game, settings) + [exe] + args + _user_args(game), _merge(env, _user_env(game)), cwd
    pre, wenv, runner = wine_env(game, settings)
    env.update(wenv)
    if runner in ("umu", "proton"):
        env.update(proton_flags(game, settings))
    else:
        dxvk, vkd3d, nvapi = components(game, settings)
        dlls = []
        if dxvk:
            dlls += CO.DXVK_DLLS
        if vkd3d:
            dlls += CO.VKD3D_DLLS
        if nvapi:
            dlls += CO.NVAPI_DLLS
        if dlls:
            env["WINEDLLOVERRIDES"] = ",".join(dlls) + "=n,b;" + NO_MENUS
    return _wrappers(game, settings) + pre + [exe] + args + _user_args(game), _merge(env, _user_env(game)), cwd


def _merge(a, b):
    out = dict(a)
    out.update(b)
    # Overrides add up (a later one wins per DLL): a game's own must not drop DXVK's
    if a.get("WINEDLLOVERRIDES") and b.get("WINEDLLOVERRIDES"):
        out["WINEDLLOVERRIDES"] = a["WINEDLLOVERRIDES"] + ";" + b["WINEDLLOVERRIDES"]
    return out


def tool_command(game, tool, settings=None):
    """(argv, env) for a prefix tool: winecfg, regedit, explorer, taskmgr, cmd, kill, winetricks [verbs]."""
    settings = settings or C.settings()
    runner, proton = pick_runner(game, settings)
    pre, env, runner = wine_env(game, settings, runner, proton)
    name = tool[0] if isinstance(tool, list) else tool
    rest = tool[1:] if isinstance(tool, list) else []
    if name == "winetricks":
        if runner == "umu":
            return ["umu-run", "winetricks"] + (rest or ["--gui"]), env
        if runner == "proton":
            env["WINE"] = os.path.join(proton, "files/bin/wine")
            env["WINESERVER"] = os.path.join(proton, "files/bin/wineserver")
            if not os.path.exists(env["WINE"]):
                env["WINE"] = os.path.join(proton, "dist/bin/wine")
                env["WINESERVER"] = os.path.join(proton, "dist/bin/wineserver")
        return ["winetricks"] + (rest or ["--gui"]), env
    if name == "kill" and runner == "wine":
        return [env.get("WINESERVER", "wineserver"), "-k"], env
    if name == "kill":
        if runner == "proton":
            ws = os.path.join(proton, "files/bin/wineserver")
            return [ws if os.path.exists(ws) else "wineserver", "-k"], env
        if runner == "umu":
            return ["umu-run", "wineboot", "-k"], env
        return ["wineserver", "-k"], env
    exe = {"winecfg": "winecfg", "regedit": "regedit", "explorer": "explorer", "taskmgr": "taskmgr",
           "cmd": "wineconsole", "control": "control"}.get(name, name)
    if exe == "wineconsole" and runner != "wine":
        exe = "cmd"
    return pre + [exe] + list(rest), env
