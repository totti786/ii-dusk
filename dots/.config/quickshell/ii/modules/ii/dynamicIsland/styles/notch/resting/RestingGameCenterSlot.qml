pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.dynamicIsland.bubble

// Now playing: the controller glyph and the session's time. A click opens the game in
// Games.
RestingSideSlot {
id: gameCenterSlot
sideId: "gameCenter"
contentWidth: gameCenterGlance.preferredWidth

AuxiliaryBubbleContent {
    id: gameCenterGlance
    anchors.verticalCenter: parent.verticalCenter
    width: gameCenterGlance.preferredWidth
    activityId: face.isPresent("gameCenter") ? "gameCenter" : ""
    diameter: face.glanceSize
    glanceOnly: true
    interactive: false
}

MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: GameCenterSession.openInGameCenter()
}
}
