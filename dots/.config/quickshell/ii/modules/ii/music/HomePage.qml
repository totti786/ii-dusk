pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/** Recently played, and what YouTube Music suggests. */
Item {
    id: root

    /// The play history without repeats, newest first
    readonly property var uniqueHistory: {
        const seen = {};
        const out = [];
        for (const t of MusicService.history) {
            if (!t?.id || seen[t.id])
                continue;
            seen[t.id] = true;
            out.push(t);
        }
        return out;
    }
    /// The last few songs, one tile each, for the quick-pick grid
    readonly property var quickPicks: root.uniqueHistory.slice(0, 6)
    readonly property var shelves: {
        const list = [];
        const shown = {};
        for (const t of root.uniqueHistory.slice(0, 18))
            shown[t.id] = true;
        // The quick picks are the newest six; this shelf carries on from there
        const earlier = root.uniqueHistory.slice(6, 18);
        if (earlier.length >= 3)
            list.push({ title: Translation.tr("Earlier"), tracks: earlier });
        // A suggestion shelf made only of songs already shown is the same row twice
        for (const s of MusicService.homeShelves) {
            const fresh = (s.tracks ?? []).filter(t => !shown[t.id]);
            if (fresh.length >= 3 || (s.tracks ?? []).length === 0)
                list.push(s);
        }
        return list;
    }
    readonly property bool bare: root.shelves.length === 0 && root.quickPicks.length === 0

    Component.onCompleted: {
        MusicService.loadHome();
        MusicService.loadLibrary();
    }

    M3EEmptyState {
        visible: root.bare
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Flower
        icon: MusicService.homeLoading ? "hourglass_top" : MusicService.homeError !== "" ? "cloud_off" : "library_music"
        title: MusicService.homeLoading ? Translation.tr("Loading…")
            : MusicService.homeError !== "" ? Translation.tr("Could not reach YouTube Music") : Translation.tr("Nothing here yet")
        subtitle: MusicService.homeLoading ? ""
            : MusicService.homeError !== "" ? MusicService.homeError : Translation.tr("Search for a song and it will show up here")
    }

    Flickable {
        id: flick
        anchors.fill: parent
        anchors.margins: 10
        contentWidth: width
        contentHeight: column.implicitHeight + 12
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: StyledScrollBar {}
        WheelScroll {}

        ColumnLayout {
            id: column
            width: flick.width
            spacing: 18

            // ── quick picks ──
            GridLayout {
                visible: root.quickPicks.length > 0
                Layout.fillWidth: true
                Layout.topMargin: 2
                columns: flick.width > 720 ? 3 : (flick.width > 440 ? 2 : 1)
                columnSpacing: 8
                rowSpacing: 8

                Repeater {
                    model: root.quickPicks
                    delegate: Rectangle {
                        id: pick
                        required property var modelData
                        readonly property bool current: MusicService.track?.id === modelData.id
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: 72
                        radius: AudioPlayerStyle.radiusBlock
                        color: pick.current ? Appearance.colors.colSecondaryContainer
                            : pickArea.containsMouse ? AudioPlayerStyle.colFieldFocus : AudioPlayerStyle.colField
                        Behavior on color {
                            enabled: !Appearance.reducedMotion
                            ColorAnimation { duration: 120 }
                        }

                        MouseArea {
                            id: pickArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: MusicService.playOne(pick.modelData)
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: 8
                            spacing: 12
                            RoundedCover {
                                Layout.preferredWidth: 56
                                Layout.preferredHeight: 56
                                radius: AudioPlayerStyle.radiusArt
                                path: pick.modelData.thumb ?? ""
                                seed: pick.modelData.title
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.rightMargin: 4
                                spacing: 0
                                StyledText {
                                    Layout.fillWidth: true
                                    text: pick.modelData.title
                                    color: pick.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
                                    font.pixelSize: 14
                                    font.weight: Font.Bold
                                    horizontalAlignment: Text.AlignLeft
                                    elide: Text.ElideRight
                                }
                                ArtistLink {
                                    Layout.fillWidth: true
                                    track: pick.modelData
                                    pixelSize: 12
                                    color: pick.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colSubtext
                                }
                            }
                            MaterialSymbol {
                                Layout.rightMargin: 8
                                visible: pick.current && MusicService.playing
                                text: "equalizer"
                                iconSize: 20
                                color: Appearance.colors.colPrimary
                            }
                        }
                    }
                }
            }

            Repeater {
                model: root.shelves
                delegate: ColumnLayout {
                    id: shelf
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 6

                    MusicHeading {
                        Layout.fillWidth: true
                        Layout.leftMargin: 10
                        text: shelf.modelData.title
                    }
                    ListView {
                        WheelScroll {}
                        Layout.fillWidth: true
                        Layout.preferredHeight: 222
                        orientation: ListView.Horizontal
                        spacing: 4
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        model: shelf.modelData.tracks
                        delegate: Card {
                            required property var modelData
                            path: modelData.thumb ?? ""
                            title: modelData.title
                            subtitle: modelData.artist
                            track: modelData
                            onActivated: MusicService.playOne(modelData)
                        }
                    }
                }
            }
        }
    }
}
