pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** The mediator browser as a full-screen overlay on the focused monitor. */
PanelWindow {
    contentItem.LayoutMirroring.enabled: Translation.isRtl
    contentItem.LayoutMirroring.childrenInherit: true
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
    WlrLayershell.namespace: "quickshell:mediator"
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
            color: Qt.rgba(Appearance.colors.colLayer0.r, Appearance.colors.colLayer0.g, Appearance.colors.colLayer0.b, 0.9)
            MouseArea {
                anchors.fill: parent
                onClicked: root.closeRequested()
            }
        }

        // Swallows clicks on the empty parts of the browser, so only the margin around it dismisses.
        MouseArea {
            anchors.fill: browser
        }

        MediatorBrowser {
            id: browser
            anchors { fill: parent; leftMargin: parent.width * 0.06; rightMargin: parent.width * 0.06; topMargin: 56; bottomMargin: 12 }
            overlay: true
            onCloseRequested: root.closeRequested()
            onWindowRequested: root.windowRequested()
        }
    }
}
