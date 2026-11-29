"""What the gaming stack has, what is missing, and how to get it."""

import glob
import os
import re
import subprocess

import gc_common as C

# id, binary to look for, package, repo|aur, group, what it is for
TOOLS = [
    ("steam", "steam", "steam", "repo", "core", "Steam client: Steam games and Proton builds"),
    ("umu", "umu-run", "umu-launcher", "repo", "core", "Runs Windows games with Proton outside Steam"),
    ("wine", "wine", "wine", "repo", "core", "System Wine, the fallback runner"),
    ("winetricks", "winetricks", "winetricks", "repo", "core", "Installs runtimes (vcrun, dotnet, fonts) into a prefix"),
    ("protontricks", "protontricks", "protontricks", "repo", "core", "Winetricks for Steam games' prefixes"),
    ("gamemode", "gamemoderun", "gamemode lib32-gamemode", "repo", "perf", "Asks the CPU governor and scheduler for full speed"),
    ("mangohud", "mangohud", "mangohud lib32-mangohud", "repo", "perf", "FPS, frame time and temperature overlay"),
    ("gamescope", "gamescope", "gamescope", "repo", "perf", "Micro-compositor: fixed resolution, FSR upscaling, frame limit"),
    ("legendary", "legendary", "legendary", "aur", "stores", "Epic Games Store downloads and sign-in"),
    ("gogdl", "gogdl", "heroic-gogdl", "aur", "stores", "GOG downloads and sign-in"),
    ("nile", "nile", "nile-git", "aur", "stores", "Amazon Games downloads and sign-in"),
    ("retroarch", "retroarch", "retroarch libretro-core-info", "repo", "emu", "Runs ROMs through libretro cores"),
    ("vulkaninfo", "vulkaninfo", "vulkan-tools", "repo", "core", "Reports the Vulkan driver (DXVK and VKD3D need Vulkan)"),
]

# Popular libretro cores in the Arch repos: package -> label
CORE_PACKAGES = [
    ("libretro-snes9x", "Super Nintendo (Snes9x)"), ("libretro-mesen", "NES (Mesen)"),
    ("libretro-gambatte", "Game Boy / Color (Gambatte)"), ("libretro-mgba", "Game Boy Advance (mGBA)"),
    ("libretro-mupen64plus-next", "Nintendo 64 (Mupen64Plus-Next)"), ("libretro-melonds", "Nintendo DS (melonDS)"),
    ("libretro-genesis-plus-gx", "Sega Genesis / Master System (Genesis Plus GX)"),
    ("libretro-beetle-psx-hw", "PlayStation (Beetle PSX HW)"), ("libretro-ppsspp", "PSP (PPSSPP)"),
    ("libretro-flycast", "Dreamcast (Flycast)"), ("libretro-dolphin", "GameCube / Wii (Dolphin)"),
    ("libretro-beetle-pce-fast", "PC Engine (Beetle PCE Fast)"), ("libretro-picodrive", "Sega 32X / CD (PicoDrive)"),
]


def _version(binname):
    try:
        if binname in ("steam", "gamemoderun"):
            return ""  # neither answers --version (gamemoderun would try to run it)
        r = subprocess.run([binname, "--version"], capture_output=True, text=True, timeout=6)
        txt = re.sub(r"\x1b\[[0-9;]*m", "", r.stdout or r.stderr).strip().splitlines()
        if not txt:
            return ""
        # "[gamescope] [Info]  console: gamescope version 3.17.0 (...)" -> "3.17.0"
        logged = re.search(r"\bgamescope version (\S+)", txt[0])
        return logged.group(1) if logged else txt[0][:60]
    except (OSError, subprocess.TimeoutExpired):
        return ""


def _pkg_installed(pkg):
    try:
        return subprocess.run(["pacman", "-Q", pkg], capture_output=True, timeout=6).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def status():
    tools = []
    for tid, binname, pkg, origin, group, desc in TOOLS:
        path = C.which(binname)
        tools.append({"id": tid, "bin": binname, "package": pkg, "origin": origin, "group": group, "description": desc,
                      "installed": bool(path), "version": _version(binname) if path and tid not in ("steam", "wine", "vulkaninfo") else ""})
    cores_have = {os.path.basename(p) for d in ("/usr/lib/libretro",) for p in glob.glob(os.path.join(d, "*.so"))}
    cores = []
    for pkg, label in CORE_PACKAGES:
        so = pkg.replace("libretro-", "").replace("-", "_") + "_libretro.so"
        cores.append({"package": pkg, "label": label, "installed": so in cores_have or _pkg_installed(pkg)})
    return {"tools": tools, "cores": cores, "system": system_info(),
            "aurHelper": aur_helper()}


def aur_helper():
    for h in ("paru", "yay"):
        if C.which(h):
            return h
    return ""


def system_info():
    gpu = ""
    driver = ""
    if C.which("vulkaninfo"):
        try:
            out = subprocess.run(["vulkaninfo", "--summary"], capture_output=True, text=True, timeout=10).stdout
            m = re.search(r"deviceName\s*=\s*(.+)", out)
            gpu = m.group(1).strip() if m else ""
            m = re.search(r"driverInfo\s*=\s*(.+)", out)
            d2 = re.search(r"driverName\s*=\s*(.+)", out)
            driver = ((d2.group(1).strip() + " ") if d2 else "") + (m.group(1).strip() if m else "")
        except (OSError, subprocess.TimeoutExpired):
            pass
    if not gpu:
        try:
            out = subprocess.run(["lspci"], capture_output=True, text=True, timeout=5).stdout
            m = re.search(r"(VGA compatible controller|3D controller): (.+)", out)
            gpu = m.group(2).strip() if m else ""
        except (OSError, subprocess.TimeoutExpired):
            pass
    gm = ""
    if C.which("gamemoded"):
        try:
            gm = subprocess.run(["gamemoded", "-s"], capture_output=True, text=True, timeout=5).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            pass
    import gc_components as CO
    lib32_vk = CO.vulkan32()
    st = os.statvfs(C.settings().get("gamesDir") if os.path.isdir(C.settings().get("gamesDir")) else C.HOME)
    return {"gpu": gpu, "driver": driver, "gamemode": gm, "vulkan32": lib32_vk,
            "freeBytes": st.f_bavail * st.f_frsize}


# Vendor -> the 32-bit Vulkan driver package
LIB32_VULKAN = {"intel": "lib32-vulkan-intel", "amd": "lib32-vulkan-radeon", "nvidia": "lib32-nvidia-utils"}


def multilib_enabled():
    try:
        with open("/etc/pacman.conf", encoding="utf-8") as f:
            return any(line.strip() == "[multilib]" for line in f)
    except OSError:
        return True  # not an Arch layout: let the package manager speak


def windows_setup():
    """What a computer still needs before Windows games can run: {missing: [{package, why}],
    multilib}. Empty when everything essential is there."""
    import gc_components as CO
    import gc_gpu as G
    missing = []
    if not C.which("umu-run"):
        missing.append({"package": "umu-launcher", "why": "umu"})
    if not CO.vulkan32():
        vendors = sorted({g["vendor"] for g in G.cards()})
        for pkg in [LIB32_VULKAN[v] for v in vendors if v in LIB32_VULKAN] + ["lib32-vulkan-icd-loader"]:
            missing.append({"package": pkg, "why": "vulkan32"})
    return {"missing": missing, "multilib": multilib_enabled()}


def install_command(packages):
    """argv that installs packages: repo ones with pkexec pacman (the shell's polkit agent asks),
    AUR ones in a terminal (makepkg must not run as root)."""
    repo = [p for p in packages if p["origin"] == "repo"]
    aur = [p for p in packages if p["origin"] == "aur"]
    names_repo = " ".join(p["package"] for p in repo)
    names_aur = " ".join(p["package"] for p in aur)
    if aur:
        helper = aur_helper()
        if not helper:
            raise RuntimeError("No AUR helper (yay or paru) is installed")
        script = ""
        if names_repo:
            script += "sudo pacman -S --needed %s && " % names_repo
        script += "%s -S --needed %s; echo; read -n1 -rsp 'Done. Press a key to close.'" % (helper, names_aur)
        term = os.environ.get("TERMINAL") or ("alacritty" if C.which("alacritty") else "kitty" if C.which("kitty") else "foot")
        return [term, "-e", "bash", "-c", script], True
    return ["pkexec", "pacman", "-S", "--needed", "--noconfirm"] + names_repo.split(), False
