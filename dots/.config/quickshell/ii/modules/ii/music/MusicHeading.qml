import QtQuick

import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/** The name over a section of a page */
StyledText {
    horizontalAlignment: Text.AlignLeft
    font.family: Appearance.font.family.title
    font.pixelSize: 18
    font.variableAxes: AudioPlayerStyle.axesDisplay
    color: Appearance.colors.colOnSurface
    elide: Text.ElideRight
}
