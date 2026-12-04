"""Contract tests for the battery-full announcement.

Where an island is drawn, its battery banner is the only announcement: no desktop
notification, and nothing at all for a pack that was already full when the shell started.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
BATTERY = ROOT / "services/Battery.qml"
SOURCE = ROOT / "modules/ii/dynamicIsland/core/sources/BatterySource.qml"
POLICY = ROOT / "modules/ii/dynamicIsland/core/IslandPolicy.qml"
STATES = ROOT / "GlobalStates.qml"


class BatteryIslandNotificationTest(unittest.TestCase):
    def setUp(self):
        self.battery = BATTERY.read_text(encoding="utf-8")
        self.source = SOURCE.read_text(encoding="utf-8")
        self.policy = POLICY.read_text(encoding="utf-8")
        self.states = STATES.read_text(encoding="utf-8")

    def test_ownership_is_published_by_the_policy(self):
        # Read from the island's own answer rather than re-derived in the service.
        self.assertIn('property: "islandOwnsBattery"', self.policy)
        self.assertIn("property bool islandOwnsBattery: false", self.states)

    def test_a_full_charge_goes_to_the_island(self):
        self.assertIn("signal chargedReached(string title, string body, string icon)", self.battery)
        owns = self.battery.split("readonly property bool islandAnnouncesCharged:", 1)[1].split("/**", 1)[0]
        self.assertIn("GlobalStates.islandOwnsBattery", owns)
        # Its surface has to exist at all (the Tablet shell draws none).
        self.assertIn("StartupState.islandReady", owns)
        # A fullscreen window must not bring the notification back.
        self.assertNotIn("focusedWindowFullscreen", owns)
        # Both ways of reaching full go there.
        self.assertEqual(self.battery.count('"battery_full", true)'), 2)

    def test_a_refused_banner_is_retried_not_notified(self):
        self.assertIn("function announce(reason): bool", self.source)
        handler = self.source.split("function onChargedReached", 1)[1].split("}", 1)[0]
        self.assertIn("source._retry.restart()", handler)
        self.assertNotIn("Battery.notify(", self.source)

    def test_a_pack_already_full_at_start_is_not_news(self):
        start = self.battery.split("if (!root.chargedSettled) {", 1)[1].split("return;", 1)[0]
        self.assertIn("root.chargedArmed = false;", start)
        self.assertNotIn("announceCharged", start)

    def test_the_end_of_charge_is_not_announced_twice(self):
        # The banner must be spent on the service's announcement alone: a second one here
        # would hit the cooldown and push the event into a notification as a duplicate.
        self.assertIn("if (Battery.isFullyCharged || Battery.chargeLimitReached)", self.source)

    def test_the_soft_reminder_stays_a_notification(self):
        # The island's banner reads "Charging" below the end of charge, so the "consider
        # unplugging" level has nothing on the island to say it.
        reminder = self.battery.split("if (opts.full <= 100 && level >= opts.full)", 1)[1].split("}", 1)[0]
        self.assertIn("root.chargedArmed = false;", reminder)
        self.assertNotIn(", true)", reminder)


if __name__ == "__main__":
    unittest.main()
