"""Every file manager shortcut comes through two functions in GlobalStates.qml.

While the standalone app is switched on they hand over to it: a running app is told the folder
and brought forward, otherwise it is started. Super+E closes a running app. Runs the real
functions against stand-ins for `qs` and `hyprctl`.
"""
import json
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from urllib.parse import unquote

# The tests run both as files from this folder and as modules from the repository
sys.path.insert(0, str(Path(__file__).parent))
from test_app_launch_quoting import HYPRCTL_STUB, JS, ROOT, qml_function

QS_STUB = """#!/bin/sh
case "$*" in
  *" ipc "*) all="$*"; echo "ipc ${all##*ipc call }" >> "$HOME/calls"; [ -e "$HOME/running" ];;
  *) echo "start $II_FILEMANAGER_INITIAL_PATH_URI" >> "$HOME/calls";;
esac
"""
FOCUS_STUB = HYPRCTL_STUB.replace(
    "m = re.match(",
    "if 'dsp.focus' in sys.argv[2]:\n    open(os.environ['HOME'] + '/calls', 'a').write('focus\\n')\n    sys.exit(0)\nm = re.match(", 1)

FUNCTIONS = ("openFileManagerApp", "openStandaloneFileManagerApp", "toggleStandaloneFileManagerApp",
             "closeStandaloneFileManagerApp", "_launchArg", "_appLaunchScript")


@unittest.skipUnless(JS, "no JavaScript runtime")
class EntryPointTest(unittest.TestCase):
    def run_function(self, call: str, enabled: bool = True, running: bool = False, floating: bool = False):
        """The window state the function left behind, and what it asked of the system."""
        source = (ROOT / "GlobalStates.qml").read_text(encoding="utf-8")
        js = ("const root = {fileManagerPath: '', fileManagerRequest: 0, fileManagerOpen: false};\n"
              f"const Config = {{options: {{fileManagerApp: {{enable: {json.dumps(enabled)}, openFloating: {json.dumps(floating)}}}}}}};\n"
              "const commands = [];\n"
              "const Quickshell = {shellPath: p => '/shell/' + p, execDetached: c => commands.push(c)};\n")
        for name in FUNCTIONS:
            js += f"root.{name} = {qml_function(source, name)};\n"
        js += f"root.{call};\nconsole.log(JSON.stringify({{root, commands}}));"
        out = json.loads(subprocess.run([*JS, js], capture_output=True, text=True, check=True).stdout)
        calls = []
        with tempfile.TemporaryDirectory() as home:
            bin_dir = Path(home, "bin")
            bin_dir.mkdir()
            for stub, body in (("qs", QS_STUB), ("hyprctl", FOCUS_STUB)):
                Path(bin_dir, stub).write_text(body, encoding="utf-8")
                Path(bin_dir, stub).chmod(0o755)
            if running:
                Path(home, "running").touch()
            for command in out["commands"]:
                subprocess.run(command, cwd=home, timeout=20, env={"HOME": home, "PATH": f"{bin_dir}:/usr/bin:/bin"})
            time.sleep(0.3)  # a start is detached
            if Path(home, "calls").exists():
                calls = Path(home, "calls").read_text(encoding="utf-8").splitlines()
        return out["root"], calls

    def test_switched_off_opens_the_shells_own_window(self):
        state, calls = self.run_function("openFileManagerApp('/home/u/My Files')", enabled=False)
        self.assertTrue(state["fileManagerOpen"])
        self.assertEqual(state["fileManagerPath"], "/home/u/My Files")
        self.assertEqual(calls, [])

    def test_running_app_is_given_the_folder_and_brought_forward(self):
        state, calls = self.run_function("openFileManagerApp('/home/u/My Files')", running=True)
        self.assertFalse(state["fileManagerOpen"])
        self.assertEqual(calls, ["ipc filemanager open /home/u/My Files", "focus"])

    def test_app_not_running_is_started_on_the_folder(self):
        for floating in (False, True):
            with self.subTest(floating=floating):
                state, calls = self.run_function("openFileManagerApp('/home/u/My Files')", floating=floating)
                self.assertFalse(state["fileManagerOpen"])
                self.assertEqual(calls[0], "ipc filemanager open /home/u/My Files")
                self.assertEqual(unquote(calls[1].removeprefix("start ")), "/home/u/My Files")
                self.assertEqual(len(calls), 2)

    def test_toggle_closes_a_running_app(self):
        _, calls = self.run_function("toggleStandaloneFileManagerApp()", running=True)
        self.assertEqual(calls, ["ipc filemanager quit"])

    def test_toggle_starts_a_closed_app(self):
        _, calls = self.run_function("toggleStandaloneFileManagerApp()")
        self.assertEqual(calls, ["ipc filemanager quit", "start "])


if __name__ == "__main__":
    unittest.main()
