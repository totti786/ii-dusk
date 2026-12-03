import QtQuick
import qs.modules.common
import qs.modules.common.widgets

/**
 * A control that sits on the picture. Its colours do not follow the theme: it has to read
 * over whatever the camera sees, so it is white on a dark fill, and the other way round
 * when it is switched on.
 */
Item {
    id: root

    property string symbol: ""
    /// Text beside the symbol, which makes the button a pill
    property string label: ""
    /// Text under a round button
    property string caption: ""
    property string tooltip: ""
    property bool toggled: false
    /// False where the pill only says something
    property bool clickable: true
    property real size: 44
    property real iconSize: 22
    property color colFill: Qt.rgba(0, 0, 0, 0.5)
    signal clicked()

    readonly property color colContent: root.toggled ? "#111111" : "#ffffff"

    implicitWidth: Math.max(face.width, root.caption.length > 0 ? captionText.implicitWidth : 0)
    implicitHeight: root.size + (root.caption.length > 0 ? captionText.implicitHeight + 5 : 0)
    opacity: root.enabled ? 1 : 0.4

    Rectangle {
        id: face
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        width: root.label.length > 0 ? content.implicitWidth + 28 : root.size
        height: root.size
        radius: height / 2
        color: root.toggled ? "#ffffff" : root.colFill
        scale: area.pressed && root.clickable ? 0.93 : 1

        Behavior on scale { NumberAnimation { duration: Appearance.dur(90) } }
        Behavior on color { ColorAnimation { duration: Appearance.dur(120) } }

        // hover and press are a change of shade
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: root.toggled ? "#000000" : "#ffffff"
            opacity: !root.clickable ? 0 : area.pressed ? 0.22 : area.containsMouse ? 0.12 : 0
        }

        Row {
            id: content
            anchors.centerIn: parent
            spacing: 7

            MaterialSymbol {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.symbol.length > 0
                text: root.symbol
                iconSize: root.iconSize
                fill: root.toggled ? 1 : 0
                color: root.colContent
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.label.length > 0
                text: root.label
                color: root.colContent
                font.pixelSize: 13
                font.weight: Font.DemiBold
            }
        }

        MouseArea {
            id: area
            anchors.fill: parent
            enabled: root.enabled && root.clickable
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.clicked()
        }

        StyledToolTip {
            text: root.tooltip
            extraVisibleCondition: root.tooltip.length > 0 && area.containsMouse
            alternativeVisibleCondition: false
            requireOverlay: false
        }
    }

    StyledText {
        id: captionText
        visible: root.caption.length > 0
        anchors.top: face.bottom
        anchors.topMargin: 5
        anchors.horizontalCenter: parent.horizontalCenter
        text: root.caption
        color: "#ffffff"
        font.pixelSize: 11
        font.weight: Font.DemiBold
    }
}
