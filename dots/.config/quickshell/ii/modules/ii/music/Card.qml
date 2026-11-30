import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/** A cover with a title under it: a recommendation, an album, an artist. */
Item {
    id: root

    property string path: ""
    property string title: ""
    property string subtitle: ""
    property real coverSize: 150
    /// An artist: a round picture, no play button, the name centred under it
    property bool round: false
    /// A song or album whose artist names should open their pages; otherwise `subtitle` is plain text
    property var track: null
    property string symbol: "music_note"

    signal activated()

    implicitWidth: root.coverSize + 20
    implicitHeight: root.coverSize + 72

    Rectangle {
        anchors.fill: parent
        radius: AudioPlayerStyle.radiusPane
        color: hover.hovered ? AudioPlayerStyle.colHover : Qt.alpha(AudioPlayerStyle.colHover, 0)
        Behavior on color {
            enabled: !Appearance.reducedMotion
            ColorAnimation { duration: 120 }
        }
    }

    HoverHandler {
        id: hover
        cursorShape: Qt.PointingHandCursor
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.activated()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 8

        RoundedCover {
            Layout.preferredWidth: root.coverSize
            Layout.preferredHeight: root.coverSize
            radius: root.round ? root.coverSize / 2 : AudioPlayerStyle.radiusBlock
            symbol: root.round ? "artist" : root.symbol
            path: root.path
            seed: root.title

            Rectangle {
                visible: !root.round && hover.hovered
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 10
                width: 40
                height: 40
                radius: 20
                color: Appearance.colors.colPrimary
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: "play_arrow"
                    fill: 1
                    iconSize: 24
                    color: Appearance.colors.colOnPrimary
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0
            StyledText {
                Layout.fillWidth: true
                text: root.title
                color: Appearance.colors.colOnSurface
                font.pixelSize: 14
                font.weight: Font.Bold
                font.variableAxes: AudioPlayerStyle.axesRound
                horizontalAlignment: root.round ? Text.AlignHCenter : Text.AlignLeft
                elide: Text.ElideRight
            }
            ArtistLink {
                visible: root.track !== null
                Layout.fillWidth: true
                track: root.track
                pixelSize: 12
                color: Appearance.colors.colSubtext
            }
            StyledText {
                visible: root.track === null
                Layout.fillWidth: true
                text: root.subtitle
                color: Appearance.colors.colSubtext
                font.pixelSize: 12
                horizontalAlignment: root.round ? Text.AlignHCenter : Text.AlignLeft
                elide: Text.ElideRight
            }
        }
        Item { Layout.fillHeight: true }
    }
}
