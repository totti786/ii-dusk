"""Runners and graphics components: Proton and Wine builds, DXVK, VKD3D-Proton, DXVK-NVAPI.

Each kind has a GitHub release source and a directory it installs into. Proton builds go to
Steam's compatibilitytools.d (Steam can use them too); everything else lives under
~/.local/share/ii-gamecenter. Release lists are cached for an hour; the GitHub token from
`gh auth token` is used when present (anonymous calls are limited to 60 an hour).
"""

import fcntl
import glob
import http.client
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

import gc_common as C
import gc_steam as S

RUNNERS_DIR = os.path.join(C.DATA_DIR, "runners")
COMP_DIR = os.path.join(C.DATA_DIR, "components")


def _proton_dest():
    return os.path.join(S.steam_root() or os.path.join(C.HOME, ".local/share/Steam"), "compatibilitytools.d")


KINDS = {
    "proton": {
        "label": "Proton", "repo": "GloriousEggroll/proton-ge-custom", "asset": r"^GE-Proton[\d\-]+(-x86_64)?\.tar\.gz$",
        "about": "Valve's Proton with extra fixes and codecs (GE-Proton). Runs Windows games through umu or directly.",
    },
    "wine": {
        "label": "Wine", "repo": "Kron4ek/Wine-Builds", "asset": r"^wine-[\w.\-]+-amd64(-wow64)?\.tar\.xz$",
        "about": "Plain Wine builds (vanilla, Staging, Staging-TkG). DXVK and VKD3D below are added to the prefix for them.",
    },
    "dxvk": {
        "label": "DXVK", "repo": "doitsujin/dxvk", "asset": r"^dxvk-[\d.]+\.tar\.gz$",
        "about": "Direct3D 8, 9, 10 and 11 on Vulkan. Proton has its own; this is for games run with Wine.",
    },
    "vkd3d": {
        "label": "VKD3D-Proton", "repo": "HansKristian-Work/vkd3d-proton", "asset": r"\.tar\.(zst|xz|gz)$",
        "about": "Direct3D 12 on Vulkan, for games run with Wine.",
    },
    "nvapi": {
        "label": "DXVK-NVAPI", "repo": "jp7677/dxvk-nvapi", "asset": r"^dxvk-nvapi-v[\d.]+\.tar\.gz$",
        "about": "NVIDIA's NVAPI for DLSS and Reflex. Only does something on NVIDIA GPUs.",
    },
}


def dest_dir(kind):
    if kind == "proton":
        return _proton_dest()
    if kind == "wine":
        return os.path.join(RUNNERS_DIR, "wine")
    return os.path.join(COMP_DIR, kind)


# ───────────────────────────── installed ─────────────────────────────

def installed(kind):
    """[{name, path, source, removable}] for one kind."""
    out = []
    if kind == "proton":
        for b in S.proton_builds():
            out.append({"name": b["name"], "path": b["path"], "source": b["source"],
                        "removable": os.path.realpath(b["path"]).startswith(os.path.realpath(_proton_dest()) + os.sep)})
        return out
    if kind == "wine":
        if C.which("wine"):
            ver = ""
            try:
                ver = subprocess.run(["wine", "--version"], capture_output=True, text=True, timeout=10).stdout.strip()
            except (OSError, subprocess.TimeoutExpired):
                pass
            out.append({"name": ver or "System Wine", "path": "", "source": "system", "removable": False})
        for d in sorted(glob.glob(os.path.join(dest_dir("wine"), "*")), reverse=True):
            if os.path.isfile(os.path.join(d, "bin", "wine")):
                out.append({"name": os.path.basename(d), "path": d, "source": "download", "removable": True})
        return out
    for d in sorted(glob.glob(os.path.join(dest_dir(kind), "*")), key=_version_key, reverse=True):
        if os.path.isdir(os.path.join(d, "x64")) or os.path.isdir(os.path.join(d, "x86")) or os.path.isdir(os.path.join(d, "x32")):
            out.append({"name": os.path.basename(d), "path": d, "source": "download", "removable": True})
    return out


def _version_key(path):
    nums = re.findall(r"\d+", os.path.basename(path))
    return [int(n) for n in nums[:4]]


def newest(kind):
    inst = installed(kind)
    return inst[0]["path"] if inst else ""


def resolve(kind, value):
    """A component path from an option value: a path, a name, "" (newest) or "none"."""
    if value == "none":
        return ""
    inst = installed(kind)
    for i in inst:
        if value and (i["path"] == value or i["name"] == value):
            return i["path"]
    return inst[0]["path"] if inst and kind not in ("wine",) else ""


# ───────────────────────────── remote releases ─────────────────────────────

def _token():
    if not C.which("gh"):
        return ""
    try:
        return subprocess.run(["gh", "auth", "token"], capture_output=True, text=True, timeout=8).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def _github(url):
    h = {"User-Agent": "ii-gamecenter/1.0", "Accept": "application/vnd.github+json"}
    tok = _token()
    if tok:
        h["Authorization"] = "Bearer " + tok
    with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=25) as r:
        return json.loads(r.read())


def releases(kind, force=False):
    """[{tag, name, date, url, size, installed}] newest first (several assets per tag for Wine)."""
    spec = KINDS[kind]
    cache = os.path.join(C.CACHE_DIR, "releases-%s.json" % kind)
    data = None
    if not force:
        c = C.read_json(cache, None)
        if c and time.time() - c.get("at", 0) < 3600:
            data = c["data"]
    if data is None:
        data = _github("https://api.github.com/repos/%s/releases?per_page=10" % spec["repo"])
        C.write_json_atomic(cache, {"at": time.time(), "data": [
            {"tag_name": r.get("tag_name"), "published_at": r.get("published_at"),
             "assets": [{"name": a["name"], "browser_download_url": a["browser_download_url"], "size": a.get("size", 0)}
                        for a in r.get("assets", [])]} for r in data]})
    have = {os.path.basename(i["path"]) for i in installed(kind) if i["path"]} | {i["name"] for i in installed(kind)}
    rx = re.compile(spec["asset"])
    out = []
    for rel in data:
        for a in rel.get("assets", []):
            if not rx.search(a["name"]):
                continue
            name = rel["tag_name"] if kind == "proton" else _strip_ext(a["name"])
            out.append({"tag": rel["tag_name"], "name": name, "date": (rel.get("published_at") or "")[:10],
                        "url": a["browser_download_url"], "size": a.get("size", 0), "installed": name in have})
    return out


def _strip_ext(n):
    return re.sub(r"\.tar\.(gz|xz|zst|bz2)$", "", n)


STALL_SECONDS = 30
STALL_BYTES = 256 * 1024  # less than this in STALL_SECONDS counts as stopped
RETRIES = 5  # in a row without getting anywhere


def download(url, path, name, progress, cancelled):
    """Fetches url into path, continuing a partial file. A connection that drops, or all but
    stops, is closed and picked up where it was."""
    failures = 0
    reported = 0
    while True:
        have = os.path.getsize(path) if os.path.exists(path) else 0
        headers = {"User-Agent": "ii-gamecenter/1.0"}
        if have:
            headers["Range"] = "bytes=%d-" % have
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=STALL_SECONDS) as r:
                resumed = have and r.status == 206
                done = have if resumed else 0
                length = int(r.headers.get("Content-Length") or 0)
                total = done + length if length else 0
                mark, marked = time.monotonic(), done
                with open(path, "ab" if resumed else "wb") as f:
                    while True:
                        if cancelled():
                            raise RuntimeError("Cancelled")
                        chunk = r.read1(1 << 18)  # what has arrived, so a trickle is noticed
                        if not chunk:
                            break
                        f.write(chunk)
                        done += len(chunk)
                        now = time.monotonic()
                        if now - reported > 0.3:
                            reported = now
                            progress(100.0 * done / total if total else None, "Downloading %s" % name)
                        if now - mark >= STALL_SECONDS:
                            if done - marked < STALL_BYTES:
                                raise OSError("the download stalled")
                            mark, marked = now, done
            if done < total:
                raise OSError("the connection closed early")
            return
        except urllib.error.HTTPError as e:
            e.close()
            if e.code != 416 or not have:
                raise
            os.unlink(path)  # the partial file is longer than the real one
        except (OSError, http.client.HTTPException) as e:
            gained = (os.path.getsize(path) if os.path.exists(path) else 0) - have
            failures = 0 if gained >= STALL_BYTES else failures + 1
            if failures > RETRIES:
                raise RuntimeError("Download failed: %s" % e)
            progress(None, "Connection lost, trying again…")
            time.sleep(min(2 * failures, 10))


def install(kind, url, name, progress, cancelled):
    """Downloads and unpacks one release into its kind's directory. Returns the installed path."""
    os.makedirs(C.CACHE_DIR, exist_ok=True)
    tmp = os.path.join(C.CACHE_DIR, url.rsplit("/", 1)[-1] + ".part")
    # The Runners page and a game's first launch may want the same file at once
    with open(tmp + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            download(url, tmp, name, progress, cancelled)
        except BaseException:
            if cancelled() and os.path.exists(tmp):
                os.unlink(tmp)
            raise  # a failed download keeps its partial file for next time
        return _unpack(kind, tmp, name, progress)


def _unpack(kind, tmp, name, progress):
    """Unpacks a downloaded archive into its kind's directory and removes the archive."""
    dest = dest_dir(kind)
    os.makedirs(dest, exist_ok=True)
    progress(None, "Unpacking %s…" % name)
    work = tempfile.mkdtemp(prefix=".gc-unpack-", dir=dest)
    try:
        # GNU tar picks the decompressor (gz, xz, zst) and refuses names that climb out
        r = subprocess.run(["tar", "-xf", tmp, "-C", work, "--no-same-owner"], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError("Unpacking failed: %s" % (r.stderr.strip()[-300:] or r.returncode))
        entries = [e for e in os.listdir(work) if not e.startswith(".")]
        src = os.path.join(work, entries[0]) if len(entries) == 1 and os.path.isdir(os.path.join(work, entries[0])) else work
        final = os.path.join(dest, name if kind != "proton" else os.path.basename(src) if src != work else name)
        if os.path.exists(final):
            shutil.rmtree(final)
        if src == work:
            os.rename(work, final)
            work = None
        else:
            os.rename(src, final)
        return final
    finally:
        if work and os.path.isdir(work):
            shutil.rmtree(work, ignore_errors=True)
        if os.path.exists(tmp):
            os.unlink(tmp)


def remove(kind, path):
    rp = os.path.realpath(path)
    root = os.path.realpath(dest_dir(kind))
    if not rp.startswith(root + os.sep):
        raise RuntimeError("Only downloaded builds can be removed here")
    shutil.rmtree(rp)


def status():
    out = {}
    for kind, spec in KINDS.items():
        out[kind] = {"label": spec["label"], "about": spec["about"], "installed": installed(kind)}
    return out


# ───────────────────────────── applying to a prefix ─────────────────────────────

DXVK_DLLS = ["d3d8", "d3d9", "d3d10core", "d3d11", "dxgi"]
VKD3D_DLLS = ["d3d12", "d3d12core"]
NVAPI_DLLS = ["nvapi", "nvapi64", "nvofapi64"]


def _copy_dlls(src_dir, prefix):
    """Copies a component's x64/x32 DLLs into a prefix. Returns the DLL names copied."""
    names = set()
    sys32 = os.path.join(prefix, "drive_c/windows/system32")
    wow = os.path.join(prefix, "drive_c/windows/syswow64")
    for sub, target in (("x64", sys32), ("x32", wow), ("x86", wow)):
        d = os.path.join(src_dir, sub)
        if not os.path.isdir(d) or not os.path.isdir(target):
            continue
        for dll in glob.glob(os.path.join(d, "*.dll")):
            shutil.copy2(dll, os.path.join(target, os.path.basename(dll)))
            names.add(os.path.basename(dll)[:-4].lower())
    return names


def wine_lib_dir(wine_bin):
    """Wine's own Windows DLL tree (holding x86_64-windows/ and i386-windows/) for a wine binary."""
    real = os.path.realpath(C.which(wine_bin) or wine_bin)
    root = os.path.dirname(os.path.dirname(real))
    for cand in (os.path.join(root, "lib", "wine"), os.path.join(root, "lib64", "wine"), "/usr/lib/wine", "/usr/lib64/wine"):
        if os.path.isdir(os.path.join(cand, "x86_64-windows")):
            return cand
    return ""


def _restore_builtin(prefix, names, wine_lib):
    """Puts Wine's own copies of DLLs back after a graphics layer is turned off; a DLL Wine
    does not ship is removed so nothing of the layer is left behind."""
    pairs = (("x86_64-windows", "drive_c/windows/system32"), ("i386-windows", "drive_c/windows/syswow64"))
    for name in names:
        for arch, target in pairs:
            dest = os.path.join(prefix, target, name + ".dll")
            if not os.path.exists(dest):
                continue
            src = os.path.join(wine_lib, arch, name + ".dll") if wine_lib else ""
            if src and os.path.isfile(src):
                shutil.copy2(src, dest)
            else:
                os.unlink(dest)


def apply_to_prefix(prefix, dxvk, vkd3d, nvapi, wine_lib=""):
    """Puts the chosen DXVK/VKD3D/NVAPI into a Wine prefix (only when the choice changed), and
    restores Wine's own DLLs for a layer that was turned off. Returns the WINEDLLOVERRIDES value."""
    marker = os.path.join(prefix, ".gc-components.json")
    want = {"dxvk": dxvk or "", "vkd3d": vkd3d or "", "nvapi": nvapi or ""}
    have = C.read_json(marker, {})
    if have.get("want") != want:
        dlls = set()
        for path in (dxvk, vkd3d, nvapi):
            if path:
                dlls |= _copy_dlls(path, prefix)
        _restore_builtin(prefix, sorted(set(have.get("dlls") or []) - dlls), wine_lib)
        C.write_json_atomic(marker, {"want": want, "dlls": sorted(dlls)})
    overrides = []
    if dxvk:
        overrides += DXVK_DLLS
    if vkd3d:
        overrides += VKD3D_DLLS
    if nvapi:
        overrides += NVAPI_DLLS
    return ",".join(overrides) + "=n,b" if overrides else ""


def vulkan32():
    """True when every installed Vulkan driver also has its 32-bit library."""
    found = False
    for icd in glob.glob("/usr/share/vulkan/icd.d/*.json"):
        lib = (C.read_json(icd, {}).get("ICD") or {}).get("library_path", "")
        if not lib:
            continue
        base = os.path.basename(lib)
        if os.path.exists(os.path.join("/usr/lib32", base)):
            found = True
    return found
