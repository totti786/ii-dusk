import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** One drive in the list: what it is, how big, and whether anything on it is in use. */
RippleButton {
    id: root

    required property var drive
    property bool selected: false

    readonly property int mountedCount: root.drive.volumes.filter(v => v.mounted || (v.cleartext && v.cleartext.mounted)).length

    implicitHeight: 72
    buttonRadius: ClockStyle.radiusLarge
    colBackground: root.selected ? ClockStyle.colActiveCard : "transparent"
    colBackgroundHover: root.selected ? ClockStyle.colActiveCardHover : ClockStyle.colSurfaceHover

    contentItem: RowLayout {
        spacing: ClockStyle.gap

        Rectangle {
            Layout.preferredWidth: 44
            Layout.preferredHeight: 44
            Layout.leftMargin: ClockStyle.gapSmall
            radius: root.selected ? ClockStyle.radiusNormal : ClockStyle.radiusFull
            color: root.selected ? ClockStyle.colPrimary : ClockStyle.colSurfaceHigh

            MaterialSymbol {
                anchors.centerIn: parent
                text: DiskFormat.kindIcon(root.drive.kind)
                iconSize: 24
                fill: root.selected ? 1 : 0
                color: root.selected ? ClockStyle.colOnPrimary : ClockStyle.colOnSurfaceVariant
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1

            StyledText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: DiskFormat.driveTitle(root.drive)
                font.weight: Font.Medium
                color: root.selected ? ClockStyle.colOnActiveCard : ClockStyle.colOnBackground
            }
            StyledText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: `${DiskFormat.size(root.drive.size)} • ${root.drive.device}`
                font.pixelSize: ClockStyle.textSmall
                color: root.selected ? ClockStyle.colOnActiveCard : ClockStyle.colSubtext
                opacity: 0.85
            }
        }

        MaterialSymbol {
            visible: root.drive.health === "failing"
            text: "heart_broken"
            fill: 1
            iconSize: 20
            color: ClockStyle.colError
        }

        Rectangle {
            visible: root.mountedCount > 0
            Layout.rightMargin: ClockStyle.gapSmall
            implicitWidth: 8
            implicitHeight: 8
            radius: 4
            color: ClockStyle.colPrimary
        }
    }
}
