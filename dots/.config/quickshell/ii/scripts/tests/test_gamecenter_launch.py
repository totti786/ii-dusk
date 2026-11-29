#!/usr/bin/env python3
"""Games launches: gamescope's default arguments, which graphics card a game gets,
what a ProtonDB report becomes, which .exe files are offered as the game and which Proton
runs it."""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "gamecenter"))
import gc_gpu as G  # noqa: E402
import gc_launch as L  # noqa: E402
import gc_local as LO  # noqa: E402
import gc_protondb as PDB  # noqa: E402

SCREEN = {"width": 2560, "height": 1440, "refresh": 165.0}


def card(slot, vendor, driver, discrete):
    return {"id": slot, "name": vendor, "vendor": vendor, "driver": driver, "discrete": discrete}


INTEL = card("0000:00:02.0", "intel", "i915", False)
NVIDIA = card("0000:01:00.0", "nvidia", "nvidia", True)
AMD = card("0000:03:00.0", "amd", "amdgpu", True)


class GamescopeArgs(unittest.TestCase):
    def args(self, game=None, glob=""):
        with mock.patch.object(L, "display", return_value=SCREEN):
            return L.gamescope_args({"options": {"gamescopeArgs": game}}, {"gamescopeArgs": glob})

    def test_default_is_the_display_resolution(self):
        self.assertEqual(self.args(), "-W 2560 -H 1440 -f")

    def test_old_default_counts_as_unset(self):
        self.assertEqual(self.args("-f"), "-W 2560 -H 1440 -f")
        self.assertEqual(self.args("-f", "-r 60 -f"), "-r 60 -f")

    def test_game_then_global(self):
        self.assertEqual(self.args("-F fsr", "-r 60"), "-F fsr")
        self.assertEqual(self.args("default", "-r 60"), "-r 60")

    def test_unknown_display(self):
        self.assertEqual(L.gamescope_default({}), "-f")


class GraphicsCard(unittest.TestCase):
    def test_one_card_needs_nothing(self):
        self.assertEqual(G.env_for("auto", [INTEL]), {})
        self.assertEqual(G.env_for("auto", [NVIDIA]), {})

    def test_nvidia_is_used_by_default(self):
        env = G.env_for("auto", [NVIDIA, INTEL])
        self.assertEqual(env["__NV_PRIME_RENDER_OFFLOAD"], "1")
        self.assertEqual(env["__VK_LAYER_NV_optimus"], "NVIDIA_only")
        self.assertEqual(env["__GLX_VENDOR_LIBRARY_NAME"], "nvidia")

    def test_mesa_dedicated_card(self):
        self.assertEqual(G.env_for("auto", [AMD, INTEL]), {"DRI_PRIME": "pci-0000_03_00_0"})

    def test_integrated_on_an_nvidia_laptop(self):
        env = G.env_for("integrated", [NVIDIA, INTEL])
        self.assertEqual(env["DRI_PRIME"], "pci-0000_00_02_0")
        self.assertEqual(env["__VK_LAYER_NV_optimus"], "non_NVIDIA_only")

    def test_named_card_and_a_missing_one(self):
        self.assertIn("DRI_PRIME", G.env_for(AMD["id"], [NVIDIA, AMD, INTEL]))
        self.assertIn("__NV_PRIME_RENDER_OFFLOAD", G.env_for("0000:09:00.0", [NVIDIA, INTEL]))

    def test_the_games_own_variables_win(self):
        game = {"id": "x", "source": "native", "exe": "/bin/true", "options": {"env": "__NV_PRIME_RENDER_OFFLOAD=0"}}
        settings = dict(L.C.DEFAULT_SETTINGS, gamemode=False)
        with mock.patch.object(G, "cards", return_value=[NVIDIA, INTEL]):
            _argv, env, _cwd = L.build(game, settings)
        self.assertEqual(env["__NV_PRIME_RENDER_OFFLOAD"], "0")
        self.assertEqual(env["__VK_LAYER_NV_optimus"], "NVIDIA_only")


class ProtonDbReport(unittest.TestCase):
    SCREEN = {"width": 1920, "height": 1080, "refresh": 60.049}

    def parse(self, text):
        return PDB.parse_launch_options(text, (), self.SCREEN)

    def gamescope(self, args):
        res = self.parse("gamescope %s -- %%command%%" % args)
        return res["patch"]["gamescopeArgs"], "screen" in res["adjusted"]

    def test_prime_run_is_the_card_setting(self):
        res = self.parse("prime-run %command%")
        self.assertEqual(res["patch"], {"gpu": "auto"})
        self.assertEqual(res["adjusted"], ["gpu"])

    def test_offload_variables_are_the_card_setting(self):
        res = self.parse("__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia "
                         "__VK_LAYER_NV_optimus=NVIDIA_only DRI_PRIME=1 A=1 %command%")
        self.assertEqual(res["patch"], {"gpu": "auto", "env": "A=1"})

    def test_variables_that_pick_no_dedicated_card_stay(self):
        res = self.parse("DRI_PRIME=0 __GLX_VENDOR_LIBRARY_NAME=mesa %command%")
        self.assertNotIn("gpu", res["patch"])
        self.assertEqual(res["patch"]["env"], "DRI_PRIME=0 __GLX_VENDOR_LIBRARY_NAME=mesa")

    def test_the_reporters_exact_card_is_dropped(self):
        res = self.parse('DXVK_FILTER_DEVICE_NAME="RTX 4080" MESA_VK_DEVICE_SELECT=1002:73bf A=1 %command%')
        self.assertEqual(res["patch"], {"env": "A=1"})
        self.assertEqual(res["adjusted"], ["gpu"])

    def test_env(self):
        self.assertEqual(self.parse("env A=1 B=2 gamemoderun %command% -x")["patch"],
                         {"env": "A=1 B=2", "gamemode": True, "args": "-x"})
        self.assertEqual(self.parse('gamescope -f -- env LD_PRELOAD="" %command%')["patch"]["env"], "LD_PRELOAD=")

    def test_env_switches_and_other_programs_are_refused(self):
        for text in ("env -u SDL_VIDEODRIVER %command%", "env -i %command%", "env sh %command%"):
            self.assertFalse(self.parse(text)["ok"], text)

    def test_their_resolution_becomes_ours(self):
        self.assertEqual(self.gamescope("-W 3440 -H 1440 -w 3440 -h 1440 -f"), ("-W 1920 -H 1080 -f", True))
        self.assertEqual(self.gamescope("-W2560 --output-height=1440 -F fsr"), ("-W 1920 -H 1080 -F fsr", True))
        self.assertEqual(self.gamescope("-W 1920 -H 1080 -f"), ("-W 1920 -H 1080 -f", False))

    def test_lower_game_resolution_of_our_shape_is_kept(self):
        self.assertEqual(self.gamescope("-w 1280 -h 720 -W 2560 -H 1440 -F fsr"),
                         ("-W 1920 -H 1080 -w 1280 -h 720 -F fsr", True))
        self.assertEqual(self.gamescope("-h 720"), ("-W 1920 -H 1080 -w 1280 -h 720", False))

    def test_game_resolution_that_does_not_fit_is_dropped(self):
        for args in ("-w 2560 -h 1440 -W 3840 -H 2160", "-w 1280 -h 800", "-w 3440 -h 1440 -W 5120 -H 2160"):
            self.assertEqual(self.gamescope(args), ("-W 1920 -H 1080", True), args)

    def test_frame_limit_stays_within_the_refresh_rate(self):
        self.assertEqual(self.gamescope("-r 165 -f"), ("-W 1920 -H 1080 -r 60 -f", True))
        self.assertEqual(self.gamescope("-r 30 -f"), ("-W 1920 -H 1080 -r 30 -f", False))

    def test_empty_arguments_and_unknown_screen_are_left_alone(self):
        self.assertEqual(self.parse("gamescope -- %command%")["patch"]["gamescopeArgs"], "")
        res = PDB.parse_launch_options("gamescope -W 3440 -H 1440 -- %command%", (), {})
        self.assertEqual(res["patch"]["gamescopeArgs"], "-W 3440 -H 1440")


class ExeFinder(unittest.TestCase):
    GAMES = ["Control.exe", "Control_DX12.exe", "CrashBandicootNSaneTrilogy.exe", "PeaceDeath.exe",
             "BeachBuggyRacing.exe", "ReachGame.exe", "TheExplorer.exe", "ServiceSim.exe", "SpaceEngineers.exe",
             "Celeste.exe", "Hades.exe", "witcher3.exe", "DeadSpace.exe", "BlackMesa.exe", "SetupWizardQuest.exe",
             "The Install.exe", "Updated.exe", "Directive.exe", "start_protected_game.exe", "PureRef.exe",
             "terminal64.exe", "Cmder.exe", "Reporter.exe", "HelperQuest-Win64-Shipping.exe"]
    HELPERS = ["setup.exe", "Setup_x64.exe", "setup_hollow_knight_1.5.exe", "GameSetup.exe", "MyGameInstaller.exe",
               "unins000.exe", "uninstall.exe", "Uninstaller.exe", "vc_redist.x64.exe", "vcredist_x86.exe",
               "DXSETUP.exe", "dxwebsetup.exe", "directx_Jun2010_redist.exe", "dotNetFx40_Full_setup.exe",
               "ndp48-x86-x64-allos-enu.exe", "oalinst.exe", "PhysX_9.19_SystemSoftware.exe",
               "UE4PrereqSetup_x64.exe", "EasyAntiCheat_Setup.exe", "EasyAntiCheat_EOS_Setup.exe",
               "BEService_x64.exe", "UnityCrashHandler64.exe", "CrashReportClient.exe", "crashpad_handler.exe",
               "steamerrorreporter.exe", "steamwebhelper.exe", "notification_helper.exe", "QtWebEngineProcess.exe",
               "GameUpdater.exe", "iexplore.exe", "wmplayer.exe", "wordpad.exe"]

    def found(self, root):
        return {e["name"] for e in LO.find_exes(root)}

    def touch(self, *parts):
        path = os.path.join(*parts)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write("x")

    def test_games_are_offered_and_helpers_are_not(self):
        with tempfile.TemporaryDirectory() as d:
            for name in self.GAMES + self.HELPERS:
                self.touch(d, name)
            found = self.found(d)
        self.assertEqual(sorted(set(self.GAMES) - found), [])
        self.assertEqual(sorted(set(self.HELPERS) & found), [])

    def test_system_folders_below_the_root_are_skipped(self):
        with tempfile.TemporaryDirectory() as d:
            self.touch(d, "windows", "system32", "Tool.exe")
            self.touch(d, "users", "steamuser", "Temp", "Unpacked.exe")
            self.touch(d, "users", "steamuser", "AppData", "Local", "Programs", "Indie", "Indie.exe")
            self.touch(d, "Game", "_CommonRedist", "Thing.exe")
            self.assertEqual(self.found(d), {"Indie.exe"})

    def test_a_directory_named_windows_can_hold_the_games(self):
        with tempfile.TemporaryDirectory() as d:
            self.touch(d, "Windows", "Hades", "Hades.exe")
            self.assertEqual(self.found(os.path.join(d, "Windows")), {"Hades.exe"})


class UmuProton(unittest.TestCase):
    VALVE = {"name": "Proton - Experimental", "path": "/s/Experimental", "source": "steam"}
    GE = {"name": "GE-Proton10-1", "path": "/s/GE-Proton10-1", "source": "custom"}

    def pick(self, builds, game=None, glob=""):
        with mock.patch.object(L.S, "proton_builds", return_value=builds):
            return L.umu_proton({"options": {"proton": game}} if game else {}, {"defaultProton": glob})

    def test_a_build_with_game_fixes_wins(self):
        self.assertEqual(self.pick([self.VALVE, self.GE]), "/s/GE-Proton10-1")

    def test_a_chosen_build_is_kept(self):
        self.assertEqual(self.pick([self.VALVE, self.GE], game="/s/Experimental"), "/s/Experimental")
        self.assertEqual(self.pick([self.VALVE, self.GE], glob="Proton - Experimental"), "/s/Experimental")

    def test_without_one_the_installed_build_is_used(self):
        self.assertEqual(self.pick([self.VALVE]), "/s/Experimental")
        self.assertEqual(self.pick([]), "")

    def ensure(self, builds, releases):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(L.S, "proton_builds", return_value=builds), \
                mock.patch.object(L.C, "which", return_value="/usr/bin/umu-run"), mock.patch.object(L.C, "CACHE_DIR", d), \
                mock.patch.object(L.CO, "releases", side_effect=releases), mock.patch.object(L.CO, "install") as install:
            return L.ensure_proton({}, {"defaultRunner": "auto"}), install.call_count

    def test_download_only_when_no_build_has_fixes(self):
        self.assertEqual(self.ensure([self.GE], AssertionError("not needed")), ("", 0))
        self.assertEqual(self.ensure([self.VALVE], lambda kind: [{"url": "u", "name": "GE-Proton10-1"}]), ("", 1))

    def test_a_failed_download_falls_back_to_an_installed_build(self):
        note, count = self.ensure([self.VALVE], OSError("rate limit"))
        self.assertIn("rate limit", note)
        self.assertEqual(count, 0)
        with self.assertRaisesRegex(RuntimeError, "Could not download Proton"):
            self.ensure([], OSError("offline"))


class WineMenus(unittest.TestCase):
    """Wine's menu builder stays off, also next to the DLL overrides of DXVK."""

    def overrides(self, dxvk):
        game = {"id": "local:x", "source": "windows", "exe": "/g/x.exe", "options": {"runner": "wine"}}
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(L, "prefix_for", return_value=d), \
                mock.patch.object(L, "pick_runner", return_value=("wine", "")), \
                mock.patch.object(L, "components", return_value=(dxvk, "", "")), \
                mock.patch.object(L.C, "settings", return_value={}):
            return L.build(game)[1]["WINEDLLOVERRIDES"]

    def test_plain_and_with_dxvk(self):
        self.assertEqual(self.overrides(""), "winemenubuilder.exe=d")
        self.assertIn("=n,b;winemenubuilder.exe=d", self.overrides("/dxvk"))


if __name__ == "__main__":
    unittest.main()
