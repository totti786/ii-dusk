pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components
import "MusicFormat.js" as Fmt

/** One song: cover, title and artist, and what can be done with it. */
Item {
    id: root

    required property var track
    property int rowIndex: 0
    property bool current: MusicService.hasTrack && MusicService.track.id === root.track.id
    property bool removable: false
    property bool showIndex: false
    /// Too little room to show the buttons beside the title
    readonly property bool narrow: root.width < 440

    readonly property color foreground: root.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
    readonly property color faded: root.current ? Qt.alpha(Appearance.colors.colOnSecondaryContainer, 0.8) : Appearance.colors.colSubtext

    signal activated()
    signal removeRequested()

    // A handler, not an area's hover: a button over the row takes the hover from the row's
    // area, which hid the buttons and made the row flicker.
    readonly property bool hovered: rowHover.hovered

    implicitHeight: 58

    HoverHandler {
        id: rowHover
    }

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: 1
        anchors.bottomMargin: 1
        radius: height / 2
        color: root.current ? Appearance.colors.colSecondaryContainer
            : (root.hovered ? AudioPlayerStyle.colHover : Qt.alpha(AudioPlayerStyle.colHover, 0))
        Behavior on color {
            enabled: !Appearance.reducedMotion
            ColorAnimation { duration: 120 }
        }
    }

    // Under the row's buttons, so theirs win
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.activated()
    }

    component RowButton: AudioIconButton {
        size: 36
        iconSize: 19
        foreground: root.foreground
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: root.narrow ? 12 : 18
        spacing: root.narrow ? 8 : 12

        StyledText {
            visible: root.showIndex && !root.narrow
            Layout.preferredWidth: 30
            horizontalAlignment: Text.AlignHCenter
            text: root.rowIndex + 1
            font.pixelSize: 13
            font.variableAxes: AudioPlayerStyle.axesCondensed
            color: root.faded
        }

        RoundedCover {
            Layout.preferredWidth: 42
            Layout.preferredHeight: 42
            radius: root.current ? 21 : AudioPlayerStyle.radiusArt
            path: root.track.thumb ?? ""
            seed: root.track.album || root.track.title || ""
            Behavior on radius {
                enabled: !Appearance.reducedMotion
                animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
            }

            Rectangle {
                anchors.fill: parent
                visible: root.current || root.hovered
                color: root.current ? Appearance.colors.colPrimary : Appearance.colors.colSecondaryContainer
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: !root.current ? "play_arrow" : (MusicService.playing ? "equalizer" : "pause")
                    fill: 1
                    iconSize: 22
                    color: root.current ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondaryContainer
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1
            StyledText {
                Layout.fillWidth: true
                text: root.track.title ?? ""
                horizontalAlignment: Text.AlignLeft
                color: root.foreground
                font.pixelSize: 14
                font.weight: root.current ? Font.Bold : Font.Medium
                elide: Text.ElideRight
            }
            ArtistLink {
                Layout.fillWidth: true
                track: root.track
                suffix: root.track.album ? " · " + root.track.album : ""
                pixelSize: 12
                color: root.faded
                hoverColor: root.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colPrimary
            }
        }

        MaterialSymbol {
            visible: (root.track.cached ?? false) && !MusicService.isDownloaded(root.track.id)
                && !MusicService.isDownloading(root.track.id)
            text: "offline_pin"
            iconSize: 18
            color: root.faded
        }

        RowButton {
            visible: root.hovered && !root.removable && !root.narrow
            symbol: "queue_music"
            tip: Translation.tr("Play next")
            onClicked: MusicService.enqueue(root.track, true)
        }
        RowButton {
            visible: root.hovered && !root.removable
            symbol: "playlist_add"
            tip: Translation.tr("Add to queue")
            onClicked: MusicService.enqueue(root.track, false)
        }
        RowButton {
            visible: root.removable && root.hovered && !root.current
            symbol: "close"
            tip: Translation.tr("Remove from the queue")
            onClicked: root.removeRequested()
        }

        RowButton {
            readonly property bool done: MusicService.isDownloaded(root.track.id)
            readonly property bool busy: MusicService.isDownloading(root.track.id)
            visible: done || busy || (root.hovered && !root.narrow)
            symbol: done ? "download_done" : busy ? "downloading" : "download"
            foreground: done && !root.current ? Appearance.colors.colPrimary : root.foreground
            tip: done ? Translation.tr("Remove the download") : Translation.tr("Download for offline")
            onClicked: MusicService.toggleDownload(root.track)
        }

        RowButton {
            readonly property bool on: MusicService.isFav(root.track.id)
            visible: on || root.hovered
            symbol: "favorite"
            filled: on
            foreground: on ? Appearance.colors.colError : root.foreground
            tip: on ? Translation.tr("Remove from favourites") : Translation.tr("Favourite")
            onClicked: MusicService.toggleFav(root.track)
        }

        StyledText {
            Layout.preferredWidth: 44
            horizontalAlignment: Text.AlignRight
            text: Fmt.time(root.track.duration)
            color: root.foreground
            font.pixelSize: 13
            font.weight: Font.DemiBold
            font.variableAxes: AudioPlayerStyle.axesCondensed
        }
    }
}
