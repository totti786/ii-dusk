#!/usr/bin/env python3
"""Local Phonon (Arabic) speech worker on a private Unix socket, started on demand.

Phonon-40m-ar (gradium, CC BY-NC) through the `ptts` runtime: about 300 MB resident, loads in a few
seconds, synthesises ~7x faster than real time on this CPU. It has no speed control, so `speed` is
ignored. The worker exits after `--idle` seconds without a request; the next request starts it again.
"""
import argparse
import json
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import voice_core  # noqa: E402
from voice_core import Backend  # noqa: E402

MODEL = "hf://gradium/phonon-40m-ar"
SEED = 4242424242424242


def catalog_voices(lang="ar"):
    """[{name, description, gender, cached}] for the catalog voices of one language."""
    from tts_catalog import voices
    return voices(lang)


class Phonon(Backend):
    name = "phonon"
    label = "local Phonon"
    default_voice = "default"
    speed_range = (0., 10.)   # ignored

    def __init__(self):
        # The model and the voices are cached by `tts_setup.py get phonon`; never wait on the network.
        os.environ.setdefault("HF_HUB_OFFLINE", "1")
        import numpy as np
        import ptts
        self.np = np
        self.tts = ptts.TTS(MODEL, lang="ar", quant="q8", seed=SEED)
        self._names = ["default"] + [v["name"] for v in catalog_voices() if v["cached"]]
        self.tts.synth("مرحبا.")

    def voices(self):
        return self._names

    def check(self, voice, speed):
        if voice not in self._names:
            raise ValueError(f"The Arabic voice “{voice}” is not installed.")

    def synth(self, text, voice, speed):
        samples = self.np.asarray(self.tts.synth(text, voice=None if voice == "default" else voice, seed=SEED), dtype=self.np.float32)
        return samples, self.tts.sample_rate


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--idle", type=int, default=120, help="seconds without a request before exiting; 0 keeps it")
    args = parser.parse_args()
    backend = Phonon()
    voice_core.run(backend, backend.np, "ii-phonon-voice.sock", args.idle)
