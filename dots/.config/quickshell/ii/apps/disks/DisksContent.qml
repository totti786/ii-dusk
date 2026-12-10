pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * The Disks window: the drives on the left, the selected drive on the right drawn to
 * scale with its partitions, and a side sheet for anything that needs a form.
 */
FocusScope {
    id: root

    signal closeRequested()

    readonly property bool compact: root.width < ClockStyle.compactMax
    readonly property bool shown: root.Window.window?.visible ?? true
    readonly property var drive: DisksService.selectedDrive
    readonly property real sheetWidth: root.compact
        ? Math.max(ClockStyle.sheetWidthMin, root.width - ClockStyle.paneGap * 2)
        : Math.max(ClockStyle.sheetWidthMin, Math.min(ClockStyle.sheetWidth, root.width * 0.3))

    Binding {
        target: DisksService
        property: "active"
        value: root.shown
    }

    Keys.onPressed: event => {
        const ctrl = event.modifiers & Qt.ControlModifier;
        if (ctrl && (event.key === Qt.Key_W || event.key === Qt.Key_Q)) {
            root.closeRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_F5 || (ctrl && event.key === Qt.Key_R)) {
            DisksService.refresh();
            event.accepted = true;
        }
    }

    Component {
        id: formatSheet
        FormatSheet {}
    }
    Component {
        id: confirmSheet
        ConfirmSheet {}
    }
    Component {
        id: passphraseSheet
        PassphraseSheet {}
    }
    Component {
        id: resizeSheet
        ResizeSheet {}
    }
    Component {
        id: tableSheet
        TableSheet {}
    }
    Component {
        id: imageSheet
        ImageSheet {}
    }
    Component {
        id: smartSheet
        SmartSheet {}
    }
    Component {
        id: renameSheet
        ClockTextPromptSheet {}
    }

    function showFormat(volume: var): void {
        sidePanel.show(formatSheet, { drive: root.drive, volume: volume });
    }
    function showCreate(gap: var): void {
        sidePanel.show(formatSheet, { drive: root.drive, create: true, offset: gap.offset, maxSize: gap.size });
    }
    function showResize(volume: var): void {
        sidePanel.show(resizeSheet, { drive: root.drive, volume: volume });
    }
    function showUnlock(volume: var): void {
        sidePanel.show(passphraseSheet, { volume: volume });
    }
    function showSmart(): void {
        sidePanel.show(smartSheet, { drive: root.drive });
    }
    function showTable(): void {
        sidePanel.show(tableSheet, { drive: root.drive });
    }
    function showImage(): void {
        sidePanel.show(imageSheet, {});
    }

    function showRename(volume: var): void {
        const sheet = sidePanel.show(renameSheet, {
            title: Translation.tr("Rename"),
            subtitle: volume.device,
            caption: Translation.tr("Name"),
            initialText: volume.label ?? "",
            symbol: "label"
        });
        sheet?.submitted.connect(text => DisksService.operate(Translation.tr("Renaming"), ["label", volume.path, text]));
    }

    function showDelete(volume: var): void {
        const sheet = sidePanel.show(confirmSheet, {
            title: Translation.tr("Delete partition"),
            subtitle: `${DiskFormat.volumeTitle(volume)} • ${volume.device}`,
            message: Translation.tr("This partition and everything in it will be erased."),
            detail: Translation.tr("The space becomes free, and can be used for something else."),
            confirmLabel: Translation.tr("Delete"),
            confirmSymbol: "delete"
        });
        sheet?.confirmed.connect(() => {
            const remove = () => DisksService.operate(Translation.tr("Deleting the partition"), ["delete", volume.path], "",
                ok => { if (ok) DisksService.selectItem(""); });
            if (volume.mounted)
                DisksService.operate(Translation.tr("Unmounting"), ["unmount", volume.path], "", ok => { if (ok) remove(); });
            else
                remove();
        });
    }

    function showEject(drive: var): void {
        const inUse = drive.volumes.filter(v => v.mounted || (v.cleartext && v.cleartext.mounted));
        const finish = () => DisksService.operate(drive.canPowerOff ? Translation.tr("Powering off") : Translation.tr("Ejecting"),
            [drive.canPowerOff ? "poweroff" : "eject", drive.path]);
        const unmountAll = () => {
            const next = inUse.shift();
            if (!next) {
                finish();
                return;
            }
            const target = next.mounted ? next : next.cleartext;
            DisksService.operate(Translation.tr("Unmounting"), ["unmount", target.path], "", ok => { if (ok) unmountAll(); });
        };
        unmountAll();
    }

    Rectangle {
        anchors.fill: parent
        color: ClockStyle.colBackground
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: ClockStyle.paneGap
        spacing: ClockStyle.paneGap

        ClockTopBar {
            Layout.fillWidth: true
            title: Translation.tr("Disks")
            subtitle: root.drive ? DiskFormat.driveTitle(root.drive) : Translation.tr("Drives and partitions")
            onCloseRequested: root.closeRequested()

            ClockButton {
                variant: "text"
                symbol: "draft"
                label: Translation.tr("Attach image")
                iconOnly: root.width < 760
                onClicked: root.showImage()
            }
            ClockIconButton {
                symbol: "refresh"
                tooltip: Translation.tr("Refresh (F5)")
                onClicked: DisksService.refresh()
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: ClockStyle.paneGap

            // ── Drives ──────────────────────────────────────────────────
            Rectangle {
                Layout.fillHeight: true
                Layout.preferredWidth: root.compact ? 0 : 300
                visible: !root.compact
                radius: ClockStyle.radiusCard
                color: ClockStyle.colPane

                Flickable {
                    anchors.fill: parent
                    anchors.margins: ClockStyle.panePadding
                    contentWidth: width
                    contentHeight: driveColumn.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: driveColumn
                        width: parent.width
                        spacing: ClockStyle.gapTiny

                        Repeater {
                            model: DisksService.drives

                            delegate: DriveRow {
                                required property var modelData
                                Layout.fillWidth: true
                                drive: modelData
                                selected: root.drive?.id === modelData.id
                                onClicked: {
                                    sidePanel.closeNow();
                                    DisksService.selectDrive(modelData.id);
                                }
                            }
                        }
                    }
                }
            }

            // ── The drive ───────────────────────────────────────────────
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true

                Flickable {
                    id: flick
                    anchors.fill: parent
                    contentWidth: width
                    contentHeight: page.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    visible: root.drive !== null

                    ColumnLayout {
                        id: page
                        width: flick.width
                        spacing: ClockStyle.paneGap

                        // Compact windows have no list, so the drives become chips.
                        Flow {
                            Layout.fillWidth: true
                            visible: root.compact
                            spacing: ClockStyle.gapSmall

                            Repeater {
                                model: DisksService.drives
                                delegate: ClockChip {
                                    required property var modelData
                                    symbol: DiskFormat.kindIcon(modelData.kind)
                                    label: DiskFormat.driveTitle(modelData)
                                    selected: root.drive?.id === modelData.id
                                    onClicked: DisksService.selectDrive(modelData.id)
                                }
                            }
                        }

                        // Messages
                        Rectangle {
                            Layout.fillWidth: true
                            visible: DisksService.busy || DisksService.lastError.length > 0 || DisksService.lastNotice.length > 0
                            implicitHeight: message.implicitHeight + ClockStyle.gapLarge * 2
                            radius: ClockStyle.radiusLarge
                            color: DisksService.lastError.length > 0 ? ClockStyle.colErrorContainer : ClockStyle.colSurfaceHigh

                            RowLayout {
                                id: message
                                anchors.fill: parent
                                anchors.margins: ClockStyle.gapLarge
                                spacing: ClockStyle.gap

                                MaterialLoadingIndicator {
                                    visible: DisksService.busy
                                    loading: DisksService.busy
                                    implicitSize: 22
                                }
                                MaterialSymbol {
                                    visible: !DisksService.busy
                                    text: DisksService.lastError.length > 0 ? "error" : "check_circle"
                                    iconSize: 22
                                    fill: 1
                                    color: DisksService.lastError.length > 0 ? ClockStyle.colOnErrorContainer : ClockStyle.colPrimary
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.Wrap
                                    text: DisksService.busy ? DisksService.busyLabel + "…"
                                        : DisksService.lastError.length > 0 ? DisksService.lastError : DisksService.lastNotice
                                    color: DisksService.lastError.length > 0 ? ClockStyle.colOnErrorContainer : ClockStyle.colOnBackground
                                }
                                ClockIconButton {
                                    visible: !DisksService.busy
                                    symbol: "close"
                                    tooltip: Translation.tr("Dismiss")
                                    size: 32
                                    iconSize: 18
                                    onClicked: {
                                        DisksService.lastError = "";
                                        DisksService.lastNotice = "";
                                    }
                                }
                            }
                        }

                        // The drive
                        ClockHero {
                            Layout.fillWidth: true
                            compact: root.compact
                            symbol: DiskFormat.kindIcon(root.drive?.kind ?? "")
                            title: DiskFormat.driveTitle(root.drive)
                            text: {
                                const d = root.drive;
                                if (!d)
                                    return "";
                                const parts = [DiskFormat.size(d.size), DiskFormat.kindName(d.kind), d.device];
                                parts.push(DiskFormat.tableName(d.table));
                                return parts.join(" • ");
                            }
                            trailing: [
                                ClockButton {
                                    visible: root.drive?.hasSmart ?? false
                                    variant: "tonal"
                                    danger: root.drive?.health === "failing"
                                    symbol: root.drive?.health === "failing" ? "heart_broken" : "favorite"
                                    label: root.drive?.health === "failing" ? Translation.tr("Failing")
                                        : root.drive?.health === "ok" ? Translation.tr("Healthy") : Translation.tr("Health")
                                    onClicked: root.showSmart()
                                },
                                ClockButton {
                                    visible: (root.drive?.canPowerOff ?? false) || (root.drive?.ejectable ?? false)
                                    variant: "tonal"
                                    symbol: "eject"
                                    label: (root.drive?.canPowerOff ?? false) ? Translation.tr("Power off") : Translation.tr("Eject")
                                    enabled: !DisksService.busy
                                    onClicked: root.showEject(root.drive)
                                },
                                ClockButton {
                                    visible: root.drive?.kind === "image"
                                    variant: "tonal"
                                    symbol: "eject"
                                    label: Translation.tr("Detach")
                                    enabled: !DisksService.busy
                                    onClicked: DisksService.operate(Translation.tr("Detaching"), ["loop-detach", root.drive.block])
                                }
                            ]
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            visible: root.drive?.health === "failing"
                            implicitHeight: failing.implicitHeight + ClockStyle.gapLarge * 2
                            radius: ClockStyle.radiusLarge
                            color: ClockStyle.colErrorContainer

                            RowLayout {
                                id: failing
                                anchors.fill: parent
                                anchors.margins: ClockStyle.gapLarge
                                spacing: ClockStyle.gap

                                MaterialSymbol {
                                    text: "heart_broken"
                                    iconSize: 24
                                    fill: 1
                                    color: ClockStyle.colOnErrorContainer
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.Wrap
                                    text: Translation.tr("This drive reports that it is failing. Copy what matters off it now.")
                                    font.weight: Font.Medium
                                    color: ClockStyle.colOnErrorContainer
                                }
                                ClockButton {
                                    variant: "text"
                                    label: Translation.tr("Details")
                                    onClicked: root.showSmart()
                                }
                            }
                        }

                        // The drive to scale
                        ClockPane {
                            Layout.fillWidth: true
                            visible: root.drive !== null && (root.drive.volumes.length > 0 || root.drive.free.length > 0)
                            title: Translation.tr("Partitions")
                            symbol: "view_column"
                            shape: MaterialShape.Shape.Clover4Leaf
                            count: root.drive ? root.drive.volumes.length : 0

                            headerExtras: [
                                ClockButton {
                                    visible: root.drive && root.drive.kind !== "optical"
                                    variant: "text"
                                    symbol: "table_rows"
                                    label: Translation.tr("New table")
                                    iconOnly: root.compact
                                    onClicked: root.showTable()
                                }
                            ]

                            VolumeMap {
                                Layout.fillWidth: true
                                drive: root.drive
                                selectedKey: DisksService.selectedItem.length > 0 ? DisksService.selectedItem
                                    : (DisksService.selectedVolume?.isFree ? "free:" + DisksService.selectedVolume.offset : DisksService.selectedVolume?.path ?? "")
                                onPicked: key => {
                                    sidePanel.closeNow();
                                    DisksService.selectItem(key);
                                }
                            }
                        }

                        VolumeCard {
                            Layout.fillWidth: true
                            visible: DisksService.selectedVolume !== null && root.drive !== null
                            volume: DisksService.selectedVolume
                            drive: root.drive ?? ({ volumes: [], free: [] })

                            onFormatRequested: root.showFormat(DisksService.selectedVolume)
                            onCreateRequested: root.showCreate(DisksService.selectedVolume)
                            onRenameRequested: root.showRename(DisksService.selectedVolume)
                            onResizeRequested: root.showResize(DisksService.selectedVolume)
                            onDeleteRequested: root.showDelete(DisksService.selectedVolume)
                            onUnlockRequested: root.showUnlock(DisksService.selectedVolume)
                        }

                        // An empty drive: no table and nothing on it.
                        ClockEmptyState {
                            Layout.alignment: Qt.AlignHCenter
                            visible: root.drive !== null && root.drive.volumes.length === 0 && root.drive.free.length === 0
                            symbol: "table_rows"
                            title: root.drive?.mediaAvailable === false ? Translation.tr("No media") : Translation.tr("Nothing on this drive")
                            subtitle: root.drive?.mediaAvailable === false ? Translation.tr("Put a disc or card in") : Translation.tr("Create a partition table to start using it")
                        }

                        ClockButton {
                            Layout.alignment: Qt.AlignHCenter
                            visible: root.drive !== null && root.drive.volumes.length === 0 && root.drive.free.length === 0 && root.drive.mediaAvailable
                            variant: "filled"
                            symbol: "table_rows"
                            label: Translation.tr("Create partition table")
                            onClicked: root.showTable()
                        }
                    }
                }

                ClockEmptyState {
                    anchors.centerIn: parent
                    visible: root.drive === null
                    symbol: DisksService.loadError.length > 0 ? "error" : "hard_drive"
                    title: DisksService.loadError.length > 0 ? Translation.tr("Cannot read the drives")
                        : DisksService.loaded ? Translation.tr("No drives found") : Translation.tr("Looking for drives…")
                    subtitle: DisksService.loadError
                }
            }

            // ── Side sheet ──────────────────────────────────────────────
            Item {
                Layout.fillHeight: true
                Layout.preferredWidth: sidePanel.open ? root.sheetWidth : 0
                visible: Layout.preferredWidth > 1
                clip: true

                Behavior on Layout.preferredWidth {
                    enabled: !ClockStyle.reducedMotion
                    animation: ClockStyle.motionDefault.numberAnimation.createObject(this)
                }

                ClockSidePanel {
                    id: sidePanel
                    anchors {
                        top: parent.top
                        bottom: parent.bottom
                        right: parent.right
                    }
                    width: root.sheetWidth
                }
            }
        }
    }
}
