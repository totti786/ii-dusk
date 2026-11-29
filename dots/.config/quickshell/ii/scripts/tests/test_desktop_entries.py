#!/usr/bin/env python3
"""The launchers shipped in dots/.local: they exist, and claim only what they can open."""
import os
import re
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DOTS = os.path.normpath(os.path.join(HERE, *[os.pardir] * 5))
APPS = os.path.join(DOTS, ".local/share/applications")
GLOBS = "/usr/share/mime/globs2"
sys.dont_write_bytecode = True


def entries():
    for name in sorted(os.listdir(APPS)):
        with open(os.path.join(APPS, name), encoding="utf-8") as f:
            yield name, f.read()


# The installed shell has these tests too, but not the repo's dots/ around them
IN_REPO = os.path.basename(DOTS) == "dots"


@unittest.skipUnless(IN_REPO, "needs the repository")
class DesktopEntries(unittest.TestCase):
    def test_every_exec_is_a_shipped_launcher(self):
        for name, text in entries():
            for command in re.findall(r"(?m)^Exec=(\S+)", text):
                self.assertTrue(os.access(os.path.join(DOTS, ".local/bin", command), os.X_OK), "%s: %s" % (name, command))

    @unittest.skipUnless(os.path.isfile(GLOBS), "needs shared-mime-info")
    def test_audio_player_claims_only_what_it_scans(self):
        with open(os.path.join(HERE, os.pardir, "media/library_index.py"), encoding="utf-8") as f:
            source = f.read()
        accepted = set()
        for line in re.findall(r"(?m)^(?:AUDIO|PLAYLIST)_SUFFIXES = .*$", source):
            accepted.update(re.findall(r'"(\.\w+)"', line))
        globs = {}
        with open(GLOBS, encoding="utf-8") as f:
            for line in f:
                if not line.startswith("#"):
                    _weight, mime, glob = line.strip().split(":")[:3]
                    globs.setdefault(mime, []).append(glob.lower())
        claimed = re.search(r"(?m)^MimeType=(.*)$", dict(entries())["ii-audio-player.desktop"]).group(1)
        for mime in filter(None, claimed.split(";")):
            self.assertTrue(any(g[1:] in accepted for g in globs.get(mime, [])), mime)


@unittest.skipUnless(IN_REPO and os.path.isfile("/bin/sh"), "needs the repository and sh")
class FilesLauncher(unittest.TestCase):
    def opened(self, argument):
        with tempfile.TemporaryDirectory() as d:
            stub = os.path.join(d, "qs")
            with open(stub, "w", encoding="utf-8") as f:
                # the launcher silences qs, so the stub leaves what it was asked to open in a file
                f.write('#!/bin/sh\nfor a; do last=$a; done\nprintf %s "$last" > "$0.opened"\n')
            os.chmod(stub, 0o755)
            env = dict(os.environ, PATH=d + os.pathsep + os.environ.get("PATH", ""))
            subprocess.run([os.path.join(DOTS, ".local/bin/ii-files"), argument], env=env, check=True)
            with open(stub + ".opened", "rb") as f:
                return f.read()

    def test_file_uris_are_decoded_whole(self):
        self.assertEqual(self.opened("file:///home/u/%D9%85%D9%84%D9%81%20%231%25"), "/home/u/\u0645\u0644\u0641 #1%".encode())
        self.assertEqual(self.opened("file://localhost/tmp/a%3Fb"), b"/tmp/a?b")

    def test_plain_paths_pass_through(self):
        self.assertEqual(self.opened("/tmp/100%25 done"), b"/tmp/100%25 done")


if __name__ == "__main__":
    unittest.main()
