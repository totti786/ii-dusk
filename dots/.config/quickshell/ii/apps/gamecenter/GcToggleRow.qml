import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/** Icon, label, description and a switch; the whole row toggles. Hover is a surface shade. */
RippleButton {
    id: root

    property string iconName: ""
    property string label: ""
    property string description: ""
    property bool isOn: false
    signal flipped(bool value)

    Layout.fillWidth: true
    implicitHeight: Math.max(60, rowLayout.implicitHeight + 20)
    buttonRadius: Appearance.rounding.normal
    colBackground: Appearance.colors.colLayer3
    colBackgroundHover: Appearance.colors.colLayer3Hover
    colRipple: Appearance.colors.colLayer3Active
    opacity: root.enabled ? 1 : 0.5
    onClicked: root.flipped(!root.isOn)

    contentItem: RowLayout {
        id: rowLayout
        spacing: 14
        MaterialSymbol {
            Layout.leftMargin: 16
            visible: root.iconName.length > 0
            text: root.iconName
            iconSize: 22
            color: Appearance.colors.colOnLayer3
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1
            StyledText {
                Layout.fillWidth: true
                text: root.label
                color: Appearance.colors.colOnLayer3
                font.variableAxes: ({ "wght": 580 })
            }
            StyledText {
                Layout.fillWidth: true
                visible: root.description.length > 0
                text: root.description
                wrapMode: Text.Wrap
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }
        StyledSwitch {
            id: sw
            Layout.rightMargin: 12
            checked: root.isOn
            // The row owns the value: a click on the switch goes through the row
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.flipped(!root.isOn)
            }
        }
    }
}
