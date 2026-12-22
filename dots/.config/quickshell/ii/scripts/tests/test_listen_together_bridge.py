"""together_bridge.py: the app's player standing in for the one together.py drives."""
import asyncio
import importlib.util
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location(
    "together_bridge", Path(__file__).resolve().parents[1] / "music" / "together_bridge.py")
bridge = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(bridge)
together = bridge.load_together()

A, B, C, MINE = "aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc", "mmmmmmmmmmm"


def track(vid):
    return {"id": vid, "title": vid, "artist": "Someone", "album": "", "duration": 200, "art": ""}


def state(current=A, upcoming=(), paused=False, loading=False, position=10.0, ack=0, idle=False):
    return {"cmd": "state", "current": track(current) if current else None,
            "upcoming": [track(i) for i in upcoming], "paused": paused, "loading": loading,
            "position": position, "volume": 80, "error": "", "ack": ack, "idle": idle}


class Base(unittest.TestCase):
    def setUp(self):
        self.now, self.out, self.sent = 100.0, [], []
        self.player = bridge.Player(self.out.append, lambda: self.now)
        self.room = together.Room(self.player, Path("/nonexistent/together.json"), lambda *_: None)
        self.player.room = self.room

        async def send(kind, **values):
            self.sent.append((kind, values))

        self.room.send = send

    def run_(self, coroutine):
        return asyncio.run(coroutine)

    def report(self, **values):
        self.run_(self.player.report(state(**values)))

    def done(self):
        return [m.get("do") for m in self.out if "do" in m]


class Reports(Base):
    def test_what_the_app_plays_is_what_the_room_reads(self):
        self.report(upcoming=(B, C), position=30.0)
        self.assertEqual(self.player.current()["id"], A)
        self.assertEqual([t["id"] for t in self.player.queue[1:]], [B, C])
        self.assertEqual(self.player.loaded_id, A)
        self.now += 2
        self.assertAlmostEqual(self.player.position_now(), 32.0)

    def test_a_loading_song_is_not_loaded_yet(self):
        self.report(loading=True)
        self.assertEqual((self.player.loading, self.player.loaded_id), (True, ""))

    def test_reports_from_before_a_load_are_ignored(self):
        self.report(current=A)
        self.player.queue = [track(B)]
        self.run_(self.player.play_index(0, paused=True))
        self.assertEqual(self.done(), ["load", "pause"])
        self.report(current=A)  # the app has not got to it yet
        self.assertEqual((self.player.current()["id"], self.player.loading), (B, True))
        self.report(current=B, paused=True, ack=1)
        self.assertEqual((self.player.loaded_id, self.player.loading), (B, False))

    def test_the_queue_is_only_sent_back_when_the_room_changed_it(self):
        self.report(upcoming=(B,))
        self.run_(self.player.broadcast(True))
        self.assertNotIn("queue", self.done())
        self.player.queue = [track(A), track(C)]
        self.run_(self.player.broadcast(True))
        self.assertIn("queue", self.done())


class Guest(Base):
    def setUp(self):
        super().setUp()
        self.room.status, self.room.role = "in", "guest"
        self.room.target = {"track": track(A), "playing": True, "position": 10.0, "at": 0}
        self.player.room_ids = {A, B}
        self.report(current=A, upcoming=(B,))

    def test_a_pause_pressed_here_stays(self):
        self.report(paused=True)
        self.assertTrue(self.room.held)
        self.report(paused=False)
        self.assertFalse(self.room.held)

    def test_the_rooms_own_pause_is_not_a_person(self):
        self.player.send(["set_property", "pause", True])
        self.report(paused=False)  # not obeyed yet
        self.report(paused=True)
        self.assertFalse(self.room.held)

    def test_a_song_running_out_is_not_a_pause(self):
        self.report(paused=True, idle=True)
        self.assertFalse(self.room.held)

    def test_playing_while_the_host_is_paused_is_undone(self):
        self.room.target["playing"] = False
        self.player.send(["set_property", "pause", True])
        self.report(paused=True)
        self.now += 5
        self.out.clear()
        self.report(paused=False)
        self.assertEqual(self.done()[-1], "pause")

    def test_picking_a_song_suggests_it_and_returns_to_the_rooms(self):
        self.report(current=MINE)
        self.assertEqual([(k, v["track_info"]["id"]) for k, v in self.sent], [("suggest_track", MINE)])
        load = next(m for m in self.out if m.get("do") == "load")
        self.assertEqual([t["id"] for t in load["tracks"]], [A])

    def test_skipping_ahead_returns_without_suggesting(self):
        self.report(current=B)
        self.assertEqual(self.sent, [])
        self.assertIn("load", self.done())

    def test_running_out_early_waits_for_the_host(self):
        self.room.target.update(playing=False, position=199.0)
        self.report(current=B, paused=True)
        self.assertNotIn("load", self.done())


class Lines(Base):
    def test_commands_are_answered_and_a_bad_line_is_survived(self):
        async def lines():
            yield b"not json\n"
            yield b'{"cmd": "together", "op": "join", "name": "Bo", "code": "", "rid": 3}\n'

        self.run_(bridge.serve(lines(), self.player, self.room, self.out.append))
        reply = next(m for m in self.out if m.get("event") == "reply")
        self.assertEqual((reply["rid"], reply["reply"]["ok"]), (3, False))


if __name__ == "__main__":
    unittest.main()
