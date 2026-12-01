pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.modules.common
import qs.modules.common.widgets

/// A labelled row of choices, one of them selected. The hint under the label is the selected one's.
ColumnLayout {
    id: root

    property string label
    property var options: [] // [{ value, label, hint }]
    property string value
    property string original
    readonly property bool changed: root.value !== root.original

    Layout.fillWidth: true
    spacing: 8

    StyledText {
        text: root.label
        color: Appearance.colors.colOnLayer0
        font.weight: Font.Medium
    }
    Flow {
        Layout.fillWidth: true
        spacing: 6

        Repeater {
            model: root.options

            Rectangle {
                id: choice
                required property var modelData
                readonly property bool selected: root.value === choice.modelData.value

                implicitWidth: choiceText.implicitWidth + 30
                implicitHeight: 34
                radius: Appearance.rounding.full
                color: choice.selected ? Appearance.colors.colPrimary
                    : choiceArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                activeFocusOnTab: true
                border.width: choice.activeFocus ? 2 : 0
                border.color: Appearance.colors.colOnLayer0
                Accessible.role: Accessible.RadioButton
                Accessible.name: choice.modelData.label
                Accessible.checked: choice.selected
                Keys.onSpacePressed: root.value = choice.modelData.value
                Keys.onReturnPressed: root.value = choice.modelData.value

                StyledText {
                    id: choiceText
                    anchors.centerIn: parent
                    text: choice.modelData.label
                    color: choice.selected ? Appearance.colors.colOnPrimary : Appearance.colors.colOnLayer0
                }
                MouseArea {
                    id: choiceArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.value = choice.modelData.value
                }
            }
        }
    }
    StyledText {
        Layout.fillWidth: true
        text: root.options.find(o => o.value === root.value)?.hint ?? ""
        wrapMode: Text.Wrap
        color: Appearance.colors.colSubtext
        font.pixelSize: Appearance.font.pixelSize.smaller
    }
}
