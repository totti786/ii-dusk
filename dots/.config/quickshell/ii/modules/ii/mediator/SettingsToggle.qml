pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets

/// A labelled on/off row.
Item {
    id: root

    property string label
    property string hint
    property bool checked: false
    property bool original: false
    readonly property bool changed: root.checked !== root.original

    signal toggled(bool value)

    function toggle(): void {
        if (!root.enabled)
            return;
        root.checked = !root.checked;
        root.toggled(root.checked);
    }

    Layout.fillWidth: true
    implicitHeight: Math.max(52, labels.implicitHeight + 12)
    activeFocusOnTab: enabled
    Accessible.role: Accessible.CheckBox
    Accessible.name: root.label
    Accessible.description: root.hint
    Accessible.checkable: true
    Accessible.checked: root.checked
    Accessible.onPressAction: root.toggle()
    Keys.onSpacePressed: root.toggle()
    Keys.onReturnPressed: root.toggle()

    ColumnLayout {
        id: labels
        anchors { left: parent.left; right: sw.left; rightMargin: 16; verticalCenter: parent.verticalCenter }
        spacing: 2
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: root.label
            color: Appearance.colors.colOnLayer0
            font.weight: Font.Medium
        }
        StyledText {
            visible: root.hint !== ""
            Layout.fillWidth: true
            text: root.hint
            wrapMode: Text.Wrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
    }

    Rectangle {
        id: sw
        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
        width: 52
        height: 30
        radius: Appearance.rounding.full
        color: root.checked ? Appearance.colors.colPrimary : Appearance.colors.colLayer2
        border.width: root.activeFocus ? 2 : 0
        border.color: root.checked ? Appearance.colors.colOnPrimary : Appearance.colors.colPrimary
        Behavior on color {
            ColorAnimation { duration: Appearance.dur(120) }
        }
        Rectangle {
            width: 22
            height: 22
            radius: Appearance.rounding.full
            y: 4
            x: root.checked ? parent.width - width - 4 : 4
            color: root.checked ? Appearance.colors.colOnPrimary : Appearance.colors.colSubtext
            Behavior on x {
                NumberAnimation { duration: Appearance.dur(140); easing.type: Easing.OutCubic }
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.toggle()
    }
}
