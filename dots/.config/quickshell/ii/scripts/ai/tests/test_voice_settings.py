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
  checked: Config.options.dock.dimIcons; onCheckedChanged: Config.options.dock.dimIcons = checked
}
B {
  checked: !Config.options.island.disableWeather; onCheckedChanged: Config.options.island.disableWeather = !checked
}
C {
  checked: Config.options.bar.shadow && !Policy.blocked
}
D {
  checked: Config.options.lock.blur.enable; onCheckedChanged: Config.options.lock.blur.enable = checked
}
E {
  value: Config.options.dock.height; onValueChanged: Config.options.dock.height = value
}
F {
  currentValue: Config.options.dock.position; onSelected: v => { Config.options.dock.position = v }
}
G {
  value: Config.options.overview.scale * 100; onValueChanged: Config.options.overview.scale = value / 100
}
H {
  currentValue: Config.options.bar.corner; onSelected: v => { Config.options.bar.corner = v; Config.options.bar.notch = false }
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
            entry("dock.height", "Dock height", "int", range={"from": 30, "to": 100}, line=4),
            entry("dock.position", "Dock position", "enum", options=[{"label": "Bottom", "value": "bottom"}, {"label": "Left", "value": "left"}], line=5),
            entry("overview.scale", "Overview scale", "int", page="Overview", line=6),
            entry("bar.corner", "Bar corner style", "enum", page="Bar", line=7, options=[{"label": "Float", "value": 1}]),
            entry("dock.userCommand", "Dock click command", "bool"),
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

    def test_scaled_numbers_and_linked_choices_are_only_opened(self):
        for text in ("set overview scale to 80", "set bar corner style to float"):
            self.assertEqual(self.args(text)[0][0][0], "open", text)

    def test_protected_settings_are_neither_read_nor_changed(self):
        for text in ("turn on dock click command", "is dock click command on"):
            self.assertEqual(self.ask(text)["actions"], [], text)

    def live(self, values):
        path = Path(settings.SHELL, "config.json")
        path.write_text(json.dumps(values))
        patcher = mock.patch.object(settings, "CONFIG", path)
        patcher.start()
        self.addCleanup(patcher.stop)

    def talk(self, memory, text):
        found = settings.respond(text, memory)
        return found and ([a for _, a in found["actions"]], bool(found.get("confirm")), found["say"])

    def test_it_means_the_setting_just_talked_about(self):
        self.live({"dock": {"height": 56, "dimIcons": True}})
        memory = settings.Memory()
        self.talk(memory, "turn on dim inactive dock icons")
        self.assertEqual(self.talk(memory, "turn it off")[0], [["set", "dock.dimIcons", "false", "Dim inactive dock icons"]])
        self.talk(memory, "what is the dock height set to")
        self.assertEqual(self.talk(memory, "a bit higher")[:2], ([["set", "dock.height", "62", "Dock height"]], True))
        self.assertEqual(self.talk(memory, "set it to 40")[0], [["set", "dock.height", "40", "Dock height"]])

    def test_it_means_nothing_after_other_talk(self):
        memory = settings.Memory()
        self.talk(memory, "turn on dim inactive dock icons")
        self.assertIsNone(self.talk(memory, "tell me a joke"))
        self.assertIsNone(self.talk(memory, "turn it off"))

    def test_everyday_words_ask_first(self):
        self.live({"dock": {"height": 56}})
        self.assertEqual(self.talk(settings.Memory(), "make the dock bigger")[:2],
                         ([["set", "dock.height", "62", "Dock height"]], True))
        self.assertEqual(self.talk(settings.Memory(), "make the dock shorter")[0], [["set", "dock.height", "50", "Dock height"]])

    def test_a_switch_already_there_is_not_asked_about(self):
        self.live({"dock": {"dimIcons": True}})
        self.assertEqual(self.talk(settings.Memory(), "turn on dim inactive dock icons"),
                         ([], False, "Dim inactive dock icons is already on."))

    def test_listing_gives_values_and_no_protected_ones(self):
        self.live({"dock": {"height": 56, "dimIcons": False, "position": "left", "userCommand": True}})
        said = self.talk(settings.Memory(), "what can i change about the dock")[2]
        self.assertIn("Dock height, 56", said)
        self.assertIn("Dock position, Left", said)
        self.assertNotIn("command", said)

    def test_sentences_that_name_no_setting_are_left_alone(self):
        for text in ("turn off the lights", "turn off the tv", "hide the window", "set an alarm to wake me",
                     "show me the money", "enable it", "make dinner", "turn it off", "a bit higher", "make it bigger",
                     "make me a sandwich bigger", "stop hiding the truth", "use the force", "use your head",
                     "what can i change about my life", "what settings are there for happiness",
                     "choose a nice restaurant", "make the text of my email shorter"):
            self.assertIsNone(self.ask(text), text)

    def test_pages_open_by_name(self):
        self.assertEqual(self.args("open dock settings"), ([["open", "dock", "", ""]], False))

    def test_reading(self):
        self.assertEqual(self.args("what is the dock height set to")[0], [["read", "dock.height", "Dock height"]])


if __name__ == "__main__":
    unittest.main()
