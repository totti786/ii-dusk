import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** A question with a consequence: says what is about to be lost, and asks once. */
ClockSheet {
    id: root

    property string message: ""
    property string detail: ""
    property string confirmLabel: Translation.tr("Confirm")
    property string confirmSymbol: "check"
    property bool danger: true

    signal confirmed()

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: warning.implicitHeight + ClockStyle.gapLarge * 2
        radius: ClockStyle.radiusNormal
        color: root.danger ? ClockStyle.colErrorContainer : ClockStyle.colSurfaceHigh

        RowLayout {
            id: warning
            anchors.fill: parent
            anchors.margins: ClockStyle.gapLarge
            spacing: ClockStyle.gap

            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: root.danger ? "warning" : "info"
                iconSize: 24
                fill: 1
                color: root.danger ? ClockStyle.colOnErrorContainer : ClockStyle.colOnSurfaceVariant
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4

                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: root.message
                    font.weight: Font.Medium
                    color: root.danger ? ClockStyle.colOnErrorContainer : ClockStyle.colOnBackground
                }

                StyledText {
                    Layout.fillWidth: true
                    visible: root.detail.length > 0
                    wrapMode: Text.Wrap
                    text: root.detail
                    font.pixelSize: ClockStyle.textSmall
                    color: root.danger ? ClockStyle.colOnErrorContainer : ClockStyle.colSubtext
                }
            }
        }
    }

    actions: [
        ClockSheetAction {
            label: Translation.tr("Cancel")
            symbol: "close"
            onClicked: root.close()
        },
        ClockSheetAction {
            primary: true
            danger: root.danger
            label: root.confirmLabel
            symbol: root.confirmSymbol
            onClicked: {
                root.confirmed();
                root.close();
            }
        }
    ]
}
