#!/usr/bin/env python3
"""apply_system_fonts.py: push one font profile into every store the desktop reads.

The Quickshell settings page owns the choice; this script is the only writer. There are six
copies of "the system font" on this machine and they have to move together:

  fontconfig   ~/.config/fontconfig/fonts.conf        Qt apps, GTK fallback, Chromium, anything libfontconfig
  GTK 3/4      ~/.config/gtk-{3,4}.0/settings.ini     GTK apps (the file, not just gsettings)
  GNOME/GTK    gsettings org.gnome.desktop.interface  GTK apps that read dconf, and XDG portals
  Qt           ~/.config/qt{5,6}ct/qt{5,6}ct.conf     Qt apps under QT_QPA_PLATFORMTHEME=qt6ct
  Firefox      ~/.mozilla/firefox/<profile>/user.js   content families and sizes, per profile

Writing one and not the others is not a partial success: the next app that starts picks its
own store and the desktop is half in the new font. Hence one script.

fontconfig is the one that needs surgery, not just an append. The hand-written
~/.config/fontconfig/fonts.conf used to pin every Arabic request to Tajawal with six
<match> blocks, one of which also forced Arabic to 15px regardless of the requested size.
Those blocks are removed here (backed up first) and replaced by the block between
BEGIN/END ii-system-fonts, so the setting is the single source of truth. Anything else in
that file, including the rgba=none rendering rule, is left alone.

Usage:
  apply_system_fonts.py --ui "Noto Sans" --arabic Tajawal --document "Noto Serif" \\
      --monospace "JetBrainsMono Nerd Font" \\
      --ui-size 10 --document-size 12 --monospace-size 10 \\
      --firefox-size 16 --firefox-mono-size 13 \\
      [--no-firefox] [--shell-families "Google Sans Flex,Readex Pro"] [--dry-run]
  apply_system_fonts.py --from-config

Output: "STEP <what>" lines, then a final "RESULT <json>". Exit 0 only when every target was
written (a target that does not exist on the machine is skipped, not failed).

Environment (tests): HOME and XDG_CONFIG_HOME select the tree written to; II_MOZILLA_DIR
overrides the Firefox root. Standard library only.
"""
from __future__ import annotations

import argparse
import configparser
import json
import os
import re
import shutil
import subprocess
import sys
import time

MARK_BEGIN = "BEGIN ii-system-fonts"
MARK_END = "END ii-system-fonts"
INLINE_BEGIN = "/* BEGIN ii-system-fonts"
INLINE_END = "/* END ii-system-fonts"

DEFAULT_FAMILIES = {
    "ui": "Noto Sans",
    "arabic": "Tajawal",
    "document": "Noto Serif",
    "monospace": "JetBrainsMono Nerd Font",
}
DEFAULT_SIZES = {"ui": 10, "document": 12, "monospace": 10}
DEFAULT_FIREFOX = {"size": 16, "mono_size": 13}


class Fail(Exception):
    pass


def step(text: str) -> None:
    print(f"STEP {text}", flush=True)


def result(ok: bool, **data) -> int:
    print("RESULT " + json.dumps(dict(ok=ok, **data), ensure_ascii=False), flush=True)
    return 0 if ok else 1


def home() -> str:
    return os.path.expanduser("~")


def config_home() -> str:
    return os.environ.get("XDG_CONFIG_HOME") or os.path.join(home(), ".config")


def read_text(path: str) -> str:
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return handle.read()
    except FileNotFoundError:
        return ""


def write_text(path: str, text: str) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".ii-tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(text)
    os.replace(tmp, path)


def backup(path: str) -> str | None:
    if not os.path.exists(path):
        return None
    stamp = time.strftime("%Y%m%d-%H%M%S")
    target = f"{path}.bak-ii-{stamp}"
    shutil.copy2(path, target)
    return target


def xml_escape(value: str) -> str:
    return (value.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))


def clean_family(name: str, label: str) -> str:
    name = " ".join(str(name).split())
    if not name:
        raise Fail(f"{label} font is empty")
    if len(name) > 200:
        raise Fail(f"{label} font name is too long")
    return name


# ── fontconfig ────────────────────────────────────────────────────────────────


def fontconfig_match(families: list[str], arabic: str) -> str:
    """Rules for the generic families plus the named ones the shell/GTK ask for.

    Arabic is *appended* to the requested families, not prepended: Latin keeps the chosen
    face and only the glyphs it lacks (Arabic) fall through to the Arabic face. The lang=ar
    rule is prepended instead, because a request that already says "Arabic" has no Latin to
    protect.
    """
    lines: list[str] = []
    for family in ("sans-serif", "system-ui", "serif", "monospace"):
        name = {"sans-serif": families[0], "system-ui": families[0],
                "serif": families[1], "monospace": families[2]}[family]
        lines += [
            '  <match target="pattern">',
            f'    <test qual="any" name="family"><string>{xml_escape(family)}</string></test>',
            f'    <edit name="family" mode="prepend" binding="strong"><string>{xml_escape(name)}</string></edit>',
            '  </match>',
        ]
    lines += [
        '  <!-- Any request that says Arabic resolves to the chosen Arabic face first. -->',
        '  <match target="pattern">',
        '    <test name="lang" compare="contains"><string>ar</string></test>',
        f'    <edit name="family" mode="prepend" binding="strong"><string>{xml_escape(arabic)}</string></edit>',
        '  </match>',
    ]
    seen: set[str] = set()
    for family in families:
        key = family.casefold()
        if key in seen:
            continue
        seen.add(key)
        lines += [
            '  <match target="pattern">',
            f'    <test qual="any" name="family"><string>{xml_escape(family)}</string></test>',
            f'    <edit name="family" mode="append" binding="weak"><string>{xml_escape(arabic)}</string></edit>',
            '  </match>',
        ]
    return "\n".join(lines)


def strip_legacy_arabic(text: str) -> tuple[str, int]:
    """Drop the <match> blocks that pinned Arabic to Tajawal and 15px.

    Every block the old hand-written config used for Arabic names Tajawal, so that string
    is the test. Other <match> blocks (rgba, hinting) are kept verbatim.
    """
    kept: list[str] = []
    block: list[str] = []
    inside = False
    removed = 0
    for line in text.splitlines(keepends=True):
        if not inside and re.search(r"<match\b", line):
            inside = True
            block = [line]
            continue
        if inside:
            block.append(line)
            if "</match>" in line:
                joined = "".join(block)
                if "Tajawal" in joined:
                    removed += 1
                else:
                    kept.extend(block)
                inside = False
                block = []
            continue
        kept.append(line)
    if inside:  # unbalanced file: leave it exactly as it was
        return text, 0
    return "".join(kept), removed


def write_fontconfig(families: list[str], arabic: str, dry: bool) -> dict:
    path = os.path.join(config_home(), "fontconfig", "fonts.conf")
    text = read_text(path)
    if not text:
        text = '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "fonts.dtd">\n<fontconfig>\n</fontconfig>\n'
    # Remove the previous generated region before scanning <match> blocks: otherwise the
    # legacy filter sees the generated rules (they name the Arabic family) and keeps them.
    text = re.sub(
        r"\n?[ \t]*<!--\s*" + re.escape(MARK_BEGIN) + r".*?" + re.escape(MARK_END) + r"\s*-->\n?",
        "\n", text, flags=re.DOTALL)
    text, removed = strip_legacy_arabic(text)
    if "</fontconfig>" not in text:
        raise Fail("fonts.conf has no </fontconfig>; refusing to rewrite it")
    region = (
        f"  <!-- {MARK_BEGIN}: generated by scripts/fonts/apply_system_fonts.py, do not edit. -->\n"
        f"{fontconfig_match(families, arabic)}\n"
        f"  <!-- {MARK_END} -->\n"
    )
    text = text.replace("</fontconfig>", region + "</fontconfig>", 1)
    if not dry:
        if removed:
            step(f"fontconfig: removing {removed} legacy Arabic block(s) (backup kept)")
            saved = backup(path)
        else:
            saved = None
        write_text(path, text)
    return {"path": path, "removed": removed, "backup": saved if not dry else None}


# ── GTK ───────────────────────────────────────────────────────────────────────


def ini_set(text: str, section: str, key: str, value: str) -> str:
    """Set key=value in [section], creating both if needed, keeping every other line."""
    lines = text.splitlines()
    if not lines:
        lines = [f"[{section}]"]
    try:
        start = next(i for i, line in enumerate(lines) if line.strip() == f"[{section}]")
    except StopIteration:
        if lines and lines[-1].strip():
            lines.append("")
        lines.append(f"[{section}]")
        start = len(lines) - 1
    end = start + 1
    while end < len(lines) and not lines[end].lstrip().startswith("["):
        end += 1
    for i in range(start + 1, end):
        if lines[i].split("=", 1)[0].strip() == key:
            lines[i] = f"{key}={value}"
            return "\n".join(lines) + "\n"
    lines.insert(end, f"{key}={value}")
    return "\n".join(lines) + "\n"


def gtk_font(family: str, size: float) -> str:
    # Pango size syntax. GTK 4 used to be written as "Family, 10" here, which Pango reads as
    # a family whose name ends in a comma; normalising both files to "Family 10" fixes that.
    number = int(size) if float(size).is_integer() else float(size)
    return f"{family} {number}"


def write_gtk(family: str, size: float, mono: str, mono_size: float, dry: bool) -> list[str]:
    written: list[str] = []
    conf = config_home()
    for version in ("3.0", "4.0"):
        path = os.path.join(conf, f"gtk-{version}", "settings.ini")
        # Written even when missing: on a fresh install the font keys are the only ones this
        # needs, and GTK merges the file with whatever dconf/portals already say.
        text = read_text(path)
        text = ini_set(text, "Settings", "gtk-font-name", gtk_font(family, size))
        text = ini_set(text, "Settings", "gtk-monospace-font-name", gtk_font(mono, mono_size))
        if not dry:
            write_text(path, text)
        written.append(path)
    return written


def write_gsettings(family: str, size: float, document: str, doc_size: float,
                    mono: str, mono_size: float, dry: bool) -> list[str]:
    # dconf is session-wide, not $HOME-relative, so tests opt out rather than write the real one.
    if not shutil.which("gsettings") or os.environ.get("II_NO_GSETTINGS"):
        return []
    values = {
        "font-name": gtk_font(family, size),
        "document-font-name": gtk_font(document, doc_size),
        "monospace-font-name": gtk_font(mono, mono_size),
    }
    done: list[str] = []
    for key, value in values.items():
        try:
            current = subprocess.run(["gsettings", "get", "org.gnome.desktop.interface", key],
                                     capture_output=True, text=True, timeout=5)
            if current.returncode == 0 and current.stdout.strip().strip("'") == value:
                continue
            if not dry:
                subprocess.run(["gsettings", "set", "org.gnome.desktop.interface", key, value],
                               capture_output=True, text=True, timeout=5, check=False)
            done.append(key)
        except (OSError, subprocess.SubprocessError):
            continue
    return done


# ── Qt (qt5ct / qt6ct) ────────────────────────────────────────────────────────


def qfont_string(family: str, size: float, template: str) -> str:
    """QFont::toString(), keeping the existing hinting/strategy tail when there is one."""
    parts = [part for part in template.split(",") if part != ""]
    tail = ",".join(parts[2:]) if len(parts) > 2 else "-1,5,400,0,0,0,0,0,0,0,0,0,0,0,1,Regular"
    number = int(size) if float(size).is_integer() else float(size)
    return f"{family},{number},{tail}"


def write_qtct(family: str, size: float, mono: str, mono_size: float, dry: bool) -> list[str]:
    written: list[str] = []
    for conf_file in ("qt5ct/qt5ct.conf", "qt6ct/qt6ct.conf"):
        path = os.path.join(config_home(), conf_file)
        if not os.path.exists(path):
            continue
        text = read_text(path)
        general = re.search(r'^general="?(.*?)"?$', text, re.MULTILINE)
        fixed = re.search(r'^fixed="?(.*?)"?$', text, re.MULTILINE)
        text = ini_set(text, "Fonts", "general",
                       f'"{qfont_string(family, size, general.group(1) if general else "")}"')
        text = ini_set(text, "Fonts", "fixed",
                       f'"{qfont_string(mono, mono_size, fixed.group(1) if fixed else "")}"')
        if not dry:
            write_text(path, text)
        written.append(path)
    return written


# ── Firefox ───────────────────────────────────────────────────────────────────


def firefox_profiles(root: str) -> list[str]:
    path = os.path.join(root, "profiles.ini")
    if not os.path.exists(path):
        return []
    parser = configparser.ConfigParser(interpolation=None)
    try:
        parser.read(path, encoding="utf-8")
    except configparser.Error:
        return []
    profiles: list[str] = []
    for section in parser.sections():
        if not section.lower().startswith("profile"):
            continue
        location = parser.get(section, "Path", fallback="").strip()
        if not location:
            continue
        if location.startswith("/") or location.startswith("~"):
            directory = os.path.expanduser(location)
        else:
            directory = os.path.join(root, location)
        if os.path.isdir(directory):
            profiles.append(directory)
    return profiles


def firefox_prefs(ui: str, arabic: str, document: str, mono: str,
                  size: int, mono_size: int) -> list[tuple[str, str, object]]:
    prefs: list[tuple[str, str, object]] = []
    prefs += [
        ("font.name.sans-serif.x-western", "string", ui),
        ("font.name-list.sans-serif.x-western", "string", f"{ui}, {arabic}"),
        ("font.name.sans-serif.ar", "string", arabic),
        ("font.name-list.sans-serif.ar", "string", arabic),
        ("font.name.serif.x-western", "string", document),
        ("font.name-list.serif.x-western", "string", f"{document}, {arabic}"),
        ("font.name.serif.ar", "string", arabic),
        ("font.name-list.serif.ar", "string", arabic),
        ("font.name.monospace.x-western", "string", mono),
        ("font.name-list.monospace.x-western", "string", mono),
        ("font.name.monospace.ar", "string", arabic),
        ("font.name-list.monospace.ar", "string", arabic),
        ("font.size.variable.x-western", "int", int(size)),
        ("font.size.variable.ar", "int", int(size)),
        ("font.size.monospace.x-western", "int", int(mono_size)),
        ("font.size.monospace.ar", "int", int(mono_size)),
    ]
    return prefs


def write_firefox(ui: str, arabic: str, document: str, mono: str,
                  size: int, mono_size: int, dry: bool) -> list[str]:
    root = os.environ.get("II_MOZILLA_DIR") or os.path.join(home(), ".mozilla", "firefox")
    profiles = firefox_profiles(root)
    if not profiles:
        return []
    body = "\n".join(
        f'user_pref("{key}", {json.dumps(value)});' if kind == "string"
        else f'user_pref("{key}", {value});'
        for key, kind, value in firefox_prefs(ui, arabic, document, mono, size, mono_size))
    block = f"{INLINE_BEGIN} (managed by apply_system_fonts.py; this block is replaced) */\n{body}\n{INLINE_END} */\n"
    managed = {key for key, _kind, _value in firefox_prefs(ui, arabic, document, mono, size, mono_size)}
    written: list[str] = []
    for directory in profiles:
        path = os.path.join(directory, "user.js")
        text = read_text(path)
        pattern = re.compile(r"/\* BEGIN ii-system-fonts.*?/\* END ii-system-fonts \*/\n?", re.DOTALL)
        text = pattern.sub("", text, count=1)
        # Drop loose copies of the prefs managed here (an older hand-written line would
        # otherwise sit above the block and drift out of sync with it).
        kept = []
        for line in text.splitlines(keepends=True):
            match = re.match(r"\s*user_pref\(\"([^\"]+)\"", line)
            if match and match.group(1) in managed:
                continue
            kept.append(line)
        text = "".join(kept)
        if text and not text.endswith("\n"):
            text += "\n"
        text += block
        if not dry:
            write_text(path, text)
        written.append(path)
    return written


# ── main ──────────────────────────────────────────────────────────────────────


def from_config() -> dict:
    path = os.path.join(config_home(), "illogical-impulse", "config.json")
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        return {}
    fonts = (data.get("appearance") or {}).get("fonts") or {}
    system = fonts.get("system") or {}
    return {
        "ui": system.get("ui"), "arabic": system.get("arabic"),
        "document": system.get("document"), "monospace": system.get("monospace"),
        "ui_size": system.get("uiSize"), "document_size": system.get("documentSize"),
        "mono_size": system.get("monospaceSize"),
        "firefox_size": system.get("firefoxSize"),
        "firefox_mono_size": system.get("firefoxMonospaceSize"),
        "firefox": system.get("toFirefox"),
        "shell": fonts.get("main"), "shell_more": ",".join(
            fonts.get(key) for key in ("title", "numbers", "reading", "expressive", "monospace")
            if fonts.get(key)),
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--ui")
    parser.add_argument("--arabic")
    parser.add_argument("--document")
    parser.add_argument("--monospace")
    parser.add_argument("--ui-size", type=float)
    parser.add_argument("--document-size", type=float)
    parser.add_argument("--monospace-size", type=float)
    parser.add_argument("--firefox-size", type=int)
    parser.add_argument("--firefox-mono-size", type=int)
    parser.add_argument("--shell-families", default="")
    parser.add_argument("--no-firefox", action="store_true")
    parser.add_argument("--from-config", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    stored = from_config() if args.from_config else {}
    try:
        ui = clean_family(args.ui or stored.get("ui") or DEFAULT_FAMILIES["ui"], "UI")
        arabic = clean_family(args.arabic or stored.get("arabic") or DEFAULT_FAMILIES["arabic"], "Arabic")
        document = clean_family(args.document or stored.get("document") or DEFAULT_FAMILIES["document"], "Document")
        mono = clean_family(args.monospace or stored.get("monospace") or DEFAULT_FAMILIES["monospace"], "Monospace")
    except Fail as error:
        return result(False, error=str(error))

    ui_size = args.ui_size or stored.get("ui_size") or DEFAULT_SIZES["ui"]
    doc_size = args.document_size or stored.get("document_size") or DEFAULT_SIZES["document"]
    mono_size = args.monospace_size or stored.get("mono_size") or DEFAULT_SIZES["monospace"]
    firefox_size = args.firefox_size or stored.get("firefox_size") or DEFAULT_FIREFOX["size"]
    firefox_mono = args.firefox_mono_size or stored.get("firefox_mono_size") or DEFAULT_FIREFOX["mono_size"]
    to_firefox = not args.no_firefox and (args.firefox_size is not None or stored.get("firefox") is not False)

    shell_families = [f.strip() for f in (args.shell_families or "").split(",") if f.strip()]
    if stored.get("shell"):
        shell_families.append(stored["shell"])
    if stored.get("shell_more"):
        shell_families += [f.strip() for f in stored["shell_more"].split(",") if f.strip()]

    dry = args.dry_run
    written: list[str] = []
    notes: list[str] = []
    try:
        step("Writing fontconfig rules")
        info = write_fontconfig([ui, document, mono] + shell_families, arabic, dry)
        written.append(info["path"])
        if info["removed"]:
            notes.append(f"removed {info['removed']} legacy Arabic rule(s)")
        if info["backup"]:
            notes.append(f"backup: {info['backup']}")

        step("Writing GTK settings")
        written += write_gtk(ui, ui_size, mono, mono_size, dry)

        step("Updating gsettings")
        written += [f"gsettings:{key}" for key in
                    write_gsettings(ui, ui_size, document, doc_size, mono, mono_size, dry)]

        step("Writing Qt platform theme fonts")
        written += write_qtct(ui, ui_size, mono, mono_size, dry)

        if to_firefox:
            step("Writing Firefox profile prefs")
            written += write_firefox(ui, arabic, document, mono,
                                     firefox_size, firefox_mono, dry)
    except Fail as error:
        return result(False, error=str(error), written=written)
    except OSError as error:
        return result(False, error=f"{error.strerror or error}: {error.filename or ''}".strip(), written=written)

    restart = ["qt-apps", "shell"]
    if to_firefox:
        restart.insert(0, "firefox")
    return result(True, written=written, notes=notes, restart=restart,
                  profile={"ui": ui, "arabic": arabic, "document": document, "monospace": mono,
                           "uiSize": ui_size, "documentSize": doc_size, "monospaceSize": mono_size,
                           "firefoxSize": firefox_size, "firefoxMonospaceSize": firefox_mono})


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Fail as failure:
        sys.exit(result(False, error=str(failure)))
