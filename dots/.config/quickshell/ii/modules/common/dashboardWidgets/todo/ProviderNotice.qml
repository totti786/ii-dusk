import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets

/**
 * A warning strip for when the task provider cannot take changes, with an
 * optional text action (usually "open the Tasks settings page").
 */
Rectangle {
    id: root

    property string text: ""
    property string actionText: ""
    property bool dense: false
    signal actionClicked()

    implicitHeight: row.implicitHeight + (root.dense ? 8 : 12)
    radius: Appearance.rounding.normal
    color: Appearance.colors.colErrorContainer

    Accessible.role: Accessible.AlertMessage
    Accessible.name: root.text

    RowLayout {
        id: row
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: root.dense ? 8 : 12
        anchors.rightMargin: 4
        spacing: root.dense ? 6 : 8

        MaterialSymbol {
            Layout.alignment: Qt.AlignVCenter
            text: "cloud_off"
            iconSize: root.dense ? Appearance.font.pixelSize.normal : Appearance.font.pixelSize.larger
            color: Appearance.colors.colOnErrorContainer
        }

        StyledText {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            text: root.text
            wrapMode: Text.Wrap
            font.pixelSize: root.dense ? Appearance.font.pixelSize.smaller : Appearance.font.pixelSize.small
            color: Appearance.colors.colOnErrorContainer
        }

        RippleButton {
            id: actionButton
            visible: root.actionText.length > 0
            Layout.alignment: Qt.AlignVCenter
            implicitHeight: root.dense ? 28 : 32
            implicitWidth: actionLabel.implicitWidth + (root.dense ? 16 : 24)
            buttonRadius: Appearance.rounding.full
            colBackground: "transparent"
            colBackgroundHover: Appearance.colors.colErrorContainerHover
            colRipple: Appearance.colors.colErrorContainerActive
            onClicked: root.actionClicked()
            Accessible.name: root.actionText

            contentItem: StyledText {
                id: actionLabel
                anchors.centerIn: parent
                text: root.actionText
                font.pixelSize: root.dense ? Appearance.font.pixelSize.smaller : Appearance.font.pixelSize.small
                font.weight: Font.DemiBold
                color: Appearance.colors.colOnErrorContainer
            }
        }
    }
}
