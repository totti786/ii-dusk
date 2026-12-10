pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: jobs

    readonly property var running: ProgressService.runningJobs
    readonly property bool failed: jobs.running.length === 0 && ProgressService.jobs.some(j => j.state === "failed")
    readonly property real discSize: host.diameter - 8
    readonly property real preferredWidth: host.diameter
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [jobsDisc]

    Item {
        id: jobsBox
        x: (host.diameter - jobs.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        width: jobs.discSize
        height: jobs.discSize

        Rectangle {
            id: jobsDisc
            anchors.centerIn: parent
            width: jobs.discSize
            height: width
            radius: width / 2
            color: jobs.failed ? Appearance.colors.colErrorContainer : Appearance.colors.colPrimaryContainer
            Behavior on color {
                animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
            }

            MaterialSymbol {
                anchors.centerIn: parent
                text: jobs.running.length > 0 ? (jobs.running[0].icon ?? "downloading") : (jobs.failed ? "error" : (ProgressService.pausedJobs.length > 0 && ProgressService.pausedJobs.length === ProgressService.jobs.length ? "pause" : "check"))
                fill: 1
                iconSize: Math.round(jobs.discSize * 0.56)
                color: jobs.failed ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnPrimaryContainer
            }
        }

        Canvas {
            anchors.fill: parent
            property real f: ProgressService.overallFraction
            property color stroke: jobs.failed ? Appearance.colors.colError : Appearance.colors.colPrimary
            onFChanged: requestPaint()
            onStrokeChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.lineWidth = 2.5;
                ctx.lineCap = "round";
                ctx.strokeStyle = stroke;
                ctx.beginPath();
                ctx.arc(width / 2, height / 2, width / 2 - 1.5, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * Math.max(0.02, Math.min(1, f)));
                ctx.stroke();
            }
        }
    }

    CountBadge {
        diameter: host.diameter
        visible: !host.glanceOnly && jobs.running.length > 1
        label: String(jobs.running.length)
    }
}

