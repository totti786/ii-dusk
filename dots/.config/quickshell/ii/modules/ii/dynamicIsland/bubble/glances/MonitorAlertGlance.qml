pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

Item {
    required property var host
    id: alert

    readonly property bool isMemory: ResourceAlerts.kind === "memory"
    readonly property real discSize: host.diameter - 8
    readonly property real preferredWidth: host.diameter
    readonly property real balanceWidth: host.diameter
    readonly property var heroItems: [alertDisc]

    Item {
        id: alertBox
        x: (host.diameter - alert.discSize) / 2
        anchors.verticalCenter: parent.verticalCenter
        width: alert.discSize
        height: alert.discSize

        Rectangle {
            id: alertDisc
            anchors.centerIn: parent
            width: alert.discSize
            height: width
            radius: width / 2
            color: Appearance.colors.colErrorContainer

            MaterialSymbol {
                anchors.centerIn: parent
                text: alert.isMemory ? "memory" : "speed"
                fill: 1
                iconSize: Math.round(alert.discSize * 0.56)
                color: Appearance.colors.colOnErrorContainer
            }
        }

        Canvas {
            anchors.fill: parent
            property real f: ResourceAlerts.value
            onFChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.lineWidth = 2.5;
                ctx.lineCap = "round";
                ctx.strokeStyle = Appearance.colors.colError;
                ctx.beginPath();
                ctx.arc(width / 2, height / 2, width / 2 - 1.5, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * Math.max(0.02, Math.min(1, f)));
                ctx.stroke();
            }
        }
    }
}

