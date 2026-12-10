import QtQuick
import QtQuick.Layouts
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** A small read-only pill: a fact about the volume, not a button. */
Rectangle {
    id: root

    property string symbol: ""
    property string label: ""
    property bool active: false

    implicitWidth: row.implicitWidth + 20
    implicitHeight: 28
    radius: 14
    color: root.active ? ClockStyle.colPrimaryContainer : ClockStyle.colSurfaceHigh

    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 6

        MaterialSymbol {
            visible: root.symbol.length > 0
            text: root.symbol
            iconSize: 16
            color: root.active ? ClockStyle.colOnPrimaryContainer : ClockStyle.colOnSurfaceVariant
        }
        StyledText {
            text: root.label
            font.pixelSize: ClockStyle.textSmall
            color: root.active ? ClockStyle.colOnPrimaryContainer : ClockStyle.colOnSurfaceVariant
        }
    }
}
