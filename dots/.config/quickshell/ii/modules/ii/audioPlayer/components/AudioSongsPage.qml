pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Widgets

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** The song list, headed by a banner while one album, artist or directory is browsed */
ColumnLayout {
    id: root

    required property var controller
    readonly property bool scoped: root.controller.scopeKind !== ""
    /// No column for a list without a single album name
    readonly property real albumWidth: root.width > 640 && root.controller.shown.some(t => t.album)
        ? Math.round(Math.min(280, root.width * 0.26)) : 0
    readonly property string scopeTitle: root.controller.scopeKind === "dir"
        ? root.controller.scopeName.slice(root.controller.scopeName.lastIndexOf("/") + 1)
        : root.controller.scopeName
    spacing: 0

    // ── banner ──
    ClippingRectangle {
        Layout.fillWidth: true
        Layout.margins: 10
        Layout.bottomMargin: 0
        visible: root.scoped
        implicitHeight: 164
        radius: AudioPlayerStyle.radiusBlock
        color: Appearance.colors.colPrimaryContainer

        MaterialShape {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.rightMargin: -70
            anchors.topMargin: -80
            implicitSize: 280
            shape: MaterialShape.Shape.Cookie12Sided
            color: Qt.alpha(Appearance.colors.colOnPrimaryContainer, 0.07)
        }

        RowLayout {
            anchors.fill: parent
            anchors.margins: 18
            spacing: 20

            AudioArt {
                Layout.preferredWidth: 128
                Layout.preferredHeight: 128
                radius: root.controller.scopeKind === "artist" ? 64 : AudioPlayerStyle.radiusBlock
                source: root.controller.shown.find(t => t.artUrl)?.artUrl ?? ""
                seed: root.scopeTitle
                symbol: root.controller.scopeKind === "dir" ? "folder"
                    : (root.controller.scopeKind === "artist" ? "artist" : "album")
                // The banner already wears the primary container
                color: Appearance.colors.colSecondaryContainer
                symbolColor: Appearance.colors.colOnSecondaryContainer
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 6
                StyledText {
                    Layout.fillWidth: true
                    text: root.scopeTitle
                    horizontalAlignment: Text.AlignLeft
                    font.family: Appearance.font.family.title
                    font.pixelSize: 32
                    font.variableAxes: AudioPlayerStyle.axesDisplay
                    color: Appearance.colors.colOnPrimaryContainer
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.controller.songCount(root.controller.shown.length) + " · " + root.controller.totalTime(root.controller.shown)
                    font.pixelSize: 14
                    color: Appearance.colors.colOnPrimaryContainer
                    opacity: 0.85
                    elide: Text.ElideRight
                }
                RowLayout {
                    Layout.topMargin: 8
                    spacing: 8
                    AudioPillButton {
                        primary: true
                        symbol: "play_arrow"
                        label: Translation.tr("Play")
                        enabled: root.controller.shown.length > 0
                        onClicked: root.controller.playList(root.controller.shown, 0)
                    }
                    AudioPillButton {
                        symbol: "shuffle"
                        label: Translation.tr("Shuffle")
                        enabled: root.controller.shown.length > 0
                        onClicked: root.controller.shuffleList(root.controller.shown)
                    }
                }
            }
        }
    }

    // ── column names ──
    RowLayout {
        Layout.fillWidth: true
        Layout.leftMargin: 18
        Layout.rightMargin: 32
        Layout.topMargin: 12
        Layout.bottomMargin: 4
        visible: root.controller.shown.length > 0
        spacing: 14

        component Heading: StyledText {
            font.pixelSize: 12
            font.weight: Font.DemiBold
            color: Appearance.colors.colSubtext
        }

        Heading {
            Layout.fillWidth: true
            Layout.leftMargin: 56
            text: Translation.tr("Title")
        }
        Heading {
            Layout.preferredWidth: root.albumWidth
            visible: root.albumWidth > 0
            text: Translation.tr("Album")
        }
        Heading {
            Layout.preferredWidth: 52
            horizontalAlignment: Text.AlignRight
            text: Translation.tr("Time")
        }
    }

    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        ListView {
            id: list
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            clip: true
            model: root.controller.shown
            boundsBehavior: Flickable.StopAtBounds
            reuseItems: true
            cacheBuffer: 600
            bottomMargin: 10
            ScrollBar.vertical: StyledScrollBar {}
            WheelScroll {}

            delegate: AudioTrackRow {
                required property var modelData
                required property int index
                width: ListView.view.width
                title: modelData.title || ""
                artist: modelData.artist || ""
                album: modelData.album || ""
                durationSec: modelData.durationSec || 0
                artUrl: modelData.artUrl || ""
                current: root.controller.currentPath === modelData.path
                playing: root.controller.player.isPlaying
                albumWidth: root.albumWidth
                onActivated: root.controller.playList(root.controller.shown, index)
            }
        }

        M3EEmptyState {
            anchors.centerIn: parent
            visible: root.controller.shown.length === 0
            readonly property bool empty: root.controller.tracks.length === 0
            shape: MaterialShape.Shape.Flower
            icon: root.controller.scanning ? "hourglass_top" : (empty ? "library_music" : "search_off")
            title: root.controller.scanning ? Translation.tr("Indexing your music…")
                : (empty ? Translation.tr("No music found") : Translation.tr("No matches"))
            subtitle: root.controller.scanning ? ""
                : (empty ? Translation.tr("Add a directory that holds your music.") : Translation.tr("Try another title, artist or album."))
            actionLabel: root.controller.scanning ? ""
                : (empty ? Translation.tr("Manage directories")
                    : (root.controller.query.length > 0 ? Translation.tr("Clear search") : ""))
            onActionTriggered: {
                if (empty)
                    root.controller.go("folders");
                else
                    root.controller.query = "";
            }
        }
    }
}
