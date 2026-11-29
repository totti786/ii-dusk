"""The entries Games keeps itself: Windows .exe, native programs, ROMs, imported .desktop games."""

import configparser
import glob
import hashlib
import os
import re
import struct
import subprocess

import gc_common as C

# ───────────────────────────── emulators ─────────────────────────────

CORE_DIRS = ["/usr/lib/libretro", "/usr/lib64/libretro", os.path.join(C.XDG_CONFIG, "retroarch/cores"),
             os.path.join(C.HOME, ".var/app/org.libretro.RetroArch/config/retroarch/cores")]
INFO_DIRS = ["/usr/share/libretro/info", os.path.join(C.XDG_CONFIG, "retroarch/cores"), os.path.join(C.XDG_CONFIG, "retroarch/info")]

# Which core wins when several take the same extension (first installed one)
CORE_PREFERENCE = {
    "sfc": ["snes9x", "bsnes", "bsnes_hd_beta", "mesen-s"], "smc": ["snes9x", "bsnes", "mesen-s"],
    "nes": ["mesen", "nestopia", "fceumm", "quicknes"], "fds": ["mesen", "nestopia", "fceumm"],
    "gb": ["gambatte", "sameboy", "mgba", "gearboy", "bsnes"], "gbc": ["gambatte", "sameboy", "mgba", "gearboy", "bsnes"],
    "gba": ["mgba", "vba_next", "vbam", "gpsp"],
    "n64": ["mupen64plus_next", "parallel_n64"], "z64": ["mupen64plus_next", "parallel_n64"], "v64": ["mupen64plus_next", "parallel_n64"],
    "nds": ["melonds", "melondsds", "desmume"],
    "md": ["genesis_plus_gx", "picodrive", "blastem"], "gen": ["genesis_plus_gx", "picodrive"], "smd": ["genesis_plus_gx", "picodrive"],
    "sms": ["genesis_plus_gx", "picodrive", "gearsystem"], "gg": ["genesis_plus_gx", "gearsystem"],
    "cue": ["swanstation", "mednafen_psx_hw", "mednafen_psx", "pcsx_rearmed", "genesis_plus_gx", "mednafen_saturn"],
    "chd": ["swanstation", "mednafen_psx_hw", "pcsx_rearmed", "flycast", "genesis_plus_gx"],
    "pbp": ["swanstation", "pcsx_rearmed", "mednafen_psx_hw"],
    "iso": ["ppsspp", "dolphin", "pcsx2", "play"], "cso": ["ppsspp"],
    "pce": ["mednafen_pce_fast", "mednafen_pce"], "a26": ["stella", "stella2014"], "lnx": ["handy", "mednafen_lynx"],
    "ws": ["mednafen_wswan"], "wsc": ["mednafen_wswan"], "ngp": ["mednafen_ngp"], "ngc": ["mednafen_ngp"],
    "gdi": ["flycast"], "cdi": ["flycast"], "rvz": ["dolphin"], "gcm": ["dolphin"], "wbfs": ["dolphin"],
}
# Extensions that many cores claim but that are rarely ROMs on their own
WEAK_EXT = {"zip", "7z", "bin", "img", "elf", "dol", "exe", "m3u", "ccd", "toc", "mds", "rom", "dsk", "ipf", "lha", "txt", "json"}

# Standalone emulators, used when no RetroArch core takes the extension
STANDALONE = [
    ("dolphin-emu", ["rvz", "gcm", "wbfs", "iso", "wad", "dol"], "Nintendo GameCube / Wii", ["dolphin-emu", "-b", "-e", "{rom}"]),
    ("pcsx2-qt", ["iso", "chd", "cso"], "Sony PlayStation 2", ["pcsx2-qt", "-batch", "-fullscreen", "{rom}"]),
    ("ppsspp", ["iso", "cso", "pbp"], "Sony PSP", ["ppsspp", "--fullscreen", "{rom}"]),
    ("PPSSPPSDL", ["iso", "cso", "pbp"], "Sony PSP", ["PPSSPPSDL", "--fullscreen", "{rom}"]),
    ("duckstation-qt", ["cue", "chd", "pbp"], "Sony PlayStation", ["duckstation-qt", "-fullscreen", "{rom}"]),
    ("rpcs3", ["pkg"], "Sony PlayStation 3", ["rpcs3", "--no-gui", "{rom}"]),
    ("melonDS", ["nds"], "Nintendo DS", ["melonDS", "{rom}"]),
    ("azahar", ["3ds", "cci", "cxi"], "Nintendo 3DS", ["azahar", "{rom}"]),
    ("Ryujinx", ["nsp", "xci"], "Nintendo Switch", ["Ryujinx", "{rom}"]),
    ("cemu", ["wud", "wux", "wua", "rpx"], "Nintendo Wii U", ["cemu", "-f", "-g", "{rom}"]),
    ("xemu", ["xiso"], "Microsoft Xbox", ["xemu", "-dvd_path", "{rom}"]),
]


def _read_info(path):
    out = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                m = re.match(r'\s*(\w+)\s*=\s*"?(.*?)"?\s*$', line)
                if m:
                    out[m.group(1)] = m.group(2)
    except OSError:
        pass
    return out


def cores():
    """Installed libretro cores: [{id, path, name, system, exts}]."""
    out = []
    seen = set()
    for d in CORE_DIRS:
        for so in sorted(glob.glob(os.path.join(d, "*_libretro.so"))):
            cid = os.path.basename(so)[:-len("_libretro.so")]
            if cid in seen:
                continue
            seen.add(cid)
            info = {}
            for idir in INFO_DIRS:
                p = os.path.join(idir, cid + "_libretro.info")
                if os.path.isfile(p):
                    info = _read_info(p)
                    break
            exts = [e.lower() for e in (info.get("supported_extensions") or "").split("|") if e]
            out.append({"id": cid, "path": so, "name": info.get("display_name") or cid,
                        "system": info.get("systemname") or info.get("manufacturer") or "",
                        "exts": exts})
    return out


def emulators():
    out = []
    for binname, exts, system, cmd in STANDALONE:
        if C.which(binname):
            out.append({"id": binname, "exts": exts, "system": system, "command": cmd})
    return out


_TAG_RE = re.compile(r"\s*[\(\[][^\)\]]*[\)\]]")


def clean_rom_title(filename):
    base = os.path.splitext(os.path.basename(filename))[0]
    t = _TAG_RE.sub("", base).replace("_", " ").strip()
    # "Legend of Zelda, The" -> "The Legend of Zelda"
    m = re.match(r"^(.*), (The|A|An)$", t)
    if m:
        t = "%s %s" % (m.group(2), m.group(1))
    return t or base


def _pick_core(ext, by_ext, core_by_id):
    cands = by_ext.get(ext) or []
    for pref in CORE_PREFERENCE.get(ext, []):
        if pref in core_by_id and core_by_id[pref] in cands:
            return core_by_id[pref]
    return cands[0] if cands else None


def scan_roms(dirs, max_depth=4):
    if not dirs:
        return []
    cs = cores()
    core_by_id = {c["id"]: c for c in cs}
    by_ext = {}
    for c in cs:
        for e in c["exts"]:
            by_ext.setdefault(e, []).append(c)
    standalone = {}
    for emu in emulators():
        for e in emu["exts"]:
            standalone.setdefault(e, emu)
    out = []
    for root_dir in dirs:
        root_dir = os.path.expanduser(root_dir)
        base_depth = root_dir.rstrip("/").count("/")
        for dirpath, dirnames, files in os.walk(root_dir):
            if dirpath.count("/") - base_depth >= max_depth:
                dirnames[:] = []
            dirnames[:] = [d for d in dirnames if not d.startswith(".")]
            # A .cue/.m3u claims its .bin tracks: list the sheet only
            claimed = set()
            for f in files:
                if f.lower().endswith((".cue", ".m3u", ".gdi")):
                    try:
                        with open(os.path.join(dirpath, f), encoding="utf-8", errors="replace") as fh:
                            for line in fh:
                                m = re.search(r'"([^"]+)"', line) or re.match(r"^([^#\s].*)$", line.strip())
                                if m:
                                    claimed.add(os.path.basename(m.group(1)).lower())
                    except OSError:
                        pass
            for f in files:
                if f.lower() in claimed:
                    continue
                ext = f.rsplit(".", 1)[-1].lower() if "." in f else ""
                if not ext or ext in WEAK_EXT:
                    continue
                core = _pick_core(ext, by_ext, core_by_id)
                emu = None if core else standalone.get(ext)
                if not core and not emu:
                    continue
                path = os.path.join(dirpath, f)
                gid = "rom:" + hashlib.sha1(path.encode()).hexdigest()[:14]
                out.append({
                    "id": gid, "source": "emulator", "title": clean_rom_title(f), "installed": True,
                    "rom": path, "core": core["path"] if core else "", "coreName": core["name"] if core else emu["id"],
                    "system": (core["system"] if core else emu["system"]) or ext.upper(),
                    "options": {"command": " ".join(emu["command"])} if emu else {},
                    "platform": "emulator", "size": _size(path), "art": {},
                })
    return out


def _size(p):
    try:
        return os.path.getsize(p)
    except OSError:
        return 0


# ───────────────────────────── .desktop games ─────────────────────────────

APP_DIRS = [os.path.join(C.XDG_DATA, "applications"), "/usr/share/applications", "/usr/local/share/applications",
            "/var/lib/flatpak/exports/share/applications", os.path.join(C.XDG_DATA, "flatpak/exports/share/applications")]
LAUNCHER_IDS = re.compile(r"(^|[./-])(steam|lutris|heroic|retroarch|bottles|itch|minigalaxy|gamehub|ii-games|protonup|discord)", re.I)


def desktop_games():
    out = []
    seen = set()
    for d in APP_DIRS:
        for path in glob.glob(os.path.join(d, "*.desktop")):
            did = os.path.basename(path)
            if did in seen:
                continue
            seen.add(did)
            cp = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                cp.read(path, encoding="utf-8")
                e = cp["Desktop Entry"]
            except (configparser.Error, KeyError, UnicodeDecodeError):
                continue
            cats = e.get("Categories", "")
            if "Game" not in cats.split(";") or e.get("NoDisplay", "").lower() == "true" or e.get("Hidden", "").lower() == "true":
                continue
            exe = e.get("Exec", "")
            if "steam://" in exe or LAUNCHER_IDS.search(did) or LAUNCHER_IDS.search(exe.split(" ")[0] if exe else ""):
                continue
            if "Emulator" in cats.split(";"):
                continue
            cmd = re.sub(r"\s%[fFuUdDnNickvm]", "", exe).strip()
            gid = "desktop:" + did[:-8]
            out.append({
                "id": gid, "source": "native", "title": e.get("Name", did[:-8]), "installed": True,
                "command": cmd, "desktopFile": path, "iconName": e.get("Icon", ""),
                "platform": "linux", "art": {}, "imported": True,
            })
    return out


# ───────────────────────────── Windows programs ─────────────────────────────

# Programs that are never the game, matched against the whole name without ".exe": a game
# whose name only contains one of these words (Control, Peace, Crash Bandicoot) must be listed
SKIP_EXE = re.compile(r"""
    # Windows' and Wine's own programs
    winecfg | wineconsole | regedit | explorer | iexplore | notepad | rundll(32)? | msiexec | wmplayer
  | winhlp32 | winver | hh | cmd | start | services | wordpad | plugplay | svchost | conhost | dllhost
  | mshta | wscript | cscript | xcopy | taskmgr | winemine | wusa
    # Installers, uninstallers and updaters
  | unins\d* | .*uninst(all(er)?)? (?:[\ ._-].*)?
  | .*(setup|installer) (?:[\ ._-]? (x86|x64|win32|win64|\d+))?
  | (setup|install)[\ ._-].* | install | update | .*updater
    # Runtimes that games ship with
  | .*prereq.* | (vc_?redist|dotnetfx|ndp\d|oalinst|directx|dxsetup|physx).* | .*redist (?:[\ ._-].*)?
    # Crash reporters, anti-cheat services and embedded browsers
  | .*crash[\ _-]?(handler|report|pad|sender).* | .*errorreporter.*
  | (easyanticheat|battleye|beservice) (?:[\ ._-].*)? | eac[\ ._-]?(launcher|setup)
  | .*(web|notification|launcher)[\ _-]?helper.* | .*cefprocess.* | qtwebengineprocess
""", re.I | re.X)


def is_helper_exe(name):
    """True for an .exe that sets up or assists a game rather than being it."""
    return bool(SKIP_EXE.fullmatch(os.path.splitext(name)[0]))


def find_exes(root_dir, limit=200):
    """Likely game executables under a folder, biggest first (skips installers and Wine's own)."""
    out = []
    root_dir = os.path.expanduser(root_dir)
    for dirpath, dirnames, files in os.walk(root_dir):
        # Only folders below the one asked for: the games may well sit in "~/Games/Windows"
        dirnames[:] = [d for d in dirnames
                       if d.lower() not in ("windows", "programdata", "$recycle.bin", "temp", "_commonredist", "redist")]
        for f in files:
            if not f.lower().endswith(".exe") or is_helper_exe(f):
                continue
            p = os.path.join(dirpath, f)
            out.append({"path": p, "name": f, "size": _size(p), "dir": dirpath})
    out.sort(key=lambda x: -x["size"])
    return out[:limit]


def exe_icon(exe, dest_png):
    """Extracts the largest icon of a Windows .exe with 7z (best effort). Returns a path or ""."""
    if not C.which("7z") or not os.path.isfile(exe):
        return ""
    try:
        listing = subprocess.run(["7z", "l", "-ba", exe], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""
    best, best_size = None, 0
    for line in listing.splitlines():
        parts = line.split()
        if len(parts) < 4:
            continue
        name = parts[-1]
        if "/ICON/" not in name.upper().replace("\\", "/") and not name.upper().startswith(".RSRC/ICON"):
            continue
        try:
            size = int(parts[-3]) if parts[-3].isdigit() else int(parts[-2])
        except ValueError:
            continue
        if size > best_size:
            best, best_size = name, size
    if not best:
        return ""
    try:
        data = subprocess.run(["7z", "e", "-so", exe, best], capture_output=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if not data:
        return ""
    os.makedirs(os.path.dirname(dest_png), exist_ok=True)
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        out = os.path.splitext(dest_png)[0] + ".png"
        with open(out, "wb") as f:
            f.write(data)
        return out
    # A raw DIB: give it an .ico header so Qt can read it
    try:
        _hsize, w, h2, _planes, bpp = struct.unpack_from("<IiiHH", data, 0)
    except struct.error:
        return ""
    w = abs(w)
    h = abs(h2) // 2
    header = struct.pack("<HHH", 0, 1, 1) + struct.pack("<BBBBHHII", w if w < 256 else 0, h if h < 256 else 0, 0, 0, 1, bpp, len(data), 22)
    out = os.path.splitext(dest_png)[0] + ".ico"
    with open(out, "wb") as f:
        f.write(header + data)
    return out


def own_games():
    lib = C.load_library()
    return [dict(g, id=gid) for gid, g in lib["games"].items()]
