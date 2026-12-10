import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * The selected volume (or stretch of free space): what it is, how full, and everything
 * that can be done to it. The sheets that need a form are opened by the page, so this
 * only asks for them.
 */
Rectangle {
    id: root

    required property var volume
    required property var drive

    signal formatRequested()
    signal createRequested()
    signal renameRequested()
    signal resizeRequested()
    signal deleteRequested()
    signal unlockRequested()

    readonly property bool isFree: root.volume?.isFree ?? false
    readonly property bool mounted: root.volume?.mounted ?? false
    readonly property var space: root.volume?.space ?? null
    readonly property bool busy: DisksService.busy
    // The volume this one was unlocked from, if it is the inside of an encrypted one.
    readonly property var container: root.drive.volumes.find(v => v.cleartext && v.cleartext.path === root.volume?.path) ?? null
    readonly property string mountPoint: (root.volume?.mountPoints ?? [])[0] ?? ""

    implicitHeight: column.implicitHeight + ClockStyle.cardPadding * 2
    radius: ClockStyle.radiusCard
    color: ClockStyle.colPane

    function copy(text: string): void {
        Quickshell.clipboardText = text;
        DisksService.lastNotice = Translation.tr("Copied");
    }

    component Line: RowLayout {
        id: line
        property string label: ""
        property string value: ""
        property bool copyable: false

        Layout.fillWidth: true
        visible: line.value.length > 0
        spacing: ClockStyle.gap

        StyledText {
            Layout.preferredWidth: 120
            text: line.label
            font.pixelSize: ClockStyle.textSmall
            color: ClockStyle.colSubtext
        }
        StyledText {
            Layout.fillWidth: true
            elide: Text.ElideMiddle
            text: line.value
            font.pixelSize: ClockStyle.textSmall
            font.family: line.copyable ? Appearance.font.family.monospace : ClockStyle.fontMain
            color: ClockStyle.colOnBackground
        }
        ClockIconButton {
            visible: line.copyable
            symbol: "content_copy"
            tooltip: Translation.tr("Copy")
            size: 28
            iconSize: 16
            onClicked: root.copy(line.value)
        }
    }

    ColumnLayout {
        id: column
        anchors {
            fill: parent
            margins: ClockStyle.cardPadding
        }
        spacing: ClockStyle.gapLarge

        // Header
        RowLayout {
            Layout.fillWidth: true
            spacing: ClockStyle.gap

            ClockBadge {
                size: 52
                text: root.isFree ? "add_circle" : root.volume?.encrypted ? (root.volume?.unlocked ? "lock_open" : "lock")
                    : root.volume?.fsType === "swap" ? "swap_horiz" : root.mounted ? "folder_open" : "folder"
                shape: MaterialShape.Shape.Cookie9Sided
                color: root.mounted ? ClockStyle.colPrimary : ClockStyle.colSecondaryContainer
                colSymbol: root.mounted ? ClockStyle.colOnPrimary : ClockStyle.colOnSecondaryContainer
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1

                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: DiskFormat.volumeTitle(root.volume)
                    font.family: Appearance.font.family.title
                    font.variableAxes: ({ "wght": 650, "wdth": 100, "ROND": 100 })
                    font.pixelSize: Appearance.font.pixelSize.huge
                    color: ClockStyle.colOnBackground
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: {
                        if (!root.volume)
                            return "";
                        if (root.isFree)
                            return Translation.tr("%1 not used by any partition").arg(DiskFormat.size(root.volume.size));
                        const parts = [];
                        if (root.volume.fsType)
                            parts.push(DiskFormat.fsName(root.volume.fsType) + (root.volume.fsVersion ? " " + root.volume.fsVersion : ""));
                        else if (root.volume.partTypeName)
                            parts.push(root.volume.partTypeName);
                        parts.push(DiskFormat.size(root.volume.size));
                        return parts.join(" • ");
                    }
                    font.pixelSize: ClockStyle.textNormal
                    color: ClockStyle.colSubtext
                }
            }

            ClockChip {
                visible: root.container !== null
                symbol: "arrow_back"
                label: Translation.tr("Encrypted volume")
                onClicked: DisksService.selectItem(root.container.path)
            }
        }

        // Status chips
        Flow {
            Layout.fillWidth: true
            visible: !root.isFree
            spacing: ClockStyle.gapSmall

            StatusChip {
                visible: root.volume?.hasFilesystem ?? false
                symbol: root.mounted ? "link" : "link_off"
                label: root.mounted ? Translation.tr("Mounted") : Translation.tr("Not mounted")
                active: root.mounted
            }
            StatusChip {
                visible: root.volume?.encrypted ?? false
                symbol: root.volume?.unlocked ? "lock_open" : "lock"
                label: root.volume?.unlocked ? Translation.tr("Unlocked") : Translation.tr("Locked")
            }
            StatusChip {
                visible: root.volume?.readOnly ?? false
                symbol: "edit_off"
                label: Translation.tr("Read only")
            }
            StatusChip {
                visible: root.volume?.bootable ?? false
                symbol: "rocket_launch"
                label: Translation.tr("Boot")
            }
            StatusChip {
                visible: root.volume?.system ?? false
                symbol: "shield"
                label: Translation.tr("System")
            }
        }

        // Usage
        ColumnLayout {
            Layout.fillWidth: true
            visible: root.space !== null && root.space !== undefined
            spacing: 6

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 14
                radius: 7
                color: ClockStyle.colSurfaceHigh

                Rectangle {
                    width: parent.width * (root.space && root.space.total > 0 ? root.space.used / root.space.total : 0)
                    height: parent.height
                    radius: 7
                    color: root.space && root.space.avail / root.space.total < 0.1 ? ClockStyle.colError : ClockStyle.colPrimary

                    Behavior on width {
                        enabled: !ClockStyle.reducedMotion
                        animation: ClockStyle.motionFast.numberAnimation.createObject(this)
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true

                StyledText {
                    Layout.fillWidth: true
                    text: root.space ? Translation.tr("%1 used of %2").arg(DiskFormat.size(root.space.used)).arg(DiskFormat.size(root.space.total)) : ""
                    font.pixelSize: ClockStyle.textSmall
                    color: ClockStyle.colOnBackground
                }
                StyledText {
                    text: root.space ? Translation.tr("%1 free").arg(DiskFormat.size(root.space.avail)) : ""
                    font.pixelSize: ClockStyle.textSmall
                    color: ClockStyle.colSubtext
                }
            }
        }

        // Details
        ColumnLayout {
            Layout.fillWidth: true
            spacing: ClockStyle.gapSmall

            Line {
                visible: !root.isFree
                label: Translation.tr("Device")
                value: root.volume?.device ?? ""
                copyable: true
            }
            Line {
                label: Translation.tr("Mounted at")
                value: root.mountPoint
                copyable: true
            }
            Line {
                label: Translation.tr("UUID")
                value: root.volume?.uuid ?? ""
                copyable: true
            }
            Line {
                label: Translation.tr("Partition")
                value: {
                    if (root.isFree || !root.volume?.isPartition)
                        return "";
                    const bits = [Translation.tr("Number %1").arg(root.volume.number)];
                    if (root.volume.partTypeName)
                        bits.push(root.volume.partTypeName);
                    if (root.volume.logical)
                        bits.push(Translation.tr("logical"));
                    return bits.join(" • ");
                }
            }
            Line {
                label: Translation.tr("Starts at")
                value: root.isFree || root.volume?.offset !== undefined ? DiskFormat.size(root.volume?.offset ?? 0) : ""
            }
            Line {
                visible: root.isFree
                label: Translation.tr("Size")
                value: root.isFree ? DiskFormat.size(root.volume.size) : ""
            }
        }

        // What to do
        Flow {
            Layout.fillWidth: true
            spacing: ClockStyle.gapSmall

            ClockButton {
                visible: root.isFree
                variant: "filled"
                symbol: "add"
                label: Translation.tr("Create partition")
                enabled: !root.busy
                onClicked: root.createRequested()
            }

            ClockButton {
                visible: !root.isFree && (root.volume?.encrypted ?? false) && !(root.volume?.unlocked ?? false)
                variant: "filled"
                symbol: "lock_open"
                label: Translation.tr("Unlock")
                enabled: !root.busy
                onClicked: root.unlockRequested()
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.encrypted ?? false) && (root.volume?.unlocked ?? false)
                variant: "tonal"
                symbol: "folder_open"
                label: Translation.tr("Open contents")
                onClicked: DisksService.selectItem(root.volume.cleartext.path)
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.encrypted ?? false) && (root.volume?.unlocked ?? false)
                variant: "tonal"
                symbol: "lock"
                label: Translation.tr("Lock")
                enabled: !root.busy
                onClicked: {
                    const inner = root.volume.cleartext;
                    if (inner.mounted)
                        DisksService.operate(Translation.tr("Unmounting"), ["unmount", inner.path], "",
                            ok => { if (ok) DisksService.operate(Translation.tr("Locking"), ["lock", root.volume.path]); });
                    else
                        DisksService.operate(Translation.tr("Locking"), ["lock", root.volume.path]);
                }
            }

            ClockButton {
                visible: !root.isFree && (root.volume?.hasFilesystem ?? false) && !root.mounted
                variant: "filled"
                symbol: "link"
                label: Translation.tr("Mount")
                enabled: !root.busy
                onClicked: DisksService.mount(root.volume.path)
            }
            ClockButton {
                visible: root.mounted
                variant: "filled"
                symbol: "folder_open"
                label: Translation.tr("Open")
                onClicked: Quickshell.execDetached(["sh", "-c", "ii-files \"$1\" || xdg-open \"$1\"", "sh", root.mountPoint])
            }
            ClockButton {
                visible: root.mounted
                variant: "tonal"
                symbol: "link_off"
                label: Translation.tr("Unmount")
                enabled: !root.busy
                onClicked: DisksService.unmount(root.volume.path)
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.hasFilesystem ?? false)
                variant: "text"
                symbol: "edit"
                label: Translation.tr("Rename")
                enabled: !root.busy
                onClicked: root.renameRequested()
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.hasFilesystem ?? false) && !root.mounted
                variant: "text"
                symbol: "health_and_safety"
                label: Translation.tr("Check")
                enabled: !root.busy
                onClicked: DisksService.operate(Translation.tr("Checking the filesystem"), ["check", root.volume.path], "", (ok, data) => {
                    if (ok)
                        DisksService.lastNotice = data.clean ? Translation.tr("The filesystem is clean") : Translation.tr("The filesystem has errors. Use Repair.");
                })
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.hasFilesystem ?? false) && !root.mounted
                variant: "text"
                symbol: "build"
                label: Translation.tr("Repair")
                enabled: !root.busy
                onClicked: DisksService.operate(Translation.tr("Repairing the filesystem"), ["repair", root.volume.path], "", (ok, data) => {
                    if (ok)
                        DisksService.lastNotice = data.repaired ? Translation.tr("The filesystem was repaired") : Translation.tr("It could not be repaired");
                })
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.isPartition ?? false) && !(root.volume?.container ?? false) && root.container === null
                variant: "text"
                symbol: "aspect_ratio"
                label: Translation.tr("Resize")
                enabled: !root.busy
                onClicked: root.resizeRequested()
            }
            ClockButton {
                visible: !root.isFree && !(root.volume?.container ?? false)
                variant: "text"
                symbol: "mop"
                label: Translation.tr("Format")
                enabled: !root.busy
                onClicked: root.formatRequested()
            }
            ClockButton {
                visible: !root.isFree && (root.volume?.isPartition ?? false) && root.container === null
                variant: "text"
                danger: true
                symbol: "delete"
                label: Translation.tr("Delete")
                enabled: !root.busy
                onClicked: root.deleteRequested()
            }
        }
    }
}
