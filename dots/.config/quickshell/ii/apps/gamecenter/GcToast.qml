import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/** Snackbar: `show(text, icon, actionText, action)`; gone after a few seconds. */
Rectangle {
    id: root

    property string text: ""
    property string icon: "info"
    property string actionText: ""
    property var action: null

    function show(text: string, icon: string, actionText: string, action: var): void {
        root.text = text;
        root.icon = icon || "info";
        root.actionText = actionText || "";
        root.action = action || null;
        root.shown = true;
        hideTimer.interval = root.actionText.length > 0 ? 7000 : 4200;
        hideTimer.restart();
    }

    property bool shown: false
    visible: opacity > 0.01
    opacity: root.shown ? 1 : 0
    scale: root.shown ? 1 : 0.92
    Behavior on opacity { NumberAnimation { duration: 180 } }
    Behavior on scale { NumberAnimation { duration: 260; easing.type: Easing.OutBack } }

    implicitWidth: Math.min(640, row.implicitWidth + 36)
    implicitHeight: 56
    radius: Appearance.rounding.full
    color: Appearance.m3colors.m3inverseSurface

    Timer {
        id: hideTimer
        onTriggered: root.shown = false
    }

    HoverHandler {
        onHoveredChanged: hovered ? hideTimer.stop() : hideTimer.restart()
    }

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 10
        spacing: 12

        MaterialSymbol {
            text: root.icon
            iconSize: 22
            color: root.icon === "error" ? Appearance.m3colors.m3errorContainer : Appearance.m3colors.m3inverseOnSurface
        }
        StyledText {
            Layout.fillWidth: true
            Layout.maximumWidth: 460
            text: root.text
            elide: Text.ElideRight
            color: Appearance.m3colors.m3inverseOnSurface
        }
        RippleButton {
            visible: root.actionText.length > 0
            implicitHeight: 38
            implicitWidth: actionLabel.implicitWidth + 28
            buttonRadius: Appearance.rounding.full
            colBackground: "transparent"
            colBackgroundHover: Qt.rgba(1, 1, 1, 0.1)
            onClicked: {
                root.shown = false;
                if (root.action)
                    root.action();
            }
            contentItem: StyledText {
                id: actionLabel
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: root.actionText
                color: Appearance.m3colors.m3inversePrimary
                font.variableAxes: ({ "wght": 650 })
            }
        }
        Item {
            implicitWidth: root.actionText.length > 0 ? 0 : 8
        }
    }
}
