#!/usr/bin/env python3
"""Make a file, directory or playlist opened from outside the library playable in the app.

    open_files.py PATH       ->  {"ok": true, "tracks": [...]}
    open_files.py --library  ->  {"ok": true, "dirs": [...]}  once: the directories the old
                                 Audio Player showed, for the app to add as local sources

The files are read with the shell's own scanner and listed in opened.json, which sources.py
consults for any local id its library does not hold. Nothing is added to the library.
"""
import importlib.util
import json
import os
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
KEEP = 2000  # opened files remembered, so a restored queue still finds them


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module  # dataclasses in the module look themselves up here
    spec.loader.exec_module(module)
    return module


def entry_from(track, sources):
    """One scanned file in the shape of the library index."""
    path = Path(os.path.realpath(track["path"]))
    stat = path.stat()
    return {
        "videoId": sources._local_id(str(path)), "path": str(path), "mtime": stat.st_mtime, "size": stat.st_size,
        "title": str(track.get("title") or path.stem), "artist": str(track.get("artist") or ""),
        "albumArtist": "", "album": str(track.get("album") or ""), "albumId": "",
        "discNumber": 0, "trackNumber": 0, "genre": "", "year": 0,
        "durationSeconds": int(float(track.get("durationSec") or 0)), "format": path.suffix.lstrip(".").upper(),
        "embeddedCover": str(track.get("artUrl") or ""), "folderCover": "", "folder": str(path.parent),
        "filename": path.name, "untagged": False, "added": int(time.time()),
    }


def public(entry):
    return {"videoId": entry["videoId"], "title": entry["title"], "artist": entry["artist"],
            "album": entry["album"], "thumbnail": entry["embeddedCover"],
            "durationSeconds": entry["durationSeconds"], "format": entry["format"],
            "folder": entry["folder"], "filename": entry["filename"]}


def open_path(raw, scanner, sources):
    path = scanner.local_path(raw)
    folder = path.is_dir()
    covers = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "quickshell/media/local-media/covers"
    entries, failure = [], ""
    for record in scanner.scan([path], request_id="open", folder=folder, cache_dir=covers):
        payload = record.get("payload") or {}
        if record.get("event") == "failed":
            failure = str(payload.get("message") or "")
        elif record.get("event") == "finished":
            for track in payload.get("entries") or []:
                try:
                    entries.append(entry_from(track, sources))
                except (OSError, KeyError, ValueError):
                    continue
    if not entries:
        return {"ok": False, "error": failure or "nothing to play"}
    listing = sources._state_dir() / "opened.json"
    known = sources._read_json(listing, {})
    known = known if isinstance(known, dict) else {}
    for entry in entries:
        known.pop(entry["videoId"], None)
        known[entry["videoId"]] = entry
    sources._ensure_private_dir(listing.parent)
    sources._write_json_atomic(listing, dict(list(known.items())[-KEEP:]))
    return {"ok": True, "tracks": [public(entry) for entry in entries]}


def library_once(home=None):
    home = home or Path.home()
    marker = home / ".local/state/ii-music/library-seeded"
    if marker.exists():
        return {"ok": True, "dirs": []}
    try:
        states = json.loads((home / ".local/state/quickshell/states.json").read_text(encoding="utf-8"))
        saved = states["background"]["mediaMode"]["audioLibraryDirs"]
    except (OSError, ValueError, KeyError, TypeError):
        saved = []
    dirs = [str(d) for d in saved or [] if d] or [os.environ.get("XDG_MUSIC_DIR") or str(home / "Music")]
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.touch()
    return {"ok": True, "dirs": [d for d in dirs if os.path.isdir(d)]}


def main():
    if sys.argv[1:] == ["--library"]:
        print(json.dumps(library_once()))
        return 0
    if len(sys.argv) != 2 or not sys.argv[1]:
        print(json.dumps({"ok": False, "error": "no path"}))
        return 2
    sys.path.insert(0, str(HERE))  # sources.py imports its neighbours; -I leaves them out
    scanner = load("ii_library_index", HERE.parent / "media/library_index.py")
    sources = load("ii_music_sources", HERE / "sources.py")
    try:
        result = open_path(sys.argv[1], scanner, sources)
    except (OSError, ValueError) as error:
        result = {"ok": False, "error": str(error)}
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
