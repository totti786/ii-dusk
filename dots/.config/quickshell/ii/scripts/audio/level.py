#!/usr/bin/env python3
"""Prints the loudness of one PipeWire/Pulse source, about 20 times a second, as a number from 0 to 1.

usage: level.py <source name>   (a sink's monitor is <sink name>.monitor)
Stops when its input closes or the source goes away.
"""
import array
import math
import subprocess
import sys

RATE = 8000
CHUNK = RATE // 20  # 50 ms

def main() -> int:
    if len(sys.argv) < 2:
        return 2
    cmd = ["parec", "-d", sys.argv[1], "--raw", "--format=s16le", f"--rate={RATE}", "--channels=1",
           "--latency-msec=50", "--client-name=ii-mixer-level", "--stream-name=level"]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        while True:
            data = proc.stdout.read(CHUNK * 2)
            if not data:
                return 1
            samples = array.array("h")
            samples.frombytes(data[: len(data) // 2 * 2])
            if not samples:
                continue
            peak = max(max(samples), -min(samples)) / 32768
            # A dB-ish curve so quiet speech still moves the bar.
            level = 0.0 if peak <= 0 else max(0.0, min(1.0, 1 + math.log10(peak) / 3))
            print(f"{level:.3f}", flush=True)
    except (BrokenPipeError, KeyboardInterrupt):
        return 0
    finally:
        proc.terminate()

if __name__ == "__main__":
    sys.exit(main())
