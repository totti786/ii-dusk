import QtQuick
import qs.modules.common
import qs.modules.common.widgets
import ".."

/// A small round action on a row
RippleButton {
    id: root

    property string symbol: ""
    property string tip: ""
    property color fg: FileManagerStyle.colOnSurfaceVariant

    implicitWidth: 32
    implicitHeight: 32
    buttonRadius: 16
    padding: 0
    colBackground: "transparent"
    colBackgroundHover: FileManagerStyle.colLayer2Hover
    Accessible.name: root.tip

    StyledToolTip {
        text: root.tip
    }

    contentItem: Item {
        anchors.fill: parent
        MaterialSymbol {
            anchors.centerIn: parent
            text: root.symbol
            iconSize: 18
            color: root.fg
        }
    }
}
