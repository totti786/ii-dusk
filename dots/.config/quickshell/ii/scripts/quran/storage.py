#!/usr/bin/env python3
"""What the Quran reader keeps on disk (~/.local/share/ii-quran), and how it gets there and leaves.

  storage.py list                       one JSON object: everything present, with sizes
  storage.py audio <reciter> <surah>... recitation audio and timings for offline listening ("all" = 1-114)
  storage.py size <reciter>             {"bytes": n}: what the whole Quran by that reciter weighs
  storage.py model tilawa|tajweed       the recitation-checking models (checksummed)
  storage.py tafsir <id>                every surah of one tafsir
  storage.py remove <kind> [id] [surah] kind: fonts, model, translation, tafsir, audio

Downloads print {"done": n, "total": n} lines. Partial files are kept and resumed."""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.expanduser("~/.local/share/ii-quran")
API = "https://api-staging.mp3quran.net/v4/recitations/"
# Kept in step with ii-tilawa_src (serve.rs and tajweed/mod.rs), which checks the size before loading
MODELS = {
    "tilawa": ("model.onnx", 67_805_289, "755f72bd74d7a1867823ad1a5849c04439454a0fbf571713a49168a01c157f8a",
               "https://tilawa.dev/v2/models/tilawa-v2-full-c16-l128-int8/1/model.onnx"),
    "tajweed": ("tajweed-v2.onnx", 82_523_204, "44851c4df6bccc718ea56f843693b343539f268a2b340c80abad26cbee8f684d",
                "https://huggingface.co/HisnLabs/tajweed-v2/resolve/b3b0503d32b4d9a8a0447880b4564fd3e9d69c15/onnx/model-fp32.onnx"),
}
FONT_PARTS = ["fonts", "fonts.orig", "pages", "raw", "pages.json", "pages.json.tmp"]


class Failed(Exception):
    pass


def say(**fields):
    print(json.dumps(fields), flush=True)


def size_of(path):
    if os.path.isfile(path):
        return os.path.getsize(path)
    total = 0
    for base, _, files in os.walk(path):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(base, name))
            except OSError:
                pass
    return total


def reciter_dir(code):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*(/[A-Za-z0-9][A-Za-z0-9_-]*)?", code):
        raise Failed("bad reciter code")
    return os.path.join(ROOT, "audio", code)


def surah_number(text):
    n = int(text)
    if not 1 <= n <= 114:
        raise Failed("bad surah number")
    return n


# ── inventory ──

def inventory():
    qcf = os.path.join(ROOT, "qcf")
    font_bytes = sum(size_of(os.path.join(qcf, p)) for p in FONT_PARTS)
    out = {
        "fonts": {"present": os.path.isfile(os.path.join(qcf, "pages.json")), "bytes": font_bytes},
        "models": {},
        "translations": {},
        "tafsir": {},
        "audio": {},
    }
    for key, (name, want, _, _) in MODELS.items():
        path = os.path.join(ROOT, "tilawa", name)
        have = size_of(path)
        part = sum(size_of(os.path.join(ROOT, "tilawa", name + s)) for s in (".part", ".dl"))
        out["models"][key] = {"present": have == want, "bytes": have + part, "size": want}
    if os.path.isdir(ROOT):
        for name in os.listdir(ROOT):
            m = re.fullmatch(r"tr-(\d+)\.json", name)
            if m:
                out["translations"][m[1]] = size_of(os.path.join(ROOT, name))
    tafsir = os.path.join(ROOT, "tafsir")
    if os.path.isdir(tafsir):
        for tid in os.listdir(tafsir):
            d = os.path.join(tafsir, tid)
            if tid.isdigit() and os.path.isdir(d):
                n = sum(1 for f in os.listdir(d) if re.fullmatch(r"\d+\.json", f))
                if n:
                    out["tafsir"][tid] = {"bytes": size_of(d), "surahs": n}
    audio = os.path.join(ROOT, "audio")
    for base, _, files in os.walk(audio):
        code = os.path.relpath(base, audio).replace(os.sep, "/")
        if code == ".":
            continue
        surahs = sorted(int(f[:3]) for f in files if re.fullmatch(r"\d{3}\.json", f) and f[:3] + ".mp3" in files)
        if files:
            out["audio"][code] = {"bytes": size_of(base), "surahs": surahs}
    out["total"] = (font_bytes + sum(m["bytes"] for m in out["models"].values()) + sum(out["translations"].values())
                    + sum(t["bytes"] for t in out["tafsir"].values()) + sum(a["bytes"] for a in out["audio"].values()))
    return out


# ── fetching ──

def request(url, headers=None):
    h = {"User-Agent": "ii-quran", "Accept": "*/*"}
    h.update(headers or {})
    return urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=60)


def api(path, whole=False):
    last = None
    for attempt in range(4):
        try:
            with request(API + path, {"Accept": "application/json"}) as r:
                body = json.load(r)
                return body if whole else body["data"]
        except urllib.error.HTTPError as e:
            if 400 <= e.code < 500 and e.code != 429:
                raise Failed("not found on the recitation service" if e.code == 404 else f"the recitation service refused ({e.code})")
            last = e
            time.sleep(1 + attempt)
        except (OSError, ValueError, KeyError) as e:
            last = e
            time.sleep(1 + attempt)
    raise Failed(f"could not reach the recitation service ({last})")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def fetch_file(url, dest, size, digest, progress):
    """Download into dest + ".dl", resuming it, then check and move it into place."""
    part = dest + ".dl"
    last = None
    for attempt in range(4):
        have = size_of(part) if os.path.exists(part) else 0
        if size and have > size:
            os.remove(part)
            have = 0
        try:
            if not size or have < size:
                with request(url, {"Range": f"bytes={have}-"} if have else None) as r:
                    if have and r.status != 206:
                        have = 0
                    with open(part, "ab" if have else "wb") as f:
                        shown = 0.0
                        while True:
                            block = r.read(1 << 18)
                            if not block:
                                break
                            f.write(block)
                            have += len(block)
                            if time.monotonic() - shown > 0.3:
                                shown = time.monotonic()
                                progress(have)
            if size and size_of(part) < size:
                raise OSError("the connection closed early")
            break
        except OSError as e:
            last = e
            time.sleep(1 + attempt)
    else:
        raise Failed(f"download failed ({last})")
    if (size and size_of(part) != size) or (digest and sha256(part) != digest):
        os.remove(part)
        raise Failed("the downloaded file failed its checksum")
    os.replace(part, dest)
    progress(size_of(dest))


def room_for(bytes_needed):
    os.makedirs(ROOT, exist_ok=True)
    free = shutil.disk_usage(ROOT).free
    if free < bytes_needed + (200 << 20):
        raise Failed(f"not enough disk space ({bytes_needed >> 20} MB needed, {free >> 20} MB free)")


def surah_list(code):
    reciter_dir(code)
    out, path = {}, f"{code}/surahs"
    while path:  # fifty surahs to a page
        body = api(path, whole=True)
        out.update({row["surah"]: row["files"] for row in body["data"]})
        nxt = (body.get("links") or {}).get("next")
        path = nxt.split("/v4/recitations/", 1)[1] if nxt else None
    return out


def pick(files):
    for key in ("mp3_64", "original", "opus_48"):
        if key in files:
            return key
    raise Failed("no audio file for this surah")


def audio(code, wanted):
    folder = reciter_dir(code)
    # Only the whole book needs the long listing; a few surahs are asked for one by one, which starts at once
    items = {}
    if wanted == ["all"]:
        listing = surah_list(code)
        surahs = sorted(listing)
    else:
        surahs = [surah_number(s) for s in wanted]
        items = {s: api(f"{code}/surahs/{s}") for s in surahs}
        listing = {s: item["files"] for s, item in items.items()}
    sizes = {s: listing[s][pick(listing[s])]["bytes"] for s in surahs}
    total = sum(sizes.values())

    def stored(s):
        return all(os.path.exists(os.path.join(folder, f"{s:03d}{x}")) for x in (".mp3", ".json"))

    room_for(sum(v for s, v in sizes.items() if not stored(s)))
    os.makedirs(folder, exist_ok=True)
    done = 0
    for index, s in enumerate(surahs, 1):
        def progress(have, s=s, index=index):
            say(done=done + have, total=total, surah=s, index=index, count=len(surahs))

        if not stored(s):
            base = f"{code}/surahs/{s}"
            item = items.get(s) or api(base)
            key = pick(item["files"])
            f = item["files"][key]
            # The timings are what make the page follow the voice, so a surah is only kept with them
            ayahs = api(base + "/ayah-timings").get("ayahs") or []
            if not ayahs:
                raise Failed(f"no timings for surah {s}")
            entry = {"surah": s, "audio": f"{s:03d}.mp3", "ayahTimings": ayahs, "words": [], "wordText": {}}
            if "word" in (item.get("timings") or []):
                w = api(base + "/word-timings?include=text")
                entry["words"] = w.get("words") or []
                for a in (w.get("text") or {}).get("ayahs") or []:
                    entry["wordText"][str(a[0])] = [x[1] for x in a[1]]
            fetch_file(f["url"], os.path.join(folder, entry["audio"]), f.get("bytes"), f.get("sha256"), progress)
            meta = os.path.join(folder, f"{s:03d}.json")
            with open(meta + ".tmp", "w", encoding="utf-8") as out:
                json.dump(entry, out, ensure_ascii=False, separators=(",", ":"))
            os.replace(meta + ".tmp", meta)
        done += sizes[s]
        say(done=done, total=total, surah=s, index=index, count=len(surahs), stored=s)


def model(key):
    name, size, digest, url = MODELS[key]
    dest = os.path.join(ROOT, "tilawa", name)
    if size_of(dest) == size:
        say(done=size, total=size)
        return
    room_for(size)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    fetch_file(url, dest, size, digest, lambda have: say(done=have, total=size))


def tafsir(tid):
    tid = str(int(tid))
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tafsir.py")
    for s in range(1, 115):
        if not os.path.exists(os.path.join(ROOT, "tafsir", tid, f"{s}.json")):
            r = subprocess.run([sys.executable, script, tid, str(s)], capture_output=True, text=True, timeout=180)
            if r.returncode != 0:
                lines = r.stderr.strip().splitlines()
                raise Failed(f"surah {s}: {lines[-1] if lines else 'download failed'}")
        say(done=s, total=114)


# ── removing ──

def drop(path):
    if os.path.commonpath([os.path.realpath(path), os.path.realpath(ROOT)]) != os.path.realpath(ROOT):
        raise Failed("refusing to delete outside the Quran data")
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path)
    elif os.path.lexists(path):
        os.remove(path)


def remove(kind, args):
    if kind == "fonts":
        # pages.json first: without it the reader no longer counts the fonts as there
        for p in reversed(FONT_PARTS):
            drop(os.path.join(ROOT, "qcf", p))
    elif kind == "model":
        name = MODELS[args[0]][0]
        for suffix in ("", ".part", ".dl"):
            drop(os.path.join(ROOT, "tilawa", name + suffix))
    elif kind == "translation":
        drop(os.path.join(ROOT, f"tr-{int(args[0])}.json"))
    elif kind == "tafsir":
        drop(os.path.join(ROOT, "tafsir", str(int(args[0]))))
    elif kind == "audio":
        folder = reciter_dir(args[0])
        if len(args) > 1:
            s = surah_number(args[1])
            for suffix in (".json", ".mp3", ".mp3.dl"):
                drop(os.path.join(folder, f"{s:03d}{suffix}"))
        else:
            drop(folder)
        # folders left empty, up to audio/
        while folder != os.path.join(ROOT, "audio") and os.path.isdir(folder) and not os.listdir(folder):
            os.rmdir(folder)
            folder = os.path.dirname(folder)
    else:
        raise Failed("unknown kind")


def main(argv):
    cmd, args = argv[0], argv[1:]
    if cmd == "list":
        say(**inventory())
    elif cmd == "audio":
        audio(args[0], args[1:])
    elif cmd == "size":
        say(bytes=sum(f[pick(f)]["bytes"] for f in surah_list(args[0]).values()))
    elif cmd == "model":
        model(args[0])
    elif cmd == "tafsir":
        tafsir(args[0])
    elif cmd == "remove":
        remove(args[0], args[1:])
    else:
        raise Failed("unknown command")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Failed as e:
        print(e, file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, KeyError, IndexError) as e:
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
