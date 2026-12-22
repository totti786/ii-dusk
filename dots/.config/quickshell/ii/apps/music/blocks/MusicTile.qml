pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.services
import qs.music

// Compact horizontal tile for the dense home grid ("listen again"): cover, bold title,
// subtitle on its own surface. Hover tints the surface, turns the cover into the shape of its
// kind and shows a play button at its end.
AbstractButton {
    id: root
    property var item: ({})
    property var list: []
    property int itemIndex: 0
    property string sourceName: ""
    property bool inOrder: false
    readonly property bool current: !!item?.videoId && item.videoId === MusicPlayer.current?.videoId
    readonly property bool isArtist: item?.type === "artist"
    // HoverHandler, not `hovered`: the play button would end the hover.
    readonly property bool engaged: tileHover.hovered || root.visualFocus

    implicitHeight: MusicStyle.tileHeight
    leftPadding: (MusicStyle.tileHeight - MusicStyle.tileCover) / 2
    rightPadding: MusicStyle.gapLarge
    hoverEnabled: true
    Accessible.name: item?.title || ""
    onClicked: root.current ? MusicPlayer.togglePlay() : MusicStore.activate(item, list, itemIndex, sourceName, inOrder)

    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: point => {
            const p = root.mapToItem(null, point.position.x, point.position.y);
            MusicStore.openMenu(root.item?.videoId ? "track" : "collection", root.item, null, p.x, p.y);
        }
    }
    HoverHandler {
        id: tileHover
        cursorShape: Qt.PointingHandCursor
    }

    background: Rectangle {
        radius: MusicStyle.listRowRadius
        color: root.current ? MusicStyle.colSecondaryContainer
            : root.down ? MusicStyle.colLayer2Active
            : root.engaged ? MusicStyle.colLayer2Hover : MusicStyle.colLayer2
        Behavior on color {
            enabled: MusicStyle.animate
            ColorAnimation { duration: MusicStyle.motionFast.duration }
        }
        MusicFocusRing {
            active: root.visualFocus
            radiusValue: parent.radius
        }
    }

    contentItem: RowLayout {
        spacing: MusicStyle.gap
        MusicCover {
            id: cover
            size: MusicStyle.tileCover
            url: root.item?.thumbnail || ""
            fallbackSymbol: root.isArtist ? "person" : "music_note"
            radius: root.isArtist ? MusicStyle.tileCover / 2 : MusicStyle.radiusSmall
            hoverShape: MusicStyle.hoverShape(root.item?.type || "")
            lifted: root.engaged
            scale: root.down ? 0.96 : (root.engaged ? 1.04 : 1)
            Behavior on scale {
                enabled: MusicStyle.animate
                MusicSpring { epsilon: 0.0005 }
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: MusicStyle.listTitleGap
            MusicText {
                id: tileTitle
                Layout.fillWidth: true
                text: root.item?.title || ""
                textFormat: Text.PlainText
                elide: Text.ElideRight
                axes: root.current ? MusicStyle.axesRowCurrent : MusicStyle.axesRowTitle
                color: root.current ? MusicStyle.colOnSecondaryContainer : MusicStyle.colOnSurface
                Behavior on color {
                    enabled: MusicStyle.animate
                    ColorAnimation { duration: MusicStyle.motionFast.duration }
                }
                font.pixelSize: MusicStyle.listTitleSize
            }
            MusicText {
                Layout.fillWidth: true
                visible: text.length > 0
                text: MusicStore.cardSubtitle(root.item)
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: root.current ? MusicStyle.colOnSecondaryContainer : MusicStyle.colSubtext
                Behavior on color {
                    enabled: MusicStyle.animate
                    ColorAnimation { duration: MusicStyle.motionFast.duration }
                }
                font.pixelSize: MusicStyle.textSmallSize
                font.weight: MusicStyle.listSubtitleWeight
            }
        }
        // Its own place at the end, so it never hides the cover. The room is kept while the
        // button is away, or the title would reflow under the pointer.
        Item {
            visible: !root.isArtist
            Layout.preferredWidth: MusicStyle.iconButtonSmall
            Layout.preferredHeight: MusicStyle.iconButtonSmall
            MusicReveal {
                anchors.fill: parent
                shown: root.engaged || root.current
                sourceComponent: MusicIconButton {
                    readonly property bool playing: root.current && MusicPlayer.isPlaying
                    size: MusicStyle.iconButtonSmall
                    iconPx: MusicStyle.iconNormal
                    kind: "filled"
                    symbol: playing ? "pause" : "play_arrow"
                    label: playing ? Translation.tr("Pause") : Translation.tr("Play")
                    showTooltip: false
                    onClicked: root.current ? MusicPlayer.togglePlay() : MusicStore.playContainer(root.item, root.sourceName)
                }
            }
        }
    }
}
