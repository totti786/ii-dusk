"""Downloads that share a file name must not touch each other, run with the real yt-dlp and
aria2c against a local server."""
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

YTDL = Path(__file__).resolve().parents[1] / "ytdl" / "ytdl.py"
PAGES = {}
CUT = set()  # paths that drop the connection halfway, once


class Server(http.server.ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        pass  # the cut downloads reset their connections


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.answer(body=False)

    def do_GET(self):
        self.answer(body=True)

    def answer(self, body):
        data = PAGES.get(self.path)
        if data is None:
            self.send_error(404)
            return
        start, end = 0, len(data) - 1
        wanted = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if wanted:
            start = int(wanted.group(1))
            end = int(wanted.group(2)) if wanted.group(2) else end
        self.send_response(206 if wanted else 200)
        self.send_header("Content-Type", "video/mp4" if self.path.endswith(".mp4") else "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if wanted:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        if not body:
            return
        chunk = data[start:end + 1]
        if self.path in CUT:
            chunk = chunk[:len(chunk) // 2]
            self.close_connection = True
        try:
            self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass


def video(path, seconds):
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"color=size=64x64:duration={seconds}",
                    "-c:v", "mpeg4", str(path)], check=True)
    return path.read_bytes()


def duration(path):
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                           capture_output=True, text=True)
    return round(float(probe.stdout or 0))


@unittest.skipUnless(all(shutil.which(t) for t in ("yt-dlp", "aria2c", "ffmpeg", "ffprobe")), "download tools missing")
class SharedNameTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = Server(("127.0.0.1", 0), Handler)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.server.server_port}"
        with tempfile.TemporaryDirectory() as tmp:
            PAGES["/a/clip.mp4"] = video(Path(tmp) / "a.mp4", 1)
            PAGES["/b/clip.mp4"] = video(Path(tmp) / "b.mp4", 3)
        PAGES["/data.bin"] = os.urandom(3 * 1024 * 1024)

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.folder = self.home / "Downloads"
        self.folder.mkdir()
        config = self.home / ".config" / "ytdl"
        config.mkdir(parents=True)
        (config / "config.json").write_text(json.dumps({"dir": str(self.folder), "cookies_browser": "", "notify": False}))
        CUT.clear()

    def tearDown(self):
        self.tmp.cleanup()

    def ytdl(self, *args):
        env = {"HOME": str(self.home), "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "no_proxy": "*"}
        run = subprocess.run([sys.executable, str(YTDL), *args], capture_output=True, text=True, env=env, timeout=60)
        return json.loads(run.stdout)

    def wait(self, job_id):
        deadline = time.time() + 60
        while time.time() < deadline:
            job = next(j for j in self.ytdl("list")["jobs"] if j["id"] == job_id)
            if job["status"] not in ("queued", "running", "processing"):
                return job
            time.sleep(0.2)
        self.fail("the job did not finish")

    def download(self, path, *args):
        return self.wait(self.ytdl("start", self.base + path, *args)["job"]["id"])

    def finished(self, job):
        self.assertEqual(job["status"], "done", job["error"])
        return Path(job["file"])

    def test_smaller_file_of_the_same_name_is_not_built_upon(self):
        (self.folder / "data.bin").write_bytes(b"mine" * 100)
        made = self.finished(self.download("/data.bin", "--kind", "file"))
        self.assertEqual(made.read_bytes(), PAGES["/data.bin"])
        self.assertEqual((self.folder / "data.bin").read_bytes(), b"mine" * 100)

    def test_larger_file_of_the_same_name_is_not_taken_for_the_download(self):
        old = b"x" * (4 * 1024 * 1024)
        (self.folder / "data.bin").write_bytes(old)
        made = self.finished(self.download("/data.bin", "--kind", "file"))
        self.assertEqual(made.read_bytes(), PAGES["/data.bin"])
        self.assertEqual((self.folder / "data.bin").read_bytes(), old)

    def test_the_same_file_again_is_not_copied(self):
        first = self.finished(self.download("/data.bin", "--kind", "file"))
        second = self.finished(self.download("/data.bin", "--kind", "file"))
        self.assertEqual(first, second)
        self.assertEqual([p.name for p in self.folder.iterdir()], ["data.bin"])

    def test_two_videos_of_one_title_are_both_kept(self):
        first = self.finished(self.download("/a/clip.mp4"))
        second = self.finished(self.download("/b/clip.mp4"))
        self.assertNotEqual(first, second)
        self.assertEqual((duration(first), duration(second)), (1, 3))

    def test_the_same_video_again_is_not_downloaded_twice(self):
        first = self.finished(self.download("/a/clip.mp4"))
        second = self.finished(self.download("/a/clip.mp4"))
        self.assertEqual(first, second)
        self.assertEqual([p.name for p in self.folder.iterdir()], [first.name])

    def test_a_cut_download_resumes_on_retry_and_leaves_nothing_behind(self):
        CUT.add("/data.bin")
        job = self.download("/data.bin", "--kind", "file")
        self.assertEqual(job["status"], "error")
        self.assertFalse((self.folder / "data.bin").exists())
        CUT.clear()
        self.ytdl("retry", job["id"])
        self.assertEqual(self.finished(self.wait(job["id"])).read_bytes(), PAGES["/data.bin"])
        self.assertEqual([p.name for p in self.folder.iterdir()], ["data.bin"])

    def test_removing_a_failed_download_deletes_its_partial_file(self):
        CUT.add("/data.bin")
        job = self.download("/data.bin", "--kind", "file")
        self.assertEqual(job["status"], "error")
        self.ytdl("remove", job["id"])
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_a_job_named_by_another_app_lands_under_that_name(self):
        made = self.finished(self.download("/a/clip.mp4", "--name", "Show S01E02", "--tag", "anime:1|2"))
        self.assertEqual(made.parent, self.folder)
        self.assertEqual(made.stem, "Show S01E02")


if __name__ == "__main__":
    unittest.main()
