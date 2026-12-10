"""Static contracts for idle CPU/GPU/RAM lifecycle and demand-driven services."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class IdlePerformanceLifecycleContractTests(unittest.TestCase):
    def read(self, path: str) -> str:
        return (ROOT / path).read_text(encoding="utf-8")

    def test_consumer_gated_services_share_lease_contract(self):
        for rel in (
            "services/CavaService.qml",
            "services/PortWatcher.qml",
            "services/AiPlanUsage.qml",
        ):
            src = self.read(rel)
            self.assertIn("property int consumerRequests: 0", src, rel)
            self.assertIn("function requestConsumer(on: bool)", src, rel)
            self.assertIn("consumerRequests > 0", src, rel)

        lease = self.read("services/ConsumerLease.qml")
        self.assertIn("Component.onDestruction", lease)
        self.assertIn("requestConsumer", lease)

    def test_cava_consumers_hold_leases_and_gate_visibility(self):
        consumers = (
            "modules/ii/dynamicIsland/styles/notch/resting/RestingMediaVizSlot.qml",
            "modules/ii/dynamicIsland/widgets/FloatingNotchMedia.qml",
            "modules/ii/bar/widgets/media/NeuralMedia.qml",
            "modules/ii/verticalBar/VerticalNeuralMedia.qml",
            "modules/ii/mediaControls/MediaControls.qml",
            "modules/ii/easyEffects/components/TopographyField.qml",
            "modules/ii/background/MediaMode.qml",
            "modules/ii/background/widgets/media/MediaWidget.qml",
            "modules/ii/background/widgets/visualizer/VisualizerWidget.qml",
            "modules/common/quickToggles/androidStyle/media/AndroidMediaCircleToggle.qml",
        )
        for rel in consumers:
            src = self.read(rel)
            self.assertIn("service: CavaService", src, rel)

    def test_background_fullscreen_checks_use_shared_hyprland_helper(self):
        for rel in (
            "modules/ii/background/BackgroundRoot.qml",
            "modules/ii/background/BackgroundWidgetsWindow.qml",
        ):
            src = self.read(rel)
            self.assertIn("HyprlandData.monitorHasFullscreenWindow", src, rel)
            self.assertNotIn("w.fullscreen === 3", src, rel)


if __name__ == "__main__":
    unittest.main()
