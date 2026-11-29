#!/usr/bin/env python3
"""Game profiles (`ii-games profile`): what may be changed or imported, where it is saved,
undo, and trying a game. Everything runs against a scratch home with stand-in programs."""
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True
GAMECENTER = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "gamecenter"))
CLI = os.path.join(GAMECENTER, "gc_profile.py")
sys.path.insert(0, GAMECENTER)
import gc_profile as P  # noqa: E402

NATIVE = "local:aaaaaaaaaaaa"
WINDOWS = "local:bbbbbbbbbbbb"


def script(path, body):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write("#!/bin/sh\n" + body + "\n")
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


class Checks(unittest.TestCase):
    def test_compatibility_variables_are_allowed(self):
        for name in ("DXVK_HUD", "VKD3D_CONFIG", "PROTON_USE_WINED3D", "WINEDLLOVERRIDES",
                     "__GL_THREADED_OPTIMIZATIONS", "MESA_GL_VERSION_OVERRIDE", "LC_ALL",
                     "SDL_DIRECTINPUT_ENABLED"):
            self.assertEqual(P.check_env(name, "1"), "1", name)
        self.assertEqual(P.check_env("DXVK_ASYNC", True), "1")

    def test_variables_that_load_or_run_something_are_refused(self):
        for name in ("LD_PRELOAD", "LD_LIBRARY_PATH", "PATH", "WINEDLLPATH", "WINELOADER", "WINESERVER",
                     "WINE", "WINEPREFIX", "PROTONPATH", "PROTON_REMOTE_DEBUG_CMD", "PROTON_LOG_DIR",
                     "SDL_DYNAMIC_API", "VK_LAYER_PATH", "VK_INSTANCE_LAYERS", "VK_ICD_FILENAMES",
                     "LIBGL_DRIVERS_PATH", "DXVK_CONFIG_FILE", "MANGOHUD_CONFIG", "MANGOHUD_CONFIGFILE",
                     "BASH_ENV", "HOME", "XDG_CONFIG_HOME", "PYTHONPATH", "A=B", ""):
            with self.assertRaises(P.Refused, msg=name):
                P.check_env(name, "1")

    def test_values_with_paths_or_line_breaks_are_refused(self):
        for value in ("/tmp/x", "..\\x", "a\nb", "a\x00b", "x" * 2000):
            with self.assertRaises(P.Refused, msg=repr(value)):
                P.check_env("DXVK_HUD", value)

    def test_gamescope_takes_options_only(self):
        for ok in ("-W 1920 -H 1080 -f", "-W1280 --nested-height=720 -F fsr --sharpness 5",
                   "--adaptive-sync --force-grab-cursor -r 60 -m 1.5"):
            self.assertEqual(P.check_gamescope_args(ok), ok)
        for bad in ("-f -- sh -c x", "-f xterm", "--reshade-effect x", "--stats-path /tmp/x", "-W",
                    "-W wide", "-F $(x)", "--fullscreen=1 x", "--", "-T /tmp/pipe"):
            with self.assertRaises(P.Refused, msg=bad):
                P.check_gamescope_args(bad)

    def test_a_launch_command_is_never_accepted(self):
        for value in ("sh -c x", "default", None):
            with self.assertRaises(P.Refused):
                P.check_option("command", value)
        with self.assertRaises(P.Refused):
            P.check_option("prefix", "/tmp")

    def test_winetricks_verbs(self):
        self.assertEqual(P.check_verbs(["vcrun2022", "dxvk", "vcrun2022", "win10"]), ["vcrun2022", "dxvk", "win10"])
        for bad in ("annihilate", "-q", "/tmp/x.verb", "x.verb", "a b", "shell", "prefix=/x"):
            with self.assertRaises(P.Refused, msg=bad):
                P.check_verbs([bad])

    def test_flat_settings_round_trip_env_with_spaces(self):
        lib = {"games": {}, "meta": {"epic:x": {"options": {"env": "'SDL_GAMECONTROLLERCONFIG=a b'"}}}}
        P.write_flat(lib, "epic:x", {"env.DXVK_HUD": "fps"})
        self.assertEqual(P.flatten(P.overrides_in(lib, "epic:x")),
                         {"env.SDL_GAMECONTROLLERCONFIG": "a b", "env.DXVK_HUD": "fps"})


class Cli(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="gc-profile-")
        self.addCleanup(shutil.rmtree, self.root, True)
        home = os.path.join(self.root, "home")
        stubs = os.path.join(self.root, "bin")
        self.env = {
            "HOME": home, "PATH": stubs + ":/usr/bin:/bin", "II_GAMES_NO_NOTIFY": "1",
            "XDG_DATA_HOME": home + "/data", "XDG_CONFIG_HOME": home + "/config",
            "XDG_CACHE_HOME": home + "/cache", "XDG_STATE_HOME": home + "/state",
            "XDG_RUNTIME_DIR": self.root, "STUB_LOG": self.root + "/umu.log",
        }
        for name in ("qs", "notify-send", "gamemoderun", "mangohud"):
            script(os.path.join(stubs, name), "exit 0")
        script(os.path.join(stubs, "hyprctl"),
               """echo '[{"focused":true,"width":1920,"height":1080,"refreshRate":60,"transform":0}]'""")
        script(os.path.join(stubs, "umu-run"), 'echo "$@" >> "$STUB_LOG"; echo "umu ran $*"')
        self.data = home + "/data/ii-gamecenter"
        self.proton = home + "/data/umu/compatibilitytools/GE-Proton9-20"
        script(self.proton + "/proton", "exit 0")
        os.makedirs(home + "/cache/ii-gamecenter")
        with open(home + "/cache/ii-gamecenter/umu-database.csv", "w") as f:
            f.write("TITLE,STORE,CODENAME,UMU_ID\n")
        # Turn off the wrappers a game gets by default, so a native game is just its script
        os.makedirs(home + "/state/quickshell/user/apps")
        with open(home + "/state/quickshell/user/apps/gamecenter.json", "w") as f:
            json.dump({"gamemode": False, "importDesktopGames": False, "playtimeNotify": False}, f)
        self.game_script = home + "/games/native/run.sh"
        script(self.game_script, "echo started; sleep 60")
        script(home + "/games/win/Game.exe", "")
        os.makedirs(self.data)
        self.write_library({
            "games": {
                NATIVE: {"source": "native", "title": "Native Game", "exe": self.game_script, "installed": True},
                WINDOWS: {"source": "windows", "title": "Windows Game", "exe": home + "/games/win/Game.exe",
                          "installed": True, "platform": "windows"},
            },
            "meta": {},
        })

    def write_library(self, lib):
        with open(self.data + "/library.json", "w") as f:
            json.dump(lib, f)

    def library(self):
        with open(self.data + "/library.json") as f:
            return json.load(f)

    def cli(self, *args, code=0):
        p = subprocess.run([sys.executable, "-B", CLI] + list(args), env=self.env, capture_output=True,
                           text=True, timeout=90)
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        return json.loads(p.stdout)

    def options(self, gid=WINDOWS):
        return self.library()["games"][gid].get("options") or {}

    def test_apply_saves_where_the_window_reads_and_records_why(self):
        out = self.cli("apply", "windows game", "--set", "proton=GE-Proton", "--env", "DXVK_HUD=fps",
                       "--set", "esync=off", "--why", "black screen", "--who", "agent")
        self.assertTrue(out["applied"])
        self.assertEqual(self.options(), {"proton": self.proton, "env": "DXVK_HUD=fps", "esync": False})
        entry = self.cli("history", WINDOWS)["history"][0]
        self.assertEqual((entry["who"], entry["why"]), ("agent", "black screen"))
        shown = self.cli("show", WINDOWS)
        self.assertEqual(shown["launches"]["env"]["PROTONPATH"], self.proton)
        self.assertEqual(shown["launches"]["env"]["DXVK_HUD"], "fps")

    def test_a_game_from_a_store_is_saved_in_its_metadata(self):
        lib = {"games": {}, "meta": {}}
        P.write_flat(lib, "gog:1", {"runner": "wine"})
        self.assertEqual(lib, {"games": {}, "meta": {"gog:1": {"options": {"runner": "wine"}}}})

    def test_a_leftover_metadata_value_does_not_hide_the_change(self):
        lib = self.library()
        lib["meta"][WINDOWS] = {"options": {"runner": "proton"}}
        self.write_library(lib)
        self.cli("apply", WINDOWS, "--set", "runner=wine")
        self.assertEqual(self.options()["runner"], "wine")
        self.assertNotIn("options", self.library()["meta"][WINDOWS])

    def test_one_bad_setting_changes_nothing(self):
        out = self.cli("apply", WINDOWS, "--set", "runner=wine", "--env", "LD_PRELOAD=x.so", code=1)
        self.assertIn("LD_PRELOAD", out["error"])
        self.assertEqual(self.options(), {})
        self.cli("apply", WINDOWS, "--patch", '{"command": "sh"}', code=1)
        self.cli("apply", WINDOWS, "--set", "proton=/tmp", code=1)
        self.cli("apply", WINDOWS, "--set", "proton=GE-Proton99", code=1)

    def test_revert_undoes_one_change_at_a_time_and_keeps_later_edits(self):
        self.cli("apply", WINDOWS, "--set", "runner=wine", "--env", "DXVK_HUD=fps")
        self.cli("apply", WINDOWS, "--env", "DXVK_ASYNC=1")
        # the user changes the runner on the game's page afterwards
        lib = self.library()
        lib["games"][WINDOWS]["options"]["runner"] = "umu"
        self.write_library(lib)
        out = self.cli("revert", WINDOWS)
        self.assertEqual(out["undid"], [2])
        self.assertEqual(self.options(), {"runner": "umu", "env": "DXVK_HUD=fps"})
        out = self.cli("revert", WINDOWS)
        self.assertEqual(out["keptBecauseChangedSince"], {"runner": "umu"})
        self.assertEqual(self.options(), {"runner": "umu"})

    def test_revert_all_returns_to_the_start(self):
        self.cli("apply", WINDOWS, "--set", "runner=wine")
        self.cli("apply", WINDOWS, "--set", "runner=proton", "--set", "mangohud=on")
        diff = self.cli("diff", WINDOWS)
        self.assertEqual(diff["changed"], {"runner": [None, "proton"], "mangohud": [None, True]})
        self.cli("revert", WINDOWS, "--all")
        self.assertEqual(self.options(), {})
        self.assertEqual(self.cli("diff", WINDOWS)["changed"], {})
        self.assertIn("no change", self.cli("revert", WINDOWS)["message"])

    def test_dry_runs_write_nothing(self):
        before = self.library()
        self.assertFalse(self.cli("apply", WINDOWS, "--set", "runner=wine", "--dry-run")["applied"])
        self.assertEqual(self.library(), before)
        self.assertFalse(os.path.exists(self.data + "/profile-history.jsonl"))

    def test_changes_wait_for_the_library_lock(self):
        import fcntl
        with open(self.data + "/library.json.lock", "a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            p = subprocess.Popen([sys.executable, "-B", CLI, "apply", WINDOWS, "--set", "runner=wine"],
                                 env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            time.sleep(1.5)
            self.assertIsNone(p.poll())
            self.assertEqual(self.options(), {})
            fcntl.flock(lock, fcntl.LOCK_UN)
        p.communicate(timeout=30)
        self.assertEqual(self.options(), {"runner": "wine"})

    def test_winetricks_runs_is_remembered_and_is_not_undone(self):
        out = self.cli("winetricks", WINDOWS, "vcrun2022", "--why", "missing DLL")
        self.assertTrue(out["ok"], out)
        with open(self.env["STUB_LOG"]) as f:
            self.assertEqual(f.read().split(), ["winetricks", "vcrun2022"])
        self.assertEqual(self.library()["meta"][WINDOWS]["winetricks"], ["vcrun2022"])
        self.assertEqual(self.cli("revert", WINDOWS, "--all")["notReversible"], ["vcrun2022"])
        self.cli("winetricks", WINDOWS, "annihilate", code=1)
        self.cli("winetricks", NATIVE, "vcrun2022", code=1)

    def test_a_slow_install_carries_on_after_the_answer(self):
        script(os.path.join(self.root, "bin", "umu-run"), "sleep 4")
        out = self.cli("winetricks", WINDOWS, "vcrun2022", "--wait", "1")
        self.assertTrue(out["stillInstalling"])
        self.assertTrue(self.cli("show", WINDOWS)["winetricksJob"]["running"])
        self.assertIn("still installing", self.cli("try", WINDOWS, code=1)["error"])
        self.cli("winetricks", WINDOWS, "dxvk", code=1)
        for _ in range(40):
            job = self.cli("show", WINDOWS)["winetricksJob"]
            if job.get("done"):
                break
            time.sleep(0.5)
        self.assertTrue(job["ok"], job)
        self.assertEqual(self.library()["meta"][WINDOWS]["winetricks"], ["vcrun2022"])

    def test_a_quick_install_answers_with_its_result(self):
        out = self.cli("winetricks", WINDOWS, "vcrun2022", "--wait", "30")
        self.assertTrue(out["ok"], out)

    def tool(self, name, arguments, *more, code=0):
        return self.cli("tool", name, json.dumps(arguments), *more, code=code)

    def test_a_tool_call_previews_then_applies(self):
        call = {"action": "apply", "game": "Windows Game", "why": "black screen",
                "changes": [{"key": "runner", "value": "wine"}, {"key": "env.DXVK_HUD", "value": "fps"},
                            {"key": "mangohud", "value": "true"}]}
        preview = self.tool("game_change", call, "--preview")
        self.assertEqual(preview["changes"]["runner"], [None, "wine"])
        self.assertEqual(self.options(), {})
        self.assertTrue(self.tool("game_change", call)["applied"])
        self.assertEqual(self.options(), {"runner": "wine", "mangohud": True, "env": "DXVK_HUD=fps"})
        self.assertEqual(self.cli("history", WINDOWS)["history"][0]["who"], "agent")
        self.tool("game_change", {"action": "apply", "game": WINDOWS, "why": "x",
                                  "changes": [{"key": "env.DXVK_HUD", "value": "default"}]})
        self.assertNotIn("env", self.options())
        self.assertEqual(self.tool("game_change", {"action": "revert", "game": WINDOWS, "all": True},
                                   "--preview")["restored"]["runner"], ["wine", None])
        self.assertEqual(self.options()["runner"], "wine")

    def test_a_tool_call_cannot_slip_in_options_or_commands(self):
        for call in ({"action": "show", "game": "--all"}, {"action": "log", "game": "x", "lines": "many"},
                     {"action": "wipe", "game": WINDOWS}):
            self.tool("game_inspect", call, code=1)
        for change in ({"key": "command", "value": "sh"}, {"key": "env.LD_PRELOAD", "value": "x"},
                       {"key": "env", "value": "A=1"}):
            self.tool("game_change", {"action": "apply", "game": WINDOWS, "why": "x", "changes": [change]}, code=1)
        self.tool("game_change", {"action": "apply", "game": WINDOWS, "changes": []}, code=1)
        self.tool("game_winetricks", {"game": WINDOWS, "verbs": ["--force"], "why": "x"}, code=1)
        self.assertEqual(self.options(), {})

    def test_an_import_preview_and_an_export_preview_write_nothing(self):
        path = self.profile_file(options={"runner": "wine"}, winetricks=["vcrun2022"])
        shown = self.tool("game_share", {"action": "import", "file": path, "withWinetricks": True}, "--preview")
        self.assertEqual((shown["changes"]["runner"][1], shown["winetricks"]), ("wine", ["vcrun2022"]))
        self.assertEqual(self.options(), {})
        self.cli("apply", WINDOWS, "--set", "runner=wine")
        shown = self.tool("game_share", {"action": "export", "game": WINDOWS}, "--preview")
        self.assertEqual(shown["profile"]["options"], {"runner": "wine"})
        self.assertFalse(os.path.exists(self.env["HOME"] + "/Documents"))

    def test_apply_then_try_reports_both(self):
        script(self.game_script, "exit 2")
        out = self.tool("game_change", {"action": "apply", "game": NATIVE, "why": "x", "thenTry": True,
                                        "changes": [{"key": "env.DXVK_HUD", "value": "fps"}]})
        self.assertTrue(out["applied"])
        self.assertEqual(out["tried"]["outcome"], "failed")

    def test_export_is_portable_and_imports_elsewhere(self):
        self.cli("apply", WINDOWS, "--set", "proton=GE-Proton9-20", "--env", "DXVK_HUD=fps",
                 "--set", "gamescope=on", "--set", "gamescopeArgs=-W 1920 -H 1080 -F fsr", "--why", "stutter")
        lib = self.library()
        lib["games"][WINDOWS]["options"]["command"] = "sh -c secret"
        lib["games"][WINDOWS]["options"]["env"] += " LD_PRELOAD=x.so DXVK_FILTER_DEVICE_NAME=card"
        self.write_library(lib)
        out = self.cli("export", WINDOWS)
        self.assertTrue(out["path"].startswith(self.env["HOME"] + "/Documents/game-profiles/"))
        profile = out["profile"]
        self.assertEqual(profile["options"]["proton"], "GE-Proton9-20")
        self.assertEqual(profile["options"]["env"], {"DXVK_HUD": "fps"})
        self.assertEqual(profile["notes"], "stutter")
        text = json.dumps(profile)
        for private in (self.env["HOME"], "secret", "LD_PRELOAD", "local:", "card"):
            self.assertNotIn(private, text)
        self.assertEqual(len(out["leftOut"]), 3)

        self.cli("revert", WINDOWS, "--all", "--force")
        preview = self.cli("import", out["path"])
        self.assertFalse(preview["applied"])
        self.assertEqual(preview["changes"]["proton"][1], self.proton)
        before = self.options()
        self.assertNotIn("proton", before)
        done = self.cli("import", out["path"], "--yes")
        self.assertTrue(done["applied"])
        self.assertEqual(self.options()["proton"], self.proton)
        self.assertEqual(self.library()["meta"][WINDOWS]["notes"], "stutter")
        self.assertEqual(self.cli("history", WINDOWS)["history"][-1]["who"], "import")

    def profile_file(self, **parts):
        path = os.path.join(self.root, "x.game-profile.json")
        data = {"schema": 1, "game": {"title": "Windows Game", "exe": "Game.exe"}}
        data.update(parts)
        with open(path, "w") as f:
            json.dump(data, f)
        return path

    def test_an_unsafe_profile_is_refused_whole(self):
        for options in ({"runner": "wine", "command": "sh"}, {"runner": "wine", "env": {"LD_PRELOAD": "x"}},
                        {"runner": "wine", "gamescopeArgs": "-- sh"}, {"runner": "wine", "prefix": "/"},
                        {"proton": "/tmp/evil"}, {"env": ["x"]}):
            out = self.cli("import", self.profile_file(options=options), "--yes", code=1)
            self.assertIn("refused", out["error"], options)
        self.cli("import", self.profile_file(options={}, winetricks=["annihilate"]), "--yes", code=1)
        self.cli("import", self.profile_file(options={}, script="x"), "--yes", code=1)
        self.cli("import", self.profile_file(schema=2), code=1)
        self.assertEqual(self.options(), {})

    def test_what_is_missing_here_is_skipped_and_verbs_need_their_own_yes(self):
        path = self.profile_file(options={"proton": "GE-Proton99-1", "runner": "umu",
                                          "gpu": "0000:99:00.0"}, winetricks=["vcrun2022"])
        out = self.cli("import", path, "--yes")
        self.assertEqual(self.options(), {"runner": "umu", "gpu": "auto"})
        self.assertEqual(out["winetricksNotRun"], ["vcrun2022"])
        self.assertTrue(any("GE-Proton99-1" in s for s in out["skipped"]))
        self.assertFalse(os.path.exists(self.env["STUB_LOG"]))
        self.cli("import", path, "--yes", "--with-winetricks")
        self.assertTrue(os.path.exists(self.env["STUB_LOG"]))

    def test_steam_style_unknown_game_is_not_guessed(self):
        path = self.profile_file(game={"title": "Other"}, options={"runner": "wine"})
        self.assertIn("--game", self.cli("import", path, code=1)["error"])
        out = self.cli("import", path, "--game", WINDOWS)
        self.assertTrue(out["warnings"])

    def test_try_reports_a_game_that_closes(self):
        script(self.game_script, "echo missing library >&2; exit 3")
        out = self.cli("try", NATIVE, "--seconds", "5")
        self.assertEqual(out["outcome"], "failed", out)
        self.assertEqual(out["result"]["code"], 3)
        self.assertIn("missing library", out["log"])
        self.assertEqual(self.cli("log", NATIVE)["lastRun"]["code"], 3)

    def test_try_reports_a_game_that_stays_open_and_can_close_it(self):
        out = self.cli("try", NATIVE, "--seconds", "5", "--stop")
        self.assertEqual(out["outcome"], "running", out)
        self.assertTrue(out["stoppedAfterwards"])
        self.assertIsNone(self.cli("show", NATIVE)["running"])

    def test_a_running_game_is_not_started_twice_and_stops(self):
        self.assertEqual(self.cli("try", NATIVE, "--seconds", "5")["outcome"], "running")
        self.assertIn("already running", self.cli("try", NATIVE, code=1)["error"])
        self.assertTrue(self.cli("stop", NATIVE)["stopped"])
        self.assertIsNone(self.cli("show", NATIVE)["running"])

    def test_the_log_collapses_repeats(self):
        os.makedirs(self.data + "/logs", exist_ok=True)
        with open(self.data + "/logs/local_bbbbbbbbbbbb.log", "w") as f:
            f.write("start\n" + "".join("01%02x:fixme:thing 0x%x\n" % (i, i) for i in range(50)) + "end\n")
        text = self.cli("log", WINDOWS)["text"].splitlines()
        self.assertEqual(len(text), 4)
        self.assertIn("49 more times", text[2])

    def test_a_long_log_keeps_its_end_for_the_assistant(self):
        os.makedirs(self.data + "/logs", exist_ok=True)
        with open(self.data + "/logs/local_bbbbbbbbbbbb.log", "w") as f:
            f.write("".join("line %d %s\n" % (i, chr(65 + i % 26) * 400) for i in range(200)) + "the real error\n")
        out = self.cli("tool", "game_inspect", json.dumps({"action": "log", "game": WINDOWS}))
        self.assertLess(len(out["text"]), 7100)
        self.assertTrue(out["text"].startswith("… (earlier lines cut)\n"))
        self.assertTrue(out["text"].endswith("the real error"))
        self.assertGreater(len(self.cli("log", WINDOWS)["text"]), 20000)

    def test_arguments_that_name_a_folder_are_not_shared(self):
        self.cli("apply", WINDOWS, "--set", "args=-config /home/someone/my.ini", "--set", "mangohud=on")
        out = self.cli("export", WINDOWS, "--out=-")
        self.assertNotIn("args", out["profile"]["options"])
        self.assertNotIn("someone", json.dumps(out["profile"]))
        self.cli("apply", WINDOWS, "--set", "args=/windowed -dx11")
        self.assertEqual(self.cli("export", WINDOWS, "--out=-")["profile"]["options"]["args"], "/windowed -dx11")


if __name__ == "__main__":
    unittest.main()
