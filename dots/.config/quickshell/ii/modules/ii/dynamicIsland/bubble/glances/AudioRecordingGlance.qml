pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.bar.widgets.indicators

Item {
    required property var host
    id: audioRec
    readonly property int seconds: AudioRecorderService.elapsed
    readonly property string timeText: {
        const s = audioRec.seconds;
        const hours = Math.floor(s / 3600);
        const clock = String(Math.floor((s % 3600) / 60)).padStart(2, "0") + ":" + String(s % 60).padStart(2, "0");
        return hours > 0 ? String(hours) + ":" + clock : clock;
    }
    readonly property real preferredWidth: row.implicitWidth + 2 * host.endPadding
    readonly property var heroItems: [audioRecDot, audioRecTime]

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 7

        // A held take goes amber and dim; a running one is the saturated red.
        Rectangle {
            id: audioRecDot
            anchors.verticalCenter: parent.verticalCenter
            width: 9
            height: 9
            radius: 4.5
            color: AudioRecorderService.paused ? Appearance.colors.colWarning : Appearance.colors.colErrorContainer
            opacity: AudioRecorderService.paused ? 0.65 : 1
        }

        RecordTimerText {
            id: audioRecTime
            anchors.verticalCenter: parent.verticalCenter
            value: audioRec.timeText
            pixelSize: Appearance.font.pixelSize.small
            colText: host.colText
            animate: !Appearance.reducedMotion && !AudioRecorderService.paused
        }
    }
}

