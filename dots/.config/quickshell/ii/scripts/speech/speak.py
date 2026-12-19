#!/usr/bin/env python3
"""The shell's text-to-speech router: one script for everything that speaks (read aloud, the voice orb,
notifications, IPC, agents), not tied to any one part of the shell.

    speak.py                  one request on stdin  {"text": ..., plus the options below}
    speak.py --stream         a first line of options, then {"text": ...} lines as a reply is written,
                              then {"end": true}; one connection and one player for the whole reply
    speak.py status           JSON: which engines can speak right now

It reads `speech.*` from the shell's config.json and lets the caller override any option per request:
  speed, gapMs, englishVoice, arabicEngine ("phonon" | "edge" | "off"), arabicVoice, edgeVoice, cloud.

Where a piece of text goes, by its script:
  English / Latin   -> Kokoro, local                     (Edge when Kokoro is missing and the cloud is allowed)
  Arabic            -> Phonon, local, by default         (Edge when chosen, or when Phonon is missing and allowed)
  anything else     -> Edge, cloud, only when allowed    (nothing local speaks it)
Edge sends the text to Microsoft, so it is used only when `cloud` is true (the setting, and the AI policy
"remote allowed"); with it off the text never leaves the machine.
"""
import array
import json
import math
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "ai"))
import aec  # noqa: E402

CONFIG = Path.home() / ".config/illogical-impulse/config.json"
LEGACY = Path.home() / ".config/illogical-impulse/companion-voice.json"
DEFAULTS = {"speed": 1.25, "gapMs": 50, "englishVoice": "af_heart", "arabicEngine": "phonon",
            "arabicVoice": "default", "edgeVoice": "en-US-EmmaMultilingualNeural", "cloud": True}
ARABIC = re.compile(r"[؀-ۿݐ-ݿࢠ-ࣿﭐ-﷿ﹰ-﻿]")
LATIN = re.compile(r"[A-Za-zÀ-ɏ]")
OTHER = re.compile(r"[Ѐ-ԯ֐-׿ऀ-෿぀-ヿ㐀-鿿가-힯]")
VOICE_NAME = re.compile(r"[A-Za-z0-9_+\-]{1,40}")


def runtime_dir():
    return Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))


SOCKETS = {"kokoro": "ii-companion-voice.sock", "phonon": "ii-phonon-voice.sock"}
MISSING = {"kokoro": "The English voice (Kokoro) is not installed. Download it in Settings > Speech.",
           "phonon": "The Arabic voice (Phonon) is not installed. Download it in Settings > Speech."}


def run(argv, *, data=None, timeout=15):
    result = subprocess.run(argv, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, check=False)
    if result.returncode:
        raise RuntimeError((result.stderr or result.stdout).decode(errors="replace")[:1000] or f"{argv[0]} exited {result.returncode}")
    return result.stdout


# ── settings ────────────────────────────────────────────────────────────────────

def speech_settings():
    """`speech.*` from config.json over the defaults, with the old companion-voice.json filling in for a
    config that has no `speech` section yet."""
    found = dict(DEFAULTS)
    try:
        legacy = json.loads(LEGACY.read_text())
        if isinstance(legacy, dict):
            found.update({k: legacy[k] for k in ("speed", "edgeVoice") if k in legacy})
            if "voice" in legacy: found["englishVoice"] = legacy["voice"]
    except (OSError, ValueError):
        pass
    try:
        config = json.loads(CONFIG.read_text())
        section = config.get("speech", {}) if isinstance(config, dict) else {}
        if isinstance(section, dict):
            found.update({k: section[k] for k in DEFAULTS if k in section})
            found["cloud"] = bool(found.get("cloud", True)) and int(config.get("policies", {}).get("ai", 1)) == 1
    except (OSError, ValueError, TypeError, AttributeError):
        pass
    return found


def merged(options):
    settings = speech_settings()
    for key in DEFAULTS:
        if options.get(key) is not None:
            settings[key] = options[key]
    if os.environ.get("II_LOCAL_ONLY") == "1":
        settings["cloud"] = False
    return settings


def speech_speed(options, settings, rate=175):
    """The Kokoro speed: the setting, scaled by the tool's words-per-minute when one is given."""
    try:
        base = float(options.get("speed", settings["speed"]))
    except (TypeError, ValueError):
        base = 1.05
    return min(2, max(.5, rate / 175 * base))


def script_of(text):
    """"ar", "other" (a script only the cloud voice speaks) or "latin"."""
    arabic = len(ARABIC.findall(text))
    latin = len(LATIN.findall(text))
    other = len(OTHER.findall(text))
    if arabic and arabic >= latin and arabic >= other: return "ar"
    if other and other > latin: return "other"
    return "latin"


def edge_binary():
    base = Path(os.environ.get("ILLOGICAL_IMPULSE_VIRTUAL_ENV") or Path.home() / ".local/state/quickshell/.venv")
    binary = base / "bin/edge-tts"
    return str(binary) if binary.is_file() else shutil.which("edge-tts")


def edge_usable(settings):
    return bool(settings.get("cloud")) and bool(edge_binary())


def choose(text, settings):
    """("kokoro" | "phonon" | "edge", reason-if-unavailable). The engine for this text, before checking
    that it is actually installed."""
    kind = script_of(text)
    if kind == "latin":
        return "kokoro"
    if kind == "ar":
        engine = settings.get("arabicEngine", "phonon")
        if engine == "off":
            raise RuntimeError("Arabic speech is turned off in Settings > Speech.")
        return "edge" if engine == "edge" else "phonon"
    return "edge"


# ── engines ─────────────────────────────────────────────────────────────────────

def connect_voice(engine, wait=15.0):
    """Connect to a warm local voice, starting its daemon first when it is not up (the models are held
    only while needed). Raises OSError when it stays away."""
    path = str(runtime_dir() / SOCKETS[engine])
    deadline = time.monotonic() + wait
    started = False
    while True:
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(30)
        try:
            client.connect(path)
            return client
        except OSError:
            client.close()
            if not started:
                subprocess.Popen(["bash", str(HERE / "daemons.sh"), f"start-{engine}"], stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, start_new_session=True)
                started = True
            elif time.monotonic() >= deadline:
                raise
            time.sleep(.25)


def installed(engine):
    if engine == "kokoro":
        return all((Path.home() / ".local/share/quickshell-ii/kokoro" / name).is_file() for name in ("kokoro-v1.0.onnx", "voices-v1.0.bin"))
    if engine == "phonon":
        return any(Path.home().joinpath(".cache/huggingface/hub/models--gradium--phonon-40m-ar/snapshots").glob("*/model.q8.gguf"))
    return False


def voice_request(engine, options, settings, extra):
    if engine == "kokoro":
        voice = options.get("voice") or settings["englishVoice"]
        request = {"voice": voice, "speed": speech_speed(options, settings, extra.get("rate", 175))}
    else:
        voice = options.get("arabicVoice") or settings["arabicVoice"]
        request = {"voice": voice}
    gap = options.get("gapMs", settings.get("gapMs"))
    if gap is not None:
        request["gapMs"] = gap
    return request


def speak_edge(arguments, settings, progress=None):
    if not settings.get("cloud"):
        raise RuntimeError("Remote speech is off, so this text is not sent to Edge TTS and no local voice can say it.")
    text = arguments.get("text", "")
    if not isinstance(text, str) or not text.strip() or len(text) > 4000:
        raise ValueError("Speech requires 1–4000 characters.")
    voice = arguments.get("voice", settings["edgeVoice"])
    if not isinstance(voice, str) or not re.fullmatch(r"[A-Za-z0-9_+\-]{1,40}", voice):
        raise ValueError("Invalid Edge TTS voice.")
    rate = int(arguments.get("rate", 175))
    if not 80 <= rate <= 350:
        raise ValueError("Speech rate must be between 80 and 350.")
    edge = edge_binary()
    if not edge:
        raise RuntimeError("Edge TTS is not installed.")
    # Text goes over stdin, never a shell command; the private temporary audio is removed.
    with tempfile.TemporaryDirectory(prefix="ii-speech-") as directory:
        path = str(Path(directory) / "speech.mp3")
        percent = round((rate / 175 - 1) * 100)
        run([edge, "--file", "-", "--voice", voice, f"--rate={percent:+d}%", "--write-media", path], data=text.encode(), timeout=60)
        if progress is None:
            run(["mpv", "--no-config", "--no-video", "--really-quiet", *aec.mpv_args(), path], timeout=360)
        else:
            pcm = run(["ffmpeg", "-v", "error", "-i", path, "-f", "s16le", "-ac", "1", "-ar", "16000", "-"], timeout=15)
            levels = []
            for offset in range(0, len(pcm) - 1, 3200):
                samples = array.array("h", pcm[offset:offset + 3200])
                if sys.byteorder != "little": samples.byteswap()
                rms = math.sqrt(sum(v * v for v in samples) / max(1, len(samples))) / 32768
                levels.append(min(1, rms * 7))
            player = subprocess.Popen(["mpv", "--no-config", "--no-video", "--really-quiet", *aec.mpv_args(), path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            progress({"event": "phase", "phase": "speaking", "backend": "edge"})
            started = time.monotonic()
            try:
                while player.poll() is None:
                    elapsed = time.monotonic() - started
                    if elapsed > 360: raise RuntimeError("Speech playback timed out.")
                    index = int(max(0, elapsed - .15) * 10)
                    progress({"event": "level", "level": levels[index] if index < len(levels) else 0})
                    time.sleep(.1)
            finally:
                if player.poll() is None: player.terminate()
    return {"text": "Finished speaking with Edge.", "isError": False}


def speak(arguments, progress=None):
    """Speak `arguments["text"]` once, on whichever engine fits its script."""
    text = arguments.get("text", "")
    if not isinstance(text, str) or not text.strip() or len(text) > 4000:
        raise ValueError("Speech requires 1–4000 characters.")
    voice = arguments.get("voice")
    if voice is not None and (not isinstance(voice, str) or not VOICE_NAME.fullmatch(voice)):
        raise ValueError("Invalid speech voice.")
    rate = int(arguments.get("rate", 175))
    if not 80 <= rate <= 350:
        raise ValueError("Speech rate must be between 80 and 350.")
    backend = arguments.get("backend")
    if backend is not None and backend not in ("kokoro", "edge", "phonon"):
        raise ValueError("Unknown speech backend.")
    settings = merged(arguments)
    if backend == "edge" or (voice and voice.endswith("Neural")):
        engine = "edge"
    else:
        engine = backend or choose(text, settings)
    if engine == "edge":
        edge_args = dict(arguments)
        if not voice or not voice.endswith("Neural"):
            edge_args["voice"] = settings["edgeVoice"]
        return speak_edge(edge_args, settings, progress)
    request = {"text": text, **voice_request(engine, arguments, settings, {"rate": rate})}
    if arguments.get("dryRun"): request["dryRun"] = True      # synthesise and meter, play nothing (tests)
    try:
        client = connect_voice(engine)
    except OSError as error:
        if edge_usable(settings):
            return speak_edge({**arguments, "voice": settings["edgeVoice"]}, settings, progress)
        raise RuntimeError(MISSING[engine]) from error
    done = None
    with client:
        client.sendall(json.dumps(request).encode() + b"\n")
        with client.makefile("r") as stream:
            for line in stream:
                event = json.loads(line)
                if event.get("isError"):
                    raise RuntimeError(event.get("text", "Local speech failed."))
                if progress: progress(event)
                if event.get("event") == "done":
                    done = event
                    break
    if done is None:
        raise RuntimeError("The voice disconnected before playback completed.")
    return {"text": done.get("text", "Finished speaking."), "isError": False}


def speak_stream(emit):
    """A whole spoken reply on one local voice connection. stdin: a first line of options, then
    {"text": ...} lines as the answer is written, then {"end": true}. One player and one connection for
    the reply, so sentences run together. The engine is picked from the first text, so a reply stays in
    one voice; text only the cloud voice can say is collected and spoken once at the end."""
    options = json.loads(sys.stdin.readline() or "{}")
    settings = merged(options)
    lines = []
    client = None
    engine = None
    failure = []
    done = threading.Event()

    def listen(stream):
        try:
            for line in stream:
                event = json.loads(line)
                if event.get("isError"):
                    failure.append(event.get("text", "Local speech failed."))
                    break
                emit(event)
                if event.get("event") == "done":
                    break
        except (OSError, ValueError) as error:
            failure.append(str(error))
        finally:
            done.set()

    while True:
        line = sys.stdin.readline()
        if not line:
            break
        message = json.loads(line)
        if message.get("end"):
            break
        text = message.get("text")
        if not isinstance(text, str) or not text.strip():
            continue
        if client is None and not lines:
            engine = choose(text, settings)
            if engine != "edge":
                try:
                    client = connect_voice(engine)
                except OSError as error:
                    if not edge_usable(settings):
                        raise RuntimeError(MISSING[engine]) from error
                    engine = "edge"
            if engine == "edge":
                lines.append(text)           # collected: the cloud voice wants the whole reply
                continue
            client.settimeout(None)
            client.sendall(json.dumps({"stream": True, **voice_request(engine, options, settings, {})}).encode() + b"\n")
            threading.Thread(target=listen, args=(client.makefile("r"),), daemon=True).start()
        if client is not None:
            client.sendall(json.dumps({"text": text}).encode() + b"\n")
        else:
            lines.append(text)
    if client is not None:
        try:
            client.sendall(b'{"end": true}\n')
        except OSError:
            pass
        done.wait(120)
        client.close()
        if failure:
            raise RuntimeError(failure[0])
        return {"text": f"Finished speaking with local {engine}.", "isError": False}
    if lines:
        return speak_edge({"text": " ".join(lines)[:4000], "voice": settings["edgeVoice"]}, settings, emit)
    return {"text": "Nothing to speak.", "isError": False}


def status():
    settings = speech_settings()
    return {"kokoro": installed("kokoro"), "phonon": installed("phonon"), "edge": bool(edge_binary()),
            "cloud": settings["cloud"]}


if __name__ == "__main__":
    import signal
    # Read-aloud uses a process group so Stop also terminates mpv and edge-tts.
    os.setpgrp()
    signal.signal(signal.SIGTERM, lambda *_: (signal.signal(signal.SIGTERM, signal.SIG_IGN), os.killpg(os.getpgrp(), signal.SIGTERM), sys.exit(0)))
    try:
        if len(sys.argv) > 1 and sys.argv[1] == "status":
            print(json.dumps(status()))
        elif len(sys.argv) > 1 and sys.argv[1] == "--stream":
            print(json.dumps(speak_stream(lambda event: print(json.dumps(event), flush=True))), flush=True)
        else:
            print(json.dumps(speak(json.loads(sys.stdin.readline()), lambda event: print(json.dumps(event), flush=True))), flush=True)
    except Exception as error:
        print(json.dumps({"isError": True, "text": str(error)}))
        sys.exit(1)
