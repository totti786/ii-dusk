import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * Format an existing volume, or create a new partition and format it: the two are
 * the same form, so they are one sheet. `create` set means a new partition of the
 * free stretch (offset, maxSize); otherwise `volume` is wiped and made again.
 */
ClockSheet {
    id: root

    property var drive: null
    property var volume: null
    property bool create: false
    property real offset: 0
    property real maxSize: 0

    property string fsType: "ext4"
    property bool erase: false
    property bool encrypt: false
    property string problem: ""

    readonly property real mib: 1048576
    readonly property real maxGb: Math.floor(root.maxSize / root.mib) * root.mib / 1e9

    title: root.create ? Translation.tr("New partition") : Translation.tr("Format")
    subtitle: root.create ? Translation.tr("%1 free").arg(DiskFormat.size(root.maxSize))
        : `${DiskFormat.volumeTitle(root.volume)} • ${root.volume?.device ?? ""}`

    function sizeBytes(): real {
        const wanted = Number(String(sizeField.text).replace(",", "."));
        if (!(wanted > 0))
            return 0;
        const bytes = Math.min(root.maxSize, Math.round(wanted * 1e9));
        // The partition table works in whole mebibytes.
        return Math.floor(bytes / root.mib) * root.mib;
    }

    function submit(): void {
        root.problem = "";
        if (root.create && root.sizeBytes() < root.mib * 4) {
            root.problem = Translation.tr("Give the partition a size of at least 4 MB.");
            return;
        }
        if (root.encrypt) {
            if (passphrase.text.length < 1) {
                root.problem = Translation.tr("Choose a passphrase for the encryption.");
                return;
            }
            if (passphrase.text !== repeat.text) {
                root.problem = Translation.tr("The two passphrases are not the same.");
                return;
            }
        }
        const pass = root.encrypt ? passphrase.text : "";
        const label = labelField.text.trim();
        if (root.create) {
            DisksService.operate(Translation.tr("Creating the partition"),
                ["create", root.drive.block, String(Math.max(root.offset, root.mib)), String(root.sizeBytes()),
                    root.fsType, label, root.encrypt ? "1" : "0"], pass,
                ok => { if (ok) DisksService.selectItem(""); });
            root.close();
            return;
        }
        const path = root.volume.path;
        const doFormat = () => DisksService.operate(Translation.tr("Formatting"),
            ["format", path, root.fsType, label, root.erase ? "1" : "0", root.encrypt ? "1" : "0"], pass);
        if (root.volume.mounted)
            DisksService.operate(Translation.tr("Unmounting"), ["unmount", path], "", ok => { if (ok) doFormat(); });
        else
            doFormat();
        root.close();
    }

    Component.onCompleted: {
        if (root.create) {
            sizeField.text = root.maxGb.toFixed(root.maxGb >= 10 ? 1 : 2);
        } else {
            labelField.text = root.volume?.label ?? "";
            const current = root.volume?.fsType ?? "";
            if (DisksService.fsTypes.some(t => t.id === current))
                root.fsType = current;
        }
        if (!DisksService.fsTypes.some(t => t.id === root.fsType) && DisksService.fsTypes.length > 0)
            root.fsType = DisksService.fsTypes[0].id;
    }

    Rectangle {
        Layout.fillWidth: true
        visible: !root.create
        implicitHeight: erases.implicitHeight + ClockStyle.gapLarge * 2
        radius: ClockStyle.radiusNormal
        color: ClockStyle.colErrorContainer

        RowLayout {
            id: erases
            anchors.fill: parent
            anchors.margins: ClockStyle.gapLarge
            spacing: ClockStyle.gap

            MaterialSymbol {
                text: "warning"
                iconSize: 22
                fill: 1
                color: ClockStyle.colOnErrorContainer
            }
            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: Translation.tr("Everything on this volume will be erased.")
                color: ClockStyle.colOnErrorContainer
                font.weight: Font.Medium
            }
        }
    }

    ClockFormField {
        id: sizeField
        visible: root.create
        symbol: "straighten"
        caption: Translation.tr("Size in GB (up to %1)").arg(root.maxGb.toFixed(root.maxGb >= 10 ? 1 : 2))
        placeholder: "10"
    }

    StyledText {
        text: Translation.tr("Type")
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    Flow {
        Layout.fillWidth: true
        spacing: ClockStyle.gapSmall

        Repeater {
            model: [...DisksService.fsTypes, ...(root.create
                ? [{ id: "none", name: Translation.tr("None"), hint: Translation.tr("Leave it empty") }]
                : [{ id: "empty", name: Translation.tr("Erase only"), hint: Translation.tr("Remove the filesystem, make no new one") }])]

            delegate: ClockChip {
                required property var modelData
                label: modelData.name
                selected: root.fsType === modelData.id
                onClicked: root.fsType = modelData.id
            }
        }
    }

    StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: (DisksService.fsTypes.find(t => t.id === root.fsType)?.hint
            ?? (root.fsType === "none" ? Translation.tr("Leave it empty") : root.fsType === "empty" ? Translation.tr("Remove the filesystem, make no new one") : ""))
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    ClockFormField {
        id: labelField
        visible: root.fsType !== "none" && root.fsType !== "empty"
        symbol: "label"
        caption: Translation.tr("Name")
        placeholder: Translation.tr("Optional")
    }

    ClockFormToggle {
        visible: !root.create && root.fsType !== "none"
        symbol: "mop"
        label: Translation.tr("Overwrite with zeros")
        description: Translation.tr("Slow, but nothing can be recovered afterwards.")
        checked: root.erase
        onToggled: value => root.erase = value
    }

    ClockFormToggle {
        visible: DisksService.encryptionAvailable && root.fsType !== "none" && root.fsType !== "empty" && root.fsType !== "swap"
        symbol: "lock"
        label: Translation.tr("Encrypt")
        description: Translation.tr("Locks it with a passphrase (LUKS). There is no way back without the passphrase.")
        checked: root.encrypt
        onToggled: value => root.encrypt = value
    }

    ClockFormField {
        id: passphrase
        visible: root.encrypt
        symbol: "key"
        caption: Translation.tr("Passphrase")
        Component.onCompleted: input.echoMode = TextInput.Password
    }

    ClockFormField {
        id: repeat
        visible: root.encrypt
        symbol: "key"
        caption: Translation.tr("Passphrase again")
        onAccepted: root.submit()
        Component.onCompleted: input.echoMode = TextInput.Password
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
            danger: !root.create
            label: root.create ? Translation.tr("Create") : Translation.tr("Format")
            symbol: root.create ? "add" : "mop"
            enabled: !DisksService.busy
            onClicked: root.submit()
        }
    ]
}
