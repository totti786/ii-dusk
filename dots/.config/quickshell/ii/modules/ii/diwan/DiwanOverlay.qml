pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

import qs
import qs.modules.common
import qs.modules.common.widgets
import qs.services

/// The poetry reader as a full-screen overlay on the focused monitor.
PanelWindow {
    id: root

    signal closeRequested()
    signal windowRequested()

    /// False while the overlay animates away; `dismissed()` follows
    property bool presented: true
    signal dismissed()
    mask: root.presented ? null : nothing
    Region { id: nothing }

    screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "quickshell:diwan"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.presented ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    color: "transparent"
    anchors { top: true; bottom: true; left: true; right: true }

    OverlayStage {
        id: stage
        anchors.fill: parent
        open: root.presented
        onClosed: root.dismissed()
        backdrop: Rectangle {
            anchors.fill: parent
            color: Qt.rgba(Appearance.colors.colLayer0.r, Appearance.colors.colLayer0.g, Appearance.colors.colLayer0.b, 1)
        }

        DiwanReader {
            anchors.fill: parent
            onCloseRequested: root.closeRequested()
            onWindowRequested: root.windowRequested()
        }
    }
}
