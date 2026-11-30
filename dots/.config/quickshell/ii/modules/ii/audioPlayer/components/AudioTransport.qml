pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** The player bar: the song, the controls with the seek bar, and the volume */
Rectangle {
    id: root

    required property var controller
    readonly property var player: root.controller.player
    readonly property bool hasTrack: root.controller.hasTrack
    readonly property bool roomy: root.width > 760
    /// The song and the volume get equal room, which centres the controls
    readonly property real sideWidth: Math.round(Math.max(170, root.width * 0.24))

    implicitHeight: 104
    radius: AudioPlayerStyle.radiusPane
    color: AudioPlayerStyle.colPane

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        spacing: 16

        // ── the song ──
        Item {
            Layout.preferredWidth: root.sideWidth
            Layout.maximumWidth: root.sideWidth
            Layout.fillHeight: true

            RowLayout {
                anchors.fill: parent
                spacing: 14
                AudioArt {
                    Layout.preferredWidth: root.roomy ? 68 : 52
                    Layout.preferredHeight: Layout.preferredWidth
                    source: root.player.trackArtUrl
                    seed: root.player.trackAlbum || root.player.trackTitle
                    radius: AudioPlayerStyle.radiusBlock
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    StyledText {
                        Layout.fillWidth: true
                        text: root.hasTrack ? root.player.trackTitle : Translation.tr("Not playing")
                        horizontalAlignment: Text.AlignLeft
                        font.pixelSize: 15
                        font.weight: Font.Bold
                        font.variableAxes: AudioPlayerStyle.axesRound
                        color: Appearance.colors.colOnSurface
                        elide: Text.ElideRight
                    }
                    StyledText {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: root.player.trackArtist
                        horizontalAlignment: Text.AlignLeft
                        font.pixelSize: 12
                        color: Appearance.colors.colSubtext
                        elide: Text.ElideRight
                    }
                }
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.controller.go("now")
            }
        }

        // ── controls and seek ──
        ColumnLayout {
            // Media controls and the seek bar read left to right in every language.
            LayoutMirroring.enabled: false
            LayoutMirroring.childrenInherit: true
            Layout.fillWidth: true
            spacing: 4

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: 6

                AudioIconButton {
                    size: 40
                    iconSize: 20
                    symbol: "shuffle"
                    tip: Translation.tr("Shuffle")
                    active: root.player.shuffle
                    enabled: root.hasTrack
                    onClicked: LocalMediaService.setShuffle(!root.player.shuffle)
                }
                AudioIconButton {
                    size: 44
                    iconSize: 28
                    symbol: "skip_previous"
                    filled: true
                    tip: Translation.tr("Previous")
                    enabled: root.hasTrack
                    onClicked: LocalMediaService.previous()
                }
                // Wide and squared off while playing, a circle-ended pill when paused
                AudioIconButton {
                    implicitWidth: 68
                    implicitHeight: 48
                    buttonRadius: root.player.isPlaying ? 16 : 24
                    buttonRadiusPressed: 12
                    iconSize: 30
                    tone: "primary"
                    symbol: root.player.isPlaying ? "pause" : "play_arrow"
                    tip: root.player.isPlaying ? Translation.tr("Pause") : Translation.tr("Play")
                    enabled: root.hasTrack
                    onClicked: LocalMediaService.playPause()
                }
                AudioIconButton {
                    size: 44
                    iconSize: 28
                    symbol: "skip_next"
                    filled: true
                    tip: Translation.tr("Next")
                    enabled: root.hasTrack
                    onClicked: LocalMediaService.next()
                }
                AudioIconButton {
                    size: 40
                    iconSize: 20
                    symbol: root.player.loopState === 2 ? "repeat_one" : "repeat"
                    tip: root.player.loopState === 2 ? Translation.tr("Repeating this song")
                        : (root.player.loopState === 1 ? Translation.tr("Repeating the queue") : Translation.tr("Repeat"))
                    active: root.player.loopState !== 0
                    enabled: root.hasTrack
                    onClicked: LocalMediaService.setLoopState((root.player.loopState + 1) % 3)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                component Time: StyledText {
                    Layout.preferredWidth: 46
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    font.variableAxes: AudioPlayerStyle.axesCondensed
                    color: Appearance.colors.colSubtext
                }

                Time {
                    horizontalAlignment: Text.AlignRight
                    text: AudioPlayerStyle.formatTime(root.hasTrack ? root.controller.shownPos : 0)
                }
                Item {
                    id: seek
                    Layout.fillWidth: true
                    implicitHeight: 20
                    readonly property real fraction: root.controller.duration > 0
                        ? Math.max(0, Math.min(1, root.controller.shownPos / root.controller.duration)) : 0

                    M3EWavyProgressBar {
                        anchors.fill: parent
                        value: seek.fraction
                        // Still while paused, and while the window is closed
                        running: root.controller.shownOnScreen && root.player.isPlaying && !root.controller.seeking
                        trackColor: Appearance.colors.colSecondaryContainer
                    }
                    Rectangle {
                        visible: seekArea.containsMouse || root.controller.seeking
                        x: Math.max(0, Math.min(seek.width - width, seek.width * seek.fraction - width / 2))
                        anchors.verticalCenter: parent.verticalCenter
                        width: root.controller.seeking ? 4 : 6
                        height: 20
                        radius: width / 2
                        color: Appearance.colors.colPrimary
                    }
                    MouseArea {
                        id: seekArea
                        anchors.fill: parent
                        hoverEnabled: true
                        preventStealing: true
                        enabled: root.hasTrack && root.player.canSeek && root.controller.duration > 0
                        cursorShape: Qt.PointingHandCursor
                        function value(mx: real): real {
                            return Math.max(0, Math.min(1, mx / width)) * root.controller.duration;
                        }
                        onPressed: mouse => {
                            root.controller.seekValue = value(mouse.x);
                            root.controller.seeking = true;
                        }
                        onPositionChanged: mouse => {
                            if (pressed)
                                root.controller.seekValue = value(mouse.x);
                        }
                        onReleased: mouse => {
                            root.controller.seekTo(value(mouse.x));
                            root.controller.seeking = false;
                        }
                        onCanceled: root.controller.seeking = false
                    }
                }
                Time {
                    text: AudioPlayerStyle.formatTime(root.controller.duration)
                }
            }
        }

        // ── volume ──
        RowLayout {
            Layout.preferredWidth: root.roomy ? root.sideWidth : -1
            Layout.maximumWidth: root.roomy ? root.sideWidth : implicitWidth
            spacing: 0
            // Pushes the volume to the far end of its room
            Item {
                Layout.fillWidth: true
                visible: root.roomy
            }
            RowLayout {
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true
                spacing: 4
                AudioIconButton {
                    size: 40
                    iconSize: 20
                    symbol: root.player.volume <= 0.001 ? "volume_off" : (root.player.volume < 0.5 ? "volume_down" : "volume_up")
                    tip: root.player.volume > 0.001 ? Translation.tr("Mute") : Translation.tr("Unmute")
                    onClicked: root.player.volume = root.player.volume > 0.001 ? 0 : 0.7
                }
                M3ESplitTrackSlider {
                    id: volume
                    visible: root.roomy
                    from: 0
                    to: 100
                    stepSize: 5
                    leadingIcon: ""
                    trailingIcon: ""
                    trackWidth: Math.round(Math.max(90, Math.min(160, root.width * 0.11)))
                    onMoved: v => root.player.volume = v / 100
                    // Dragging assigns the value, so this has to be a Binding that outlives it
                    Binding {
                        target: volume
                        property: "value"
                        value: Math.round(root.player.volume * 100)
                    }
                }
            }
        }
    }
}
