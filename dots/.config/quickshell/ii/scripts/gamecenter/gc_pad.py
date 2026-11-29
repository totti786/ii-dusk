"""Game controllers through evdev, without python-evdev: reads /dev/input/event* directly.

Emits simple navigation events (up/down/left/right/a/b/x/y/start/select/lb/rb) so couch mode
can be driven from a pad. Needs read access to the event nodes (the `input` group).
"""

import fcntl
import os
import select
import struct
import threading
import time

EV_KEY, EV_ABS = 0x01, 0x03
EVENT = struct.Struct("llHHi")  # timeval (2 longs), type, code, value

BTN = {
    0x130: "a", 0x131: "b", 0x133: "x", 0x134: "y",  # BTN_SOUTH EAST NORTH WEST (Xbox layout)
    0x136: "lb", 0x137: "rb", 0x13a: "select", 0x13b: "start", 0x13c: "guide",
    0x220: "up", 0x221: "down", 0x222: "left", 0x223: "right",  # BTN_DPAD_*
}
ABS_X, ABS_Y, ABS_HAT0X, ABS_HAT0Y = 0x00, 0x01, 0x10, 0x11


def pads():
    """[(event path, name)] of joysticks/gamepads from /proc/bus/input/devices."""
    out = []
    try:
        with open("/proc/bus/input/devices") as f:
            blocks = f.read().split("\n\n")
    except OSError:
        return out
    for b in blocks:
        name = ""
        handlers = ""
        for line in b.splitlines():
            if line.startswith("N: Name="):
                name = line.split("=", 1)[1].strip().strip('"')
            elif line.startswith("H: Handlers="):
                handlers = line.split("=", 1)[1]
        if "js" not in handlers:
            continue
        ev = next((h for h in handlers.split() if h.startswith("event")), None)
        if ev:
            out.append(("/dev/input/" + ev, name))
    return out


def _abs_range(fd, code):
    """(min, max) of an absolute axis via EVIOCGABS; a signed 16-bit guess when that fails."""
    buf = bytearray(24)
    req = (2 << 30) | (24 << 16) | (ord("E") << 8) | (0x40 + code)
    try:
        fcntl.ioctl(fd, req, buf)
        _value, lo, hi = struct.unpack_from("iii", buf, 0)
        if hi > lo:
            return lo, hi
    except OSError:
        pass
    return -32768, 32767


class PadReader:
    def __init__(self, emit):
        self.emit = emit
        self.stop = threading.Event()
        self.thread = None

    def start(self):
        if self.thread and self.thread.is_alive():
            return
        self.stop.clear()
        self.thread = threading.Thread(target=self._loop, daemon=True)
        self.thread.start()

    def close(self):
        self.stop.set()

    def _loop(self):
        fds = {}
        axis_state = {}
        last_scan = 0
        repeat = {}  # axis -> (direction, next repeat time)
        ranges = {}
        while not self.stop.is_set():
            now = time.monotonic()
            if now - last_scan > 3:
                last_scan = now
                current = dict(pads())
                for path, name in current.items():
                    if path not in [p for p, _ in fds.values()]:
                        try:
                            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
                            fds[fd] = (path, name)
                            self.emit({"event": "pad", "kind": "connected", "name": name})
                        except OSError:
                            pass
                for fd, (path, name) in list(fds.items()):
                    if path not in current:
                        os.close(fd)
                        del fds[fd]
                        self.emit({"event": "pad", "kind": "disconnected", "name": name})
            if not fds:
                self.stop.wait(1.0)
                continue
            r, _, _ = select.select(list(fds.keys()), [], [], 0.05)
            for fd in r:
                try:
                    data = os.read(fd, EVENT.size * 64)
                except OSError:
                    os.close(fd)
                    fds.pop(fd, None)
                    continue
                for i in range(0, len(data) - EVENT.size + 1, EVENT.size):
                    _s, _us, typ, code, val = EVENT.unpack_from(data, i)
                    if typ == EV_KEY and code in BTN and val == 1:
                        self.emit({"event": "pad", "kind": "button", "button": BTN[code]})
                    elif typ == EV_ABS and code in (ABS_HAT0X, ABS_HAT0Y):
                        if val != 0:
                            d = ("left" if val < 0 else "right") if code == ABS_HAT0X else ("up" if val < 0 else "down")
                            self.emit({"event": "pad", "kind": "button", "button": d})
                    elif typ == EV_ABS and code in (ABS_X, ABS_Y):
                        # Sticks report 0..65535 or -32768..32767; treat past 60 % of the range as a press
                        axis_state[(fd, code)] = val
            # Stick directions with key-repeat
            now = time.monotonic()
            for (fd, code), val in list(axis_state.items()):
                lo, hi = ranges.get((fd, code)) or _abs_range(fd, code)
                ranges[(fd, code)] = (lo, hi)
                mid = (lo + hi) / 2.0
                half = max(1.0, (hi - lo) / 2.0)
                norm = (val - mid) / half
                if code == ABS_X:
                    d = "left" if norm < -0.6 else "right" if norm > 0.6 else None
                else:
                    d = "up" if norm < -0.6 else "down" if norm > 0.6 else None
                key = (fd, code)
                if d is None:
                    repeat.pop(key, None)
                    continue
                nxt = repeat.get(key)
                if nxt is None or nxt[0] != d:
                    self.emit({"event": "pad", "kind": "button", "button": d})
                    repeat[key] = (d, now + 0.4)
                elif now >= nxt[1]:
                    self.emit({"event": "pad", "kind": "button", "button": d})
                    repeat[key] = (d, now + 0.12)
        for fd in fds:
            try:
                os.close(fd)
            except OSError:
                pass
