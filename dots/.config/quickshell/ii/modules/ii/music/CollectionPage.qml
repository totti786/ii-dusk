pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/** An album or a playlist: the cover and title, play and shuffle, and the songs. */
Item {
    id: root

    required property var controller
    readonly property var head: MusicService.collection.head ?? ({})
    readonly property var tracks: MusicService.collection.tracks ?? []
    readonly property bool narrow: root.width < 440
    readonly property bool tight: root.width < 300
    readonly property bool ready: !MusicService.collectionLoading && MusicService.collectionError === ""

    M3EEmptyState {
        visible: !root.ready
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Cookie9Sided
        icon: MusicService.collectionLoading ? "hourglass_top" : "cloud_off"
        title: MusicService.collectionLoading ? Translation.tr("Loading…") : Translation.tr("Could not open that")
        subtitle: MusicService.collectionLoading ? "" : MusicService.collectionError
    }

    component Banner: ClippingRectangle {
        implicitHeight: banner.implicitHeight + 36
        radius: AudioPlayerStyle.radiusBlock
        color: Appearance.colors.colPrimaryContainer

        MaterialShape {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.rightMargin: -80
            anchors.topMargin: -80
            implicitSize: 280
            shape: MaterialShape.Shape.Cookie12Sided
            color: Qt.alpha(Appearance.colors.colOnPrimaryContainer, 0.07)
        }

        RowLayout {
            id: banner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 18
            spacing: root.narrow ? 12 : 20

            RoundedCover {
                visible: !root.tight
                Layout.preferredWidth: root.narrow ? 72 : 128
                Layout.preferredHeight: Layout.preferredWidth
                radius: AudioPlayerStyle.radiusBlock
                path: root.head.thumb ?? ""
                seed: root.head.title ?? ""
                symbol: "album"
                // The banner already wears the primary container
                color: Appearance.colors.colSecondaryContainer
                symbolColor: Appearance.colors.colOnSecondaryContainer
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                StyledText {
                    Layout.fillWidth: true
                    text: root.head.title ?? ""
                    horizontalAlignment: Text.AlignLeft
                    color: Appearance.colors.colOnPrimaryContainer
                    font.family: Appearance.font.family.title
                    font.pixelSize: root.narrow ? 20 : 30
                    font.variableAxes: AudioPlayerStyle.axesDisplay
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                ArtistLink {
                    Layout.fillWidth: true
                    track: ({ artist: root.head.artist ?? "", artistRefs: root.head.artistRefs ?? [] })
                    linked: (root.head.artistRefs ?? []).length > 0
                    suffix: " · " + [root.head.year, root.controller.songCount(root.tracks.length)]
                        .filter(s => s && String(s).length > 0).join(" · ")
                    pixelSize: 14
                    color: Appearance.colors.colOnPrimaryContainer
                    hoverColor: Appearance.colors.colPrimary
                }
                Flow {
                    Layout.fillWidth: true
                    Layout.topMargin: 8
                    spacing: 8
                    AudioPillButton {
                        primary: true
                        symbol: "play_arrow"
                        label: Translation.tr("Play")
                        enabled: root.tracks.length > 0
                        onClicked: MusicService.play(root.tracks, 0)
                    }
                    AudioPillButton {
                        visible: !root.tight
                        symbol: "shuffle"
                        label: Translation.tr("Shuffle")
                        enabled: root.tracks.length > 0
                        onClicked: MusicService.shuffleAndPlay(root.tracks)
                    }
                    AudioIconButton {
                        visible: root.tight
                        size: 44
                        symbol: "shuffle"
                        tone: "tonal"
                        tip: Translation.tr("Shuffle")
                        enabled: root.tracks.length > 0
                        onClicked: MusicService.shuffleAndPlay(root.tracks)
                    }
                }
            }
        }
    }

    TrackList {
        id: songs
        anchors.fill: parent
        anchors.margins: 10
        visible: root.ready
        tracks: root.tracks
        asQueue: true
        showIndex: true
        // The banner arrives with no height and grows; stay at the top while it does
        onTracksChanged: Qt.callLater(songs.positionViewAtBeginning)
        header: Item {
            width: songs.width
            implicitHeight: page.implicitHeight + 8
            onImplicitHeightChanged: Qt.callLater(songs.positionViewAtBeginning)
            Banner {
                id: page
                width: parent.width
            }
        }
    }
}
