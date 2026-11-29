pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import ".."

/// A two-line list row: leading mark, title, detail, and actions at the end
RippleButton {
    id: root

    property string title: ""
    property string detail: ""
    property string symbol: ""
    property color symbolColor: FileManagerStyle.colOnSurfaceVariant
    property bool selected: false
    property Component leading: null
    default property alias trailing: tail.data

    implicitHeight: root.detail.length > 0 ? 52 : 42
    buttonRadius: 14
    padding: 0
    toggled: root.selected
    colBackground: "transparent"
    colBackgroundHover: FileManagerStyle.colLayer2Hover
    colBackgroundToggled: FileManagerStyle.colSecondaryContainer
    colBackgroundToggledHover: FileManagerStyle.colSecondaryContainerHover

    readonly property color fg: root.selected ? FileManagerStyle.colOnSecondaryContainer : FileManagerStyle.colOnSurface

    contentItem: Item {
        anchors.fill: parent
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 6
            spacing: 10

            Loader {
                active: root.leading !== null
                visible: active
                sourceComponent: root.leading
            }
            MaterialSymbol {
                visible: root.symbol.length > 0
                text: root.symbol
                iconSize: 18
                color: root.symbolColor
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideMiddle
                    text: root.title
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    font.weight: root.selected ? Font.Bold : Font.Medium
                    color: root.fg
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: root.detail.length > 0
                    elide: Text.ElideRight
                    text: root.detail
                    textFormat: Text.PlainText
                    font.pixelSize: 11
                    color: root.selected ? Qt.alpha(FileManagerStyle.colOnSecondaryContainer, 0.8) : FileManagerStyle.colSubtext
                }
            }
            RowLayout {
                id: tail
                spacing: 4
            }
        }
    }
}
