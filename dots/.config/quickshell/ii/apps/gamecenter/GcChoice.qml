pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/**
 * A row of choice chips: `options` = [{value, label, icon?, hint?}], `value` is the chosen one.
 * The chosen chip is a solid fill; the others are a surface shade.
 */
Flow {
    id: root

    property var options: []
    property var value
    property bool small: false
    signal picked(var value)

    spacing: 8

    Repeater {
        model: root.options
        delegate: RippleButton {
            id: chip
            required property var modelData
            readonly property bool chosen: root.value === chip.modelData.value
            implicitHeight: root.small ? 34 : 38
            implicitWidth: chipRow.implicitWidth + 28
            buttonRadius: Appearance.rounding.full
            enabled: chip.modelData.enabled ?? true
            opacity: enabled ? 1 : 0.45
            colBackground: chip.chosen ? Appearance.colors.colSecondaryContainer : Appearance.colors.colLayer2
            colBackgroundHover: chip.chosen ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer2Hover
            colRipple: chip.chosen ? Appearance.colors.colSecondaryContainerActive : Appearance.colors.colLayer2Active
            onClicked: root.picked(chip.modelData.value)

            StyledToolTip {
                extraVisibleCondition: (chip.modelData.hint ?? "").length > 0
                text: chip.modelData.hint ?? ""
            }

            contentItem: Item {
                RowLayout {
                    id: chipRow
                    anchors.centerIn: parent
                    spacing: 6
                    MaterialSymbol {
                        visible: chip.chosen || (chip.modelData.icon ?? "").length > 0
                        text: chip.chosen ? "check" : (chip.modelData.icon ?? "")
                        iconSize: 18
                        color: chip.chosen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer2
                    }
                    StyledText {
                        text: chip.modelData.label
                        color: chip.chosen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer2
                        font.pixelSize: root.small ? Appearance.font.pixelSize.small : Appearance.font.pixelSize.normal
                        font.variableAxes: chip.chosen ? ({ "wght": 620 }) : ({ "wght": 480 })
                    }
                }
            }
        }
    }
}
