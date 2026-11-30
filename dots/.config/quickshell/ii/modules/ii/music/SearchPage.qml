pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/** Songs, albums and playlists from YouTube Music. The search field is in the toolbar. */
Item {
    id: root

    required property var controller
    readonly property string kind: root.controller.searchKind
    signal collectionRequested(string kind, string id)

    // Results are stale the moment the text moves on from what they were for
    readonly property bool stale: MusicService.searching && MusicService.searchItems.length > 0 && MusicService.searchKind === root.kind
    readonly property bool skeleton: MusicService.searching && (MusicService.searchItems.length === 0 || MusicService.searchKind !== root.kind)

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 8

        Flow {
            Layout.fillWidth: true
            Layout.margins: 4
            spacing: 8
            Repeater {
                model: [{ id: "songs", label: Translation.tr("Songs"), icon: "music_note" },
                        { id: "artists", label: Translation.tr("Artists"), icon: "artist" },
                        { id: "albums", label: Translation.tr("Albums"), icon: "album" },
                        { id: "playlists", label: Translation.tr("Playlists"), icon: "queue_music" }]
                delegate: M3EChip {
                    required property var modelData
                    symbol: modelData.icon
                    label: modelData.label
                    selected: root.kind === modelData.id
                    onClicked: {
                        root.controller.searchKind = modelData.id;
                        root.controller.releaseKeys();
                        if (root.controller.searchText.trim().length > 0)
                            root.controller.runSearch();
                    }
                }
            }
        }

        // A thin bar under the chips while a search is out
        StyledIndeterminateProgressBar {
            Layout.fillWidth: true
            Layout.leftMargin: 4
            Layout.rightMargin: 4
            Layout.topMargin: -6
            Layout.bottomMargin: -6
            implicitHeight: 3
            opacity: MusicService.searching ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Appearance.dur(150) } }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            // Placeholder rows while the first results are on their way
            Column {
                visible: root.skeleton
                anchors.fill: parent
                anchors.margins: 8
                spacing: 12
                clip: true
                Repeater {
                    model: 7
                    delegate: Row {
                        id: ph
                        required property int index
                        width: parent.width
                        height: 46
                        spacing: 14
                        opacity: 1 - ph.index * 0.1
                        Rectangle { width: 42; height: 42; radius: AudioPlayerStyle.radiusArt; color: AudioPlayerStyle.colField }
                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8
                            Rectangle { width: 150 + (ph.index * 37) % 120; height: 11; radius: height / 2; color: AudioPlayerStyle.colField }
                            Rectangle { width: 90 + (ph.index * 53) % 80; height: 9; radius: height / 2; color: AudioPlayerStyle.colField }
                        }
                    }
                }
            }

            M3EEmptyState {
                visible: MusicService.searchItems.length === 0 && !MusicService.searching
                anchors.centerIn: parent
                shape: MaterialShape.Shape.SoftBurst
                icon: MusicService.searchError !== "" ? "cloud_off" : "search"
                title: MusicService.searchError !== "" ? Translation.tr("Search failed")
                    : MusicService.searchQuery !== "" ? Translation.tr("No results") : Translation.tr("Find something to play")
                subtitle: MusicService.searchError !== "" ? MusicService.searchError
                    : MusicService.searchQuery !== "" ? Translation.tr("Try another song, artist or album")
                    : Translation.tr("Type a song, an artist or an album")
            }

            TrackList {
                anchors.fill: parent
                visible: !root.skeleton && root.kind === "songs" && MusicService.searchKind === "songs"
                opacity: root.stale ? 0.45 : 1
                Behavior on opacity { NumberAnimation { duration: Appearance.dur(150) } }
                tracks: visible ? MusicService.searchItems : []
            }

            GridView {
                WheelScroll {}
                id: grid
                anchors.fill: parent
                visible: !root.skeleton && root.kind !== "songs" && MusicService.searchKind !== "songs"
                opacity: root.stale ? 0.45 : 1
                Behavior on opacity { NumberAnimation { duration: Appearance.dur(150) } }
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                readonly property int perRow: Math.max(1, Math.floor(width / 176))
                cellWidth: Math.floor(width / perRow)
                cellHeight: 226
                model: visible ? MusicService.searchItems : []
                ScrollBar.vertical: StyledScrollBar {}
                delegate: Item {
                    required property var modelData
                    width: grid.cellWidth
                    height: grid.cellHeight
                    Card {
                        anchors.horizontalCenter: parent.horizontalCenter
                        round: parent.modelData.kind === "artist"
                        symbol: parent.modelData.kind === "playlist" ? "queue_music" : "album"
                        track: parent.modelData.kind === "album" && (parent.modelData.artistRefs ?? []).length > 0 ? parent.modelData : null
                        path: parent.modelData.thumb ?? ""
                        title: parent.modelData.title
                        subtitle: parent.modelData.kind === "artist" ? Translation.tr("Artist")
                            : [parent.modelData.artist, parent.modelData.year].filter(s => s && String(s).length > 0).join(" · ")
                        onActivated: parent.modelData.kind === "artist"
                            ? MusicService.requestArtist(parent.modelData.id, parent.modelData.title, parent.modelData.art ?? "")
                            : root.collectionRequested(parent.modelData.kind, parent.modelData.id)
                    }
                }
            }
        }
    }
}
