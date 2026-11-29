import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/** Modal sheet centred over the window, on a scrim. Put content in `content`. */
Popup {
    id: root

    property string title: ""
    property string subtitle: ""
    default property alias content: body.data
    property real sheetWidth: 640

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(root.sheetWidth, (parent?.width ?? 800) - 48)
    height: Math.min(implicitHeight, (parent?.height ?? 600) - 48)
    modal: true
    focus: true
    padding: 28
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    Overlay.modal: Rectangle {
        color: Appearance.colors.colScrim
        Behavior on opacity { NumberAnimation { duration: 160 } }
    }

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 160 }
        NumberAnimation { property: "scale"; from: 0.94; to: 1; duration: 300; easing.type: Easing.OutBack; easing.overshoot: 1.1 }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; to: 0; duration: 120 }
        NumberAnimation { property: "scale"; to: 0.97; duration: 120 }
    }

    background: Rectangle {
        radius: Appearance.rounding.verylarge
        color: Appearance.m3colors.m3surfaceContainerHigh
    }

    contentItem: Flickable {
        implicitHeight: col.implicitHeight
        contentHeight: col.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: col
            width: parent.width
            spacing: 18

            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    StyledText {
                        Layout.fillWidth: true
                        text: root.title
                        wrapMode: Text.Wrap
                        color: Appearance.colors.colOnSurface
                        font.family: Appearance.font.family.title
                        font.pixelSize: 26
                        font.variableAxes: ({ "wght": 700, "ROND": 100 })
                    }
                    StyledText {
                        Layout.fillWidth: true
                        visible: root.subtitle.length > 0
                        text: root.subtitle
                        wrapMode: Text.Wrap
                        color: Appearance.colors.colOnSurfaceVariant
                    }
                }
                GcButton {
                    Layout.alignment: Qt.AlignTop
                    kind: "text"
                    iconName: "close"
                    onClicked: root.close()
                }
            }

            ColumnLayout {
                id: body
                Layout.fillWidth: true
                spacing: 16
            }
        }
    }
}
