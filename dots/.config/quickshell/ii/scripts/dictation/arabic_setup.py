#!/usr/bin/env python3
"""What Arabic dictation needs, and the one step that gets it.

  arabic_setup.py status   JSON: {"helper", "model", "bytes", "total", "running", "failed"}
  arabic_setup.py get      download the model, then install the helper

The helper is ii-dictate (rust-helpers.sh). The model is TinyASR's Arabic one with the Silero voice
detector, GPL-3.0, from one fixed revision on Hugging Face. A cut-off download goes on from where it
stopped, now or the next time. A file is checked against its hash and unpacked beside its final name,
so half of one is never mistaken for a model.
"""
import gzip
import hashlib
import http.client
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
HELPER = SCRIPTS / "dictation/ii-dictate"
MODELS = Path.home() / ".local/share/quickshell-ii/tinyasr"
STATE = Path.home() / ".local/state/quickshell/user/dictation"
LOCK, FAILED = STATE / "arabic.lock", STATE / "arabic.failed"
REVISION = "7a22af6ecb5b28aab96afb92be6b528b079a4d7d"
BASE = os.environ.get("II_TINYASR_URL", f"https://huggingface.co/TelegramMessenger/TinyASR/resolve/{REVISION}/models/")
FILES = [("silero_vad.onnx", 1_936_861, "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
         ("ar.tzf", 31_288_180, "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3")]


def part(name):
    return MODELS / f"{name}.gz.part"


def have_model():
    return all((MODELS / name).is_file() for name, _, _ in FILES)


def running():
    try:
        os.kill(int(LOCK.read_text()), 0)
        return True
    except (OSError, ValueError):
        return False


def status():
    got = sum(size if (MODELS / name).is_file() else part(name).stat().st_size if part(name).is_file() else 0
              for name, size, _ in FILES)
    return {"helper": os.access(HELPER, os.X_OK), "model": have_model(), "bytes": got,
            "total": sum(size for _, size, _ in FILES), "running": running(),
            "failed": FAILED.read_text() if FAILED.is_file() else ""}


def fetch(url, path, size):
    stalled = 0
    while (have := path.stat().st_size if path.is_file() else 0) < size:
        if stalled == 5:
            raise OSError("The connection keeps dropping. Download again to go on from here.")
        if stalled:
            time.sleep(stalled)
        request = urllib.request.Request(url, headers={"User-Agent": "ii-shell", "Range": f"bytes={have}-"})
        try:
            with urllib.request.urlopen(request, timeout=30) as reply:
                with open(path, "ab" if reply.status == 206 else "wb") as out:
                    shutil.copyfileobj(reply, out, 1 << 16)
        except urllib.error.HTTPError as error:
            if error.code < 500 and error.code != 429:
                raise
        except (OSError, http.client.HTTPException):
            pass
        stalled = 0 if path.is_file() and path.stat().st_size > have else stalled + 1


def get_model():
    MODELS.mkdir(parents=True, exist_ok=True)
    for name, size, digest in FILES:
        if (MODELS / name).is_file():
            continue
        packed, unpacked = part(name), MODELS / f"{name}.part"
        fetch(f"{BASE}{name}.gz", packed, size)
        with open(packed, "rb") as got:
            if hashlib.file_digest(got, "sha256").hexdigest() != digest:
                packed.unlink()
                raise OSError(f"{name} arrived damaged")
        with gzip.open(packed) as source, open(unpacked, "wb") as out:
            shutil.copyfileobj(source, out, 1 << 20)
        os.replace(unpacked, MODELS / name)
        packed.unlink()


def get_helper():
    if os.access(HELPER, os.X_OK):
        return
    done = subprocess.run(["bash", str(SCRIPTS / "rust-helpers.sh"), "install", "ii-dictate"],
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=1200)
    if done.returncode or not os.access(HELPER, os.X_OK):
        lines = [line for line in done.stderr.splitlines() if line.strip()]
        raise OSError(lines[-1] if lines else "the ii-dictate helper could not be installed")


def get():
    STATE.mkdir(parents=True, exist_ok=True)
    if running():
        return 0
    LOCK.write_text(str(os.getpid()))
    try:
        FAILED.unlink(missing_ok=True)
        get_model()
        get_helper()
        return 0
    except (OSError, EOFError, subprocess.SubprocessError) as error:
        FAILED.write_text(str(error))
        return 1
    finally:
        LOCK.unlink(missing_ok=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["status"]:
        print(json.dumps(status()))
    elif sys.argv[1:] == ["get"]:
        sys.exit(get())
    else:
        sys.exit(__doc__)
