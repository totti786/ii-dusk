#!/usr/bin/env python3
"""Warm local Kokoro (English) speech worker on a private Unix socket; no network listener."""
import os
from pathlib import Path
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # sibling modules, also when loaded by path
import voice_core  # noqa: E402
from voice_core import Backend, segments, trim_edges, gap_for, Server  # noqa: E402,F401  (re-exported)

ROOT = Path.home() / ".local/share/quickshell-ii/kokoro"
SOCKET = voice_core.runtime_dir() / "ii-companion-voice.sock"
PREFIXES = ("af_", "am_", "bf_", "bm_")


class Kokoro(Backend):
    name = "kokoro"
    label = "local Kokoro"
    default_voice = "af_heart"
    speed_range = (.5, 2.)

    def __init__(self):
        import numpy as np
        import onnxruntime as ort
        from kokoro_onnx import Kokoro as Model
        self.np = np
        options = ort.SessionOptions()
        options.intra_op_num_threads = 6
        options.inter_op_num_threads = 1
        options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        session = ort.InferenceSession(str(ROOT / "kokoro-v1.0.onnx"), sess_options=options,
                                       providers=["CPUExecutionProvider"])
        self.model = Model.from_session(session, str(ROOT / "voices-v1.0.bin"))
        self.model.create("Ready.", voice="af_heart", speed=1.05, lang="en-us")

    def voices(self):
        return [v for v in self.model.get_voices() if v.startswith(PREFIXES)]

    def check(self, voice, speed):
        if voice not in self.voices():
            raise ValueError("Choose an installed English Kokoro voice.")
        if not self.speed_range[0] <= speed <= self.speed_range[1]:
            raise ValueError("Speech speed must be between 0.5 and 2.")

    def synth(self, text, voice, speed):
        return self.model.create(text, voice=voice, speed=speed, lang="en-gb" if voice.startswith("b") else "en-us")


if __name__ == "__main__":
    backend = Kokoro()
    voice_core.run(backend, backend.np, "ii-companion-voice.sock")
