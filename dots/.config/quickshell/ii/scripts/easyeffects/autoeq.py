#!/usr/bin/env python3
"""Headphone correction from the AutoEq project (github.com/jaakkopasanen/AutoEq).

  autoeq.py search WORDS...      JSON list of {name, by, path}; searched locally
  autoeq.py fetch PATH NAME      saves the correction as an output preset, prints its name
  autoeq.py import FILE          the same for a local ParametricEQ.txt (Equalizer APO format)

Only the download of a chosen entry names a headphone to the server.
"""

import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

sys.dont_write_bytecode = True
from light_engine import PRESETS, Refused, tables

BASE = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "ii-autoeq/INDEX.md"
TYPES = {"PK": "Bell", "LS": "Lo-shelf", "LSC": "Lo-shelf", "HS": "Hi-shelf", "HSC": "Hi-shelf",
         "LP": "Lo-pass", "LPQ": "Lo-pass", "HP": "Hi-pass", "HPQ": "Hi-pass", "NO": "Notch"}
ENTRY = re.compile(r"^- \[(.+?)\]\(\./(.+)\) by (.+)$")
FILTER = re.compile(r"^Filter(?:\s+\d+)?:\s+ON\s+(\w+)\s+Fc\s+([\d.]+)\s*Hz"
                    r"(?:\s+Gain\s+(-?[\d.]+)\s*dB)?(?:\s+Q\s+([\d.]+))?", re.I)


def download(path):
    try:
        with urllib.request.urlopen(BASE + path, timeout=20) as reply:
            return reply.read(4_000_000).decode("utf-8-sig")
    except (OSError, ValueError):
        raise Refused("Couldn't reach the AutoEq database.")


def index():
    if not CACHE.exists() or time.time() - CACHE.stat().st_mtime > 7 * 86400:
        try:
            text = download("INDEX.md")
            CACHE.parent.mkdir(parents=True, exist_ok=True)
            CACHE.write_text(text)
        except Refused:
            if not CACHE.exists():
                raise
    return CACHE.read_text()


def search(words, limit=60):
    wanted = [w.lower() for w in words]
    found = []
    for line in index().splitlines():
        match = ENTRY.match(line)
        if match and all(w in match[1].lower() for w in wanted):
            found.append({"name": match[1], "path": match[2], "by": match[3]})
    found.sort(key=lambda e: (not e["name"].lower().startswith(" ".join(wanted)), len(e["name"]),
                              not e["by"].startswith("oratory1990")))
    return found[:limit]


def parse(text):
    """(preamp dB, [(type, Hz, dB, Q)]). A filter this can't express is refused, not dropped."""
    preamp, filters = 0.0, []
    for line in map(str.strip, text.splitlines()):
        if line.lower().startswith("preamp:"):
            preamp = float(line.split()[1])
        elif line.startswith("Filter") and " OFF " not in f"{line} ":
            match = FILTER.match(line)
            kind = match and TYPES.get(match[1].upper())
            if not kind:
                raise Refused(f"Unsupported filter: {line}")
            filters.append((kind, float(match[2]), float(match[3] or 0), float(match[4] or 0.7071)))
    if not filters or len(filters) > 32:
        raise Refused("That file holds no parametric equalizer, or more than 32 filters.")
    return preamp, filters


def preset(preamp, filters):
    spec = tables()[0]["equalizer"]
    block = {}
    for control in spec["controls"]:
        block[control["key"]] = control["default"]
    block.update({"num-bands": len(filters), "input-gain": preamp})
    for channel in spec["channels"]:
        block[channel] = {}
        for n, (kind, hz, db, q) in enumerate(filters):
            band = {c["key"]: c["defaults"][n] for c in spec["bands"]["controls"] if n >= c.get("fromBand", 0)}
            band.update({"type": kind, "mode": "APO (DR)", "frequency": hz, "gain": db, "q": q})
            block[channel][f"band{n}"] = band
    return {"output": {"blocklist": [], "plugins_order": ["equalizer#0"], "equalizer#0": block}}


def save(name, text):
    body = preset(*parse(text))
    name = re.sub(r"[/\\\x00-\x1f]", " ", name).strip().lstrip(".") or "Imported"
    target = PRESETS / "output" / f"{name}.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    # the same headphone again refreshes its preset
    target.write_text(json.dumps(body, indent=4) + "\n")
    return name


def main(argv):
    command, rest = (argv[0], argv[1:]) if argv else ("", [])
    if command == "search" and rest:
        print(json.dumps(search(" ".join(rest).split())))
    elif command == "fetch" and len(rest) == 2:
        path = rest[0].rstrip("/")
        file = urllib.parse.quote(urllib.parse.unquote(path.rsplit("/", 1)[-1]) + " ParametricEQ.txt")
        print(save(rest[1], download(f"{path}/{file}")))
    elif command == "import" and len(rest) == 1:
        source = Path(rest[0])
        try:
            text = source.read_text(encoding="utf-8-sig")
        except (OSError, ValueError):
            raise Refused("Couldn't read that file.")
        print(save(re.sub(r"\s*ParametricEQ$", "", source.stem), text))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as why:
        print(why)
        sys.exit(1)
