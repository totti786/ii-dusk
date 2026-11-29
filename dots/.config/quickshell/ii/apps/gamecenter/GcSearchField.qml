import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** Pill search field. Esc clears it. */
Rectangle {
    id: root

    property alias text: input.text
    property alias input: input
    property string placeholder: Translation.tr("Search games")

    implicitHeight: 44
    implicitWidth: 300
    radius: Appearance.rounding.full
    color: input.activeFocus ? Appearance.colors.colLayer2Hover : (hover.hovered ? Appearance.colors.colLayer2Hover : Appearance.colors.colLayer2)
    Behavior on color {
        ColorAnimation {
            duration: 140
        }
    }

    HoverHandler {
        id: hover
        cursorShape: Qt.IBeamCursor
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 8
        spacing: 10

        MaterialSymbol {
            text: "search"
            iconSize: 20
            color: Appearance.colors.colOnSurfaceVariant
        }

        TextInput {
            id: input
            Layout.fillWidth: true
            color: Appearance.colors.colOnLayer2
            selectionColor: Appearance.colors.colPrimaryContainer
            selectedTextColor: Appearance.colors.colOnPrimaryContainer
            font.family: Appearance.font.family.main
            font.pixelSize: Appearance.font.pixelSize.normal
            clip: true
            Keys.onEscapePressed: ev => {
                if (input.text.length > 0) {
                    input.text = "";
                    ev.accepted = true;
                } else {
                    ev.accepted = false;
                    input.focus = false;
                }
            }

            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                visible: input.text.length === 0
                text: root.placeholder
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.normal
            }
        }

        GcButton {
            visible: input.text.length > 0
            kind: "text"
            iconName: "close"
            implicitWidth: 32
            implicitHeight: 32
            onClicked: input.text = ""
        }
    }
}
