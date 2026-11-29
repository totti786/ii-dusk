import QtQuick
import qs.modules.common
import qs.modules.common.widgets
import ".."

/// The one-letter mark on a changed file or directory
Rectangle {
    id: root

    property string state_: ""

    implicitWidth: 20
    implicitHeight: 20
    radius: 10
    color: root.state_ === "conflict" ? Git.colRemovedContainer
        : root.state_ === "untracked" ? FileManagerStyle.colTertiaryContainer
        : root.state_ === "staged" ? FileManagerStyle.colPrimary
        : FileManagerStyle.colPrimaryContainer

    StyledText {
        anchors.centerIn: parent
        text: Git.stateLetter(root.state_)
        font.pixelSize: 11
        font.weight: Font.Bold
        color: root.state_ === "conflict" ? Git.colOnRemovedContainer
            : root.state_ === "untracked" ? FileManagerStyle.colOnTertiaryContainer
            : root.state_ === "staged" ? FileManagerStyle.colOnPrimary
            : FileManagerStyle.colOnPrimaryContainer
    }
}
