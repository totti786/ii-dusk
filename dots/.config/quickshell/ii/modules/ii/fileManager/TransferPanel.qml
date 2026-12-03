pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.services

/// Running and just-finished operations, bottom right, each with progress, cancel and, where
/// the owner sets canPause, pause for copies and moves.
Item {
    id: root

    property var jobs: []
    property bool canPause: false

    signal pauseRequested(int id, bool paused)
    signal cancelRequested(int id)
    signal dismissRequested(int id)

    implicitWidth: 360
    implicitHeight: col.implicitHeight

    function bytes(s: real): string {
        if (s < 1024 * 1024)
            return Math.round(s / 1024) + " KiB";
        if (s < 1024 * 1024 * 1024)
            return (s / 1048576).toFixed(1) + " MiB";
        return (s / 1073741824).toFixed(2) + " GiB";
    }

    function duration(seconds: real): string {
        if (seconds < 60)
            return Translation.tr("%1 s").arg(Math.max(1, Math.round(seconds)));
        if (seconds < 3600)
            return Translation.tr("%1 min").arg(Math.round(seconds / 60));
        return Translation.tr("%1 h").arg((seconds / 3600).toFixed(1));
    }

    function progressLine(job: var): string {
        if (job.paused === true)
            return job.total > 1 ? Translation.tr("Paused") + "  ·  " + root.bytes(job.done) + " / " + root.bytes(job.total) : Translation.tr("Paused");
        if (job.total <= 1)
            return job.current;
        let line = root.bytes(job.done) + " / " + root.bytes(job.total);
        if (job.speed > 0) {
            line += "  ·  " + root.bytes(job.speed) + "/s";
            if (job.total > job.done)
                line += "  ·  " + Translation.tr("%1 left").arg(root.duration((job.total - job.done) / job.speed));
        }
        return line;
    }

    Column {
        id: col
        width: parent.width
        spacing: 8

        Repeater {
            model: root.jobs
            delegate: Rectangle {
                id: job
                required property var modelData
                readonly property real frac: modelData.total > 0 ? Math.min(1, modelData.done / modelData.total) : 0
                readonly property bool finished: modelData.state !== "running"
                width: col.width
                height: 78
                radius: Appearance.rounding.large
                color: ClockStyle.colSheet

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 14
                    spacing: 6
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        MaterialSymbol {
                            text: job.modelData.state === "error" ? "error" : job.finished ? "check_circle" : (job.modelData.icon ?? "sync")
                            iconSize: 20
                            fill: 1
                            color: job.modelData.state === "error" ? ClockStyle.colError : ClockStyle.colPrimary
                        }
                        StyledText {
                            Layout.fillWidth: true
                            text: job.modelData.title
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.weight: Font.DemiBold
                            color: ClockStyle.colOnSurface
                            elide: Text.ElideRight
                        }
                        FmIconButton {
                            visible: root.canPause && job.modelData.pausable === true && !job.finished
                            size: 26
                            iconSize: 17
                            symbol: job.modelData.paused === true ? "play_arrow" : "pause"
                            tip: job.modelData.paused === true ? Translation.tr("Resume") : Translation.tr("Pause")
                            onClicked: root.pauseRequested(job.modelData.id, job.modelData.paused !== true)
                        }
                        FmIconButton {
                            size: 26
                            iconSize: 17
                            symbol: "close"
                            tip: job.finished ? Translation.tr("Dismiss") : Translation.tr("Cancel")
                            onClicked: job.finished ? root.dismissRequested(job.modelData.id) : root.cancelRequested(job.modelData.id)
                        }
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 6
                        radius: 3
                        color: ClockStyle.colSecondaryContainer
                        Rectangle {
                            width: parent.width * (job.finished ? 1 : job.frac)
                            height: parent.height
                            radius: 3
                            color: job.modelData.state === "error" ? ClockStyle.colError : ClockStyle.colPrimary
                            Behavior on width { NumberAnimation { duration: Appearance.dur(120) } }
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: job.modelData.state === "error" ? job.modelData.message
                            : job.finished ? job.modelData.message
                            : root.progressLine(job.modelData)
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: ClockStyle.colSubtext
                        elide: Text.ElideMiddle
                    }
                }
            }
        }
    }
}
