pragma Singleton

import QtQuick
import Quickshell
import qs.services

/** Sizes and names, said the way people say them. */
Singleton {
    id: root

    // Decimal, like the drive's own label: a "512 GB" disk is not "476.9 GiB".
    function size(bytes: real): string {
        if (!(bytes > 0))
            return "0 B";
        const units = ["B", "kB", "MB", "GB", "TB", "PB"];
        let value = bytes;
        let unit = 0;
        while (value >= 1000 && unit < units.length - 1) {
            value /= 1000;
            unit++;
        }
        const digits = unit === 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2;
        return `${value.toFixed(digits)} ${units[unit]}`;
    }

    function kindName(kind: string): string {
        switch (kind) {
        case "nvme": return Translation.tr("NVMe drive");
        case "ssd": return Translation.tr("Solid-state drive");
        case "hdd": return Translation.tr("Hard disk");
        case "usb": return Translation.tr("USB drive");
        case "sdcard": return Translation.tr("Memory card");
        case "optical": return Translation.tr("Optical drive");
        case "image": return Translation.tr("Disk image");
        default: return Translation.tr("Disk");
        }
    }

    function kindIcon(kind: string): string {
        switch (kind) {
        case "nvme": return "memory";
        case "ssd": return "storage";
        case "hdd": return "hard_drive";
        case "usb": return "usb";
        case "sdcard": return "sd_card";
        case "optical": return "album";
        case "image": return "draft";
        default: return "hard_drive";
        }
    }

    function driveTitle(drive: var): string {
        if (!drive)
            return "";
        const name = `${drive.vendor ?? ""} ${drive.model ?? ""}`.trim().replace(/_/g, " ");
        return name.length > 0 ? name : root.kindName(drive.kind);
    }

    function tableName(table: string): string {
        if (table === "gpt")
            return "GPT";
        if (table === "dos")
            return "MBR";
        return table.length > 0 ? table.toUpperCase() : Translation.tr("No partition table");
    }

    function fsName(type: string): string {
        const names = {
            "ext4": "Ext4", "ext3": "Ext3", "ext2": "Ext2", "btrfs": "Btrfs", "xfs": "XFS", "f2fs": "F2FS",
            "vfat": "FAT", "exfat": "exFAT", "ntfs": "NTFS", "swap": Translation.tr("Swap"),
            "crypto_LUKS": Translation.tr("Encrypted (LUKS)"), "iso9660": "ISO 9660", "udf": "UDF",
            "LVM2_member": "LVM", "linux_raid_member": "RAID", "zfs_member": "ZFS", "bcachefs": "bcachefs"
        };
        return names[type] ?? type;
    }

    // What a person would call a volume that has no label of its own.
    function volumeTitle(volume: var): string {
        if (!volume)
            return "";
        if (volume.isFree)
            return Translation.tr("Free space");
        if (volume.label && volume.label.length > 0)
            return volume.label;
        if (volume.partName && volume.partName.length > 0)
            return volume.partName;
        if (volume.container)
            return Translation.tr("Extended partition");
        if (volume.mountPoints && volume.mountPoints.length > 0) {
            const point = volume.mountPoints[0];
            return point === "/" ? Translation.tr("System") : point.split("/").pop();
        }
        if (volume.encrypted)
            return Translation.tr("Encrypted volume");
        if (volume.fsType && volume.fsType.length > 0)
            return root.fsName(volume.fsType);
        if (volume.partTypeName)
            return volume.partTypeName;
        return Translation.tr("Unknown");
    }
}
