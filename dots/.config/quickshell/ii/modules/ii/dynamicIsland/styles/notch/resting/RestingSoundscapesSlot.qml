pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.dynamicIsland.bubble

// A soundscape mix: the lead sound, breathing while it plays, and the sleep timer's
// time left when one runs. A click pauses or resumes, a scroll sets the volume.
RestingSideSlot {
id: soundscapesSlot
sideId: "soundscapes"
contentWidth: soundscapesGlance.preferredWidth

AuxiliaryBubbleContent {
    id: soundscapesGlance
    anchors.verticalCenter: parent.verticalCenter
    width: soundscapesGlance.preferredWidth
    activityId: face.isPresent("soundscapes") ? "soundscapes" : ""
    diameter: face.glanceSize
    glanceOnly: true
    interactive: false
}

MouseArea {
    property real wheelDelta: 0
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: SoundscapesService.togglePlay()
    onWheel: wheel => {
        wheelDelta += wheel.angleDelta.y;
        if (Math.abs(wheelDelta) < 40)
            return;
        SoundscapesService.setMaster(Math.max(0, Math.min(1, SoundscapesService.master + (wheelDelta > 0 ? 0.05 : -0.05))));
        wheelDelta = 0;
    }
}
}
