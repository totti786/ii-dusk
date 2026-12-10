pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: share

    readonly property bool waiting: QuickShareService.incoming.length > 0
    readonly property bool moving: QuickShareService.active.some(t => t.state === "ReceivingFiles" || t.state === "SendingFiles")
    readonly property bool discoverable: QuickShareService.visibility !== "invisible"
    readonly property real fraction: {
        const t = QuickShareService.active.find(x => x.state === "ReceivingFiles" || x.state === "SendingFiles");
        const m = t?.meta ?? {};
        return m.total_bytes > 0 ? Math.min(1, m.ack_bytes / m.total_bytes) : 0;
    }
    readonly property real discSize: host.diameter - 8
    readonly property real preferredWidth: host.diameter
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [shareDisc]

    Item {
        id: shareBox
        x: (host.diameter - share.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        width: share.discSize
        height: share.discSize

        Repeater {
            model: 2

            Rectangle {
                id: shareRipple
                required property int index
                anchors.centerIn: parent
                width: share.discSize
                height: width
                radius: width / 2
                color: "transparent"
                border.width: 1.5
                border.color: Appearance.colors.colPrimary
                opacity: 0
                scale: 1

                SequentialAnimation {
                    running: share.discoverable && !share.moving && !Appearance.motionOff
                    loops: Animation.Infinite
                    PauseAnimation { duration: shareRipple.index * 1300 }
                    ParallelAnimation {
                        NumberAnimation { target: shareRipple; property: "scale"; from: 1; to: 1.32; duration: 2600; easing.type: Easing.OutCubic }
                        SequentialAnimation {
                            NumberAnimation { target: shareRipple; property: "opacity"; from: 0; to: 0.55; duration: 260 }
                            NumberAnimation { target: shareRipple; property: "opacity"; to: 0; duration: 2340; easing.type: Easing.OutQuad }
                        }
                    }
                    onRunningChanged: if (!running) { shareRipple.opacity = 0; shareRipple.scale = 1; }
                }
            }
        }

        Rectangle {
            id: shareDisc
            anchors.centerIn: parent
            width: share.discSize
            height: width
            radius: width / 2
            color: share.waiting ? Appearance.colors.colPrimary : Appearance.colors.colPrimaryContainer
            Behavior on color {
                animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
            }

            MaterialSymbol {
                anchors.centerIn: parent
                text: "send_to_mobile"
                fill: 1
                iconSize: Math.round(share.discSize * 0.56)
                color: share.waiting ? Appearance.colors.colOnPrimary : Appearance.colors.colOnPrimaryContainer
            }
        }

        // Progress rim while a file moves.
        Canvas {
            anchors.fill: parent
            visible: share.moving
            property real f: share.fraction
            onFChanged: requestPaint()
            onVisibleChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.lineWidth = 2.5;
                ctx.lineCap = "round";
                ctx.strokeStyle = Appearance.colors.colPrimary;
                ctx.beginPath();
                ctx.arc(width / 2, height / 2, width / 2 - 1.5, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * Math.max(0.02, f));
                ctx.stroke();
            }
        }
    }

    CountBadge {
        diameter: host.diameter
        visible: !host.glanceOnly && share.waiting
        label: String(QuickShareService.incoming.length)
    }
}

