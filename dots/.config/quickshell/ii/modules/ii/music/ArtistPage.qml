pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell.Widgets

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components
import "MusicFormat.js" as Fmt

/**
 * An artist: the picture, who they are, play / shuffle / radio / follow, their popular songs,
 * a short bio, albums, singles and similar artists. Follow is a list kept on this machine.
 */
Item {
    id: root

    property bool compact: false
    signal collectionRequested(string kind, string id)

    readonly property var page: MusicService.artist
    readonly property var head: root.page.head ?? ({})
    readonly property var songs: root.page.songs ?? []
    readonly property bool followed: MusicService.isFollowing(root.head.id ?? "")
    property bool allSongs: false
    property bool bioOpen: false
    readonly property var shownSongs: root.allSongs ? root.songs : root.songs.slice(0, 5)
    readonly property string meta: [
        root.head.subscribers ? Translation.tr("%1 subscribers").arg(root.head.subscribers) : "",
        root.head.monthly ? Translation.tr("%1 monthly listeners").arg(root.head.monthly) : ""
    ].filter(s => s.length > 0).join("  ·  ")

    function shuffled(list: var): var {
        const out = list.slice();
        for (let i = out.length - 1; i > 0; i--) {
            const j = Math.floor(Math.random() * (i + 1));
            [out[i], out[j]] = [out[j], out[i]];
        }
        return out;
    }

    M3EEmptyState {
        visible: MusicService.artistLoading || MusicService.artistError !== ""
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Clover4Leaf
        icon: MusicService.artistLoading ? "hourglass_top" : "cloud_off"
        title: MusicService.artistLoading ? Translation.tr("Loading…") : Translation.tr("Could not open that")
        subtitle: MusicService.artistLoading ? "" : MusicService.artistError
    }

    /// A row of covers with a heading: albums, singles, similar artists
    component Shelf: ColumnLayout {
        id: shelf
        property string title: ""
        property var items: []
        property bool round: false
        signal picked(var item)

        Layout.fillWidth: true
        visible: shelf.items.length > 0
        spacing: 6

        MusicHeading {
            Layout.fillWidth: true
            Layout.leftMargin: 10
            text: shelf.title
        }
        ListView {
            WheelScroll {}
            Layout.fillWidth: true
            Layout.preferredHeight: 222
            orientation: ListView.Horizontal
            spacing: 4
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: shelf.items
            delegate: Card {
                required property var modelData
                round: shelf.round
                path: modelData.thumb ?? ""
                title: modelData.title
                subtitle: modelData.year ?? ""
                onActivated: shelf.picked(modelData)
            }
        }
    }

    Flickable {
        id: flick
        WheelScroll {}
        anchors.fill: parent
        anchors.margins: 10
        visible: !MusicService.artistLoading && MusicService.artistError === ""
        ScrollBar.vertical: StyledScrollBar {}
        contentWidth: width
        contentHeight: col.implicitHeight + 12
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: col
            width: flick.width
            spacing: 18

            // ── the picture and the name ──
            ClippingRectangle {
                id: hero
                Layout.fillWidth: true
                Layout.preferredHeight: root.compact ? 180 : 250
                radius: AudioPlayerStyle.radiusBlock
                color: Appearance.colors.colPrimaryContainer
                readonly property bool pictured: banner.status === Image.Ready
                // Over a photo the text is white on a darkened foot; otherwise it wears the container
                readonly property color ink: hero.pictured ? "#FFFFFF" : Appearance.colors.colOnPrimaryContainer

                MaterialShape {
                    visible: !hero.pictured
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.rightMargin: -80
                    anchors.topMargin: -90
                    implicitSize: 320
                    shape: MaterialShape.Shape.Cookie12Sided
                    color: Qt.alpha(Appearance.colors.colOnPrimaryContainer, 0.07)
                }
                Image {
                    id: banner
                    anchors.fill: parent
                    source: Fmt.fileUrl(root.head.banner ?? "")
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    opacity: hero.pictured ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Appearance.dur(260) } }
                }
                // Dark toward the bottom, so the name reads on any picture
                Rectangle {
                    visible: hero.pictured
                    anchors.fill: parent
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#00000000" }
                        GradientStop { position: 0.5; color: "#33000000" }
                        GradientStop { position: 1.0; color: "#D9000000" }
                    }
                }
                RowLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: root.compact ? 16 : 22
                    spacing: 16
                    RoundedCover {
                        visible: !root.compact
                        Layout.preferredWidth: 96
                        Layout.preferredHeight: 96
                        radius: 48
                        symbol: "artist"
                        path: root.head.avatar ?? ""
                        seed: root.head.name ?? ""
                        color: Appearance.colors.colSecondaryContainer
                        symbolColor: Appearance.colors.colOnSecondaryContainer
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        StyledText {
                            Layout.fillWidth: true
                            text: root.head.name ?? ""
                            horizontalAlignment: Text.AlignLeft
                            color: hero.ink
                            font.family: Appearance.font.family.title
                            font.pixelSize: root.compact ? 28 : 40
                            font.variableAxes: AudioPlayerStyle.axesDisplay
                            elide: Text.ElideRight
                        }
                        StyledText {
                            Layout.fillWidth: true
                            visible: root.meta.length > 0
                            text: root.meta
                            horizontalAlignment: Text.AlignLeft
                            color: hero.ink
                            opacity: 0.85
                            elide: Text.ElideRight
                        }
                    }
                }
            }

            // ── what to do ──
            Flow {
                Layout.fillWidth: true
                spacing: 8
                AudioPillButton {
                    primary: true
                    symbol: "play_arrow"
                    label: Translation.tr("Play")
                    enabled: root.songs.length > 0
                    onClicked: MusicService.play(root.songs, 0)
                }
                AudioPillButton {
                    symbol: "shuffle"
                    label: Translation.tr("Shuffle")
                    enabled: root.songs.length > 0
                    onClicked: MusicService.play(root.shuffled(root.songs), 0)
                }
                AudioPillButton {
                    visible: (root.head.radioId ?? "") !== ""
                    symbol: "sensors"
                    label: Translation.tr("Radio")
                    onClicked: MusicService.playArtistRadio(root.head.radioId)
                }
                AudioPillButton {
                    primary: root.followed
                    symbol: root.followed ? "check" : "person_add"
                    label: root.followed ? Translation.tr("Following") : Translation.tr("Follow")
                    onClicked: MusicService.toggleFollow(root.head.id ?? "", root.head.name ?? "", root.head.art ?? "")
                }
            }

            // ── popular songs ──
            ColumnLayout {
                Layout.fillWidth: true
                visible: root.songs.length > 0
                spacing: 0
                MusicHeading {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    Layout.bottomMargin: 6
                    text: Translation.tr("Popular")
                }
                Repeater {
                    model: root.shownSongs
                    delegate: TrackRow {
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        track: modelData
                        rowIndex: index
                        showIndex: true
                        onActivated: MusicService.play(root.songs, index)
                    }
                }
                AudioPillButton {
                    Layout.topMargin: 8
                    Layout.leftMargin: 10
                    visible: root.songs.length > 5
                    symbol: root.allSongs ? "expand_less" : "expand_more"
                    label: root.allSongs ? Translation.tr("Show fewer") : Translation.tr("Show all %1 songs").arg(root.songs.length)
                    onClicked: root.allSongs = !root.allSongs
                }
            }

            Shelf {
                title: Translation.tr("Albums")
                items: root.page.albums ?? []
                onPicked: item => root.collectionRequested("album", item.id)
            }
            Shelf {
                title: Translation.tr("Singles & EPs")
                items: root.page.singles ?? []
                onPicked: item => root.collectionRequested("album", item.id)
            }

            // ── about ──
            ColumnLayout {
                Layout.fillWidth: true
                visible: (root.head.description ?? "") !== ""
                spacing: 8
                MusicHeading {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    text: Translation.tr("About")
                }
                StyledText {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    Layout.rightMargin: 10
                    text: root.head.description ?? ""
                    horizontalAlignment: Text.AlignLeft
                    color: Appearance.colors.colOnSurfaceVariant
                    wrapMode: Text.Wrap
                    maximumLineCount: root.bioOpen ? 40 : 3
                    elide: Text.ElideRight
                }
                AudioPillButton {
                    Layout.leftMargin: 10
                    symbol: root.bioOpen ? "expand_less" : "expand_more"
                    label: root.bioOpen ? Translation.tr("Less") : Translation.tr("More")
                    onClicked: root.bioOpen = !root.bioOpen
                }
            }

            Shelf {
                title: Translation.tr("Fans also like")
                round: true
                items: root.page.related ?? []
                onPicked: item => MusicService.requestArtist(item.id, item.title, item.art ?? "")
            }
        }
    }
}
