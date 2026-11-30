pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** One song in the library or the queue */
Item {
    id: root

    property string title: ""
    property string artist: ""
    property string album: ""
    property real durationSec: 0
    property string artUrl: ""
    property bool current: false
    property bool playing: false
    /// Width of the album column; 0 hides it
    property real albumWidth: 0
    /// Position in the queue; 0 shows none
    property int number: 0
    property bool removable: false
    signal activated()
    signal removeRequested()

    readonly property color foreground: root.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
    readonly property color faded: root.current ? Qt.alpha(Appearance.colors.colOnSecondaryContainer, 0.8) : Appearance.colors.colSubtext

    implicitHeight: 58

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: 1
        anchors.bottomMargin: 1
        radius: height / 2
        color: root.current ? Appearance.colors.colSecondaryContainer
            : (hover.hovered ? AudioPlayerStyle.colHover : Qt.alpha(AudioPlayerStyle.colHover, 0))
        Behavior on color {
            enabled: !Appearance.reducedMotion
            ColorAnimation { duration: 120 }
        }
    }

    HoverHandler {
        id: hover
        cursorShape: Qt.PointingHandCursor
    }

    // Under the row's buttons, so theirs win
    MouseArea {
        anchors.fill: parent
        onClicked: root.activated()
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: root.removable ? 10 : 22
        spacing: 14

        StyledText {
            Layout.preferredWidth: 30
            visible: root.number > 0
            text: root.number
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: 13
            font.variableAxes: AudioPlayerStyle.axesCondensed
            color: root.faded
        }

        AudioArt {
            id: art
            Layout.preferredWidth: 42
            Layout.preferredHeight: 42
            source: root.artUrl
            seed: root.album || root.title
            radius: root.current ? 21 : AudioPlayerStyle.radiusArt
            Behavior on radius {
                enabled: !Appearance.reducedMotion
                animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
            }

            Rectangle {
                anchors.fill: parent
                visible: root.current
                color: Appearance.colors.colPrimary
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: root.playing ? "equalizer" : "pause"
                    iconSize: 22
                    fill: 1
                    color: Appearance.colors.colOnPrimary
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1
            StyledText {
                Layout.fillWidth: true
                text: root.title
                horizontalAlignment: Text.AlignLeft
                font.pixelSize: 14
                font.weight: root.current ? Font.Bold : Font.Medium
                color: root.foreground
                elide: Text.ElideRight
            }
            StyledText {
                Layout.fillWidth: true
                text: root.artist || Translation.tr("Unknown artist")
                horizontalAlignment: Text.AlignLeft
                font.pixelSize: 12
                color: root.faded
                elide: Text.ElideRight
            }
        }

        StyledText {
            Layout.preferredWidth: root.albumWidth
            visible: root.albumWidth > 0
            text: root.album
            horizontalAlignment: Text.AlignLeft
            font.pixelSize: 13
            color: root.faded
            elide: Text.ElideRight
        }

        StyledText {
            Layout.preferredWidth: 52
            horizontalAlignment: Text.AlignRight
            text: AudioPlayerStyle.formatTime(root.durationSec)
            font.pixelSize: 13
            font.weight: Font.DemiBold
            font.variableAxes: AudioPlayerStyle.axesCondensed
            color: root.foreground
        }

        // Keeps its place when hidden, so the times stay in one column
        Item {
            visible: root.removable
            Layout.preferredWidth: 36
            Layout.preferredHeight: 36
            AudioIconButton {
                visible: !root.current
                size: 36
                iconSize: 18
                symbol: "close"
                tip: Translation.tr("Remove from queue")
                onClicked: root.removeRequested()
            }
        }
    }
}
