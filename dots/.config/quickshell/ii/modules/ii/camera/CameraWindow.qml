pragma ComponentBehavior: Bound

import QtQuick
import Quickshell

import qs
import qs.services

FloatingWindow {
    contentItem.LayoutMirroring.enabled: Translation.isRtl
    contentItem.LayoutMirroring.childrenInherit: true
    id: root

    signal closeRequested()

    readonly property real screenWidth: root.screen?.width ?? 1920
    readonly property real screenHeight: root.screen?.height ?? 1080

    title: "ii Camera"
    // The shape of the picture, so a 16:9 camera fills the window without bars
    implicitWidth: Math.round(Math.min(Math.max(960, root.screenWidth * 0.58), root.screenWidth * 0.9, root.screenHeight * 0.85 * 16 / 9))
    implicitHeight: Math.round(root.implicitWidth * 9 / 16)
    minimumSize: Qt.size(520, 420)

    color: "black"
    visible: GlobalStates.cameraOpen && !GlobalStates.screenLocked

    property bool wasVisible: false

    onVisibleChanged: {
        if (root.visible) {
            root.wasVisible = true;
        } else if (root.wasVisible && !GlobalStates.screenLocked && GlobalStates.cameraOpen) {
            GlobalStates.cameraOpen = false;
        }
    }

    CameraContent {
        anchors.fill: parent
        onCloseRequested: root.closeRequested()
    }
}
