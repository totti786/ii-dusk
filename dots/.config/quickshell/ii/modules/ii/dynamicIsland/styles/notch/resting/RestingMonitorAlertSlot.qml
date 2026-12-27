pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.dynamicIsland.bubble

// CPU or memory held high: the alert disc. A click opens the monitor.
RestingSideSlot {
id: monitorAlertSlot
sideId: "monitorAlert"
contentWidth: face.glanceSize

AuxiliaryBubbleContent {
    anchors.verticalCenter: parent.verticalCenter
    width: face.glanceSize
    activityId: face.isPresent("monitorAlert") ? "monitorAlert" : ""
    diameter: face.glanceSize
    glanceOnly: true
    interactive: false
}

MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: GlobalStates.openSystemMonitor("")
}
}
