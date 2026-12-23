#!/usr/bin/env python3
"""What the shell needs to speak aloud, and the one-step ways to get what is missing.

  tts_setup.py status          JSON: engines found, their voices, downloads in progress
  tts_setup.py get kokoro      download the English voice model (354 MB)
  tts_setup.py get phonon      download the Arabic voice model and its catalog voices (~75 MB)

The Phonon model comes from our copy on GitHub, so it needs no Hugging Face account; its voices are
open on Hugging Face. Gradium's model is CC BY-NC 4.0.

Downloads go to `<name>.part` (Kokoro) or the Hugging Face cache (Phonon) and are only used once
complete, so a cut-off one is never mistaken for a model. `status` reports progress.
"""
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import tts_catalog  # noqa: E402

HOME = Path.home()
KOKORO_DIR = HOME / ".local/share/quickshell-ii/kokoro"
STATE = HOME / ".local/state/quickshell/user/speech-setup"
KOKORO = [(KOKORO_DIR / "kokoro-v1.0.onnx", "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx", 325_532_387),
          (KOKORO_DIR / "voices-v1.0.bin", "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin", 28_214_398)]
PHONON_REPOS = ["models--gradium--phonon-40m-ar", "models--gradium--phonon-voices"]
PHONON_TOTAL = 75_000_000
GATED = "https://huggingface.co/gradium/phonon-40m-ar"
PHONON_REVISION = "ca178996b704fe683460e475b7bdc4e409381382"
PHONON_MIRROR = "https://github.com/totti786/ii-dusk/releases/download/model-phonon-40m-ar-ca178996/"
PHONON_FILES = [("config.json", "45fde111d1b399b00ff73436b11b00cf0f7a9ee72d3ed5964ee5968eb16ec22c"),
                ("tokenizer.json", "971bee545fecee3bdd96d542117c1bccab7bb2951684763d40b5beb450732845"),
                ("default-voice.safetensors", "5e7ab363c3cc115106192eaa89e54e4f4be3a9d2e3f74036d8e7edf8cf50e452"),
                ("model.q8.gguf", "116cf5247d91a9183950552a6f82ecfcbbec6ee1d2b10c4afce3bc9cfaa91385")]


def venv_python():
    base = Path(os.environ.get("ILLOGICAL_IMPULSE_VIRTUAL_ENV") or HOME / ".local/state/quickshell/.venv")
    return str(base / "bin/python")


def hf_token():
    return bool(os.environ.get("HF_TOKEN")) or (HOME / ".cache/huggingface/token").is_file()


def phonon_model():
    return any((tts_catalog.cache_root() / PHONON_REPOS[0] / "snapshots").glob("*/model.q8.gguf"))


def phonon_bytes():
    total = 0
    for repo in PHONON_REPOS:
        blobs = tts_catalog.cache_root() / repo / "blobs"
        if blobs.is_dir():
            total += sum(p.stat().st_size for p in blobs.iterdir() if p.is_file())
    return total


def kokoro_bytes():
    return sum(p.with_name(p.name + ".part").stat().st_size for p, _, _ in KOKORO if p.with_name(p.name + ".part").exists())


def running(kind):
    lock = STATE / f"{kind}.lock"
    if not lock.exists():
        return False
    try:
        os.kill(int(lock.read_text() or 0), 0)
        return True
    except (OSError, ValueError):
        return False


def status():
    voices = tts_catalog.voices("ar")
    failed = {kind: (STATE / f"{kind}.failed").read_text() for kind in ("kokoro", "phonon") if (STATE / f"{kind}.failed").exists()}
    return {
        "kokoro": all(p.is_file() for p, _, _ in KOKORO),
        "phononRuntime": importlib.util.find_spec("ptts") is not None,
        "phonon": phonon_model(),
        "phononVoices": voices,
        "phononVoicesReady": bool(voices) and all(v["cached"] for v in voices),
        "edge": bool(shutil.which("edge-tts") or (Path(venv_python()).parent / "edge-tts").is_file()),
        "downloading": {kind: {"bytes": b, "total": t} for kind, b, t in
                        (("kokoro", kokoro_bytes(), sum(t for _, _, t in KOKORO)), ("phonon", phonon_bytes(), PHONON_TOTAL))
                        if running(kind)},
        "failed": failed,
    }


def download(url, part):
    request = urllib.request.Request(url, headers={"User-Agent": "ii-shell"})
    with urllib.request.urlopen(request, timeout=30) as reply, open(part, "wb") as out:
        shutil.copyfileobj(reply, out, 1 << 20)


def get_kokoro():
    for path, url, _ in KOKORO:
        if path.is_file():
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        part = path.with_name(path.name + ".part")
        download(url, part)
        os.replace(part, path)


def fetch_phonon_mirror():
    """The Arabic model from our release, laid out as the Hugging Face cache keeps it."""
    repo = tts_catalog.cache_root() / PHONON_REPOS[0]
    blobs, shot = repo / "blobs", repo / "snapshots" / PHONON_REVISION
    blobs.mkdir(parents=True, exist_ok=True)
    for name, digest in PHONON_FILES:
        blob = blobs / digest
        if blob.is_file():
            continue
        part = blobs / f"{digest}.part"
        download(PHONON_MIRROR + name, part)
        with open(part, "rb") as got:
            if hashlib.file_digest(got, "sha256").hexdigest() != digest:
                part.unlink()
                raise OSError(f"{name} arrived damaged")
        os.replace(part, blob)
    # Linked once everything is here: the model's presence is what counts as installed.
    shot.mkdir(parents=True, exist_ok=True)
    for name, digest in PHONON_FILES:
        link = shot / name
        if not link.exists():
            link.unlink(missing_ok=True)
            link.symlink_to(f"../../blobs/{digest}")
    (repo / "refs").mkdir(exist_ok=True)
    (repo / "refs/main").write_text(PHONON_REVISION)


def get_phonon():
    if importlib.util.find_spec("ptts") is None:
        subprocess.run(["uv", "pip", "install", "--python", venv_python(), "ptts==0.10.0"], check=True, timeout=600)
    if not phonon_model():
        try:
            fetch_phonon_mirror()
        except OSError as error:
            if not hf_token():
                raise RuntimeError(f"Could not download the Arabic model ({error}). Another way: run uvx hf auth login, "
                                   f"accept the terms at {GATED}, then download again.") from error
    # Hugging Face asks for a sign-in even about files already here, so the model loads offline.
    # The voices are open: online again for those, and naming one brings the catalog with it.
    code = ("import os, sys, ptts\n"
            "if sys.argv[2]: os.environ['HF_HUB_OFFLINE'] = '1'\n"
            "t = ptts.TTS('hf://gradium/phonon-40m-ar', lang='ar', quant='q8')\n"
            "t.synth('.')\n"
            "os.environ.pop('HF_HUB_OFFLINE', None)\n"
            "t.synth('.', voice='Tala')\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import tts_catalog\n"
            "for v in tts_catalog.voices('ar'): t.synth('.', voice=v['name'])\n")
    env = dict(os.environ, HF_HUB_DISABLE_XET="1")   # Xet stalls on slow links; plain downloads resume
    done = subprocess.run([venv_python(), "-I", "-c", code, str(HERE), "1" if phonon_model() else ""], env=env, capture_output=True, text=True, timeout=1800)
    if done.returncode:
        text = (done.stderr or done.stdout).strip().splitlines()
        raise RuntimeError(text[-1] if text else "The download failed.")


def get(kind):
    STATE.mkdir(parents=True, exist_ok=True)
    if running(kind):
        return 0
    (STATE / f"{kind}.lock").write_text(str(os.getpid()))
    try:
        (STATE / f"{kind}.failed").unlink(missing_ok=True)
        get_kokoro() if kind == "kokoro" else get_phonon()
        return 0
    except Exception as error:
        (STATE / f"{kind}.failed").write_text(str(error))
        return 1
    finally:
        (STATE / f"{kind}.lock").unlink(missing_ok=True)


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "status"
    if command == "status":
        print(json.dumps(status()))
        return 0
    if command == "get" and len(sys.argv) > 2 and sys.argv[2] in ("kokoro", "phonon"):
        return get(sys.argv[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
