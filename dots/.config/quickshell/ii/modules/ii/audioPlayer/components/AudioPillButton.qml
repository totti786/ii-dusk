pragma ComponentBehavior: Bound

import QtQuick

import qs.modules.common
import qs.modules.common.widgets

/** A labelled pill button */
RippleButton {
    id: root

    property string symbol: ""
    property string label: ""
    property bool primary: false
    readonly property color foreground: root.primary ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondaryContainer

    implicitHeight: 44
    implicitWidth: row.implicitWidth + 40
    buttonRadius: 22
    buttonRadiusPressed: 14
    padding: 0
    colBackground: root.primary ? Appearance.colors.colPrimary : Appearance.colors.colSecondaryContainer
    colBackgroundHover: root.primary ? Appearance.colors.colPrimaryHover : Appearance.colors.colSecondaryContainerHover
    colBackgroundActive: root.primary ? Appearance.colors.colPrimaryActive : Appearance.colors.colSecondaryContainerActive
    colRipple: root.colBackgroundActive

    contentItem: Item {
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 8
            MaterialSymbol {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.symbol.length > 0
                text: root.symbol
                iconSize: 20
                fill: 1
                color: root.foreground
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.label
                font.pixelSize: 14
                font.weight: Font.Bold
                color: root.foreground
            }
        }
    }
}
