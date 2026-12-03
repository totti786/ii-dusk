"""Settings by voice: which setting a sentence names, and what may be flipped without asking."""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import voice_settings as settings  # noqa: E402

PAGE = '''A {
  checked: Config.options.dock.dimIcons
}
B {
  checked: !Config.options.island.disableWeather
}
C {
  checked: Config.options.bar.shadow && !Policy.blocked
}
D {
  checked: Config.options.lock.blur.enable; onCheckedChanged: Config.options.lock.blur.enable = checked
}
'''


def entry(key, label, kind="bool", page="Dock", line=0, **extra):
    lines = PAGE.splitlines(True)
    start = sum(len(x) for x in lines[:line * 3])
    return {"key": key, "label": label, "type": kind, "pageName": page, "pageId": page.lower(), "sectionTitle": "Look",
            "source": "page.qml", "blockStart": start, "blockEnd": start + sum(len(x) for x in lines[line * 3:line * 3 + 3]), **extra}


class Settings(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        Path(root.name, "page.qml").write_text(PAGE)
        index = Path(root.name, "index.json")
        index.write_text(json.dumps({"entries": [
            entry("dock.dimIcons", "Dim inactive dock icons"),
            entry("island.disableWeather", "Weather", page="Island", line=1),
            entry("bar.shadow", "Bar drop shadow", page="Bar", line=2),
            entry("lock.blur.enable", "Enable blur", page="Lock Screen", line=3),
            entry("dock.height", "Dock height", "int", range={"from": 30, "to": 100}),
            entry("dock.position", "Dock position", "enum", options=[{"label": "Bottom", "value": "bottom"}, {"label": "Left", "value": "left"}]),
            entry("night.light", "Night light indicator", page="Overlays"),
        ]}))
        for patcher in (mock.patch.object(settings, "INDEX", index), mock.patch.object(settings, "SHELL", Path(root.name)),
                        mock.patch.object(settings, "CONFIG", Path(root.name, "missing.json"))):
            patcher.start()
            self.addCleanup(patcher.stop)
        settings._cache.update(stamp=None, entries=[])
        self.addCleanup(lambda: settings._cache.update(stamp=None, entries=[]))

    def ask(self, text):
        return settings.respond(text, settings.Memory())

    def args(self, text):
        found = self.ask(text)
        return [a for _, a in found["actions"]], bool(found.get("confirm"))

    def test_a_clearly_named_switch_flips_at_once(self):
        self.assertEqual(self.args("turn on dim inactive dock icons"),
                         ([["set", "dock.dimIcons", "true", "Dim inactive dock icons"]], False))
        self.assertEqual(self.args("enable lock blur"), ([["set", "lock.blur.enable", "true", "Enable blur"]], False))

    def test_an_inverted_switch_stores_the_opposite(self):
        self.assertEqual(self.args("turn on weather in the island"),
                         ([["set", "island.disableWeather", "false", "Weather", "inverted"]], False))

    def test_a_switch_the_page_computes_is_only_opened(self):
        actions, _ = self.args("turn off the bar drop shadow")
        self.assertEqual(actions[0][0], "open")

    def test_numbers_and_choices_wait_for_yes(self):
        self.assertEqual(self.args("set dock height to 60"), ([["set", "dock.height", "60", "Dock height"]], True))
        self.assertEqual(self.args("set the dock position to left"), ([["set", "dock.position", '"left"', "Dock position"]], True))
        self.assertIn("30 to 100", self.ask("set dock height to 500")["say"])

    def test_sentences_that_name_no_setting_are_left_alone(self):
        for text in ("turn off the lights", "turn off the tv", "hide the window", "set an alarm to wake me",
                     "show me the money", "enable it", "make dinner"):
            self.assertIsNone(self.ask(text), text)

    def test_pages_open_by_name(self):
        self.assertEqual(self.args("open dock settings"), ([["open", "dock", "", ""]], False))

    def test_reading(self):
        self.assertEqual(self.args("what is the dock height set to")[0], [["read", "dock.height", "Dock height"]])


if __name__ == "__main__":
    unittest.main()
