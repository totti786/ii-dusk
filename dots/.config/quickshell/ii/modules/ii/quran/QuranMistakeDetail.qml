pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/// One mistake, spelled out: the word large, what kind of mistake it is, and every remark on it.
/// Used by the card over a hovered word and by the list of mistakes.
Rectangle {
    id: root

    /// { word, label, ref, ink, suspected, notes: [{ text, tag }] }
    required property var info
    property string wordFont: "serif"

    implicitWidth: 400
    implicitHeight: body.implicitHeight + 32
    radius: Appearance.rounding.large
    color: Appearance.colors.colLayer2

    ColumnLayout {
        id: body
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 16
        spacing: 8

        Text {
            Layout.fillWidth: true
            visible: root.info.word !== ""
            text: root.info.word
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            font.family: root.wordFont
            font.pixelSize: 44
            color: root.info.ink
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            StyledText {
                Layout.fillWidth: true
                text: root.info.label
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.huge
                font.weight: Font.DemiBold
                color: root.info.ink
            }
            StyledText {
                text: root.info.ref
                font.pixelSize: Appearance.font.pixelSize.normal
                color: Appearance.colors.colSubtext
            }
        }
        Repeater {
            model: root.info.notes
            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                StyledText {
                    visible: modelData.tag !== ""
                    text: modelData.tag
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.Medium
                    color: Appearance.colors.colSubtext
                }
                StyledText {
                    Layout.fillWidth: true
                    text: modelData.text
                    wrapMode: Text.Wrap
                    font.pixelSize: Appearance.font.pixelSize.larger
                    color: Appearance.colors.colOnLayer1
                }
            }
        }
        StyledText {
            Layout.fillWidth: true
            visible: root.info.suspected
            text: Translation.tr("Not confirmed yet")
            font.pixelSize: Appearance.font.pixelSize.small
            color: Appearance.colors.colSubtext
        }
    }
}
