pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/**
 * Material 3 Expressive chip: a filled surface pill when unselected, morphing into
 * a secondaryContainer rounded rectangle (10px) when selected.
 * Zero shell-service dependencies (safe for standalone apps/ processes).
 */
RippleButton {
    id: root

    property string label: ""
    property string trailingCount: ""
    property string symbol: ""
    property color dotColor: "transparent"
    property bool selected: false

    implicitHeight: 32
    implicitWidth: chipRow.implicitWidth + 24
    padding: 0
    toggled: root.selected
    buttonRadius: root.selected ? Math.round(10 * Appearance.rounding.scale) : 16

    colBackground: Appearance.colors.colLayer2
    colBackgroundHover: Appearance.colors.colLayer2Hover
    colBackgroundToggled: Appearance.colors.colSecondaryContainer
    colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover

    Behavior on buttonRadius {
        enabled: !Appearance.reducedMotion
        animation: Appearance.animation.elementMoveSmall.numberAnimation.createObject(this)
    }

    readonly property color fgColor: root.selected
        ? Appearance.colors.colOnSecondaryContainer
        : Appearance.colors.colOnSurfaceVariant

    contentItem: Item {
        anchors.fill: parent

        Row {
            id: chipRow
            anchors.centerIn: parent
            spacing: 6

            MaterialSymbol {
                visible: root.selected || root.symbol.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.selected ? "check" : root.symbol
                iconSize: 16
                fill: 1
                color: root.fgColor
            }

            Rectangle {
                visible: root.dotColor.a > 0
                anchors.verticalCenter: parent.verticalCenter
                width: 8
                height: 8
                radius: 4
                color: root.dotColor
            }

            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.label
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: root.fgColor
            }

            StyledText {
                visible: root.trailingCount.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.trailingCount
                font.pixelSize: 12
                font.weight: Font.DemiBold
                opacity: 0.65
                color: root.fgColor
            }
        }
    }
}
