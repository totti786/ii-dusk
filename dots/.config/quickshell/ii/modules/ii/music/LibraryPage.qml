pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** Favourites, downloads, play history and what the player has learned, all kept on this machine. */
Item {
    id: root

    required property var controller
    readonly property string section: root.controller.librarySection
    readonly property bool isTaste: root.section === "taste"
    readonly property bool isArtists: root.section === "artists"
    readonly property var tracks: root.controller.libraryTracks

    Component.onCompleted: {
        MusicService.loadLibrary();
        MusicService.loadDownloads();
        MusicService.loadTaste();
        MusicService.loadFollowing();
    }

    M3EEmptyState {
        visible: !root.isTaste && !root.isArtists && root.tracks.length === 0
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Cookie9Sided
        icon: root.section === "favorites" ? "favorite" : root.section === "downloads" ? "download" : "history"
        title: root.section === "favorites" ? Translation.tr("No favourites yet")
            : root.section === "downloads" ? Translation.tr("No downloads yet") : Translation.tr("Nothing played yet")
        subtitle: root.section === "favorites" ? Translation.tr("Tap the heart on a song to keep it here")
            : root.section === "downloads" ? Translation.tr("Tap the download arrow on a song to keep it for offline")
            : Translation.tr("What you play will be listed here")
    }

    TastePage {
        visible: root.isTaste
        anchors.fill: parent
        anchors.margins: 16
    }

    M3EEmptyState {
        visible: root.isArtists && MusicService.following.length === 0
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Clover4Leaf
        icon: "person_add"
        title: Translation.tr("Not following anyone yet")
        subtitle: Translation.tr("Open an artist and press Follow to keep them here")
    }

    GridView {
        id: followGrid
        WheelScroll {}
        visible: root.isArtists && MusicService.following.length > 0
        anchors.fill: parent
        anchors.margins: 10
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        readonly property int perRow: Math.max(1, Math.floor(width / 176))
        cellWidth: Math.floor(width / perRow)
        cellHeight: 226
        model: visible ? MusicService.following : []
        ScrollBar.vertical: StyledScrollBar {}
        delegate: Item {
            required property var modelData
            width: followGrid.cellWidth
            height: followGrid.cellHeight
            Card {
                anchors.horizontalCenter: parent.horizontalCenter
                round: true
                path: parent.modelData.thumb ?? ""
                title: parent.modelData.title
                subtitle: Translation.tr("Artist")
                onActivated: MusicService.requestArtist(parent.modelData.id, parent.modelData.title, parent.modelData.art ?? "")
            }
        }
    }

    TrackList {
        visible: !root.isTaste && !root.isArtists
        anchors.fill: parent
        anchors.margins: 10
        tracks: root.tracks
        asQueue: true
    }
}
