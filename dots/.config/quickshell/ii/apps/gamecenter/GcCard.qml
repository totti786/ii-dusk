import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/** A filled section: title, optional line under it, then the content. No outlines. */
Rectangle {
    id: root

    property string title: ""
    property string subtitle: ""
    property string icon: ""
    default property alias content: body.data
    property alias headerExtra: headerExtraRow.data

    implicitHeight: col.implicitHeight + 44
    radius: Appearance.rounding.large
    color: Appearance.colors.colLayer2

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 22
        spacing: 16

        RowLayout {
            Layout.fillWidth: true
            visible: root.title.length > 0
            spacing: 12
            MaterialSymbol {
                visible: root.icon.length > 0
                text: root.icon
                iconSize: 24
                color: Appearance.colors.colPrimary
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                StyledText {
                    text: root.title
                    color: Appearance.colors.colOnLayer2
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.variableAxes: ({ "wght": 660, "ROND": 100 })
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: root.subtitle.length > 0
                    text: root.subtitle
                    wrapMode: Text.Wrap
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.small
                }
            }
            RowLayout {
                id: headerExtraRow
                spacing: 8
            }
        }

        ColumnLayout {
            id: body
            Layout.fillWidth: true
            spacing: 14
        }
    }
}
