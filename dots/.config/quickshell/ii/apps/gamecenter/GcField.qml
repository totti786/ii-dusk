import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** Labelled text field on a filled surface, with an optional Browse button. */
ColumnLayout {
    id: root

    property string label: ""
    property alias text: input.text
    property alias input: input
    property string placeholder: ""
    property string browseLabel: ""
    property bool secret: false
    property bool mono: false
    signal browse()
    signal accepted()

    spacing: 6

    StyledText {
        Layout.fillWidth: true
        visible: root.label.length > 0
        text: root.label
        wrapMode: Text.Wrap
        color: Appearance.colors.colOnLayer2
        font.pixelSize: Appearance.font.pixelSize.small
        font.variableAxes: ({ "wght": 600 })
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 46
            radius: Appearance.rounding.normal
            color: input.activeFocus || hover.hovered ? Appearance.colors.colLayer3Hover : Appearance.colors.colLayer3
            Behavior on color { ColorAnimation { duration: 140 } }

            HoverHandler {
                id: hover
                cursorShape: Qt.IBeamCursor
            }

            TextInput {
                id: input
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                verticalAlignment: TextInput.AlignVCenter
                color: Appearance.colors.colOnLayer3
                selectionColor: Appearance.colors.colPrimaryContainer
                selectedTextColor: Appearance.colors.colOnPrimaryContainer
                font.family: root.mono ? Appearance.font.family.monospace : Appearance.font.family.main
                font.pixelSize: Appearance.font.pixelSize.normal
                echoMode: root.secret ? TextInput.Password : TextInput.Normal
                clip: true
                selectByMouse: true
                onAccepted: root.accepted()

                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: input.text.length === 0
                    width: parent.width
                    elide: Text.ElideRight
                    text: root.placeholder
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.normal
                }
            }
        }

        GcButton {
            visible: root.browseLabel.length > 0
            kind: "tonal"
            iconName: "folder_open"
            label: root.browseLabel
            implicitHeight: 46
            onClicked: root.browse()
        }
    }
}
