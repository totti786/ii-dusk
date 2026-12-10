import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * The disk drawn to scale: every partition and every stretch of free space as one
 * block, filled to show how much of it is used. Clicking a block selects it.
 */
Item {
    id: root

    required property var drive
    property string selectedKey: ""

    signal picked(string key)

    readonly property real gap: 4
    readonly property real minWidth: 84

    // Blocks in disk order. Logical partitions live inside their extended one.
    readonly property var segments: {
        const list = [];
        if (!root.drive)
            return list;
        for (const volume of root.drive.volumes) {
            if (volume.logical)
                continue;
            list.push({ key: volume.path, offset: volume.offset ?? 0, size: volume.size, volume: volume, free: false });
        }
        for (const gapSeg of root.drive.free ?? [])
            list.push({ key: "free:" + gapSeg.offset, offset: gapSeg.offset, size: gapSeg.size, volume: null, free: true });
        return list.sort((a, b) => a.offset - b.offset);
    }

    // Proportional, but never narrower than a label can be read: the blocks that
    // would be slivers take the minimum and the others give up the difference.
    readonly property var widths: {
        const list = root.segments;
        const total = list.reduce((sum, s) => sum + s.size, 0);
        const avail = Math.max(0, root.width - root.gap * Math.max(0, list.length - 1));
        if (list.length === 0 || total <= 0)
            return [];
        let fixed = new Array(list.length).fill(false);
        let widths = list.map(s => s.size / total * avail);
        for (let pass = 0; pass < list.length; pass++) {
            let changed = false;
            let pool = avail;
            let free = 0;
            list.forEach((s, i) => {
                if (fixed[i])
                    pool -= root.minWidth;
                else
                    free += s.size;
            });
            list.forEach((s, i) => {
                if (fixed[i]) {
                    widths[i] = root.minWidth;
                    return;
                }
                widths[i] = free > 0 ? s.size / free * pool : 0;
                if (widths[i] < root.minWidth) {
                    fixed[i] = true;
                    changed = true;
                }
            });
            if (!changed)
                break;
        }
        return widths;
    }

    implicitHeight: 92

    Row {
        spacing: root.gap

        Repeater {
            model: root.segments

            delegate: Item {
                id: seg

                required property var modelData
                required property int index

                readonly property bool isSelected: root.selectedKey === seg.modelData.key
                    || (!!seg.modelData.volume?.cleartext && root.selectedKey === seg.modelData.volume.cleartext.path)
                readonly property var space: seg.modelData.volume?.cleartext?.space ?? seg.modelData.volume?.space ?? null
                readonly property real fraction: seg.space && seg.space.total > 0 ? seg.space.used / seg.space.total : 0
                readonly property bool mounted: !!seg.modelData.volume && (seg.modelData.volume.mounted || !!seg.modelData.volume.cleartext?.mounted)

                width: root.widths[seg.index] ?? 0
                height: root.height

                Rectangle {
                    anchors.fill: parent
                    radius: ClockStyle.radiusNormal
                    color: seg.modelData.free ? "transparent"
                        : seg.isSelected ? ClockStyle.colSecondaryContainer : ClockStyle.colSurfaceHigh
                    border.width: seg.isSelected ? 2 : seg.modelData.free ? 1 : 0
                    border.color: seg.isSelected ? ClockStyle.colPrimary : ClockStyle.colOutline

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: ClockStyle.colOnBackground
                        opacity: hover.containsMouse ? 0.06 : 0
                    }

                    ColumnLayout {
                        anchors {
                            fill: parent
                            margins: ClockStyle.gap
                        }
                        spacing: 2
                        readonly property bool narrow: seg.width < 120

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: DiskFormat.volumeTitle(seg.modelData.free ? { isFree: true } : seg.modelData.volume)
                                font.weight: Font.Medium
                                color: seg.modelData.free ? ClockStyle.colSubtext : ClockStyle.colOnBackground
                            }
                            MaterialSymbol {
                                visible: seg.modelData.volume?.encrypted ?? false
                                text: seg.modelData.volume?.unlocked ? "lock_open" : "lock"
                                iconSize: 14
                                color: ClockStyle.colSubtext
                            }
                        }
                        StyledText {
                            Layout.fillWidth: true
                            visible: !parent.narrow
                            elide: Text.ElideRight
                            text: seg.modelData.free ? DiskFormat.size(seg.modelData.size)
                                : `${DiskFormat.fsName(seg.modelData.volume.fsType)}${seg.modelData.volume.fsType ? " • " : ""}${DiskFormat.size(seg.modelData.size)}`
                            font.pixelSize: ClockStyle.textSmall
                            color: ClockStyle.colSubtext
                        }
                        Item {
                            Layout.fillHeight: true
                        }
                        StyledText {
                            visible: !parent.narrow && seg.mounted && seg.space !== null
                            text: seg.space ? Translation.tr("%1% used").arg(Math.round(seg.fraction * 100)) : ""
                            font.pixelSize: ClockStyle.textSmall
                            color: ClockStyle.colSubtext
                        }
                        // How full it is: a bar, so the block itself stays one clean shape.
                        Rectangle {
                            visible: !seg.modelData.free
                            Layout.fillWidth: true
                            implicitHeight: 5
                            radius: 2.5
                            color: ClockStyle.colOutline
                            opacity: seg.space ? 1 : 0.35

                            Rectangle {
                                width: parent.width * seg.fraction
                                height: parent.height
                                radius: parent.radius
                                color: seg.fraction > 0.9 ? ClockStyle.colError : ClockStyle.colPrimary
                            }
                        }
                    }

                    MouseArea {
                        id: hover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.picked(seg.modelData.key)
                    }
                }
            }
        }
    }
}
