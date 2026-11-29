"""The standalone apps are started through command strings (Hyprland runs them with a shell).

A file or folder name must arrive in the app unchanged and never be read as shell syntax:
upstream put the raw path into the string, so a space broke the launch and `$(...)` ran.
Runs the real functions from GlobalStates.qml against stand-ins for `qs` and `hyprctl`.
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[2]
# Any JavaScript runtime will do; both take the program as one argument
JS = next(([exe, flag] for exe, flag in (("node", "-e"), ("deno", "eval")) if shutil.which(exe)), None)

QS_STUB = """#!/bin/sh
case "$*" in *" ipc "*) exit 1;; esac
printf '%s\\n%s\\n%s\\n' "$II_FILEMANAGER_INITIAL_PATH_URI" "$II_GALLERY_INITIAL_PATH_URI" "$II_GALLERY_INITIAL_TAB" > "$HOME/started"
"""

# Hyprland hands the command, minus the window rules, to /bin/sh
HYPRCTL_STUB = r"""#!/usr/bin/env python3
import os, re, subprocess, sys
m = re.match(r'hl\.dsp\.exec_cmd\("(.*)"\)$', sys.argv[2], re.S)
if not m or '"' in m.group(1):
    sys.exit(1)
subprocess.run(["sh", "-c", re.sub(r"^\[[^\]]*\] ", "", m.group(1))], cwd=os.environ["HOME"])
print("ok")
"""

NASTY = [
    "/home/u/Pictures",
    "/home/u/My Photos",
    "/home/u/x$(touch INJECTED)",
    "/home/u/y`touch INJECTED`",
    "/home/u/a\"; touch INJECTED; \"",
    "/home/u/b'; touch INJECTED; '",
    "/home/u/c\\\"); os.execute(\"touch INJECTED",
    "/home/u/صور (1) & more!*~;|<>#%20",
]


def qml_function(source: str, name: str) -> str:
    """The function as plain JavaScript: QML only adds type annotations to the signature."""
    start = source.index(f"function {name}(")
    brace = source.index("{", source.index(")", start))
    depth, i = 0, brace
    while True:
        depth += {"{": 1, "}": -1}.get(source[i], 0)
        if depth == 0:
            break
        i += 1
    signature = re.sub(r":\s*(string|bool|var|int)\b", "", source[start:brace])
    return signature + source[brace:i + 1]


@unittest.skipUnless(JS, "no JavaScript runtime")
class LaunchQuotingTest(unittest.TestCase):
    def launch(self, floating: bool, env_name: str, value: str) -> tuple[list[str], bool]:
        source = (ROOT / "GlobalStates.qml").read_text(encoding="utf-8")
        js = "const root = {};\n"
        for name in ("_launchArg", "_appLaunchScript"):
            js += f"root.{name} = {qml_function(source, name)};\n"
        js += ("console.log(root._appLaunchScript(%s + root._launchArg(%s), %s, '[float]'));"
               % (json.dumps(env_name + "="), json.dumps(value), "true" if floating else "false"))
        script = subprocess.run([*JS, js], capture_output=True, text=True, check=True).stdout.rstrip("\n")
        with tempfile.TemporaryDirectory() as home:
            bin_dir = Path(home, "bin")
            bin_dir.mkdir()
            for stub, body in (("qs", QS_STUB), ("hyprctl", HYPRCTL_STUB)):
                Path(bin_dir, stub).write_text(body, encoding="utf-8")
                Path(bin_dir, stub).chmod(0o755)
            subprocess.run(["bash", "-c", 'ENTRY="$1"; ' + script, "--", "/e/app.qml"], cwd=home, timeout=20,
                           env={"HOME": home, "PATH": f"{bin_dir}:/usr/bin:/bin"})
            started = Path(home, "started")
            for _ in range(100):
                if started.exists() and started.read_text().count("\n") == 3:
                    break
                time.sleep(0.02)
            self.assertTrue(started.exists(), f"nothing was started for {value!r}")
            return started.read_text(encoding="utf-8").split("\n"), Path(home, "INJECTED").exists()

    def test_names_arrive_unchanged_and_run_nothing(self):
        for floating in (True, False):
            for value in NASTY:
                with self.subTest(floating=floating, value=value):
                    lines, injected = self.launch(floating, "II_FILEMANAGER_INITIAL_PATH_URI", value)
                    self.assertFalse(injected, "part of the name ran as a command")
                    self.assertEqual(unquote(lines[0]), value)

    def test_launchers_pass_values_only_through_the_encoder(self):
        source = (ROOT / "GlobalStates.qml").read_text(encoding="utf-8")
        for name in ("openGalleryApp", "openStandaloneFileManagerApp"):
            body = qml_function(source, name)
            self.assertIn("root._appLaunchScript(", body)
            env = re.search(r"const env = (.*);", body).group(1)
            self.assertEqual(len(re.findall(r"\bclean\w+", env)), len(re.findall(r"root\._launchArg\(clean\w+\)", env)))

    def test_gallery_receives_the_file_it_was_started_with(self):
        source = (ROOT / "GlobalStates.qml").read_text(encoding="utf-8")
        self.assertIn("II_GALLERY_INITIAL_PATH_URI=", qml_function(source, "openGalleryApp"))
        self.assertIn("II_GALLERY_INITIAL_PATH_URI", (ROOT / "apps/gallery.qml").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
