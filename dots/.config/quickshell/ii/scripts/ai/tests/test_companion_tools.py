"""Boundary and transport checks for the desktop companion (no real input)."""
import base64
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import re
import unittest
from unittest.mock import patch

from PIL import Image

AI = Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, AI / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


c = load("companion_tools")
mcp = load("shell_tools_mcp")


class Companion(unittest.TestCase):
    def setUp(self):
        # What was seen is checked in screen_marks; SeenBeforeActing covers it.
        for name, value in (("monitor_record", "cafe0001"), ("recall", {}), ("check_point", None), ("check_focus", None)):
            patcher = patch.object(c.screen_marks, name, return_value=value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_shortcut_releases_modifiers_in_reverse_order(self):
        self.assertEqual(c.shortcut_codes("CTRL SHIFT, C"), ["29:1", "42:1", "46:1", "46:0", "42:0", "29:0"])
        with self.assertRaises(ValueError):
            c.shortcut_codes("FAKE, C")

    def test_capture_keeps_image_and_coordinate_metadata_through_mcp(self):
        png = b"\x89PNG\r\n\x1a\n" + bytes(8) + (960).to_bytes(4, "big") + (540).to_bytes(4, "big")
        monitor = {"name": "DP-1", "x": -960, "y": 20, "focused": True}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[monitor]), patch.object(c, "run", return_value=png):
            result = c.capture({})
        info = json.loads(result["text"])
        self.assertEqual(info["origin"], {"x": -960, "y": 20})
        self.assertEqual(info["imageWidth"], 960)
        self.assertEqual(base64.b64decode(result["content"][1]["data"]), png)
        output = io.StringIO()
        with patch.object(mcp.companion, "call_tool", return_value=result), contextlib.redirect_stdout(output):
            mcp.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "desktop_capture", "arguments": {}}})
        self.assertEqual(json.loads(output.getvalue())["result"]["content"], result["content"])

    def test_capture_refuses_an_unknown_monitor(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[]):
            with self.assertRaises(ValueError):
                c.capture({"monitor": "missing"})

    def test_offscreen_input_never_dispatches(self):
        screen = {"width": 1920, "height": 1080, "scale": 2, "x": 0, "y": 0}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[screen]), patch.object(c, "run") as run:
            with self.assertRaises(ValueError):
                c.desktop_input({"action": "move", "x": 1000, "y": 100})
            run.assert_not_called()

    def test_negative_global_coordinates_and_scaled_monitor_are_valid(self):
        screen = {"width": 1920, "height": 1080, "scale": 2, "x": -960, "y": 0}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[screen]), patch.object(c, "run") as run:
            c.desktop_input({"action": "move", "x": -400, "y": 100})
            self.assertEqual(run.call_args.args[0], ["hyprctl", "dispatch", "hl.dsp.cursor.move({ x = -400, y = 100 })"])

    def test_shortcuts_and_unknown_actions_are_validated(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run") as run:
            for args in ({"action": "key", "key": "CTRL, C; exec bad"}, {"action": "delete"}, {"action": "type", "text": ""}):
                with self.assertRaises(ValueError):
                    c.desktop_input(args)
            run.assert_not_called()

    def test_browser_mcp_errors_and_images_are_preserved(self):
        content = [{"type": "image", "mimeType": "image/png", "data": "abc"}]
        with patch.object(c.BROWSER, "start"), patch.object(c.BROWSER, "request", return_value={"content": content, "isError": True}) as request:
            result = c.call_tool("browser_call", {"name": "execute", "arguments": {"code": "return 1"}})
            self.assertTrue(result["isError"])
            self.assertEqual(result["content"][1:], content)
            request.assert_called_once_with("tools/call", {"name": "execute", "arguments": {"code": "return 1"}})

    def test_browser_discovery_omits_large_output_schemas(self):
        listing = {"tools": [{"name": "execute", "description": "Run", "inputSchema": {"type": "object"}, "outputSchema": {"huge": "x" * 100000}}]}
        with patch.object(c.BROWSER, "start"), patch.object(c.BROWSER, "request", return_value=listing):
            result = json.loads(c.call_tool("browser_tools", {})["text"])
        self.assertEqual(result["tools"][0]["inputSchema"], {"type": "object"})
        self.assertNotIn("outputSchema", result["tools"][0])

    def test_focus_rejects_stale_or_injected_window_addresses(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run", return_value=b'[]') as run:
            for address in ("0xdead", '0x12\"); bad()', None):
                with self.assertRaises(ValueError):
                    c.desktop_input({"action": "focus", "window": address})
            self.assertTrue(all(call.args[0] == ["hyprctl", "-j", "clients"] for call in run.call_args_list))

    def test_scroll_rejects_invalid_steps_before_input(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run") as run:
            for value in (0, 21, -21, True, "2"):
                with self.assertRaises(ValueError):
                    c.desktop_input({"action": "scroll", "vertical": value})
            run.assert_not_called()

    def test_scroll_uses_private_socket_and_downward_wheel_sign(self):
        with patch.object(c, "desktop_env", return_value={"XDG_RUNTIME_DIR": "/run/user/999"}), patch.object(c, "run") as run:
            c.desktop_input({"action": "scroll", "vertical": 3, "horizontal": 2})
        self.assertEqual(run.call_args.args[0], ["ydotool", "mousemove", "--wheel", "--", "2", "-3"])
        self.assertEqual(run.call_args.kwargs["env"]["YDOTOOL_SOCKET"], "/run/user/999/ii-companion-input.sock")

    def test_unicode_typing_uses_wtype_stdin(self):
        text = "مرحبا بالعالم — hello"
        with patch.object(c, "desktop_env", return_value={}), patch.object(c.shutil, "which", return_value="/usr/bin/wtype"), patch.object(c, "run") as run:
            c.desktop_input({"action": "type", "text": text})
        self.assertEqual(run.call_args.args[0], ["wtype", "-d", "2", "-"])
        self.assertEqual(run.call_args.kwargs["data"], text.encode())

    def test_typing_does_not_retry_after_ambiguous_failure(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c.shutil, "which", return_value="/usr/bin/wtype"), patch.object(c, "run", side_effect=RuntimeError("disconnected during typing")) as run:
            with self.assertRaises(RuntimeError):
                c.desktop_input({"action": "type", "text": "hello"})
        self.assertEqual(run.call_count, 1)

    def test_ascii_typing_falls_back_if_protocol_is_unavailable(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c.shutil, "which", return_value="/usr/bin/wtype"), patch.object(c, "run", side_effect=[RuntimeError("Compositor does not support the virtual keyboard protocol"), b""]) as run:
            c.desktop_input({"action": "type", "text": "hello"})
        self.assertEqual(run.call_args.args[0][:2], ["ydotool", "type"])

    def test_drag_releases_button_even_when_motion_fails(self):
        screen = {"width": 1920, "height": 1080, "scale": 1, "x": 0, "y": 0}
        calls = []
        def run(argv, **kwargs):
            calls.append(argv)
            if argv[:2] == ["ydotool", "mousemove"]:
                raise RuntimeError("motion failed")
            return b""
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[screen]), patch.object(c.Path, "exists", return_value=True), patch.object(c.time, "sleep"), patch.object(c, "run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "motion failed"):
                c.desktop_input({"action": "drag", "x": 10, "y": 10, "endX": 100, "endY": 100})
        self.assertIn(["ydotool", "click", "0x40"], calls)
        self.assertEqual(calls[-1], ["ydotool", "click", "0x80"])

    def test_drag_rejects_offscreen_destination_before_press(self):
        screen = {"width": 1920, "height": 1080, "scale": 1, "x": 0, "y": 0}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[screen]), patch.object(c, "run") as run:
            with self.assertRaises(ValueError):
                c.desktop_input({"action": "drag", "x": 10, "y": 10, "endX": 2000, "endY": 100})
            run.assert_not_called()


class SeenBeforeActing(unittest.TestCase):
    def test_input_needs_a_capture_or_a_window(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run") as run:
            for args in ({"action": "type", "text": "hello"}, {"action": "key", "key": "CTRL, C"}, {"action": "click"}):
                with self.assertRaises(ValueError):
                    c.desktop_input(args)
            run.assert_not_called()

    def test_typing_is_refused_when_another_window_has_focus(self):
        with patch.object(c.screen_marks, "focused_address", return_value="0xaa"), patch.object(c.screen_marks.time, "sleep"):
            c.screen_marks.check_focus({}, window="0xaa")
            with self.assertRaises(c.screen_marks.Stale):
                c.screen_marks.check_focus({}, window="0xbb")

    def test_a_changed_point_is_refused(self):
        seen = Image.new("L", (200, 200), 240)
        changed = seen.copy()
        changed.paste(0, (90, 90, 110, 110))
        record = {"kind": "monitor", "image": seen, "origin": (0, 0)}

        def png(image):
            def grim(env, *args):
                x, y, w, h = map(int, re.findall(r"\d+", args[args.index("-g") + 1]))
                buffer = io.BytesIO()
                image.crop((x, y, x + w, y + h)).save(buffer, "PNG")
                return buffer.getvalue()
            return grim

        with patch.object(c.screen_marks, "grim", png(seen)):
            c.screen_marks.check_point({}, record, 100, 100)
        with patch.object(c.screen_marks, "grim", png(changed)), patch.object(c.screen_marks.time, "sleep"):
            with self.assertRaises(c.screen_marks.Stale):
                c.screen_marks.check_point({}, record, 100, 100)

    def test_a_mark_needs_its_exact_label_and_window(self):
        token = c.screen_marks.remember({"kind": "window", "address": "0xaa", "marks": {1: {"text": "Save"}}})
        for number, label, address in ((1, "Delete", "0xaa"), (2, "Save", "0xaa"), (1, "Save", "0xbb")):
            with self.assertRaises(c.screen_marks.Stale):
                c.screen_marks.locate_mark({}, token, number, label, address, lambda a: self.fail("focused"))


class ActAndCheck(unittest.TestCase):
    OLD = {"kind": "window", "address": "0xaa", "pid": 7, "marks": {1: {"text": "Save"}}}

    def run_input(self, after, info=None):
        clients = [[{"address": "0xaa", "pid": 7, "class": "app"}], after]
        info = info or {"capture": "new", "marks": [{"n": 1, "text": "Saved"}]}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c.screen_marks, "recall", return_value=self.OLD), \
             patch.object(c.screen_marks, "hypr", side_effect=clients), patch.object(c.screen_marks, "settle_window"), \
             patch.object(c.screen_marks, "capture_window", return_value=(b"png", info)) as capture, patch.object(c.time, "sleep"), \
             patch.object(c, "perform_input", return_value={"text": "done", "isError": False}):
            return c.desktop_input({"action": "click", "capture": "old", "window": "0xaa"}), capture

    def test_a_window_action_returns_what_changed(self):
        result, _ = self.run_input([{"address": "0xaa", "pid": 7, "class": "app"}])
        report = json.loads(result["text"])
        self.assertEqual(report["changed"], {"appeared": ["Saved"], "gone": ["Save"]})
        self.assertEqual(result["content"][1]["type"], "image")

    def test_a_dialog_of_the_same_app_is_shown_instead(self):
        _, capture = self.run_input([{"address": "0xaa", "pid": 7}, {"address": "0xbb", "pid": 7, "class": "app"}])
        self.assertEqual(capture.call_args.args[1], "0xbb")

    def test_a_closed_window_is_reported_without_a_picture(self):
        result, capture = self.run_input([])
        self.assertEqual(json.loads(result["text"])["closed"], ["app"])
        capture.assert_not_called()

    def test_failing_to_look_does_not_fail_the_action(self):
        with patch.object(c, "look_after", side_effect=RuntimeError("no grim")):
            result, _ = self.run_input([])
        self.assertFalse(result["isError"])
        self.assertIn("done", result["text"])

    def test_double_click_presses_twice_and_needs_a_target(self):
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run") as run:
            with self.assertRaises(ValueError):
                c.desktop_input({"action": "double_click"})
            run.assert_not_called()


class Hyprland(unittest.TestCase):
    def test_the_scratchpad_is_never_photographed(self):
        screen = {"name": "eDP-1", "focused": True, "specialWorkspace": {"name": "special:special"}}
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "monitors", return_value=[screen]), patch.object(c, "run") as run:
            with self.assertRaises(RuntimeError):
                c.capture({})
        run.assert_not_called()

    def test_a_refused_dispatch_is_an_error_even_with_exit_status_zero(self):
        with patch.object(c, "run", return_value=b"warning: =[C]:-1: hl.focus: window not found\n"):
            with self.assertRaises(RuntimeError):
                c.dispatch({}, "hl.dsp.focus({})")

    def test_a_window_that_does_not_take_focus_is_left_alone(self):
        answers = {"clients": b'[{"address": "0xa1", "mapped": true}]', "activewindow": b'{"address": "0xb2"}'}
        sent = []

        def run(argv, **_):
            if argv[1] == "dispatch":
                sent.append(argv[2])
                return b"ok\n"
            return answers[argv[-1]]
        with patch.object(c, "desktop_env", return_value={}), patch.object(c, "run", side_effect=run):
            with self.assertRaises(RuntimeError):
                c.window_control({"window": "0xa1", "action": "float"})
            with self.assertRaises(ValueError):
                c.window_close({"window": "0xdead"})
        self.assertEqual(len(sent), 1)
        self.assertIn("hl.dsp.focus", sent[0])


if __name__ == "__main__":
    unittest.main()
