#!/usr/bin/env python3
"""Shared worker for the shell's local voices (Kokoro for English, Phonon for Arabic).

One engine object per daemon (see `Backend` below), one private Unix socket each, no network listener.
The worker owns everything that is the same for every voice: splitting a reply into pieces, trimming
each engine's padding and putting the pause back on purpose, one player for a whole streamed reply with
the next piece synthesised while the current one plays, level events for whatever shows a meter, and
cancelling on disconnect."""
import argparse
import json
import os
from pathlib import Path
import queue
import re
import socket
import socketserver
import subprocess
import threading
import time
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "ai"))  # aec: shared audio plumbing
import aec  # noqa: E402


def runtime_dir():
    return Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))


def segments(text, limit=150, head=70):
    """Keep the first clause short, so long replies do not delay first audio."""
    parts = []
    for sentence in re.split(r"(?<=[.!?;])\s+", text.strip()):
        while len(sentence) > limit:
            cut = sentence.rfind(" ", 35, limit)
            if cut < 0: cut = limit
            parts.append(sentence[:cut].strip())
            sentence = sentence[cut:].strip()
        if sentence: parts.append(sentence)
    # The first piece decides when audio starts, and synthesis time grows with its length.
    if parts and len(parts[0]) > head:
        first = parts[0]
        low = min(20, head - 8)
        cut = max(first.rfind(", ", low, head), first.rfind("; ", low, head), first.rfind(": ", low, head))
        cut = cut + 1 if cut >= 0 else first.rfind(" ", low, head)
        if cut > 0: parts[0:1] = [first[:cut].strip(), first[cut:].strip()]
    return parts


SILENCE = .008          # amplitude under which the start and end of a sentence count as silence
KEEP_MS = 12            # a sliver of the original edge is kept so nothing is clipped
FIRST_HEAD = 36           # characters in the first piece of a reply: first audio grows with it
DEFAULT_GAP_MS = 100    # the pause after a full sentence; clauses get half, a bare phrase a quarter


def trim_edges(np, samples, rate):
    """Kokoro pads every sentence with ~50 ms of silence in front and ~290 ms behind. Played back to
    back that is the long pause between sentences, so the padding is cut and the pause is put back
    on purpose (see gap_for)."""
    loud = np.flatnonzero(np.abs(samples) > SILENCE)
    if loud.size == 0:
        return samples[:0]
    keep = int(rate * KEEP_MS / 1000)
    return samples[max(0, loud[0] - keep): loud[-1] + keep + 1]


def gap_for(text, gap_ms):
    """Silence to play after this piece of speech, by how it ended."""
    tail = text.rstrip().rstrip("\"')]\u201d")
    if tail.endswith((".", "!", "?", "\u2026")):
        return gap_ms
    if tail.endswith((",", ";", ":", "\u2014", "-")):
        return gap_ms // 2
    return gap_ms // 4


class Backend:
    """What differs between voices: the model, the voices it has, how a piece of text becomes samples.

    `synth` returns (float32 samples, sample rate). `check` raises ValueError for a request this model
    cannot honour, before anything is locked or played. `trim` says whether the model pads each piece
    with silence that should be cut and replaced by the chosen pause."""
    name = "voice"
    label = "Local voice"
    default_voice = ""
    trim = True
    speed_range = (.5, 2.)

    def voices(self):
        return []

    def check(self, voice, speed):
        if voice not in self.voices():
            raise ValueError(f"{self.label}: voice \u201c{voice}\u201d is not available.")
        low, high = self.speed_range
        if not low <= speed <= high:
            raise ValueError(f"Speech speed must be between {low:g} and {high:g}.")

    def synth(self, text, voice, speed):
        raise NotImplementedError


class Engine:
    def __init__(self, backend, np):
        self.backend = backend
        self.np = np
        self.lock = threading.Lock()

    def speak(self, request, send, cancelled, feed=None):
        """Speak `request["text"]`, or with `feed` (a queue of sentences ending in None) a whole reply
        as it is written: one player for all of it, the next sentence synthesised while the current
        one plays, so there is no gap but the one chosen on purpose."""
        backend = self.backend
        text = request.get("text", "")
        voice = request.get("voice") or backend.default_voice
        try:
            speed = float(request.get("speed", 1.0))
        except (TypeError, ValueError):
            speed = 1.0
        try:
            gap_ms = max(0, min(600, int(request.get("gapMs", DEFAULT_GAP_MS))))
        except (TypeError, ValueError):
            gap_ms = DEFAULT_GAP_MS
        if feed is None and (not isinstance(text, str) or not text.strip() or len(text) > 4000):
            raise ValueError("Provide 1\u20134000 characters.")
        if not isinstance(voice, str):
            raise ValueError("Choose an installed voice.")
        backend.check(voice, speed)
        # The previous sentence's `done` goes out just before its lock is released, so a
        # sentence queued behind it can arrive first: wait a moment rather than refuse.
        if not self.lock.acquire(timeout=2.0):
            raise RuntimeError("The voice is still stopping its previous utterance. Try again.")
        started = time.monotonic()
        player = None
        chunks = queue.Queue(maxsize=3)
        slow = {"rtf": 0.0}
        producer = None
        try:
            def pieces():
                if feed is None:
                    yield from segments(text, head=FIRST_HEAD)
                    return
                spoken = 0
                while not cancelled.is_set():
                    try: item = feed.get(timeout=.1)
                    except queue.Empty: continue
                    if item is None: return
                    # Only the start of the reply is latency: its first piece is kept short.
                    yield from segments(item, head=FIRST_HEAD if spoken == 0 else 150)
                    spoken += len(item)
                    if spoken > 20000: return

            def produce():
                try:
                    for part in pieces():
                        if cancelled.is_set(): break
                        t0 = time.monotonic()
                        samples, rate = backend.synth(part, voice, speed)
                        took = time.monotonic() - t0
                        if backend.trim: samples = trim_edges(self.np, samples, rate)
                        if len(samples): slow["rtf"] = max(took / (len(samples) / rate), slow["rtf"] * .5)
                        pause = int(rate * gap_for(part, gap_ms) / 1000)
                        if pause: samples = self.np.concatenate([samples, self.np.zeros(pause, dtype=samples.dtype)])
                        if not len(samples): continue
                        while not cancelled.is_set():
                            try: chunks.put((samples, rate), timeout=.1); break
                            except queue.Full: pass
                except Exception as error:
                    while not cancelled.is_set():
                        try: chunks.put(error, timeout=.1); break
                        except queue.Full: pass
                finally:
                    while not cancelled.is_set():
                        try: chunks.put(None, timeout=.1); break
                        except queue.Full: pass
            producer = threading.Thread(target=produce, daemon=True)
            producer.start()
            first = True
            # A disconnect must stop playback immediately, even during inference.
            def stop_on_cancel():
                cancelled.wait()
                if player is not None and player.poll() is None:
                    player.terminate()
            threading.Thread(target=stop_on_cancel, daemon=True).start()
            while not cancelled.is_set():
                try: item = chunks.get(timeout=.1)
                except queue.Empty: continue
                if item is None: break
                if isinstance(item, Exception): raise item
                samples, rate = item
                if first and slow["rtf"] > .6 and not request.get("dryRun"):
                    # Synthesis is not far ahead of playback (a busy machine): starting now would
                    # stall between sentences, so wait briefly for the next piece to be ready.
                    deadline = time.monotonic() + min(3.0, 1.0 + slow["rtf"])
                    while chunks.qsize() < 1 and producer.is_alive() and not cancelled.is_set() and time.monotonic() < deadline:
                        time.sleep(.03)
                if first:
                    if not request.get("dryRun"):
                        player = subprocess.Popen(["pw-play", *aec.sink_args(), "--raw", "--format", "f32", "--rate", str(rate), "--channels", "1", "--latency", "40ms", "-"],
                                                  stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, bufsize=0)
                    send({"event": "phase", "phase": "speaking", "firstAudioMs": round((time.monotonic()-started)*1000), "backend": backend.name})
                    first = False
                frame_size = rate // 10
                for offset in range(0, len(samples), frame_size):
                    if cancelled.is_set(): break
                    frame = self.np.asarray(samples[offset:offset+frame_size], dtype="<f4")
                    if player is not None:
                        player.stdin.write(frame.tobytes())
                    level = min(1, float(self.np.sqrt(self.np.mean(frame*frame))) * 7)
                    send({"event": "level", "level": level})
            if player is not None:
                player.stdin.close()
                player.wait(timeout=10)
                if player.returncode and not cancelled.is_set(): raise RuntimeError("Local audio playback failed.")
            if not cancelled.is_set(): send({"event": "done", "isError": False, "text": f"Finished speaking with {backend.label}."})
        finally:
            cancelled.set()
            if player is not None and player.poll() is None:
                player.terminate()
                player.wait(timeout=3)
            # The bounded in-flight inference finishes before another request can use the model.
            if producer is not None: producer.join()
            self.lock.release()


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        cancelled = threading.Event()
        def send(event):
            try: self.request.sendall(json.dumps(event).encode() + b"\n")
            except OSError: cancelled.set()
        self.server.touch()
        try:
            self.request.settimeout(10)
            body = bytearray()
            while not body.endswith(b"\n"):
                chunk = self.request.recv(1)
                if not chunk: return
                body.extend(chunk)
                if len(body) > 24000: raise ValueError("Speech request too large.")
            request = json.loads(body)
            self.request.settimeout(None)
            if request.get("action") == "status":
                backend = self.server.engine.backend
                send({"backend": backend.name, "ready": True, "voices": backend.voices()})
                return
            feed = None
            if request.get("stream"):
                feed = queue.Queue()
                def reader():
                    # More sentences follow on the same connection; {"end": true} or a closed
                    # connection finishes the reply.
                    try:
                        with self.request.makefile("rb") as lines:
                            for line in lines:
                                message = json.loads(line)
                                if message.get("end"): break
                                piece = message.get("text")
                                if isinstance(piece, str) and piece.strip(): feed.put(piece)
                            else:
                                cancelled.set()
                    except (OSError, ValueError):
                        cancelled.set()
                    feed.put(None)
                threading.Thread(target=reader, daemon=True).start()
            else:
                def disconnected():
                    try: self.request.recv(1)
                    except OSError: pass
                    cancelled.set()
                threading.Thread(target=disconnected, daemon=True).start()
            if feed is None:
                self.server.engine.speak(request, send, cancelled)
            else:
                self.server.engine.speak(request, send, cancelled, feed)
        except Exception as error:
            send({"event": "error", "isError": True, "text": str(error)})
        finally:
            cancelled.set()
            self.server.touch()


class Server(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True
    def __init__(self, engine, path):
        self.engine = engine
        self.path = Path(path)
        self.active = 0
        self.last = time.monotonic()
        self._guard = threading.Lock()
        self.path.unlink(missing_ok=True)
        super().__init__(str(self.path), Handler)
        os.chmod(self.path, 0o600)

    def touch(self):
        self.last = time.monotonic()

    def serve_until_idle(self, idle_secs):
        """Serve until nothing has asked for speech for `idle_secs` (0 = forever): a model that is
        only needed now and then is not held in memory the rest of the day."""
        if idle_secs <= 0:
            self.serve_forever()
            return
        threading.Thread(target=self.serve_forever, daemon=True).start()
        while True:
            time.sleep(2)
            speaking = self.engine.lock.locked()
            if speaking: self.touch()
            elif time.monotonic() - self.last > idle_secs: break
        self.shutdown()


def run(backend, np, socket_name, idle_secs=0):
    aec.ensure()
    engine = Engine(backend, np)
    path = runtime_dir() / socket_name
    with Server(engine, path) as server:
        print(f"{backend.label} ready", flush=True)
        try:
            server.serve_until_idle(idle_secs)
        finally:
            path.unlink(missing_ok=True)
