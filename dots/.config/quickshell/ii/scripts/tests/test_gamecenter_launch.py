#!/usr/bin/env python3
"""Game Center launches: gamescope's default arguments, which graphics card a game gets and
what a ProtonDB report becomes."""
import os
import sys
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "gamecenter"))
import gc_gpu as G  # noqa: E402
import gc_launch as L  # noqa: E402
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


if __name__ == "__main__":
    unittest.main()
