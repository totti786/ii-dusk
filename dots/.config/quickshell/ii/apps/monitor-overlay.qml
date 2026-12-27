//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000

// ii System Monitor over the whole screen (Ctrl+Shift+Return): the same pages as apps/monitor.qml
// on a large surface above a dimmed desktop. Esc, the close button or a click outside closes it.
// It runs in its own qs -p process and stays ready for half a minute after closing.
//   qs -p ~/.config/quickshell/ii/apps/monitor-overlay.qml [ipc call monitorOverlay toggle|quit]

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.monitor

ShellRoot {
    id: root

    property bool shown: true

    function open(): void {
        linger.stop();
        root.shown = true;
    }

    function close(): void {
        root.shown = false;
        linger.restart();
    }

    // This surface is above every workspace, so a special workspace opening would stay hidden
    // behind it. The event is "id,name,monitor", with an empty name when one closes.
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "activespecialv2" && root.shown && String(event.data).split(",")[1])
                root.close();
        }
    }

    Timer {
        id: linger
        interval: 30000
        onTriggered: Qt.quit()
    }

    IpcHandler {
        target: "monitorOverlay"

        function toggle(): void {
            if (root.shown)
                root.close();
            else
                root.open();
        }

        function quit(): void {
            Qt.quit();
        }
    }

    LazyLoader {
        active: root.shown

        component: PanelWindow {
            id: panel
            contentItem.LayoutMirroring.enabled: Translation.isRtl
            contentItem.LayoutMirroring.childrenInherit: true

            screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "quickshell:monitorOverlay"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
            color: "transparent"
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Rectangle {
                anchors.fill: parent
                color: Qt.rgba(0, 0, 0, 0.5)
                MouseArea {
                    anchors.fill: parent
                    onClicked: root.close()
                }
            }

            Rectangle {
                id: surface
                anchors.centerIn: parent
                width: Math.min(panel.width - 48, Math.max(900, panel.width * 0.9))
                height: Math.min(panel.height - 48, Math.max(640, panel.height * 0.9))
                radius: 28
                color: MonitorStyle.bg

                // Swallows clicks so the surface itself does not close the overlay
                MouseArea {
                    anchors.fill: parent
                }

                ScreenFitScale {
                    anchors.fill: parent
                    anchors.margins: 6
                    focus: true
                    screen: panel.screen

                    MonitorAppContent {
                        anchors.fill: parent
                        focus: true
                        onCloseRequested: root.close()
                    }
                }
            }
        }
    }
}
