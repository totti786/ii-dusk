pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.dynamicIsland.bubble

// Quick Share: the phone glyph, rippling while the PC is visible. A click opens its window.
RestingSideSlot {
id: quickShareSlot
sideId: "quickShare"
contentWidth: face.glanceSize

AuxiliaryBubbleContent {
    anchors.verticalCenter: parent.verticalCenter
    width: face.glanceSize
    activityId: face.isPresent("quickShare") ? "quickShare" : ""
    diameter: face.glanceSize
    glanceOnly: true
    interactive: false
}

MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: GlobalStates.openQuickShareApp()
}
}
