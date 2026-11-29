import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import ".."

/// In a directory's header when it is inside a repository: branch and state, opening its page
RippleButton {
    id: root

    required property var info
    property bool compact: false

    implicitHeight: 40
    implicitWidth: row.implicitWidth + 30
    buttonRadius: 20
    padding: 0
    colBackground: FileManagerStyle.colSurfaceHighest
    colBackgroundHover: FileManagerStyle.colLayer2Hover

    StyledToolTip {
        text: Translation.tr("%1 · open the repository").arg(String(root.info?.name ?? ""))
    }

    contentItem: Item {
        anchors.fill: parent
        RowLayout {
            id: row
            anchors.centerIn: parent
            spacing: 8
            MaterialSymbol {
                text: "account_tree"
                iconSize: 18
                color: FileManagerStyle.colPrimary
            }
            StyledText {
                Layout.maximumWidth: root.compact ? 90 : 180
                elide: Text.ElideRight
                text: Git.branchText(root.info)
                font.pixelSize: 13
                font.weight: Font.Bold
                color: FileManagerStyle.colOnSurface
            }
            StyledText {
                visible: text.length > 0
                text: Git.syncText(root.info)
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: FileManagerStyle.colPrimary
            }
            StyledText {
                visible: !root.compact
                text: Git.changesText(root.info?.changes ?? 0)
                font.pixelSize: 12
                color: FileManagerStyle.colSubtext
            }
        }
    }
}
