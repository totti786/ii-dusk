#!/usr/bin/env python3
"""The detached launcher: when a game counts as started, what umu's setup lines mean, and which
runs are reported as failed."""
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "gamecenter"))
import gc_run as R  # noqa: E402
import gc_shell as SH  # noqa: E402

# From a real first launch with umu-launcher 1.4.4
FIRST_RUN = """INFO: umu-launcher version 1.4.4 (3.14.10)
CRITICAL: steamrt4 validation failed
CRITICAL: Could not find steamrt4_platform_* in '/home/u/.local/share/umu/steamrt4'
INFO: Setting up Unified Launcher for Windows Games on Linux...
INFO: Downloading steamrt4 (4.0.20261110.268882), please wait..."""
VERIFYING = """INFO: SteamLinuxRuntime_4.tar.xz: SHA256 is OK
INFO: Verifying integrity of steamrt4_platform_4.0.20261110.268882..."""
READY = """INFO: steamrt4_platform_4.0.20261110.268882: mtree is OK
INFO: Using steamrt4 (latest)
ProtonFixes[741678] INFO: Running checks"""


class RuntimeStage(unittest.TestCase):
    def test_a_first_run_downloads_then_finishes(self):
        busy = R.runtime_busy(FIRST_RUN, False)
        self.assertTrue(busy)
        busy = R.runtime_busy(VERIFYING, busy)
        self.assertTrue(busy)
        self.assertFalse(R.runtime_busy(READY, busy))

    def test_a_later_run_is_not_busy(self):
        self.assertFalse(R.runtime_busy("INFO: steamrt4 is up to date\nProton: x", False))
        self.assertTrue(R.runtime_busy("", True))


class GameProcess(unittest.TestCase):
    def test_names_come_from_the_command_and_the_game(self):
        argv = ["gamemoderun", "umu-run", "/g/My Game/Game.exe", "-x"]
        self.assertEqual(R.exe_names({}, argv), {"game.exe"})
        self.assertEqual(R.exe_names({"exe": "notepad"}, ["wine", "notepad"]), {"notepad.exe"})

    def test_only_wine_processes_count(self):
        names = {"game.exe"}
        self.assertTrue(R.is_game_process("Z:\\g\\My Game\\Game.exe", names))
        self.assertTrue(R.is_game_process("C:\\games\\GAME.EXE", names))
        self.assertFalse(R.is_game_process("/g/My Game/Game.exe", names))  # a launcher in front
        self.assertFalse(R.is_game_process("c:\\windows\\system32\\umu.exe", names))

    def test_family_follows_children_into_new_sessions(self):
        # (pid, parent, session): umu's container starts a session of its own
        procs = [(10, 1, 10), (11, 10, 10), (20, 11, 20), (30, 20, 30), (40, 1, 40), (12, 1, 10)]
        self.assertEqual(R.family(10, procs), {10, 11, 12, 20, 30})

    def test_session_alive_sees_a_real_session(self):
        p = subprocess.Popen(["sleep", "5"], start_new_session=True)
        try:
            for _ in range(50):
                if R.session_alive(p.pid):
                    break
                time.sleep(0.02)
            self.assertTrue(R.session_alive(p.pid))
        finally:
            p.kill()
            p.wait()
        self.assertFalse(R.session_alive(p.pid))


class Failure(unittest.TestCase):
    def test_never_started(self):
        self.assertEqual(R.failure(0, None, 300, 1, False), {"error": "Exited with code 1 after 300 s. See the log."})
        self.assertEqual(R.failure(0, None, 2, 0, False), {"error": "Closed after 2 s. See the log."})
        self.assertIsNone(R.failure(0, None, 600, 0, False))

    def test_closed_right_away_counts_from_when_the_game_appeared(self):
        self.assertEqual(R.failure(0, 200, 205, 0, False), {"error": "Closed after 5 s. See the log.", "quick": 5})
        self.assertIsNone(R.failure(0, 200, 260, 1, False))

    def test_a_stop_asked_for_is_not_a_failure(self):
        self.assertIsNone(R.failure(0, None, 2, -15, True))
        self.assertIsNone(R.failure(0, 1, 2, -15, True))


class WindowOpen(unittest.TestCase):
    def proc(self, *commands):
        root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, root)
        for pid, argv in enumerate(commands, 100):
            os.mkdir(os.path.join(root, str(pid)))
            with open(os.path.join(root, str(pid), "cmdline"), "wb") as f:
                f.write(b"".join(a.encode() + b"\0" for a in argv))
        return root

    def test_the_window_is_found(self):
        self.assertTrue(SH.window_open(self.proc(["qs", "-p", "/x/ii/apps/gamecenter.qml"])))

    def test_a_message_to_it_is_not_it(self):
        self.assertFalse(SH.window_open(self.proc(
            ["qs", "-p", "/x/ii/apps/gamecenter.qml", "ipc", "call", "gamecenter", "reload"], ["qs", "-c", "ii"])))


if __name__ == "__main__":
    unittest.main()
