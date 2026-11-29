#!/usr/bin/env python3
"""Games downloads against a local server that drops, stalls and ignores ranges, and the
game fixes looked up for a launch."""
import http.server
import os
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "gamecenter"))
import gc_components as CO  # noqa: E402
import gc_umudb as UDB  # noqa: E402

BODY = os.urandom(600 * 1024)


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    # What each request in turn does: "drop", "stall", "ignore-range", else serve properly
    plan = []
    ranges = []


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        srv = self.server
        mode = srv.plan.pop(0) if srv.plan else "ok"
        asked = self.headers.get("Range")
        srv.ranges.append(asked)
        start = int(asked[6:-1]) if asked and mode != "ignore-range" else 0
        if start >= len(BODY):
            self.send_error(416)
            return
        self.send_response(206 if start else 200)
        self.send_header("Content-Length", str(len(BODY) - start))
        self.end_headers()
        try:
            if mode in ("drop", "stall"):
                self.wfile.write(BODY[start:start + 300 * 1024])
                self.wfile.flush()
                if mode == "stall":
                    time.sleep(2)
            elif mode == "empty":
                pass
            else:
                self.wfile.write(BODY[start:])
        except OSError:
            pass


class Download(unittest.TestCase):
    def setUp(self):
        self.srv = Server(("127.0.0.1", 0), Handler)
        self.srv.plan, self.srv.ranges = [], []
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "file.part")
        self.url = "http://127.0.0.1:%d/file" % self.srv.server_address[1]
        self.addCleanup(self.dir.cleanup)
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)

    def fetch(self, plan, cancelled=lambda: False):
        self.srv.plan = list(plan)
        with mock.patch.object(CO.time, "sleep"), mock.patch.object(CO, "STALL_SECONDS", 0.5):
            CO.download(self.url, self.path, "file", lambda *_a: None, cancelled)
        with open(self.path, "rb") as f:
            return f.read()

    def test_a_dropped_connection_resumes_where_it_was(self):
        self.assertTrue(self.fetch(["drop"]) == BODY)
        self.assertEqual(self.srv.ranges, [None, "bytes=%d-" % (300 * 1024)])

    def test_a_stalled_connection_is_replaced(self):
        self.assertTrue(self.fetch(["stall"]) == BODY)
        self.assertEqual(len(self.srv.ranges), 2)

    def test_a_server_without_ranges_starts_over(self):
        with open(self.path, "wb") as f:
            f.write(b"x" * 1000)
        self.assertTrue(self.fetch(["ignore-range"]) == BODY)

    def test_a_partial_file_that_is_too_long_is_replaced(self):
        with open(self.path, "wb") as f:
            f.write(b"x" * (len(BODY) + 5))
        self.assertTrue(self.fetch([]) == BODY)

    def test_gives_up_when_nothing_arrives(self):
        with self.assertRaisesRegex(RuntimeError, "Download failed"):
            self.fetch(["empty"] * 20)
        self.assertEqual(len(self.srv.ranges), CO.RETRIES + 1)

    def test_cancel(self):
        with self.assertRaisesRegex(RuntimeError, "Cancelled"):
            self.fetch([], cancelled=lambda: True)


CSV = """TITLE,STORE,CODENAME,UMU_ID,COMMON ACRONYM (Optional),NOTE (Optional),EXE_STRINGS (Optional)
Borderlands 3,egs,Catnip,umu-397540,bl3,,
Age of Wonders,gog,1207658883,umu-61500,aow,,
Two Names,none,none,umu-one,,,
Two Names,egs,Other,umu-two,,,
"""


class GameFixes(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        patch = mock.patch.object(UDB.C, "CACHE_DIR", d.name)
        patch.start()
        self.addCleanup(patch.stop)
        with open(UDB.cache_path(), "w") as f:
            f.write(CSV)

    def test_store_games_match_by_their_store_id(self):
        self.assertEqual(UDB.game_id({"source": "epic", "appName": "catnip"}), "umu-397540")
        self.assertEqual(UDB.game_id({"source": "gog", "id": "gog:1207658883"}), "umu-61500")
        self.assertEqual(UDB.game_id({"source": "amazon", "id": "amazon:1207658883"}), UDB.NONE)

    def test_added_games_match_by_exact_title(self):
        self.assertEqual(UDB.game_id({"source": "windows", "title": "BORDERLANDS 3"}), "umu-397540")
        self.assertEqual(UDB.game_id({"source": "windows", "title": "Borderlands"}), UDB.NONE)
        self.assertEqual(UDB.game_id({"source": "windows", "title": "Two Names"}), UDB.NONE)
        self.assertEqual(UDB.game_id({"source": "windows", "title": ""}), UDB.NONE)

    def test_off_and_own_id(self):
        game = {"source": "windows", "title": "Borderlands 3"}
        self.assertEqual(UDB.game_id(dict(game, options={"umuFixes": "off"})), UDB.NONE)
        self.assertEqual(UDB.game_id(dict(game, umuId="umu-1")), "umu-1")


if __name__ == "__main__":
    unittest.main()
