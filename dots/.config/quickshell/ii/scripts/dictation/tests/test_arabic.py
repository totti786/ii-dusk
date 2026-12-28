"""Arabic dictation's two scripts, with stand-ins for the clipboard, the compositor and the download."""
import gzip
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
SETUP = (HERE / "arabic_setup.py").read_text()


class InsertText(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.clip, self.log = self.dir / "clip", self.dir / "log"
        self.log.touch()
        self.shim("wl-paste", 'case "$*" in *--list-types*) cat "$T/types" 2>/dev/null ;; *) cat "$T/clip" ;; esac')
        self.shim("wl-copy", 'echo "copy $*" >>"$T/log"; [ "$1" = --clear ] && { : >"$T/clip"; exit; }; cat >"$T/clip"')
        self.shim("wtype", 'echo "keys $* with $(cat "$T/clip")" >>"$T/log"; exit ${WTYPE_FAILS:-0}')
        self.shim("hyprctl", 'printf \'{"class":"%s"}\' "$CLASS"')
        self.shim("sleep", "exit 0")

    def shim(self, name, body):
        path = self.dir / name
        path.write_text(f"#!/bin/bash\n{body}\n")
        path.chmod(0o755)

    def insert(self, text, app="firefox", **env):
        env = dict(os.environ, PATH=f"{self.dir}:{os.environ['PATH']}", T=str(self.dir), CLASS=app, XDG_RUNTIME_DIR=str(self.dir), **env)
        done = subprocess.run(["bash", str(HERE / "insert_text.sh"), text], env=env, timeout=20)
        self.assertEqual(list(self.dir.glob("ii-dictate.*")), [], "the saved clipboard was left behind")
        return done.returncode, self.log.read_text().splitlines()

    def offer(self, types, content):
        (self.dir / "types").write_text("\n".join(types) + "\n")
        self.clip.write_bytes(content)

    def test_pastes_and_puts_the_text_back(self):
        self.offer(["text/plain", "text/plain;charset=utf-8"], "ما كان\nهنا\n".encode())
        code, log = self.insert("مرحبا، كيف \"حالك\" $HOME؟")
        self.assertEqual(code, 0)
        self.assertIn("keys -M ctrl -k v -m ctrl with مرحبا، كيف \"حالك\" $HOME؟", log)
        self.assertEqual(self.clip.read_bytes(), "ما كان\nهنا\n".encode())

    def test_the_history_is_told_to_skip_both_copies(self):
        self.offer(["text/plain"], b"before")
        copies = [line for line in self.insert("نص")[1] if line.startswith("copy")]
        self.assertEqual(len(copies), 2)
        self.assertTrue(all("--sensitive" in line for line in copies))

    def test_terminals_paste_with_shift(self):
        for app in ("kitty", "foot", "org.wezfurlong.wezterm", "Alacritty"):
            self.log.write_text("")
            self.assertTrue(any(line.startswith("keys -M ctrl -M shift -k v") for line in self.insert("نص", app)[1]), app)

    def test_copied_files_and_pictures_come_back_as_such(self):
        for kind, content in (("text/uri-list", b"file:///a"), ("image/png", bytes(range(256)))):
            self.log.write_text("")
            self.offer(["text/plain", kind], content)
            self.assertEqual(self.insert("نص")[1][-1], f"copy --sensitive --type {kind}")
            self.assertEqual(self.clip.read_bytes(), content)

    def test_an_empty_clipboard_ends_empty(self):
        self.assertEqual(self.insert("نص")[1][-1], "copy --clear")

    def test_text_stays_copied_when_the_keys_fail(self):
        self.offer(["text/plain"], b"before")
        self.assertEqual(self.insert("نص", WTYPE_FAILS="1")[0], 4)
        self.assertEqual(self.clip.read_text(), "نص")

    def test_nothing_said_touches_nothing(self):
        self.assertEqual(self.insert(""), (0, []))


class Server(BaseHTTPRequestHandler):
    """Serves `files`, dropping the connection after `cut` bytes of each reply."""

    def do_GET(self):
        self.server.asked.append((self.path, self.headers.get("Range")))
        content = self.server.files.get(self.path.lstrip("/"))
        if content is None:
            self.send_error(404)
            return
        start = int(self.headers["Range"].split("=")[1].rstrip("-"))
        self.send_response(206)
        self.send_header("Content-Length", str(len(content) - start))
        self.end_headers()
        self.wfile.write(content[start:start + self.server.cut])
        self.close_connection = True

    def log_message(self, *args):
        pass


class Setup(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.scripts = self.home / "scripts"
        (self.scripts / "dictation").mkdir(parents=True)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Server)
        self.server.files, self.server.asked, self.server.cut = {}, [], 1 << 20
        threading.Thread(target=self.server.serve_forever, args=(0.05,), daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        text = SETUP
        for name in ("silero_vad.onnx", "ar.tzf"):
            packed = self.server.files[f"{name}.gz"] = gzip.compress(name.encode() * 100)
            line = next(row for row in SETUP.splitlines() if f'("{name}"' in row)
            text = text.replace(line.split('"')[3], hashlib.sha256(packed).hexdigest())
            text = text.replace(line.split(",")[1].strip(), str(len(packed)))
        self.script = self.scripts / "dictation/arabic_setup.py"
        self.script.write_text(text)
        self.helper(True)

    def helper(self, works):
        (self.scripts / "rust-helpers.sh").write_text(
            '[ "$1 $2" = "install ii-dictate" ] || exit 9\n'
            + ('f="$(dirname "$0")/dictation/ii-dictate"; echo x >"$f"; chmod +x "$f"\n' if works else "echo no cargo >&2; exit 1\n"))

    def run_it(self, command):
        env = {"HOME": str(self.home), "PATH": os.environ["PATH"], "II_TINYASR_URL": f"http://127.0.0.1:{self.server.server_port}/"}
        done = subprocess.run([sys.executable, "-I", str(self.script), command], env=env, capture_output=True, text=True, timeout=30)
        return done.returncode, json.loads(done.stdout) if done.stdout else None

    def test_gets_the_model_then_the_helper(self):
        before = self.run_it("status")[1]
        self.assertEqual((before["helper"], before["model"], before["bytes"], before["running"]), (False, False, 0, False))
        self.assertEqual(self.run_it("get")[0], 0)
        after = self.run_it("status")[1]
        self.assertEqual((after["helper"], after["model"], after["running"], after["failed"]), (True, True, False, ""))
        self.assertEqual(after["bytes"], after["total"])
        models = self.home / ".local/share/quickshell-ii/tinyasr"
        self.assertEqual(sorted(p.name for p in models.iterdir()), ["ar.tzf", "silero_vad.onnx"])
        self.assertEqual((models / "ar.tzf").read_bytes(), b"ar.tzf" * 100)

    def test_a_dropped_connection_goes_on_from_where_it_stopped(self):
        self.server.cut = 20
        self.assertEqual(self.run_it("get")[0], 0)
        self.assertTrue(self.run_it("status")[1]["model"])
        self.assertIn(("/ar.tzf.gz", "bytes=20-"), self.server.asked)

    def test_a_missing_file_is_not_asked_for_again(self):
        del self.server.files["ar.tzf.gz"]
        self.assertEqual(self.run_it("get")[0], 1)
        self.assertIn("404", self.run_it("status")[1]["failed"])
        self.assertEqual(sum(path == "/ar.tzf.gz" for path, _ in self.server.asked), 1)

    def test_a_damaged_download_is_never_installed(self):
        self.server.files["ar.tzf.gz"] = bytes(len(self.server.files["ar.tzf.gz"]))
        self.assertEqual(self.run_it("get")[0], 1)
        state = self.run_it("status")[1]
        self.assertFalse(state["model"])
        self.assertIn("damaged", state["failed"])

    def test_a_missing_helper_is_reported(self):
        self.helper(False)
        self.assertEqual(self.run_it("get")[0], 1)
        state = self.run_it("status")[1]
        self.assertEqual((state["model"], state["helper"], state["failed"]), (True, False, "no cargo"))


if __name__ == "__main__":
    unittest.main()
