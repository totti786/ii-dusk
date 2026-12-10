pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.dynamicIsland.bubble

// A Discord call: headset state and headcount, with a speaking or muted outline. A
// click is the mute key, the one thing worth doing to a call without opening anything.
RestingSideSlot {
id: discordSlot
sideId: "discordVoice"
contentWidth: discordGlance.preferredWidth

AuxiliaryBubbleContent {
    id: discordGlance
    anchors.verticalCenter: parent.verticalCenter
    width: discordGlance.preferredWidth
    activityId: face.isPresent("discordVoice") ? "discordVoice" : ""
    diameter: face.glanceSize
    glanceOnly: true
}

MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: DiscordVoiceActivity.setMuted(!DiscordVoiceActivity.muted)
}
}
