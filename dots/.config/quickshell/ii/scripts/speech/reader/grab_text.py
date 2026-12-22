#!/usr/bin/env python3
"""Text for the shell's "read it to me" commands, on stdout.

    grab_text.py selection   the primary selection (whatever is highlighted)
    grab_text.py clipboard   the clipboard
    grab_text.py window      OCR of the focused window
    grab_text.py region      OCR of a region the user drags (slurp)

OCR runs locally (grim + tesseract, English and Arabic); nothing is sent anywhere. Exit 1 with a
short reason on stderr when there is nothing to read."""
import json
import shutil
import subprocess
import sys
import tempfile


def run(argv, **kw):
    return subprocess.run(argv, capture_output=True, text=True, timeout=kw.pop("timeout", 20), **kw)


def paste(primary):
    result = run(["wl-paste", "--no-newline", *(["--primary"] if primary else [])])
    return result.stdout if result.returncode == 0 else ""


def ocr(geometry):
    for tool in ("grim", "tesseract"):
        if not shutil.which(tool):
            raise SystemExit(f"{tool} is not installed.")
    with tempfile.NamedTemporaryFile(suffix=".png") as image:
        grab = run(["grim", *(["-g", geometry] if geometry else []), image.name])
        if grab.returncode != 0:
            raise SystemExit("Could not capture the screen.")
        languages = run(["tesseract", "--list-langs"]).stdout.split()
        use = "+".join(code for code in ("eng", "ara") if code in languages) or "eng"
        # --psm 6: a block of text; a screen is mostly lines and columns, which 3 splits unpredictably.
        result = run(["tesseract", image.name, "-", "-l", use, "--psm", "6"], timeout=60)
        return result.stdout


def window_geometry():
    window = json.loads(run(["hyprctl", "activewindow", "-j"]).stdout or "{}")
    if not window.get("address"):
        raise SystemExit("No focused window.")
    (x, y), (w, h) = window["at"], window["size"]
    return f"{x},{y} {w}x{h}"


def main():
    kind = sys.argv[1] if len(sys.argv) > 1 else ""
    if kind == "selection":
        text = paste(True)
    elif kind == "clipboard":
        text = paste(False)
    elif kind == "window":
        text = ocr(window_geometry())
    elif kind == "region":
        picked = run(["slurp"], timeout=120)
        if picked.returncode != 0 or not picked.stdout.strip():
            raise SystemExit("Cancelled.")
        text = ocr(picked.stdout.strip())
    else:
        raise SystemExit("usage: grab_text.py selection|clipboard|window|region")
    text = "\n".join(line.strip() for line in text.splitlines() if line.strip())
    if not text:
        raise SystemExit("Nothing to read.")
    print(text[:4000])


if __name__ == "__main__":
    main()
