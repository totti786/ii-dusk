#!/usr/bin/env python3
"""Songs the Music app keeps for offline play.

    downloads.py list              what is saved and what is still coming
    downloads.py add               save the track in $MUSIC_TRACK (JSON: id, title, artist, album, art)
    downloads.py remove            delete the track in $MUSIC_TRACK
    downloads.py tag               tag files saved before they were tagged

Every command prints {"ok", "done": [ids], "busy": [ids], "dir", "tagged"}. The files go to
~/.local/share/music/downloads, which the app adds to its local sources.
"""
import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

DATA = Path.home() / ".local" / "share" / "music"
DOWNLOADS = DATA / "downloads"
SAVED = DATA / "downloads.json"
# Not the song itself: a transfer under way, or a cover waiting to be put inside it
PARTIAL = (".part", ".ytdl", ".queued", ".jpg", ".jpeg", ".png", ".webp")
VID_RE = re.compile(r"^[A-Za-z0-9_-]{6,20}$")
USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64) ii-music"
MAX_COVER = 10 * 1024 * 1024


def read_saved():
    try:
        value = json.loads(SAVED.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    return [t for t in value if isinstance(t, dict) and VID_RE.match(str(t.get("id") or ""))] \
        if isinstance(value, list) else []


def write_saved(tracks):
    DATA.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".downloads-", dir=DATA)
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        json.dump(tracks, out, ensure_ascii=False)
    os.replace(tmp, SAVED)


def download_file(vid):
    if DOWNLOADS.exists() and VID_RE.match(vid or ""):
        for path in DOWNLOADS.glob(f"{vid}.*"):
            if path.suffix not in PARTIAL:
                return path
    return None


def state(tagged=0):
    done, busy = set(), set()
    if DOWNLOADS.exists():
        for path in DOWNLOADS.iterdir():
            if path.suffix in (".part", ".queued"):
                busy.add(path.name.split(".")[0])
            elif path.suffix not in PARTIAL:
                done.add(path.stem)
    return {"ok": True, "done": sorted(done - busy), "busy": sorted(busy), "dir": str(DOWNLOADS), "tagged": tagged}


def add(track):
    """Queue one song and leave a detached worker fetching it, so it survives the window."""
    vid = track["id"]
    if download_file(vid):
        return
    saved = [t for t in read_saved() if t["id"] != vid]
    write_saved([track] + saved)
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    (DOWNLOADS / f"{vid}.queued").touch()
    subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), "fetch", vid], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def remove(vid):
    write_saved([t for t in read_saved() if t["id"] != vid])
    for path in DOWNLOADS.glob(f"{vid}.*"):
        path.unlink(missing_ok=True)


def fetch(vid):
    marker = DOWNLOADS / f"{vid}.queued"
    track = next((t for t in read_saved() if t["id"] == vid), None)
    if track is None or download_file(vid):  # removed while waiting, or already here
        marker.unlink(missing_ok=True)
        return
    try:
        subprocess.run(["yt-dlp", "-f", "bestaudio", "--no-warnings", "--no-playlist", "--ignore-config",
                        "-o", str(DOWNLOADS / f"{vid}.%(ext)s"), f"https://music.youtube.com/watch?v={vid}"],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=900)
    except (subprocess.TimeoutExpired, OSError):
        pass
    tag_download(vid, track)
    marker.unlink(missing_ok=True)  # busy until tagged
    if not download_file(vid):  # failed: forget it so the button can be tried again
        remove(vid)


def fetch_cover(url):
    if not str(url).startswith("https://"):
        return b""
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=12) as reply:
        return reply.read(MAX_COVER + 1)[:MAX_COVER]


def tag_download(vid, track):
    """Put the title, artist, album and cover into the file, so it reads as a song to anything
    that scans the directory. YouTube's Opus arrives in WebM, which holds no tags: it is moved
    to an Ogg container without re-encoding. A failure here leaves the song as it was."""
    path = download_file(vid)
    if not path:
        return
    if path.suffix == ".webm":
        opus, part = path.with_suffix(".opus"), path.with_name(f"{vid}.opus.part")
        try:
            moved = subprocess.run(["ffmpeg", "-nostdin", "-y", "-v", "error", "-i", str(path), "-vn", "-c:a", "copy",
                                    "-f", "opus", str(part)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, timeout=300).returncode == 0
        except (subprocess.TimeoutExpired, OSError):
            moved = False
        if not moved:
            part.unlink(missing_ok=True)
            return
        part.replace(opus)
        path.unlink(missing_ok=True)
        path = opus
    try:
        import mutagen
        from mutagen.flac import Picture
        from mutagen.mp4 import MP4Cover

        song = mutagen.File(path, easy=True)
        if song is None:
            return
        for key in ("title", "artist", "album"):
            if track.get(key):
                song[key] = str(track[key])
        song.save()
        image = fetch_cover(track.get("art"))
        mime = "image/png" if image.startswith(b"\x89PNG") else "image/jpeg" if image.startswith(b"\xff\xd8") else ""
        if not mime:
            return
        song = mutagen.File(path)
        if path.suffix == ".m4a":
            form = MP4Cover.FORMAT_PNG if mime == "image/png" else MP4Cover.FORMAT_JPEG
            song["covr"] = [MP4Cover(image, imageformat=form)]
        else:
            picture = Picture()
            picture.type, picture.mime, picture.data = 3, mime, image
            song["metadata_block_picture"] = [base64.b64encode(picture.write()).decode("ascii")]
        song.save()
    except Exception:  # noqa: BLE001 - the song plays without tags
        return


def track_from_env():
    try:
        value = json.loads(os.environ.get("MUSIC_TRACK", ""))
    except ValueError:
        value = None
    if not isinstance(value, dict) or not VID_RE.match(str(value.get("id") or "")):
        sys.exit(json.dumps({"ok": False, "error": "no track"}))
    return {key: value.get(key, "") for key in ("id", "title", "artist", "album", "art")}


def main():
    parser = argparse.ArgumentParser(description="ii Music downloads")
    parser.add_argument("action", choices=["list", "add", "remove", "tag", "fetch"])
    parser.add_argument("vid", nargs="?")
    args = parser.parse_args()
    tagged = 0
    if args.action == "fetch":
        if args.vid and VID_RE.match(args.vid):
            fetch(args.vid)
        return
    if args.action == "add":
        add(track_from_env())
    elif args.action == "remove":
        remove(track_from_env()["id"])
    elif args.action == "tag":
        for track in read_saved():
            path = download_file(track["id"])
            if path and path.suffix == ".webm":
                tag_download(track["id"], track)
                tagged += 1
    print(json.dumps(state(tagged)))


if __name__ == "__main__":
    main()
