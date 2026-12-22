#!/usr/bin/env python3
"""speech-dispatcher's `generic` output module calls this once per utterance: the text on stdin, the
speech-dispatcher rate (-100..100) as the only argument. It speaks through the shell's own voices
(speak.py), so Orca and everything else on speech-dispatcher sounds like the rest of the shell.
Killing this process stops the audio: the voice daemon cancels when the connection closes."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import speak  # noqa: E402


def main():
    text = " ".join(sys.stdin.read().split())
    if not text:
        return 0
    try:
        rate = max(-100, min(100, int(float(sys.argv[1])))) if len(sys.argv) > 1 else 0
    except ValueError:
        rate = 0
    base = float(speak.speech_settings().get("speed") or 1.0)
    request = {"text": text[:4000], "speed": min(2.0, base * 2 ** (rate / 50)), "cloud": False}
    try:
        speak.speak(request)
    except Exception as error:  # nothing local can speak it: say so on stderr, never go to the cloud
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
