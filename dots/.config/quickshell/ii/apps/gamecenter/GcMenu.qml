pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/**
 * Small context menu: `open(items, x, y)` with items {icon, label, action, danger}.
 */
Popup {
    id: root

    property var items: []

    function openAt(items: var, x: real, y: real): void {
        root.items = items;
        root.x = Math.min(x, (root.parent?.width ?? 2000) - 260);
        root.y = Math.min(y, (root.parent?.height ?? 2000) - (items.length * 44 + 16));
        root.open();
    }

    padding: 8
    width: 248
    modal: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120 }
        NumberAnimation { property: "scale"; from: 0.94; to: 1; duration: 180; easing.type: Easing.OutCubic }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; to: 0; duration: 100 }
    }

    background: Rectangle {
        radius: Appearance.rounding.large
        color: Appearance.m3colors.m3surfaceContainerHigh
    }

    contentItem: ColumnLayout {
        spacing: 0
        Repeater {
            model: root.items
            delegate: RippleButton {
                id: item
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 42
                buttonRadius: Appearance.rounding.normal
                colBackground: "transparent"
                colBackgroundHover: Appearance.colors.colLayer3Hover
                colRipple: Appearance.colors.colLayer3Active
                onClicked: {
                    root.close();
                    if (item.modelData.action)
                        item.modelData.action();
                }
                contentItem: RowLayout {
                    spacing: 12
                    MaterialSymbol {
                        Layout.leftMargin: 10
                        text: item.modelData.icon ?? ""
                        iconSize: 20
                        color: item.modelData.danger ? Appearance.colors.colError : Appearance.colors.colOnSurfaceVariant
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: item.modelData.label
                        elide: Text.ElideRight
                        color: item.modelData.danger ? Appearance.colors.colError : Appearance.colors.colOnSurface
                    }
                }
            }
        }
    }
}
