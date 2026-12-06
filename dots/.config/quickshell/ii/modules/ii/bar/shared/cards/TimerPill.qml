import qs.modules.common
import qs.modules.common.widgets
import qs.services
import QtQuick
import QtQuick.Layouts

/**
 * The timer control in the clock popup: the Pomodoro (phase, tag it logs to, time left,
 * start/pause, stop), or the stopwatch while that is the one running. Idle, one press
 * starts a focus phase.
 */
Rectangle {
    id: root

    Layout.fillWidth: true
    implicitHeight: 64
    radius: Appearance.rounding.full

    /// Kept for the popup's entrance choreography; the pill has no animation of its own.
    property bool startAnim: false

    readonly property bool pomodoroActive: TimerService.pomodoroRunning || TimerService.pomodoroBreak
        || TimerService.pomodoroCycle > 0 || TimerService.pomodoroSecondsLeft < TimerService.pomodoroLapDuration
    readonly property bool stopwatchActive: TimerService.stopwatchRunning || TimerService.stopwatchTime > 0
    readonly property bool stopwatchMode: root.stopwatchActive && !root.pomodoroActive
    readonly property bool active: root.pomodoroActive || root.stopwatchActive
    readonly property bool running: root.stopwatchMode ? TimerService.stopwatchRunning : TimerService.pomodoroRunning
    readonly property bool onBreak: !root.stopwatchMode && TimerService.pomodoroBreak

    readonly property string title: root.stopwatchMode ? Translation.tr("Stopwatch")
        : TimerService.pomodoroLongBreak ? Translation.tr("Long break")
        : root.onBreak ? Translation.tr("Short break")
        : root.pomodoroActive ? Translation.tr("Focus") : Translation.tr("Pomodoro")
    // Focus is logged to Panadoro's current tag; a break or the stopwatch is not logged.
    readonly property string subtitle: {
        if (root.stopwatchMode)
            return TimerService.stopwatchRunning ? Translation.tr("Running") : Translation.tr("Paused");
        if (!root.pomodoroActive)
            return Translation.tr("%1 min focus").arg(Math.round(TimerService.focusTime / 60));
        if (!root.onBreak && PanadoroService.activeTag)
            return String(PanadoroService.activeTag.name ?? "");
        return Translation.tr("Cycle %1 of %2").arg(TimerService.pomodoroCycle + 1).arg(TimerService.cyclesBeforeLongBreak);
    }
    readonly property string timeText: {
        if (root.stopwatchMode) {
            const total = Math.floor(TimerService.stopwatchTime / 100);
            return Math.floor(total / 60).toString().padStart(2, '0') + ":" + (total % 60).toString().padStart(2, '0');
        }
        const left = root.pomodoroActive ? TimerService.pomodoroSecondsLeft : TimerService.focusTime;
        return Math.floor(left / 60) + ":" + (left % 60).toString().padStart(2, '0');
    }

    readonly property color colContainer: root.onBreak ? Appearance.colors.colTertiaryContainer
        : root.active ? Appearance.colors.colPrimaryContainer : Appearance.colors.colSurfaceContainerHighest
    readonly property color colShape: root.onBreak ? Appearance.colors.colTertiary
        : root.active ? Appearance.colors.colPrimary : Appearance.colors.colSecondary
    readonly property color colOnShape: root.onBreak ? Appearance.colors.colOnTertiary
        : root.active ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondary
    readonly property color colText: root.onBreak ? Appearance.colors.colOnTertiaryContainer
        : root.active ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnSecondaryContainer

    color: root.colContainer
    Behavior on color {
        ColorAnimation { duration: Appearance.dur(200) }
    }

    function toggle() {
        if (root.stopwatchMode)
            TimerService.toggleStopwatch();
        else
            TimerService.togglePomodoro();
    }

    function stop() {
        if (root.stopwatchMode)
            TimerService.stopwatchReset();
        else
            TimerService.resetPomodoro();
    }

    MaterialShape {
        id: shape
        anchors {
            left: parent.left
            leftMargin: 12
            verticalCenter: parent.verticalCenter
        }
        shapeString: "Circle"
        implicitSize: 40
        color: root.colShape

        MaterialSymbol {
            anchors.centerIn: parent
            text: root.stopwatchMode ? "timer" : root.onBreak ? "coffee" : "psychiatry"
            iconSize: Appearance.font.pixelSize.huge
            color: root.colOnShape
            fill: 1
        }
    }

    RowLayout {
        anchors {
            left: shape.right
            right: parent.right
            verticalCenter: parent.verticalCenter
            leftMargin: 12
            rightMargin: 12
        }
        spacing: 10

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            StyledText {
                Layout.fillWidth: true
                text: root.title
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.normal
                font.family: Appearance.font.family.title
                font.weight: Font.Bold
                color: root.colText
            }

            StyledText {
                Layout.fillWidth: true
                text: root.subtitle
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: root.colText
                opacity: 0.75
            }
        }

        StyledText {
            text: root.timeText
            font.pixelSize: Appearance.font.pixelSize.huge
            font.family: Appearance.font.family.title
            font.weight: Font.Bold
            color: root.colText
            // The stopwatch is on the same slot; digits keep their width so it doesn't shake.
            font.features: { "tnum": 1 }
        }

        RippleButton {
            Layout.preferredWidth: 40
            Layout.preferredHeight: 40
            buttonRadius: Appearance.rounding.full
            colBackground: root.colShape
            colBackgroundHover: Qt.lighter(root.colShape, 1.15)
            onClicked: root.toggle()

            MaterialSymbol {
                anchors.centerIn: parent
                text: root.running ? "pause" : "play_arrow"
                iconSize: Appearance.font.pixelSize.huge
                color: root.colOnShape
                fill: 1
            }

            StyledToolTip {
                text: root.running ? Translation.tr("Pause") : root.active ? Translation.tr("Resume") : Translation.tr("Start focus")
            }
        }

        RippleButton {
            visible: root.active
            Layout.preferredWidth: root.active ? 40 : 0
            Layout.preferredHeight: 40
            buttonRadius: Appearance.rounding.full
            colBackground: Appearance.colors.colErrorContainer
            colBackgroundHover: Appearance.colors.colErrorContainerHover
            onClicked: root.stop()

            MaterialSymbol {
                anchors.centerIn: parent
                text: "stop"
                iconSize: Appearance.font.pixelSize.huge
                color: Appearance.colors.colOnErrorContainer
                fill: 1
            }

            StyledToolTip {
                text: Translation.tr("Stop")
            }
        }
    }
}
