#!/usr/bin/python3
"""Disk management over udisks2, as JSON for the Disks app.

Everything goes through the system D-Bus service that gnome-disks itself uses, so
nothing here runs as root: udisks decides what needs authorisation and asks polkit,
which the shell's agent answers.

    diskctl.py list
    diskctl.py smart <drive-id>
    diskctl.py smart-test <drive-id> short|extended|abort
    diskctl.py types
    diskctl.py <operation> <arguments...>      (see OPERATIONS)

Secrets (a LUKS passphrase) are read from standard input, never from the arguments,
where any process on the machine could read them.

Output is one JSON object. Failures are {"error": "..."} with a non-zero exit.
Needs python-gobject.
"""
import json
import os
import shutil
import sys

try:
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except Exception:  # noqa: BLE001
    print(json.dumps({"error": "python-gobject is not installed"}))
    sys.exit(1)

SERVICE = "org.freedesktop.UDisks2"
ROOT = "/org/freedesktop/UDisks2"
BLOCK = SERVICE + ".Block"
DRIVE = SERVICE + ".Drive"
FS = SERVICE + ".Filesystem"
PART = SERVICE + ".Partition"
TABLE = SERVICE + ".PartitionTable"
ENC = SERVICE + ".Encrypted"
LOOP = SERVICE + ".Loop"
ATA = SERVICE + ".Drive.Ata"
NVME = SERVICE + ".NVMe.Controller"
TIMEOUT_MS = 6 * 3600 * 1000  # a check or a zero-fill can take hours

bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)


def fail(message, code=1):
    print(json.dumps({"error": str(message).strip()}))
    sys.exit(code)


def clean_error(error):
    text = str(error)
    # "GDBus.Error:org.freedesktop.UDisks2.Error.Failed: Error mounting..." -> the tail.
    if "GDBus.Error:" in text:
        text = text.split("GDBus.Error:", 1)[1]
        if ": " in text:
            text = text.split(": ", 1)[1]
    text = text.replace("Error.NotAuthorizedDismissed", "Authorisation was cancelled")
    # udisks ends its messages with an internal error code in brackets.
    import re
    return re.sub(r"\s*\(\d+\)\s*$", "", text.strip())


def call(path, iface, method, signature=None, args=(), interactive=True):
    params = GLib.Variant(signature, args) if signature else None
    flags = Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION if interactive else Gio.DBusCallFlags.NONE
    reply = bus.call_sync(SERVICE, path, iface, method, params, None, flags, TIMEOUT_MS, None)
    return reply.unpack() if reply is not None else ()


def managed():
    return call("/org/freedesktop/UDisks2", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects")[0]


def text(value):
    """udisks sends file names as NUL-terminated byte arrays."""
    if isinstance(value, (bytes, bytearray)):
        return bytes(value).split(b"\0", 1)[0].decode("utf-8", "replace")
    if isinstance(value, list) and value and isinstance(value[0], int):
        return bytes(value).split(b"\0", 1)[0].decode("utf-8", "replace")
    return str(value or "")


def texts(values):
    return [text(v) for v in (values or [])]


PARTITION_TYPES = {
    "c12a7328-f81f-11d2-ba4b-00a0c93ec93b": "EFI system",
    "0fc63daf-8483-4772-8e79-3d69d8477de4": "Linux filesystem",
    "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f": "Linux swap",
    "933ac7e1-2eb4-4f13-b844-0e14e2aef915": "Linux home",
    "4f68bce3-e8cd-4db1-96e7-fbcaf984b709": "Linux root (x86-64)",
    "e6d6d379-f507-44c2-a23c-238f2a3df928": "Linux LVM",
    "a19d880f-05fc-4d3b-a006-743f0f84911e": "Linux RAID",
    "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7": "Basic data",
    "e3c9e316-0b5c-4db8-817d-f92df00215ae": "Microsoft reserved",
    "de94bba4-06d1-4d40-a16a-bfd50179d6ac": "Windows recovery",
    "21686148-6449-6e6f-744e-656564454649": "BIOS boot",
    "48465300-0000-11aa-aa11-00306543ecc4": "Apple HFS+",
    "7c3457ef-0000-11aa-aa11-00306543ecc4": "Apple APFS",
    "0x83": "Linux", "0x82": "Linux swap", "0x07": "NTFS / exFAT", "0x0c": "FAT32 (LBA)",
    "0x0b": "FAT32", "0xef": "EFI system", "0x05": "Extended", "0x0f": "Extended (LBA)",
    "0x8e": "Linux LVM", "0xfd": "Linux RAID", "0xa5": "FreeBSD",
}


def used_space(mounts):
    for mount in mounts:
        try:
            st = os.statvfs(mount)
        except OSError:
            continue
        total = st.f_blocks * st.f_frsize
        free = st.f_bavail * st.f_frsize
        if total > 0:
            return {"total": total, "used": total - st.f_bfree * st.f_frsize, "avail": free}
    return None


def volume_of(path, ifaces, objects):
    block = ifaces.get(BLOCK, {})
    fs = ifaces.get(FS)
    part = ifaces.get(PART)
    enc = ifaces.get(ENC)
    mounts = texts(fs.get("MountPoints")) if fs else []
    usage = block.get("IdUsage", "")
    entry = {
        "path": path,
        "device": text(block.get("PreferredDevice") or block.get("Device")),
        "size": block.get("Size", 0),
        "label": block.get("IdLabel", ""),
        "fsType": block.get("IdType", ""),
        "fsVersion": block.get("IdVersion", ""),
        "usage": usage,
        "uuid": block.get("IdUUID", ""),
        "readOnly": bool(block.get("ReadOnly", False)),
        "system": bool(block.get("HintSystem", False)),
        "mounted": bool(mounts),
        "mountPoints": mounts,
        "hasFilesystem": fs is not None,
        "encrypted": enc is not None,
        "unlocked": False,
        "cleartext": None,
        "isPartition": part is not None,
    }
    if part:
        kind = part.get("Type", "")
        entry.update({
            "offset": part.get("Offset", 0),
            "number": part.get("Number", 0),
            "partType": kind,
            "partTypeName": PARTITION_TYPES.get(kind.lower(), kind),
            "partName": part.get("Name", ""),
            "container": bool(part.get("IsContainer", False)),
            "logical": bool(part.get("IsContained", False)),
            "bootable": bool(part.get("Flags", 0) & 0x4) or bool(part.get("Flags", 0) & 0x80),
        })
    if mounts:
        entry["space"] = used_space(mounts)
    if enc:
        # The opened volume is its own block device pointing back at this one.
        for other_path, other in objects.items():
            other_block = other.get(BLOCK)
            if other_block and other_block.get("CryptoBackingDevice") == path:
                entry["unlocked"] = True
                entry["cleartext"] = volume_of(other_path, other, objects)
                break
    return entry


def smart_health(drive):
    """ok / failing / unknown from whichever SMART interface the drive carries."""
    ata = drive.get(ATA)
    nvme = drive.get(NVME)
    if ata:
        if not ata.get("SmartSupported"):
            return "unknown"
        if not ata.get("SmartUpdated"):
            return "unknown"
        return "failing" if ata.get("SmartFailing") else "ok"
    if nvme:
        return "failing" if nvme.get("SmartCriticalWarning") else ("ok" if nvme.get("SmartUpdated") else "unknown")
    return "unknown"


def drive_kind(drive_props, ifaces):
    media = drive_props.get("Media", "")
    bus_name = drive_props.get("ConnectionBus", "")
    if drive_props.get("Optical"):
        return "optical"
    if NVME in ifaces:
        return "nvme"
    if "flash_sd" in media or "sdhc" in media or media.startswith("flash_sd") or "sd" == media:
        return "sdcard"
    if bus_name == "usb" or drive_props.get("Removable"):
        return "usb"
    rotation = drive_props.get("RotationRate", -1)
    if rotation == 0:
        return "ssd"
    if rotation and rotation > 0:
        return "hdd"
    return "disk"


def free_segments(volumes, disk_size):
    """Gaps between the top-level partitions of a table, ignoring slivers."""
    mib = 1024 * 1024
    spans = sorted((v["offset"], v["offset"] + v["size"]) for v in volumes
                   if v.get("isPartition") and not v.get("logical"))
    cursor = mib  # the first mebibyte belongs to the partition table
    gaps = []
    for start, end in spans:
        if start - cursor >= 4 * mib:
            gaps.append({"offset": cursor, "size": start - cursor})
        cursor = max(cursor, end)
    end_of_usable = disk_size - mib  # room for the backup table
    if end_of_usable - cursor >= 4 * mib:
        gaps.append({"offset": cursor, "size": end_of_usable - cursor})
    return gaps


def op_list():
    objects = managed()
    drives = []
    claimed = set()
    for path, ifaces in objects.items():
        drive = ifaces.get(DRIVE)
        if not drive:
            continue
        block_path, block_ifaces = None, None
        for other_path, other in objects.items():
            other_block = other.get(BLOCK)
            if other_block and other_block.get("Drive") == path and not other.get(PART):
                block_path, block_ifaces = other_path, other
                break
        entry = {
            "id": path.rsplit("/", 1)[-1],
            "path": path,
            "vendor": drive.get("Vendor", ""),
            "model": drive.get("Model", ""),
            "serial": drive.get("Serial", ""),
            "revision": drive.get("Revision", ""),
            "size": drive.get("Size", 0),
            "removable": bool(drive.get("Removable", False)),
            "ejectable": bool(drive.get("Ejectable", False)),
            "canPowerOff": bool(drive.get("CanPowerOff", False)),
            "mediaAvailable": bool(drive.get("MediaAvailable", True)),
            "bus": drive.get("ConnectionBus", ""),
            "rotation": drive.get("RotationRate", -1),
            "kind": drive_kind(drive, ifaces),
            "health": smart_health(ifaces),
            "hasSmart": ATA in ifaces or NVME in ifaces,
            "block": block_path,
            "device": "",
            "table": "",
            "volumes": [],
            "free": [],
        }
        if block_ifaces:
            claimed.add(block_path)
            entry["device"] = text(block_ifaces[BLOCK].get("PreferredDevice") or block_ifaces[BLOCK].get("Device"))
            table = block_ifaces.get(TABLE)
            volumes = []
            if table:
                entry["table"] = table.get("Type", "")
                for part_path in table.get("Partitions", []):
                    if part_path in objects:
                        claimed.add(part_path)
                        volumes.append(volume_of(part_path, objects[part_path], objects))
                volumes.sort(key=lambda v: v.get("offset", 0))
                entry["free"] = free_segments(volumes, entry["size"])
            elif block_ifaces[BLOCK].get("IdUsage") or FS in block_ifaces or ENC in block_ifaces:
                whole = volume_of(block_path, block_ifaces, objects)
                whole["wholeDisk"] = True
                volumes.append(whole)
            entry["volumes"] = volumes
        drives.append(entry)
    # Loop devices carry no drive of their own: an image file attached by udisks.
    loops = []
    for path, ifaces in objects.items():
        if LOOP in ifaces and path not in claimed:
            block = ifaces.get(BLOCK, {})
            if block.get("HintIgnore"):
                continue
            # A loop device with no backing file is an empty leftover slot, not an image.
            if not text(ifaces[LOOP].get("BackingFile")):
                continue
            volumes = []
            table = ifaces.get(TABLE)
            if table:
                for part_path in table.get("Partitions", []):
                    if part_path in objects:
                        claimed.add(part_path)
                        volumes.append(volume_of(part_path, objects[part_path], objects))
                volumes.sort(key=lambda v: v.get("offset", 0))
            elif block.get("IdUsage"):
                whole = volume_of(path, ifaces, objects)
                whole["wholeDisk"] = True
                volumes.append(whole)
            loops.append({
                "id": path.rsplit("/", 1)[-1],
                "path": path,
                "vendor": "",
                "model": os.path.basename(text(ifaces[LOOP].get("BackingFile"))) or "Disk image",
                "serial": "",
                "revision": "",
                "size": block.get("Size", 0),
                "removable": True,
                "ejectable": False,
                "canPowerOff": False,
                "mediaAvailable": True,
                "bus": "",
                "rotation": -1,
                "kind": "image",
                "health": "unknown",
                "hasSmart": False,
                "block": path,
                "device": text(block.get("PreferredDevice") or block.get("Device")),
                "table": table.get("Type", "") if table else "",
                "volumes": volumes,
                "free": free_segments(volumes, block.get("Size", 0)) if table else [],
                "backingFile": text(ifaces[LOOP].get("BackingFile")),
                "autoclear": bool(ifaces[LOOP].get("Autoclear", False)),
            })
    drives.sort(key=lambda d: (d["kind"] in ("usb", "sdcard", "optical", "image"), d["device"]))
    return {"drives": drives + loops}


NVME_LABELS = {
    "avail_spare": ("Available spare", "%"), "spare_thresh": ("Spare threshold", "%"),
    "percent_used": ("Life used", "%"), "total_data_read": ("Data read", "bytes"),
    "total_data_written": ("Data written", "bytes"), "ctrl_busy_time": ("Controller busy time", "min"),
    "power_cycles": ("Power cycles", ""), "unsafe_shutdowns": ("Unsafe shutdowns", ""),
    "media_errors": ("Media errors", ""), "num_err_log_entries": ("Error log entries", ""),
    "warning_temp_time": ("Time above warning temperature", "min"),
    "critical_temp_time": ("Time above critical temperature", "min"),
}


def op_smart(drive_id):
    path = f"{ROOT}/drives/{drive_id}"
    objects = managed()
    ifaces = objects.get(path)
    if not ifaces:
        fail("That drive is gone")
    result = {"id": drive_id, "kind": "", "health": smart_health(ifaces), "attributes": []}
    iface = ATA if ATA in ifaces else NVME if NVME in ifaces else None
    if not iface:
        result["kind"] = "none"
        return result
    result["kind"] = "ata" if iface == ATA else "nvme"
    try:
        call(path, iface, "SmartUpdate", "(a{sv})", ({},))
    except Exception:  # noqa: BLE001 - stale numbers beat no numbers
        pass
    ifaces = managed().get(path, ifaces)
    props = ifaces.get(iface, {})
    result["health"] = smart_health(ifaces)
    result["updated"] = props.get("SmartUpdated", 0)
    result["powerOnHours"] = props.get("SmartPowerOnHours", 0) if iface == NVME else round(props.get("SmartPowerOnSeconds", 0) / 3600)
    temp = props.get("SmartTemperature", 0)
    result["temperatureC"] = round(temp - 273.15, 1) if temp else None
    if iface == ATA:
        result["failing"] = bool(props.get("SmartFailing"))
        result["badSectors"] = props.get("SmartNumBadSectors", 0)
        result["selftest"] = {"status": props.get("SmartSelftestStatus", ""),
                              "percentRemaining": props.get("SmartSelftestPercentRemaining", -1)}
        rows = call(path, ATA, "SmartGetAttributes", "(a{sv})", ({},))[0]
        for row in rows:
            ident, name, _flags, value, worst, threshold, pretty, unit = row[:8]
            result["attributes"].append({"id": ident, "name": name.replace("-", " ").replace("_", " "),
                                         "value": value, "worst": worst, "threshold": threshold,
                                         "raw": pretty, "unit": unit,
                                         "failing": 0 < threshold >= value > 0})
    else:
        result["criticalWarnings"] = props.get("SmartCriticalWarning", [])
        result["selftest"] = {"status": props.get("SmartSelftestStatus", ""),
                              "percentRemaining": props.get("SmartSelftestPercentRemaining", -1)}
        data = call(path, NVME, "SmartGetAttributes", "(a{sv})", ({},))[0]
        for key, (label, unit) in NVME_LABELS.items():
            if key in data:
                result["attributes"].append({"id": key, "name": label, "raw": data[key], "unit": unit})
    return result


def op_smart_test(drive_id, kind):
    path = f"{ROOT}/drives/{drive_id}"
    ifaces = managed().get(path, {})
    iface = ATA if ATA in ifaces else NVME if NVME in ifaces else None
    if not iface:
        fail("This drive has no self-test")
    if kind == "abort":
        call(path, iface, "SmartSelftestAbort", "(a{sv})", ({},))
    else:
        call(path, iface, "SmartSelftestStart", "(sa{sv})", (kind, {}))
    return {"ok": True}


def available_types():
    """Filesystems udisks can make here: it shells out to mkfs.*, so a missing tool is a missing type."""
    candidates = [
        ("ext4", "Ext4", "mkfs.ext4", "Linux, the usual choice"),
        ("btrfs", "Btrfs", "mkfs.btrfs", "Linux, snapshots and compression"),
        ("xfs", "XFS", "mkfs.xfs", "Linux, large files"),
        ("f2fs", "F2FS", "mkfs.f2fs", "Linux, flash drives"),
        ("vfat", "FAT32", "mkfs.vfat", "Works everywhere, 4 GB file limit"),
        ("exfat", "exFAT", "mkfs.exfat", "Works everywhere, no file limit"),
        ("ntfs", "NTFS", "mkfs.ntfs", "Windows"),
        ("swap", "Swap", "mkswap", "Virtual memory"),
    ]
    found = [{"id": ident, "name": name, "hint": hint} for ident, name, tool, hint in candidates
             if shutil.which(tool) or os.path.exists("/usr/sbin/" + tool)]
    return {"types": found, "encryption": bool(shutil.which("cryptsetup"))}


def gpt_type(fs):
    if fs in ("vfat", "exfat", "ntfs"):
        return "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7"
    if fs == "swap":
        return "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f"
    return "0fc63daf-8483-4772-8e79-3d69d8477de4"


def dos_type(fs):
    return {"vfat": "0x0c", "exfat": "0x07", "ntfs": "0x07", "swap": "0x82"}.get(fs, "0x83")


def format_options(label, erase, passphrase):
    options = {}
    if label:
        options["label"] = GLib.Variant("s", label)
    if erase:
        options["erase"] = GLib.Variant("s", "zero")
    if passphrase:
        options["encrypt.passphrase"] = GLib.Variant("s", passphrase)
        options["encrypt.type"] = GLib.Variant("s", "luks2")
    return options


def secret():
    return sys.stdin.readline().rstrip("\n")


def main(argv):
    if not argv:
        fail("usage: diskctl.py <command>")
    cmd, args = argv[0], argv[1:]
    try:
        if cmd == "list":
            fixture = os.environ.get("DISKCTL_FIXTURE")
            if fixture:  # canned data for rendering the app without real drives
                with open(fixture) as handle:
                    return json.load(handle)
            return op_list()
        if cmd == "types":
            return available_types()
        if cmd == "smart":
            return op_smart(args[0])
        if cmd == "smart-test":
            return op_smart_test(args[0], args[1])
        if cmd == "mount":
            return {"ok": True, "mountPoint": call(args[0], FS, "Mount", "(a{sv})", ({},))[0]}
        if cmd == "unmount":
            options = {"force": GLib.Variant("b", True)} if len(args) > 1 and args[1] == "force" else {}
            call(args[0], FS, "Unmount", "(a{sv})", (options,))
            return {"ok": True}
        if cmd == "unlock":
            call(args[0], ENC, "Unlock", "(sa{sv})", (secret(), {}))
            return {"ok": True}
        if cmd == "lock":
            call(args[0], ENC, "Lock", "(a{sv})", ({},))
            return {"ok": True}
        if cmd == "poweroff":
            call(args[0], DRIVE, "PowerOff", "(a{sv})", ({},))
            return {"ok": True}
        if cmd == "eject":
            call(args[0], DRIVE, "Eject", "(a{sv})", ({},))
            return {"ok": True}
        if cmd == "label":
            call(args[0], FS, "SetLabel", "(sa{sv})", (args[1], {}))
            return {"ok": True}
        if cmd == "partition-name":
            call(args[0], PART, "SetName", "(sa{sv})", (args[1], {}))
            return {"ok": True}
        if cmd == "format":
            # format <block> <type|empty> <label> <erase 0|1> <encrypt 0|1>
            fs_type, label, erase, encrypt = args[1], args[2], args[3] == "1", args[4] == "1"
            options = format_options(label, erase, secret() if encrypt else "")
            options["take-ownership"] = GLib.Variant("b", True)
            call(args[0], BLOCK, "Format", "(sa{sv})", (fs_type, options))
            return {"ok": True}
        if cmd == "table":
            call(args[0], BLOCK, "Format", "(sa{sv})", (args[1], {}))
            return {"ok": True}
        if cmd == "delete":
            call(args[0], PART, "Delete", "(a{sv})", ({},))
            return {"ok": True}
        if cmd == "create":
            # create <table-block> <offset> <size> <type|none> <label> <encrypt 0|1>
            table_path, offset, size, fs_type, label, encrypt = args[0], int(args[1]), int(args[2]), args[3], args[4], args[5] == "1"
            table = call(table_path, "org.freedesktop.DBus.Properties", "Get", "(ss)", (TABLE, "Type"))[0]
            kind = gpt_type(fs_type) if table == "gpt" else dos_type(fs_type)
            name = label if table == "gpt" else ""
            if fs_type == "none":
                created = call(table_path, TABLE, "CreatePartition", "(ttssa{sv})", (offset, size, kind, name, {}))[0]
            else:
                options = format_options(label, False, secret() if encrypt else "")
                options["take-ownership"] = GLib.Variant("b", True)
                created = call(table_path, TABLE, "CreatePartitionAndFormat", "(ttssa{sv}sa{sv})",
                               (offset, size, kind, name, {}, fs_type, options))[0]
            return {"ok": True, "path": created}
        if cmd == "check":
            return {"ok": True, "clean": bool(call(args[0], FS, "Check", "(a{sv})", ({},))[0])}
        if cmd == "repair":
            return {"ok": True, "repaired": bool(call(args[0], FS, "Repair", "(a{sv})", ({},))[0])}
        if cmd == "resize-fs":
            call(args[0], FS, "Resize", "(ta{sv})", (int(args[1]), {}))
            return {"ok": True}
        if cmd == "resize-partition":
            call(args[0], PART, "Resize", "(ta{sv})", (int(args[1]), {}))
            return {"ok": True}
        if cmd == "loop-attach":
            fd_list = Gio.UnixFDList()
            fd = os.open(args[0], os.O_RDWR if len(args) < 2 or args[1] != "ro" else os.O_RDONLY)
            index = fd_list.append(fd)
            os.close(fd)
            options = {"read-only": GLib.Variant("b", len(args) > 1 and args[1] == "ro")}
            params = GLib.Variant("(ha{sv})", (index, options))
            reply, _ = bus.call_with_unix_fd_list_sync(SERVICE, ROOT + "/Manager", SERVICE + ".Manager", "LoopSetup", params,
                                                       None, Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, TIMEOUT_MS, fd_list, None)
            return {"ok": True, "path": reply.unpack()[0]}
        if cmd == "loop-detach":
            try:
                call(args[0], LOOP, "Delete", "(a{sv})", ({},))
            except Exception as error:  # noqa: BLE001
                if "No such device" not in str(error):  # already detached: nothing left to do
                    raise
            return {"ok": True}
        fail(f"unknown command {cmd}")
    except SystemExit:
        raise
    except IndexError:
        fail("missing argument")
    except Exception as error:  # noqa: BLE001
        fail(clean_error(error))


if __name__ == "__main__":
    print(json.dumps(main(sys.argv[1:]), ensure_ascii=False))
