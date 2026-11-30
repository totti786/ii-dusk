pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.audioPlayer.components
import "MusicFormat.js" as Fmt

/** The player bar: the song, the controls with the seek bar, and the volume */
Rectangle {
    id: root

    property bool shownOnScreen: true
    signal expandRequested()
    signal pressed()

    readonly property var track: MusicService.track
    readonly property bool hasTrack: root.track !== null
    /// Little room: the song and the controls stack, and the extras are left out
    readonly property bool tiny: root.width < 560
    readonly property bool roomy: root.width > 760
    /// The song and the volume get equal room, which centres the controls
    readonly property real sideWidth: Math.round(Math.max(170, root.width * 0.24))

    property bool seeking: false
    property real seekValue: 0
    readonly property real shownPos: root.seeking ? root.seekValue : MusicService.position

    implicitHeight: root.tiny ? 144 : 104
    radius: AudioPlayerStyle.radiusPane
    color: AudioPlayerStyle.colPane

    PointHandler {
        onActiveChanged: if (active) root.pressed()
    }

    GridLayout {
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.topMargin: root.tiny ? 10 : 0
        anchors.bottomMargin: root.tiny ? 10 : 0
        columns: root.tiny ? 1 : 3
        columnSpacing: 16
        rowSpacing: 4

        // ── the song ──
        Item {
            Layout.fillWidth: root.tiny
            Layout.preferredWidth: root.tiny ? -1 : root.sideWidth
            Layout.maximumWidth: root.tiny ? Number.POSITIVE_INFINITY : root.sideWidth
            Layout.fillHeight: true

            RowLayout {
                anchors.fill: parent
                spacing: 14

                // Under the artist link, so a name opens the artist and the rest the big view
                AudioArt {
                    Layout.preferredWidth: root.tiny ? 44 : (root.roomy ? 68 : 52)
                    Layout.preferredHeight: Layout.preferredWidth
                    source: Fmt.fileUrl(root.track?.cover || root.track?.thumb || "")
                    seed: root.track?.album || root.track?.title || ""
                    radius: root.tiny ? AudioPlayerStyle.radiusArt : AudioPlayerStyle.radiusBlock
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.expandRequested()
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    StyledText {
                        Layout.fillWidth: true
                        text: root.hasTrack ? root.track.title : Translation.tr("Nothing playing")
                        horizontalAlignment: Text.AlignLeft
                        font.pixelSize: 15
                        font.weight: Font.Bold
                        font.variableAxes: AudioPlayerStyle.axesRound
                        color: Appearance.colors.colOnSurface
                        elide: Text.ElideRight
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.expandRequested()
                        }
                    }
                    ArtistLink {
                        Layout.fillWidth: true
                        track: root.track
                        artistText: MusicService.playerError !== "" ? MusicService.playerError
                            : MusicService.loading ? Translation.tr("Loading…")
                            : root.track?.artist ?? Translation.tr("Search for a song to start")
                        linked: MusicService.playerError === "" && !MusicService.loading && root.hasTrack
                        color: MusicService.playerError !== "" ? Appearance.colors.colError : Appearance.colors.colSubtext
                    }
                }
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
                    visible: !root.tiny
                    size: 40
                    iconSize: 20
                    symbol: "shuffle"
                    tip: Translation.tr("Shuffle")
                    active: MusicService.shuffle
                    onClicked: MusicService.toggleShuffle()
                }
                AudioIconButton {
                    size: 44
                    iconSize: 28
                    symbol: "skip_previous"
                    filled: true
                    tip: Translation.tr("Previous")
                    enabled: root.hasTrack
                    onClicked: MusicService.prev()
                }
                // Wide and squared off while playing, a circle-ended pill when paused, in
                // the colour of the song
                AudioIconButton {
                    implicitWidth: 68
                    implicitHeight: 48
                    buttonRadius: MusicService.playing ? 16 : 24
                    buttonRadiusPressed: 12
                    iconSize: 30
                    tone: "primary"
                    foreground: MusicTone.onPrimary
                    colBackground: MusicTone.primary
                    colBackgroundHover: ColorUtils.mix(MusicTone.primary, MusicTone.onPrimary, 0.9)
                    colBackgroundActive: ColorUtils.mix(MusicTone.primary, MusicTone.onPrimary, 0.8)
                    symbol: MusicService.loading ? "hourglass_top" : MusicService.playing ? "pause" : "play_arrow"
                    tip: MusicService.playing ? Translation.tr("Pause") : Translation.tr("Play")
                    onClicked: MusicService.toggle()
                }
                AudioIconButton {
                    size: 44
                    iconSize: 28
                    symbol: "skip_next"
                    filled: true
                    tip: Translation.tr("Next")
                    enabled: root.hasTrack
                    onClicked: MusicService.next()
                }
                AudioIconButton {
                    visible: !root.tiny
                    size: 40
                    iconSize: 20
                    symbol: MusicService.repeatMode === "one" ? "repeat_one" : "repeat"
                    tip: Translation.tr("Repeat")
                    active: MusicService.repeatMode !== "off"
                    onClicked: MusicService.cycleRepeat()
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
                    text: Fmt.time(root.hasTrack ? root.shownPos : 0)
                }
                Item {
                    id: seek
                    Layout.fillWidth: true
                    implicitHeight: 20
                    readonly property real fraction: root.hasTrack && MusicService.duration > 0
                        ? Math.max(0, Math.min(1, root.shownPos / MusicService.duration)) : 0

                    M3EWavyProgressBar {
                        anchors.fill: parent
                        value: seek.fraction
                        // Still while paused, and while the window is closed
                        running: root.shownOnScreen && MusicService.playing && !root.seeking
                        trackColor: Appearance.colors.colSecondaryContainer
                    }
                    Rectangle {
                        visible: seekArea.containsMouse || root.seeking
                        x: Math.max(0, Math.min(seek.width - width, seek.width * seek.fraction - width / 2))
                        anchors.verticalCenter: parent.verticalCenter
                        width: root.seeking ? 4 : 6
                        height: 20
                        radius: width / 2
                        color: Appearance.colors.colPrimary
                    }
                    MouseArea {
                        id: seekArea
                        anchors.fill: parent
                        hoverEnabled: true
                        preventStealing: true
                        enabled: root.hasTrack && MusicService.duration > 0
                        cursorShape: Qt.PointingHandCursor
                        function value(mx: real): real {
                            return Math.max(0, Math.min(1, mx / width)) * MusicService.duration;
                        }
                        // One seek, when the handle is let go
                        onPressed: mouse => {
                            root.seekValue = value(mouse.x);
                            root.seeking = true;
                        }
                        onPositionChanged: mouse => {
                            if (pressed)
                                root.seekValue = value(mouse.x);
                        }
                        onReleased: mouse => {
                            MusicService.seek(value(mouse.x));
                            root.seeking = false;
                        }
                        onCanceled: root.seeking = false
                    }
                }
                Time {
                    text: Fmt.time(MusicService.duration)
                }
            }
        }

        // ── this song, and the volume ──
        RowLayout {
            visible: !root.tiny
            Layout.preferredWidth: root.roomy ? root.sideWidth : -1
            Layout.maximumWidth: root.roomy ? root.sideWidth : implicitWidth
            spacing: 0
            // Pushes the controls to the far end of their room
            Item {
                Layout.fillWidth: true
                visible: root.roomy
            }
            AudioIconButton {
                visible: root.hasTrack
                size: 38
                iconSize: 20
                symbol: MusicService.hasTrack && MusicService.isDownloaded(MusicService.track.id) ? "download_done"
                    : MusicService.hasTrack && MusicService.isDownloading(MusicService.track.id) ? "downloading" : "download"
                active: MusicService.hasTrack && MusicService.isDownloaded(MusicService.track.id)
                tip: Translation.tr("Download for offline")
                onClicked: if (MusicService.hasTrack) MusicService.toggleDownload(MusicService.track)
            }
            AudioIconButton {
                visible: root.hasTrack
                size: 38
                iconSize: 20
                symbol: "favorite"
                filled: MusicService.hasTrack && MusicService.isFav(MusicService.track.id)
                foreground: filled ? Appearance.colors.colError : Appearance.colors.colOnSurface
                tip: filled ? Translation.tr("Remove from favourites") : Translation.tr("Favourite")
                onClicked: if (MusicService.hasTrack) MusicService.toggleFav(MusicService.track)
            }
            RowLayout {
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true
                spacing: 4
                AudioIconButton {
                    property int before: 70
                    size: 38
                    iconSize: 20
                    symbol: MusicService.volume === 0 ? "volume_off" : (MusicService.volume < 50 ? "volume_down" : "volume_up")
                    tip: MusicService.volume > 0 ? Translation.tr("Mute") : Translation.tr("Unmute")
                    onClicked: {
                        if (MusicService.volume > 0) {
                            before = MusicService.volume;
                            MusicService.setVolume(0);
                        } else {
                            MusicService.setVolume(before);
                        }
                    }
                }
                M3ESplitTrackSlider {
                    id: volume
                    visible: root.roomy
                    from: 0
                    to: 100
                    stepSize: 5
                    leadingIcon: ""
                    trailingIcon: ""
                    trackWidth: Math.round(Math.max(70, Math.min(130, root.sideWidth - 130)))
                    onMoved: v => MusicService.setVolume(Math.round(v))
                    // Dragging assigns the value, so this has to be a Binding that outlives it
                    Binding {
                        target: volume
                        property: "value"
                        value: MusicService.volume
                    }
                }
            }
        }
    }
}
