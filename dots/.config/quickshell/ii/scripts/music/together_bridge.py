#!/usr/bin/env python3
"""Listen Together for the standalone Music app.

together.py speaks Metrolist's protocol and drives "a player". The app's player lives in QML, in
front of its own backend, so this stands in for it: the app sends what it is playing as JSON lines
on stdin, and what the room wants done comes back as JSON lines on stdout.

In:   {"cmd": "state", "current": track|null, "upcoming": [track], "paused", "loading", "idle",
       "position": seconds, "volume": 0..100, "error", "ack": seq of the last load obeyed}
      {"cmd": "together", "op": ..., "rid": n}     (as together.Room.command takes it)
Out:  {"event": "room", "room": {...}}, {"event": "reply", "rid": n, "reply": {...}}
      {"do": "load", "seq", "tracks"} | "pause" | "resume" | "seek" (seconds) | "speed" (value)
      | "volume" (value) | "queue" (tracks: what comes after the current song)
"""
import asyncio
import importlib.util
import json
import subprocess
import sys
import time
from pathlib import Path

# How long after telling the app to pause or play its reports are still the old state.
OBEY_SECONDS = 1.5


def load_together():
    spec = importlib.util.spec_from_file_location("together", Path(__file__).with_name("together.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def notify(title, body=""):
    try:
        subprocess.Popen(["notify-send", "-a", "Music", "-t", "2500", "--", title, body],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def write(message):
    sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
    sys.stdout.flush()


class Player:
    """What together.Room expects of a player, backed by the app's reports."""

    def __init__(self, emit=write, clock=time.monotonic):
        self.emit, self.clock = emit, clock
        self.queue, self.index = [], 0
        self.repeat, self.shuffle, self.dirty = "off", False, False
        self.volume, self.paused, self.loading = 100.0, True, False
        self.loaded_id, self.error = "", ""
        self.position, self.stamped = 0.0, clock()
        self.upcoming_known = []   # ids the app has after the current song
        self.room_ids = set()      # ids the room itself put in the app's queue
        self.seq, self.told = 0, -OBEY_SECONDS
        self.room = None

    # ── what the app reports ──
    async def report(self, state):
        current = state.get("current") or None
        self.volume = float(state.get("volume", self.volume))
        if int(state.get("ack", 0)) < self.seq:
            return  # it has not obeyed the last load yet, so this still describes the song before
        upcoming = list(state.get("upcoming") or [])
        self.queue = ([current] if current else []) + upcoming
        self.index = 0
        self.upcoming_known = [t.get("id") for t in upcoming]
        self.loading = bool(state.get("loading"))
        self.error = str(state.get("error") or "")
        self.loaded_id = "" if self.loading or not current else current.get("id", "")
        paused = bool(state.get("paused"))
        if paused != self.paused and self.clock() - self.told >= OBEY_SECONDS:
            # Nobody here asked for that, so a person pressed it: a guest who pauses stays paused.
            self.paused = paused
            pressed = True
        else:
            pressed = False
            if paused == self.paused:
                self.told = -OBEY_SECONDS
        self.position = max(0.0, float(state.get("position", 0.0)))
        self.stamped = self.clock()
        room = self.room
        if room is None or not room.guest or not room.target or self.loading:
            return
        if current and current.get("id") != room.target["track"]["id"]:
            await self.bring_back(current)
        elif pressed and not state.get("idle"):  # a song that ran out is not a person pausing
            await room.intercept({"cmd": "pause" if paused else "resume"})
            if not paused and not room.target["playing"]:
                self.send(["set_property", "pause", True])
            if self.paused == paused:
                self.told = -OBEY_SECONDS  # the app is already there: the next change is a person's too

    async def bring_back(self, current):
        """A guest is on another song: pass their pick to the host and return to the room's."""
        room, target = self.room, self.room.target
        duration = target["track"].get("duration") or 0
        if duration and room.wanted() >= duration - 3:
            return  # ours ran out a moment early; the host is about to move on too
        if current.get("id") not in self.room_ids:
            await room.intercept({"cmd": "play", "track": current})
        self.queue, self.index = [target["track"]], 0
        await self.play_index(0, paused=True)

    # ── what the room reads ──
    def current(self):
        return self.queue[self.index] if 0 <= self.index < len(self.queue) else None

    def position_now(self):
        running = not self.paused and not self.loading
        return self.position + (self.clock() - self.stamped if running else 0.0)

    # ── what the room does ──
    def send(self, command):
        if command[:2] == ["set_property", "pause"]:
            self.position, self.stamped = self.position_now(), self.clock()
            self.paused, self.told = bool(command[2]), self.clock()
            self.emit({"do": "pause" if command[2] else "resume"})
        elif command[:2] == ["set_property", "speed"]:
            self.emit({"do": "speed", "value": round(float(command[2]), 3)})
        elif command[:2] == ["set_property", "volume"]:
            self.emit({"do": "volume", "value": float(command[2])})

    def seek_to(self, seconds):
        self.position, self.stamped = max(0.0, seconds), self.clock()
        self.emit({"do": "seek", "seconds": round(self.position, 3)})

    async def play_index(self, index, paused=False):
        tracks = self.queue[index:]
        if not tracks:
            return
        self.seq += 1
        self.index, self.loading, self.loaded_id = index, True, ""
        self.upcoming_known = [t.get("id") for t in tracks[1:]]
        self.room_ids = {t.get("id") for t in tracks}
        self.paused, self.told = paused, self.clock()
        self.position, self.stamped = 0.0, self.clock()
        self.emit({"do": "load", "seq": self.seq, "tracks": tracks})
        if paused:
            self.emit({"do": "pause"})

    async def broadcast(self, with_queue=True):
        if with_queue and not self.loading:
            after = self.queue[self.index + 1:]
            ids = [t.get("id") for t in after]
            if ids != self.upcoming_known:
                self.upcoming_known = ids
                self.room_ids.update(ids)
                self.emit({"do": "queue", "tracks": after})
        if self.room is not None:
            self.emit({"event": "room", "room": self.room.public()})

    def save(self):
        pass  # the app keeps its own queue


async def serve(lines, player, room, emit=write):
    """Handle the app's lines until they end, then leave the room."""
    async for line in lines:
        try:
            message = json.loads(line)
            if message.get("cmd") == "state":
                await player.report(message)
            elif message.get("cmd") == "together":
                reply = await room.command(message)
                emit({"event": "reply", "rid": message.get("rid"), "reply": reply})
                emit({"event": "room", "room": room.public()})
        except Exception as error:  # one bad line must not end the room
            print(f"together bridge: {type(error).__name__}: {error}", file=sys.stderr, flush=True)
    if room.active:
        await room.leave()


async def stdin_lines():
    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader(limit=8 * 1024 * 1024)
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while True:
        line = await reader.readline()
        if not line:
            return
        yield line


async def main():
    together = load_together()
    data = Path.home() / ".local/share/music"  # where music.py keeps its own
    player = Player()
    # The same file as before, so the name, server and settings carry over.
    player.room = together.Room(player, data / "together.json", notify)
    write({"event": "room", "room": player.room.public()})
    await serve(stdin_lines(), player, player.room)


if __name__ == "__main__":
    asyncio.run(main())
