import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** A new, empty partition table: the whole disk is wiped. */
ClockSheet {
    id: root

    property var drive: null
    property string kind: "gpt"

    readonly property bool mounted: (root.drive?.volumes ?? []).some(v => v.mounted || (v.cleartext && v.cleartext.mounted))

    title: Translation.tr("New partition table")
    subtitle: DiskFormat.driveTitle(root.drive)

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: note.implicitHeight + ClockStyle.gapLarge * 2
        radius: ClockStyle.radiusNormal
        color: ClockStyle.colErrorContainer

        RowLayout {
            id: note
            anchors.fill: parent
            anchors.margins: ClockStyle.gapLarge
            spacing: ClockStyle.gap

            MaterialSymbol {
                Layout.alignment: Qt.AlignTop
                text: "warning"
                iconSize: 22
                fill: 1
                color: ClockStyle.colOnErrorContainer
            }
            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: Translation.tr("Every partition on %1 and everything in them will be erased.").arg(DiskFormat.driveTitle(root.drive))
                color: ClockStyle.colOnErrorContainer
                font.weight: Font.Medium
            }
        }
    }

    StyledText {
        text: Translation.tr("Type")
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    Flow {
        Layout.fillWidth: true
        spacing: ClockStyle.gapSmall

        ClockChip {
            label: "GPT"
            selected: root.kind === "gpt"
            onClicked: root.kind = "gpt"
        }
        ClockChip {
            label: "MBR"
            selected: root.kind === "dos"
            onClicked: root.kind = "dos"
        }
    }

    StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: root.kind === "gpt"
            ? Translation.tr("GPT is the modern choice: disks over 2 TB, many partitions, every current system.")
            : Translation.tr("MBR is for old systems and some devices (cameras, car stereos). It stops at 2 TB.")
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.mounted
        wrapMode: Text.Wrap
        text: Translation.tr("Unmount every volume on this drive first.")
        color: ClockStyle.colError
        font.pixelSize: ClockStyle.textSmall
    }

    actions: [
        ClockSheetAction {
            label: Translation.tr("Cancel")
            symbol: "close"
            onClicked: root.close()
        },
        ClockSheetAction {
            primary: true
            danger: true
            label: Translation.tr("Erase and create")
            symbol: "table_rows"
            enabled: !root.mounted && !DisksService.busy
            onClicked: {
                DisksService.operate(Translation.tr("Creating the partition table"), ["table", root.drive.block, root.kind]);
                root.close();
            }
        }
    ]
}
