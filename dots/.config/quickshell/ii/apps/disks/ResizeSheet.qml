import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * Grow or shrink a partition together with the filesystem inside it, in the order
 * that never leaves the filesystem larger than its container: grow the partition
 * first, shrink the filesystem first.
 */
ClockSheet {
    id: root

    property var drive: null
    property var volume: null

    readonly property real mib: 1048576
    readonly property real current: root.volume?.size ?? 0
    // Room to grow is the free stretch that starts where this partition ends.
    readonly property real room: {
        const end = (root.volume?.offset ?? 0) + root.current;
        const gap = (root.drive?.free ?? []).find(g => Math.abs(g.offset - end) <= root.mib * 2);
        return gap ? gap.size : 0;
    }
    readonly property real maxSize: root.current + root.room
    property string problem: ""

    title: Translation.tr("Resize")
    subtitle: `${DiskFormat.volumeTitle(root.volume)} • ${DiskFormat.size(root.current)}`

    function submit(): void {
        root.problem = "";
        const wanted = Number(String(field.text).replace(",", "."));
        let bytes = Math.round(wanted * 1e9);
        bytes = Math.floor(bytes / root.mib) * root.mib;
        if (!(bytes >= root.mib * 8)) {
            root.problem = Translation.tr("That is too small.");
            return;
        }
        if (bytes > root.maxSize) {
            root.problem = Translation.tr("There is only room to grow to %1.").arg(DiskFormat.size(root.maxSize));
            return;
        }
        if (bytes === root.current) {
            root.close();
            return;
        }
        const partition = root.volume.path;
        const grow = bytes > root.current;
        const hasFs = root.volume.hasFilesystem;
        const resizePartition = () => DisksService.operate(Translation.tr("Resizing the partition"),
            ["resize-partition", partition, String(bytes)]);
        const resizeFs = next => DisksService.operate(Translation.tr("Resizing the filesystem"),
            ["resize-fs", partition, String(bytes)], "", ok => { if (ok && next) next(); });
        const start = () => {
            if (!hasFs)
                resizePartition();
            else if (grow)
                DisksService.operate(Translation.tr("Resizing the partition"), ["resize-partition", partition, String(bytes)],
                    "", ok => { if (ok) resizeFs(null); });
            else
                // resize2fs and friends refuse a filesystem that has not just been checked.
                DisksService.operate(Translation.tr("Checking the filesystem"), ["check", partition], "", () => {
                    DisksService.lastError = "";
                    resizeFs(resizePartition);
                });
        };
        if (root.volume.mounted && !grow)
            DisksService.operate(Translation.tr("Unmounting"), ["unmount", partition], "", ok => { if (ok) start(); });
        else
            start();
        root.close();
    }

    Component.onCompleted: {
        field.text = (root.current / 1e9).toFixed(root.current >= 1e10 ? 1 : 2);
        Qt.callLater(field.focusInput);
    }

    ClockFormField {
        id: field
        symbol: "straighten"
        caption: Translation.tr("New size in GB (up to %1)").arg((root.maxSize / 1e9).toFixed(root.maxSize >= 1e10 ? 1 : 2))
        onAccepted: root.submit()
    }

    StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: root.room > 0
            ? Translation.tr("There are %1 of free space right after this partition.").arg(DiskFormat.size(root.room))
            : Translation.tr("Nothing is free after this partition, so it can only be made smaller.")
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: Translation.tr("Shrinking needs the volume unmounted, and the filesystem has to be able to fit in less space. Back up what matters first.")
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.problem.length > 0
        wrapMode: Text.Wrap
        text: root.problem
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
            label: Translation.tr("Resize")
            symbol: "aspect_ratio"
            onClicked: root.submit()
        }
    ]
}
