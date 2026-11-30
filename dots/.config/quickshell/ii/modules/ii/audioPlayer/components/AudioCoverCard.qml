pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets

/** An album or an artist in a grid */
Item {
    id: root

    property string name: ""
    property string detail: ""
    property string artUrl: ""
    property bool round: false
    signal activated()

    Rectangle {
        anchors.fill: parent
        anchors.margins: 4
        radius: AudioPlayerStyle.radiusPane
        color: area.containsMouse ? AudioPlayerStyle.colHover : Qt.alpha(AudioPlayerStyle.colHover, 0)
        Behavior on color {
            enabled: !Appearance.reducedMotion
            ColorAnimation { duration: 120 }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 8

            AudioArt {
                Layout.fillWidth: true
                Layout.preferredHeight: width
                source: root.artUrl
                seed: root.name
                symbol: root.round ? "artist" : "album"
                radius: root.round ? width / 2 : AudioPlayerStyle.radiusBlock
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                StyledText {
                    Layout.fillWidth: true
                    text: root.name
                    horizontalAlignment: root.round ? Text.AlignHCenter : Text.AlignLeft
                    font.pixelSize: 14
                    font.weight: Font.Bold
                    font.variableAxes: AudioPlayerStyle.axesRound
                    color: Appearance.colors.colOnSurface
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.detail
                    horizontalAlignment: root.round ? Text.AlignHCenter : Text.AlignLeft
                    font.pixelSize: 12
                    color: Appearance.colors.colSubtext
                    elide: Text.ElideRight
                }
            }
            Item { Layout.fillHeight: true }
        }

        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.activated()
        }
    }
}
