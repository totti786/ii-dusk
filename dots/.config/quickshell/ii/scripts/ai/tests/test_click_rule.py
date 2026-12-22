import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import click_rule as rule

MARKS = [{"n": 1, "text": "Network"}, {"n": 2, "text": "Network", "role": "button"},
         {"n": 3, "text": "Open"}, {"n": 4, "text": "Open"}, {"n": 5, "text": "Delete account", "role": "button"}]


class Wanted(unittest.TestCase):
    def test_plain_requests(self):
        for said, names in (("Click Network.", ["network"]),
                            ("can you press the Downloads button", ["downloads button", "downloads"]),
                            ("tap on New Tab please", ["new tab"]),
                            ("Click the history tab", ["history tab", "history"])):
            self.assertEqual(rule.wanted(said), names, said)

    def test_left_to_the_model(self):
        for said in ("press enter", "press control c", "click that", "click delete", "click the send button",
                     "click OK", "click save and close", "click the link next to the logo",
                     "open the network settings", "click the first result in the list of files"):
            self.assertEqual(rule.wanted(said), [], said)


class Pick(unittest.TestCase):
    def test_control_wins_and_twins_are_refused(self):
        self.assertEqual(rule.pick(MARKS, ["network"])["n"], 2)
        self.assertEqual(rule.pick(MARKS, ["network tab", "network"])["n"], 2)
        self.assertIsNone(rule.pick(MARKS, ["open"]))
        self.assertIsNone(rule.pick(MARKS, ["missing"]))


class Respond(unittest.TestCase):
    def run_rule(self, said, allowed=True, result=None):
        with patch.object(rule, "allowed", return_value=allowed), \
                patch.object(rule.companion, "desktop_env", return_value={}), \
                patch.object(rule.companion, "run", return_value=json.dumps({"address": "0xaa"})), \
                patch.object(rule.companion.screen_marks, "capture_window", return_value=(b"", {"capture": "c", "marks": MARKS})), \
                patch.object(rule.companion.screen_marks, "stop_reader") as stop, \
                patch.object(rule.companion, "perform_input", return_value=result or {"text": "ok", "isError": False}) as act:
            return rule.respond(said), act, stop

    def test_clicks_the_one_match(self):
        done, act, stop = self.run_rule("click network")
        self.assertEqual(done, "Network")
        self.assertEqual(act.call_args.args[1]["mark"], 2)
        stop.assert_not_called()

    def test_never_clicks_without_permission_or_a_single_match(self):
        for said, allowed in (("click network", False), ("click open", True), ("click missing", True)):
            done, act, _ = self.run_rule(said, allowed)
            self.assertIsNone(done, said)
            act.assert_not_called()

    def test_pixels_are_read_only_when_the_app_does_not_list_the_name(self):
        listed = [{"n": 1, "text": "Downloads", "role": "button"}]
        twins = [{"n": 1, "text": "Open", "role": "button"}, {"n": 2, "text": "Open", "role": "button"}]
        for said, controls, clicked, reads in (("click downloads", listed, "Downloads", [False]),
                                               ("click open", twins, None, [False]),
                                               ("click network", listed, "Network", [False, True])):
            seen = []

            def capture(env, address, text=True):
                seen.append(text)
                return b"", {"capture": "c", "marks": MARKS if text else controls}

            with patch.object(rule, "allowed", return_value=True), \
                    patch.object(rule.companion, "desktop_env", return_value={}), \
                    patch.object(rule.companion, "run", return_value=json.dumps({"address": "0xaa"})), \
                    patch.object(rule.companion.screen_marks, "capture_window", side_effect=capture), \
                    patch.object(rule.companion.screen_marks, "stop_reader"), \
                    patch.object(rule.companion, "perform_input", return_value={"isError": False}):
                self.assertEqual(rule.respond(said), clicked, said)
            self.assertEqual(seen, reads, said)

    def test_failed_click_goes_to_the_model(self):
        done, _, stop = self.run_rule("click network", result={"text": "no", "isError": True})
        self.assertIsNone(done)
        stop.assert_called()


if __name__ == "__main__":
    unittest.main()
