"""ProtonDB community reports: what people did to get a game running.

ProtonDB publishes every report monthly at github.com/bdefore/protondb-data under the ODbL.
`build` downloads the newest export (~70 MB), keeps the reports for the games the user owns
(the newest and most useful 30 each) and writes a small index; it runs as its own process
(`python3 gc_protondb.py build <appid>...`) because parsing takes ~10 s of CPU, printing JSON
progress lines. Report text is other people's writing: it is shown, never run. A report's
launch options become settings only through `parse_launch_options`, which refuses anything
that is not plain environment variables, known wrappers and game arguments.
"""

import io
import json
import os
import re
import shlex
import sys
import tarfile
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import gc_common as C  # noqa: E402

INDEX = os.path.join(C.CACHE_DIR, "protondb-reports.json")
REPO = "bdefore/protondb-data"
PER_GAME = 30
MONTHS = {m: i for i, m in enumerate(["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], 1)}
FAULTS = ["audioFaults", "graphicalFaults", "inputFaults", "performanceFaults", "saveGameFaults", "stabilityFaults",
          "windowingFaults", "significantBugs"]
NOTE_KEYS = ["verdict", "concludingNotes", "extra", "customizationsUsed", "launchFlagsUsed", "significantBugs",
             "performanceFaults", "graphicalFaults", "stabilityFaults", "windowingFaults", "audioFaults", "inputFaults",
             "saveGameFaults", "protonVersion", "variant"]

# ProtonDB's "launch flags" and what they are as settings or environment variables
FLAG_OPTIONS = {"useWineD3d11": ("wined3d", True), "enableNvapi": ("nvapi", True),
                "disableEsync": ("esync", False), "disableFsync": ("esync", False)}
FLAG_ENV = {"largeAddressAware": "PROTON_FORCE_LARGE_ADDRESS_AWARE", "disableD3d11": "PROTON_NO_D3D11",
            "disableD3d10": "PROTON_NO_D3D10", "hideNvidia": "PROTON_HIDE_NVIDIA_GPU", "heapDelayFree": "PROTON_HEAP_DELAY_FREE",
            "oldGlString": "PROTON_OLD_GL_STRING", "noWriteWatch": "PROTON_NO_WRITE_WATCH", "noXim": "PROTON_NO_XIM",
            "useSeccomp": "PROTON_USE_SECCOMP", "gameDrive": "PROTON_SET_GAME_DRIVE",
            "fullscreenIntegerScaling": "WINE_FULLSCREEN_INTEGER_SCALING"}
FLAG_LABELS = {"useWineD3d11": "WineD3D", "enableNvapi": "NVAPI", "disableEsync": "no esync", "disableFsync": "no fsync",
               "largeAddressAware": "large address aware", "disableD3d11": "no D3D11", "disableD3d10": "no D3D10",
               "hideNvidia": "hide NVIDIA", "heapDelayFree": "heap delay free", "oldGlString": "old GL string",
               "noWriteWatch": "no write watch", "noXim": "no XIM", "useSeccomp": "seccomp", "gameDrive": "game drive",
               "fullscreenIntegerScaling": "integer scaling", "useWineD9vk": "D9VK"}


def out(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


# ───────────────────────────── the export ─────────────────────────────

def _gh_headers():
    h = {"User-Agent": "ii-gamecenter/1.0", "Accept": "application/vnd.github+json"}
    try:
        import gc_components as CO
        tok = CO._token()
        if tok:
            h["Authorization"] = "Bearer " + tok
    except Exception:  # noqa: BLE001
        pass
    return h


def latest_dump():
    """(name, download url, size) of the newest monthly export. File names look like
    reports_nov1_2026.tar.gz, so they are ordered by the date in them, not alphabetically."""
    req = urllib.request.Request("https://api.github.com/repos/%s/contents/reports" % REPO, headers=_gh_headers())
    with urllib.request.urlopen(req, timeout=30) as r:
        items = json.loads(r.read())
    best = None
    for it in items:
        m = re.match(r"reports_([a-z]{3})(\d{1,2})_(\d{4})\.tar\.gz$", it.get("name", ""))
        if not m or m.group(1) not in MONTHS:
            continue
        key = (int(m.group(3)), MONTHS[m.group(1)], int(m.group(2)))
        if best is None or key > best[0]:
            best = (key, it["name"], it.get("download_url"), it.get("size", 0))
    if not best:
        raise RuntimeError("No ProtonDB export found")
    return best[1], best[2], best[3]


def _slim(o):
    """The parts of a report worth showing, trimmed."""
    r = o.get("responses") or {}
    notes = r.get("notes") or {}
    flags = [k for k, v in (r.get("launchFlagsUsed") or {}).items() if v] if isinstance(r.get("launchFlagsUsed"), dict) else []
    cust = [k for k, v in (r.get("customizationsUsed") or {}).items() if v] if isinstance(r.get("customizationsUsed"), dict) else []
    note_out = {}
    for k in NOTE_KEYS:
        v = notes.get(k)
        if isinstance(v, str) and v.strip():
            note_out[k] = v.strip()[:700]
    si = o.get("systemInfo") or {}
    proton = r.get("customProtonVersion") or r.get("protonVersion") or ""
    return {
        "at": int(o.get("timestamp") or 0),
        "works": r.get("verdict") == "yes",
        "oob": r.get("verdictOob") == "yes",
        "proton": str(proton)[:60],
        "variant": r.get("variant") or "",
        "launchOptions": (r.get("launchOptions") or "").strip()[:300],
        "flags": flags,
        "customizations": cust,
        "faults": [f for f in FAULTS if r.get(f) == "yes"],
        "notes": note_out,
        "gpu": str(si.get("gpu") or "")[:80],
        "os": str(si.get("os") or "")[:40],
    }


def _useful(rep):
    return (2 if rep["launchOptions"] else 0) + (1 if rep["notes"] else 0) + (1 if rep["flags"] or rep["customizations"] else 0)


def build(appids, log=out):
    """Downloads the newest export and writes the index for `appids`."""
    wanted = {str(a) for a in appids}
    name, url, size = latest_dump()
    os.makedirs(C.CACHE_DIR, exist_ok=True)
    tmp = os.path.join(C.CACHE_DIR, "protondb-export.tar.gz.part")
    req = urllib.request.Request(url, headers={"User-Agent": "ii-gamecenter/1.0"})
    with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or size or 0)
        done, last = 0, 0
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            f.write(chunk)
            done += len(chunk)
            if time.time() - last > 0.5:
                last = time.time()
                log({"event": "progress", "percent": round(90.0 * done / total, 1) if total else None,
                     "text": "Downloading ProtonDB reports (%d of %d MB)" % (done >> 20, total >> 20)})
    log({"event": "progress", "percent": 90, "text": "Reading reports…"})
    per = {}
    parsed = 0
    try:
        with tarfile.open(tmp, "r:gz") as tf:
            member = next((m for m in tf if m.isfile() and m.name.endswith(".json")), None)
            if member is None:
                raise RuntimeError("The export has no JSON file")
            text = io.TextIOWrapper(tf.extractfile(member), encoding="utf-8", errors="replace")
            # The export is one pretty-printed array; each report starts at "  {" and ends at
            # "  }," so reports are read one at a time instead of loading 500 MB at once.
            buf = None
            for line in text:
                if buf is None:
                    if line.startswith("  {"):
                        buf = ["{"]
                    continue
                if line.rstrip() in ("  },", "  }"):
                    buf.append("}")
                    try:
                        o = json.loads("".join(buf))
                        parsed += 1
                        aid = str(((o.get("app") or {}).get("steam") or {}).get("appId") or "")
                        if aid in wanted:
                            per.setdefault(aid, []).append(_slim(o))
                    except ValueError:
                        pass
                    buf = None
                else:
                    buf.append(line)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    if parsed == 0:
        raise RuntimeError("No reports could be read; the export's format may have changed")
    apps = {}
    for aid, reps in per.items():
        reps.sort(key=lambda r: r["at"], reverse=True)
        recent = reps[:120]
        recent.sort(key=lambda r: (_useful(r), r["at"]), reverse=True)
        keep = sorted(recent[:PER_GAME], key=lambda r: r["at"], reverse=True)
        apps[aid] = {"total": len(reps), "reports": keep, "summary": _summary(reps[:200])}
    C.write_json_atomic(INDEX, {"dump": name, "builtAt": int(time.time()), "parsed": parsed, "apps": apps})
    return {"dump": name, "games": len(apps), "parsed": parsed}


def _summary(reps):
    """What working reports have in common: Proton versions, launch options and flags."""
    from collections import Counter
    works = [r for r in reps if r["works"]]
    proton = Counter(r["proton"] for r in works if r["proton"] and r["proton"].lower() not in ("default", ""))
    lo = Counter(r["launchOptions"] for r in works if r["launchOptions"])
    flags = Counter(f for r in works for f in r["flags"])
    return {"working": len(works), "of": len(reps),
            "proton": proton.most_common(4), "launchOptions": lo.most_common(4), "flags": flags.most_common(6)}


def index():
    return C.read_json(INDEX, {})


def for_app(appid):
    idx = index()
    app = (idx.get("apps") or {}).get(str(appid))
    return {"dump": idx.get("dump", ""), "builtAt": idx.get("builtAt", 0), "app": app}


# ───────────────────────────── turning a report into settings ─────────────────────────────

_UNSAFE = re.compile(r"[;&|`<>\n\\]|\$\(|\$\{")
_ENV = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
# Variables that put a game on a particular card: the reporter's choice of hardware
_GPU_ENV = {"__NV_PRIME_RENDER_OFFLOAD": lambda v: v == "1", "__NV_PRIME_RENDER_OFFLOAD_PROVIDER": lambda v: True,
            "__VK_LAYER_NV_optimus": lambda v: v == "NVIDIA_only", "__GLX_VENDOR_LIBRARY_NAME": lambda v: v == "nvidia",
            "DRI_PRIME": lambda v: v != "0"}
# Variables that name the reporter's card or its driver file: wrong on any other computer
_GPU_PINS = {"DXVK_FILTER_DEVICE_NAME", "VKD3D_FILTER_DEVICE_NAME", "MESA_VK_DEVICE_SELECT", "VK_ICD_FILENAMES",
             "VK_DRIVER_FILES"}
# gamescope's options that depend on the screen it was written for
_SCREEN_OPTIONS = {"-W": "width", "--output-width": "width", "-H": "height", "--output-height": "height",
                   "-w": "game_width", "--nested-width": "game_width", "-h": "game_height", "--nested-height": "game_height",
                   "-r": "refresh", "--nested-refresh": "refresh"}


def _wants_dedicated_card(assignment):
    name, value = assignment.split("=", 1)
    return name in _GPU_ENV and _GPU_ENV[name](value)


def _split_screen_options(tokens):
    """gamescope arguments as ({setting: number}, everything else). The last spelling wins."""
    values, rest = {}, []
    i = 0
    while i < len(tokens):
        t = tokens[i]
        name, value = t, None
        if t in _SCREEN_OPTIONS:
            value = tokens[i + 1] if i + 1 < len(tokens) else ""
            i += 1
        elif t.startswith("--") and "=" in t:  # --output-width=1920
            name, value = t.split("=", 1)
        elif t[:2] in _SCREEN_OPTIONS and t[2:].isdigit():  # -W1920
            name, value = t[:2], t[2:]
        if value is not None and name in _SCREEN_OPTIONS:
            if value.isdigit() and int(value) > 0:
                values[_SCREEN_OPTIONS[name]] = int(value)
        else:
            rest.append(t)
        i += 1
    return values, rest


def _size(width, height):
    """A resolution with a missing side filled in as gamescope does (16:9), or None."""
    if not width and not height:
        return None
    return (width or round(height * 16 / 9), height or round(width * 9 / 16))


def fit_gamescope(tokens, screen):
    """Someone else's gamescope arguments for this screen ({width, height, refresh}): its
    resolution replaces theirs, a game resolution is kept only if it still means "render
    lower and scale up", and the frame limit stays within the refresh rate. Returns
    (tokens, whether anything they asked for changed)."""
    if not tokens or not screen:
        return tokens, False
    values, rest = _split_screen_options(tokens)
    width, height = screen["width"], screen["height"]
    theirs = _size(values.get("width"), values.get("height"))
    game_size = _size(values.get("game_width"), values.get("game_height"))
    changed = theirs is not None and theirs != (width, height)
    fitted = ["-W", str(width), "-H", str(height)]
    if game_size and game_size != theirs:
        gw, gh = game_size
        if gw < width and gh < height and abs(gw / gh - width / height) < 0.02 * width / height:
            fitted += ["-w", str(gw), "-h", str(gh)]
        else:
            changed = True
    if "refresh" in values:
        limit = round(screen.get("refresh") or 0)
        rate = min(values["refresh"], limit) if limit else values["refresh"]
        changed = changed or rate != values["refresh"]
        fitted += ["-r", str(rate)]
    return fitted + rest, changed


def parse_launch_options(text, flags=(), screen=None):
    """A report's launch options and flags as Game Center settings, or a reason they can't be.

    Steam's form is `[VAR=val ...] [wrappers ...] %command% [game args]`. Only environment
    variables (with or without `env`), gamemoderun, mangohud, prime-run, gamescope (with its
    own arguments up to `--`) and game arguments are taken; anything else (shell syntax,
    other programs) is refused. What belongs to the reporter's computer is replaced: their
    graphics card variables become the Graphics card setting, ones naming their exact card are
    dropped, and gamescope is fitted to `screen`. `adjusted` names what was replaced ("screen", "gpu")."""
    patch = {}
    env = []
    adjusted = []
    text = (text or "").strip()
    if text:
        if _UNSAFE.search(text):
            return {"ok": False, "reason": "These launch options use shell syntax, so they are shown but not applied."}
        try:
            toks = shlex.split(text)
        except ValueError:
            return {"ok": False, "reason": "These launch options could not be read."}
        if "%command%" in toks:
            i = toks.index("%command%")
            before, after = toks[:i], toks[i + 1:]
        elif all(_ENV.match(t) for t in toks):
            before, after = toks, []
        else:
            # No %command%: Steam passes the whole line to the game as arguments
            before, after = [], toks
        j = 0
        while j < len(before):
            t = before[j]
            if _ENV.match(t):
                env.append(t)
            elif t == "gamemoderun":
                patch["gamemode"] = True
            elif t == "mangohud":
                patch["mangohud"] = True
            elif t == "prime-run":
                patch["gpu"] = "auto"
                adjusted.append("gpu")
            elif t in ("env", "/usr/bin/env"):
                if j + 1 < len(before) and before[j + 1].startswith("-"):
                    return {"ok": False, "reason": "These launch options give env its own switches, so they are shown but not applied."}
            elif t == "gamescope":
                k = before.index("--", j) if "--" in before[j:] else -1
                if k < 0:
                    return {"ok": False, "reason": "gamescope without its closing -- can't be applied."}
                patch["gamescope"] = True
                args, changed = fit_gamescope(before[j + 1:k], screen)
                patch["gamescopeArgs"] = shlex.join(args)
                if changed:
                    adjusted.append("screen")
                j = k
            elif t == "--":
                pass
            else:
                return {"ok": False, "reason": "These launch options run %s, which the Game Center won't run for you." % t}
            j += 1
        if after:
            patch["args"] = shlex.join(after)
    for f in flags or []:
        if f in FLAG_OPTIONS:
            k, v = FLAG_OPTIONS[f]
            patch[k] = v
        elif f in FLAG_ENV:
            env.append("%s=1" % FLAG_ENV[f])
    if any(_wants_dedicated_card(e) for e in env):
        env = [e for e in env if not _wants_dedicated_card(e)]
        patch["gpu"] = "auto"
        adjusted.append("gpu")
    if any(e.split("=", 1)[0] in _GPU_PINS for e in env):
        env = [e for e in env if e.split("=", 1)[0] not in _GPU_PINS]
        adjusted.append("gpu")
    if env:
        patch["env"] = " ".join(shlex.quote(e) if " " in e else e for e in env)
    if not patch:
        return {"ok": False, "reason": "Nothing in this report changes how the game starts."}
    return {"ok": True, "patch": patch, "adjusted": sorted(set(adjusted))}


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "build":
        try:
            res = build(sys.argv[2:])
            out(dict(event="done", **res))
        except Exception as e:  # noqa: BLE001
            out({"event": "error", "message": str(e) or e.__class__.__name__})
            sys.exit(1)
