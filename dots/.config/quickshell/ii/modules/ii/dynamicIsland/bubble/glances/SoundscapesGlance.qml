pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.soundscapes.components

Item {
    required property var host
    id: scape

    readonly property bool playing: SoundscapesService.playing
    readonly property bool timed: SoundscapesService.timerRunning
    readonly property var ids: SoundscapesService.active
    readonly property var lead: SoundscapesService.sound(scape.ids[0] ?? "")
    readonly property int tone: SoundscapesService.styleOf(scape.lead?.groupId ?? "").tone
    readonly property color tint: scape.tone === 1 ? Appearance.colors.colSecondaryContainer
        : scape.tone === 2 ? Appearance.colors.colTertiaryContainer : Appearance.colors.colPrimaryContainer
    readonly property color onTint: scape.tone === 1 ? Appearance.colors.colOnSecondaryContainer
        : scape.tone === 2 ? Appearance.colors.colOnTertiaryContainer : Appearance.colors.colOnPrimaryContainer
    readonly property color accent: scape.tone === 1 ? Appearance.colors.colSecondary
        : scape.tone === 2 ? Appearance.colors.colTertiary : Appearance.colors.colPrimary
    readonly property real discSize: host.diameter - 8
    // Folded to the disc while no timer runs; the weight stays one circle's so that the
    // row is not re-dealt each time a timer starts or ends.
    readonly property real preferredWidth: scape.timed
        ? (host.diameter - scape.discSize) / 2 + row.implicitWidth + host.endPadding
        : host.diameter
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [disc]
    property real wheelDelta: 0

    Row {
        id: row
        x: (host.diameter - scape.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6

        Item {
            width: scape.discSize
            height: scape.discSize
            anchors.verticalCenter: parent.verticalCenter

            Repeater {
                model: 2

                Rectangle {
                    id: ripple
                    required property int index
                    anchors.centerIn: parent
                    width: scape.discSize
                    height: width
                    radius: width / 2
                    color: "transparent"
                    border.width: 1.5
                    border.color: scape.accent
                    opacity: 0
                    scale: 1

                    SequentialAnimation {
                        running: scape.playing && !Appearance.motionOff
                        loops: Animation.Infinite
                        PauseAnimation { duration: ripple.index * 1300 }
                        ParallelAnimation {
                            NumberAnimation { target: ripple; property: "scale"; from: 1; to: 1.32; duration: 2600; easing.type: Easing.OutCubic }
                            SequentialAnimation {
                                NumberAnimation { target: ripple; property: "opacity"; from: 0; to: 0.55; duration: 260 }
                                NumberAnimation { target: ripple; property: "opacity"; to: 0; duration: 2340; easing.type: Easing.OutQuad }
                            }
                        }
                        onRunningChanged: if (!running) { ripple.opacity = 0; ripple.scale = 1; }
                    }
                }
            }

            Rectangle {
                id: disc
                anchors.centerIn: parent
                width: scape.discSize
                height: width
                radius: width / 2
                color: scape.playing ? scape.tint : Appearance.colors.colSurfaceContainerHighest
                Behavior on color {
                    animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
                }

                SoundIcon {
                    anchors.centerIn: parent
                    width: Math.round(scape.discSize * 0.56)
                    height: width
                    source: scape.lead?.icon ?? ""
                    color: scape.playing ? scape.onTint : Appearance.colors.colSubtext
                    opacity: scape.playing ? 1 : 0.7
                    Behavior on opacity {
                        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                    }
                }

                // No pictogram (the library is still loading, or the sound is gone)
                MaterialSymbol {
                    anchors.centerIn: parent
                    visible: !scape.lead || (scape.lead.icon ?? "") === ""
                    text: "waves"
                    fill: 1
                    iconSize: Math.round(scape.discSize * 0.56)
                    color: scape.playing ? scape.onTint : Appearance.colors.colSubtext
                }
            }
        }

        StyledText {
            id: scapeTime
            anchors.verticalCenter: parent.verticalCenter
            opacity: scape.timed ? 1 : 0
            Behavior on opacity {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(scapeTime)
            }
            text: SoundscapesService.formatTime(SoundscapesService.timerLeft)
            font.family: Appearance.font.family.title
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.DemiBold
            font.features: ({ "tnum": 1 })
            color: host.colText
        }
    }

    // How many sounds are in the mix, or that it is paused. Inside the island itself
    // (glanceOnly) the glance is small and the badge is dropped.
    CountBadge {
        diameter: host.diameter
        visible: !host.glanceOnly && !scape.timed && (!scape.playing || scape.ids.length > 1)
        glyph: scape.playing ? "" : "pause"
        label: String(scape.ids.length)
    }

    WheelHandler {
        enabled: host.interactive
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            scape.wheelDelta += event.angleDelta.y;
            if (Math.abs(scape.wheelDelta) < 40)
                return;
            SoundscapesService.setMaster(Math.max(0, Math.min(1, SoundscapesService.master + (scape.wheelDelta > 0 ? 0.05 : -0.05))));
            scape.wheelDelta = 0;
        }
    }
}

