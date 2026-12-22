//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000
//@ pragma Env QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1

// Disks: standalone shell app, a replacement for gnome-disks. Talks to udisks2
// through scripts/disks/diskctl.py, so nothing here needs root; polkit prompts
// are answered by the shell's agent.
//   qs -p ~/.config/quickshell/ii/apps/disks.qml [ipc call disks open]

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.disks

ApplicationWindow {
    id: root

    readonly property real screenWidth: Screen.width || 1920
    readonly property real screenHeight: Screen.height || 1080

    visible: true
    title: "Disks"
    width: Math.round(Math.min(1180, root.screenWidth * 0.9))
    height: Math.round(Math.min(760, root.screenHeight * 0.85))
    minimumWidth: ClockStyle.windowMinWidth
    minimumHeight: ClockStyle.windowMinHeight
    color: ClockStyle.colBackground
    contentItem.LayoutMirroring.enabled: Translation.isRtl
    contentItem.LayoutMirroring.childrenInherit: true

    onClosing: Qt.quit()

    IpcHandler {
        target: "disks"

        function open(): void {
            root.raise();
            root.requestActivate();
            DisksService.refresh();
        }

        function quit(): void {
            Qt.quit();
        }
    }

    ScreenFitScale {
        anchors.fill: parent
        focus: true
        screen: root.screen

        DisksContent {
            anchors.fill: parent
            focus: true
            onCloseRequested: Qt.quit()
        }
    }
}
