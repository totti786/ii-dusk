pragma ComponentBehavior: Bound
import QtQuick
import qs.modules.common
import qs.modules.common.widgets

Rectangle {
id: badge
required property real diameter
property string label: ""
property string glyph: ""

readonly property real reach: Math.max(0, badge.diameter / 2 - badge.height / 2 - 1) / Math.SQRT2

x: badge.diameter / 2 + badge.reach + badge.height / 2 - badge.width
y: badge.diameter / 2 + badge.reach - badge.height / 2
width: Math.max(badge.height, badgeText.implicitWidth + 6)
height: 14
radius: badge.height / 2
color: Appearance.colors.colPrimary

MaterialSymbol {
    anchors.centerIn: parent
    visible: badge.glyph !== ""
    text: badge.glyph
    iconSize: 11
    fill: 1
    color: Appearance.colors.colOnPrimary
}

StyledText {
    id: badgeText
    anchors.centerIn: parent
    visible: badge.glyph === ""
    text: badge.label
    font.pixelSize: Appearance.font.pixelSize.smallest
    font.weight: Font.Bold
    color: Appearance.colors.colOnPrimary
}
}
