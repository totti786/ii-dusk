pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** The current song on a banner of its own, with its lyrics beside it */
Item {
    id: root

    required property var controller
    readonly property var player: root.controller.player
    readonly property bool wide: root.width > 700

    RowLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 10
        visible: root.controller.hasTrack

        ClippingRectangle {
            id: hero
            Layout.fillHeight: true
            Layout.fillWidth: !root.wide
            Layout.preferredWidth: root.wide ? Math.round(Math.min(520, root.width * 0.46)) : -1
            radius: AudioPlayerStyle.radiusBlock
            color: Appearance.colors.colPrimaryContainer

            readonly property real coverSize: Math.round(Math.max(120, Math.min(400, width - 56, height - 56 - details.implicitHeight - 20)))

            MaterialShape {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: -110
                anchors.topMargin: -100
                implicitSize: 360
                shape: MaterialShape.Shape.Cookie12Sided
                color: Qt.alpha(Appearance.colors.colOnPrimaryContainer, 0.07)
            }
            MaterialShape {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.leftMargin: -60
                anchors.bottomMargin: -70
                implicitSize: 200
                shape: MaterialShape.Shape.Clover8Leaf
                color: Qt.alpha(Appearance.colors.colOnPrimaryContainer, 0.05)
            }

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width - 56
                spacing: 20

                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: hero.coverSize
                    Layout.preferredHeight: hero.coverSize
                    // Eases back while paused
                    scale: root.player.isPlaying ? 1 : 0.94
                    Behavior on scale {
                        enabled: !Appearance.reducedMotion
                        animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                    }
                    StyledRectangularShadow {
                        target: cover
                        radius: cover.radius
                    }
                    AudioArt {
                        id: cover
                        anchors.fill: parent
                        source: root.player.trackArtUrl
                        seed: root.player.trackAlbum || root.player.trackTitle
                        color: Appearance.colors.colSecondaryContainer
                        symbolColor: Appearance.colors.colOnSecondaryContainer
                        radius: root.player.isPlaying ? AudioPlayerStyle.radiusPane : Math.round(width * 0.16)
                        Behavior on radius {
                            enabled: !Appearance.reducedMotion
                            animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                        }
                    }
                }

                ColumnLayout {
                    id: details
                    Layout.fillWidth: true
                    spacing: 4
                    StyledText {
                        Layout.fillWidth: true
                        text: root.player.trackTitle
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        font.family: Appearance.font.family.title
                        font.pixelSize: 28
                        font.variableAxes: AudioPlayerStyle.axesDisplay
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                    StyledText {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: [root.player.trackArtist, root.player.trackAlbum].filter(s => s.length > 0).join(" · ")
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        font.pixelSize: 15
                        color: Appearance.colors.colOnPrimaryContainer
                        opacity: 0.82
                    }
                }
            }
        }

        // ── lyrics ──
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.wide

            ListView {
                id: lyrics
                anchors.fill: parent
                anchors.leftMargin: 22
                anchors.rightMargin: 18
                anchors.topMargin: 14
                anchors.bottomMargin: 14
                visible: root.controller.lyricLines.length > 0
                model: root.controller.lyricLines
                clip: true
                spacing: 12
                topMargin: height / 2 - 30
                bottomMargin: height / 2
                boundsBehavior: Flickable.StopAtBounds
                highlightFollowsCurrentItem: false
                cacheBuffer: 800
                delegate: StyledText {
                    id: line
                    required property var modelData
                    required property int index
                    readonly property bool synced: root.controller.lyricsSynced
                    readonly property bool now: synced && index === root.controller.lyricIndex
                    width: ListView.view.width
                    text: line.modelData.text.length > 0 ? line.modelData.text : "♪"
                    wrapMode: Text.WordWrap
                    font.family: Appearance.font.family.title
                    // Animated through a property of its own: a Behavior on a font sub-property
                    // crashes Qt when a line being thrown away is updated one last time
                    property real lineSize: line.now ? 30 : 23
                    font.pixelSize: line.lineSize
                    font.variableAxes: line.now || !line.synced ? AudioPlayerStyle.axesDisplay : AudioPlayerStyle.axesRound
                    color: line.now ? Appearance.colors.colPrimary : Appearance.colors.colOnSurface
                    opacity: line.synced ? (line.now ? 1 : 0.42) : 0.9
                    horizontalAlignment: Text.AlignLeft
                    Behavior on opacity {
                        NumberAnimation { duration: Appearance.dur(220) }
                    }
                    Behavior on lineSize {
                        NumberAnimation { duration: Appearance.dur(180) }
                    }
                    MouseArea {
                        anchors.fill: parent
                        enabled: line.synced && line.modelData.time >= 0
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: root.controller.seekBy(line.modelData.time - root.controller.pos)
                    }
                }
                Connections {
                    target: root.controller
                    function onLyricIndexChanged(): void {
                        if (root.controller.lyricIndex >= 0 && !lyrics.moving)
                            lyrics.positionViewAtIndex(root.controller.lyricIndex, ListView.Center);
                    }
                }
            }

            M3EEmptyState {
                anchors.centerIn: parent
                visible: root.controller.lyricLines.length === 0
                shape: MaterialShape.Shape.SoftBurst
                icon: LyricsService.searching ? "hourglass_top" : "lyrics"
                title: LyricsService.searching ? Translation.tr("Looking for lyrics…") : Translation.tr("No lyrics")
                subtitle: LyricsService.searching ? "" : Translation.tr("Nothing was found for this song.")
            }
        }
    }

    M3EEmptyState {
        anchors.centerIn: parent
        visible: !root.controller.hasTrack
        shape: MaterialShape.Shape.Cookie9Sided
        icon: "music_note"
        title: Translation.tr("Nothing playing")
        subtitle: Translation.tr("Pick a song from the library, or shuffle all of it.")
        actionLabel: root.controller.tracks.length > 0 ? Translation.tr("Shuffle my music") : ""
        actionIcon: "shuffle"
        onActionTriggered: root.controller.shuffleList(root.controller.tracks)
    }
}
