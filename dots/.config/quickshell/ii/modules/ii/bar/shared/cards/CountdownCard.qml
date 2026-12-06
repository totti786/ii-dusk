import qs.modules.common
import qs.modules.common.widgets
import qs.services
import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes

/**
 * Plain countdown timers in the clock popup: each running one as a row (what it is, time
 * left, pause, remove), and a row of durations that starts a new one with one press.
 * The same timers the Clock app's Timer tab, the bar and the island show.
 */
Rectangle {
    id: root

    Layout.fillWidth: true
    implicitHeight: content.implicitHeight + 24
    radius: Appearance.rounding.large
    color: Appearance.colors.colSurfaceContainerHighest

    /// Kept for the popup's entrance choreography.
    property bool startAnim: false

    readonly property var timers: Array.from(TimerService.countdowns ?? []).slice(0, 3)
    readonly property var presets: [
        { minutes: 5, label: "5m" },
        { minutes: 10, label: "10m" },
        { minutes: 15, label: "15m" },
        { minutes: 30, label: "30m" },
        { minutes: 60, label: "1h" }
    ]

    ColumnLayout {
        id: content
        anchors {
            left: parent.left
            right: parent.right
            verticalCenter: parent.verticalCenter
            margins: 12
        }
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            MaterialSymbol {
                text: "hourglass_top"
                iconSize: 22
                fill: 1
                color: Appearance.colors.colPrimary
            }

            StyledText {
                Layout.fillWidth: true
                text: root.timers.length > 0 ? Translation.tr("Timer") : Translation.tr("Timer · start one")
                font.pixelSize: Appearance.font.pixelSize.normal
                font.family: Appearance.font.family.title
                font.weight: Font.Bold
                color: Appearance.colors.colOnSurface
            }
        }

        // The running timers.
        Repeater {
            model: root.timers

            delegate: Rectangle {
                id: row

                required property var modelData
                readonly property int secondsLeft: {
                    TimerService.countdownTick;
                    return TimerService.countdownSecondsLeft(row.modelData);
                }
                readonly property bool done: Boolean(row.modelData.notified)
                readonly property bool paused: Boolean(row.modelData.paused)
                readonly property real progress: {
                    TimerService.countdownTick;
                    return TimerService.countdownProgress(row.modelData);
                }

                Layout.fillWidth: true
                implicitHeight: 52
                radius: Appearance.rounding.normal
                color: row.done ? Appearance.colors.colPrimaryContainer : Appearance.colors.colSurfaceContainerLow
                clip: true

                // What is left of it, as an outline that runs round the row from the top
                // centre and shortens as the time goes.
                Shape {
                    id: outline
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    opacity: row.paused ? 0.45 : 1

                    readonly property real lw: 3
                    readonly property real i: lw / 2
                    readonly property real r: Math.min(row.radius, height / 2)
                    readonly property real ri: r - i
                    readonly property real length: 2 * (width - 2 * r) + 2 * (height - 2 * r) + 2 * Math.PI * ri
                    readonly property real share: row.done ? 1 : 1 - row.progress

                    component Outline: ShapePath {
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        strokeWidth: outline.lw
                        startX: outline.width / 2
                        startY: outline.i
                        PathLine { x: outline.width - outline.r; y: outline.i }
                        PathArc { x: outline.width - outline.i; y: outline.r; radiusX: outline.ri; radiusY: outline.ri }
                        PathLine { x: outline.width - outline.i; y: outline.height - outline.r }
                        PathArc { x: outline.width - outline.r; y: outline.height - outline.i; radiusX: outline.ri; radiusY: outline.ri }
                        PathLine { x: outline.r; y: outline.height - outline.i }
                        PathArc { x: outline.i; y: outline.height - outline.r; radiusX: outline.ri; radiusY: outline.ri }
                        PathLine { x: outline.i; y: outline.r }
                        PathArc { x: outline.r; y: outline.i; radiusX: outline.ri; radiusY: outline.ri }
                        PathLine { x: outline.width / 2; y: outline.i }
                    }

                    Outline {
                        strokeColor: Appearance.colors.colOutlineVariant
                        strokeStyle: ShapePath.SolidLine
                    }
                    Outline {
                        strokeColor: Appearance.colors.colPrimary
                        strokeStyle: ShapePath.DashLine
                        dashPattern: [Math.max(0.001, outline.length * outline.share / outline.lw), outline.length / outline.lw]
                    }
                }

                RowLayout {
                    anchors {
                        fill: parent
                        leftMargin: 14
                        rightMargin: 8
                    }
                    spacing: 8

                    StyledText {
                        Layout.fillWidth: true
                        text: String(row.modelData.label ?? "").length > 0 ? row.modelData.label : Translation.tr("Timer")
                        elide: Text.ElideRight
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: row.done ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colSubtext
                    }

                    StyledText {
                        text: row.done ? Translation.tr("Done") : TimerService.formatCountdownDuration(row.secondsLeft)
                        font.pixelSize: Appearance.font.pixelSize.large
                        font.family: Appearance.font.family.title
                        font.weight: Font.Bold
                        font.features: { "tnum": 1 }
                        opacity: row.paused ? 0.6 : 1
                        color: row.done ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSurface
                    }

                    RippleButton {
                        visible: !row.done
                        Layout.preferredWidth: 34
                        Layout.preferredHeight: 34
                        buttonRadius: 17
                        colBackground: Appearance.colors.colPrimary
                        colBackgroundHover: Appearance.colors.colPrimaryHover
                        onClicked: TimerService.toggleCountdown(row.modelData.id)

                        MaterialSymbol {
                            anchors.centerIn: parent
                            text: row.paused ? "play_arrow" : "pause"
                            iconSize: Appearance.font.pixelSize.larger
                            fill: 1
                            color: Appearance.colors.colOnPrimary
                        }

                        StyledToolTip {
                            text: row.paused ? Translation.tr("Resume") : Translation.tr("Pause")
                        }
                    }

                    RippleButton {
                        Layout.preferredWidth: 34
                        Layout.preferredHeight: 34
                        buttonRadius: 17
                        colBackground: row.done ? Appearance.colors.colPrimary : Appearance.colors.colErrorContainer
                        colBackgroundHover: row.done ? Appearance.colors.colPrimaryHover : Appearance.colors.colErrorContainerHover
                        onClicked: TimerService.removeCountdown(row.modelData.id)

                        MaterialSymbol {
                            anchors.centerIn: parent
                            text: row.done ? "check" : "stop"
                            iconSize: Appearance.font.pixelSize.larger
                            fill: 1
                            color: row.done ? Appearance.colors.colOnPrimary : Appearance.colors.colOnErrorContainer
                        }

                        StyledToolTip {
                            text: row.done ? Translation.tr("Dismiss") : Translation.tr("Cancel timer")
                        }
                    }
                }
            }
        }

        // One press starts a timer of that length.
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Repeater {
                model: root.presets

                delegate: RippleButton {
                    required property var modelData

                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: 36
                    buttonRadius: 18
                    colBackground: Appearance.colors.colSurfaceContainerLow
                    colBackgroundHover: Appearance.colors.colSurfaceContainerHigh
                    onClicked: TimerService.addCountdown(modelData.minutes)

                    contentItem: StyledText {
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        text: modelData.label
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnSurface
                    }

                    StyledToolTip {
                        text: Translation.tr("Start a %1 timer").arg(modelData.label)
                    }
                }
            }
        }
    }
}
