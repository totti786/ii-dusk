import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: root

    function dismissResult() {
        const path = GlobalStates.screenshotOverlayImagePath;
        const saved = GlobalStates.screenshotOverlaySavedPath === path;
        GlobalStates.screenshotOverlayOpen = false;
        GlobalStates.screenshotOverlayImagePath = "";
        GlobalStates.screenshotOverlaySavedPath = "";
        GlobalStates.screenshotOverlayMonitor = "";
        if (!saved && (path.startsWith(Directories.screenshotTemp + "/snip-") || path.startsWith("/tmp/quickshell-snip-")))
            Quickshell.execDetached(["rm", "-f", "--", path]);
    }

    ShellPopupLoader {
        id: popupLoader
        fadeIn: true
        wanted: GlobalStates.screenshotOverlayOpen

        sourceComponent: PanelWindow {
            id: popupWindow
            color: "transparent"
            visible: true
            screen: {
                const target = GlobalStates.screenshotOverlayMonitor;
                if (target) {
                    const captured = Quickshell.screens.find(s => s.name === target);
                    if (captured) return captured;
                }
                const focused = Quickshell.Hyprland?.focusedMonitor?.name;
                if (focused) {
                    const s = Quickshell.screens.find(s => s.name === focused);
                    if (s) return s;
                }
                return Quickshell.screens[0];
            }

            WlrLayershell.namespace: "quickshell:screenshotOverlay"
            WlrLayershell.layer: WlrLayer.Overlay
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0

            anchors {
                bottom: true
                left: BarPlacement.vertical ? (BarPlacement.bottom ? false : true) : true
                right: false
                top: false
            }

            margins {
                bottom: BarPlacement.vertical ? Appearance.sizes.hyprlandGapsOut : (BarPlacement.bottom ? Appearance.sizes.barHeight + Appearance.sizes.hyprlandGapsOut : Appearance.sizes.hyprlandGapsOut)
                left: BarPlacement.vertical ? Appearance.sizes.verticalBarWidth : Appearance.sizes.hyprlandGapsOut
                top: 0
                right: 0
            }

            implicitWidth: popupContent.implicitWidth
            implicitHeight: popupContent.implicitHeight
            mask: popupContent.inputRegion

            ScreenshotOverlayContent {
                id: popupContent
                onDismissed: root.dismissResult()
            }
        }
    }

    Connections {
        target: GlobalStates
        function onDashboardPanelOpenChanged() {
            if (GlobalStates.dashboardPanelOpen) {
                GlobalStates.screenshotOverlayOpen = false;
                GlobalStates.screenshotOverlayImagePath = "";
            }
        }
        function onPoliciesPanelOpenChanged() {
            if (GlobalStates.policiesPanelOpen)
                root.dismissResult();
        }
    }
}
