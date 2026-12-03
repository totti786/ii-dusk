pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets

/// What can be done with an ayah, opened where it was right-clicked. Arrows and Enter work too.
Rectangle {
    id: root

    property string title: ""
    /// [{ id, icon, text }]
    property var actions: []
    property int cursor: -1

    signal picked(string id)
    signal dismissed()

    implicitWidth: 280
    implicitHeight: column.implicitHeight + 16
    radius: Appearance.rounding.large
    color: Appearance.colors.colLayer2
    onVisibleChanged: {
        root.cursor = -1;
        if (visible)
            root.forceActiveFocus();
    }

    Keys.onPressed: event => {
        const n = root.actions.length;
        if (event.key === Qt.Key_Down) {
            root.cursor = (root.cursor + 1) % n;
        } else if (event.key === Qt.Key_Up) {
            root.cursor = (Math.max(0, root.cursor) + n - 1) % n;
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && root.cursor >= 0) {
            root.picked(root.actions[root.cursor].id);
        } else if (event.key === Qt.Key_Escape) {
            root.dismissed();
        } else {
            return;
        }
        event.accepted = true;
    }

    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    ColumnLayout {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 8
        spacing: 2

        StyledText {
            Layout.fillWidth: true
            Layout.margins: 6
            text: root.title
            horizontalAlignment: Text.AlignLeft
            font.weight: Font.DemiBold
            color: Appearance.colors.colPrimary
        }
        Repeater {
            model: root.actions
            delegate: Rectangle {
                id: row
                required property var modelData
                required property int index
                Layout.fillWidth: true
                implicitHeight: 40
                radius: Appearance.rounding.normal
                color: area.containsMouse || root.cursor === row.index ? Appearance.colors.colSecondaryContainer : "transparent"
                readonly property color ink: area.containsMouse || root.cursor === row.index ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 12
                    MaterialSymbol { text: row.modelData.icon; iconSize: 20; color: row.ink }
                    StyledText { Layout.fillWidth: true; text: row.modelData.text; elide: Text.ElideRight; color: row.ink }
                }
                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: root.cursor = row.index
                    onClicked: root.picked(row.modelData.id)
                }
            }
        }
    }
}
