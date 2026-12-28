pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import "DownloadsFormat.js" as Fmt

/** A download that is not saved yet: under way, waiting, or stopped short. */
Rectangle {
    id: root

    required property var job
    property bool compact: false

    readonly property bool active: ["queued", "running", "processing"].includes(job.status)
    readonly property bool running: job.status === "running"
    readonly property bool failed: job.status === "error"
    readonly property string name: job.current && job.playlist ? `${job.title} — ${job.current}` : (job.title ?? "")

    Layout.fillWidth: true
    implicitHeight: row.implicitHeight + ClockStyle.gap * 2
    radius: ClockStyle.radiusCard
    color: ClockStyle.colPane

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.margins: ClockStyle.gap
        spacing: ClockStyle.gapLarge

        PosterArt {
            Layout.preferredWidth: root.active ? (root.compact ? 96 : 144) : (root.compact ? 64 : 96)
            Layout.preferredHeight: Math.round(Layout.preferredWidth * 9 / 16)
            iconSize: root.active ? 32 : 22
            job: root.job
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: ClockStyle.gapTiny

            StyledText {
                Layout.fillWidth: true
                text: root.name
                color: ClockStyle.colOnBackground
                font.pixelSize: root.active ? ClockStyle.textLarge : ClockStyle.textNormal
                font.weight: Font.Medium
                elide: Text.ElideRight
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: ClockStyle.gapTiny + 2
                // Some themes give errors the accent's colour, so the icon carries it too
                MaterialSymbol {
                    visible: root.failed
                    Layout.alignment: Qt.AlignTop
                    text: "error"
                    fill: 1
                    iconSize: ClockStyle.iconSmall
                    color: ClockStyle.colError
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.active ? Fmt.progressLine(root.job, Translation.tr)
                        : root.failed ? (Fmt.errorLine(root.job.error) || Translation.tr("Failed")) : Translation.tr("Cancelled")
                    color: root.failed ? ClockStyle.colError : ClockStyle.colSubtext
                    font.pixelSize: ClockStyle.textSmall
                    font.features: ({ "tnum": 1 })
                    wrapMode: root.failed ? Text.Wrap : Text.NoWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    // Mirrored with the window, so it stays beside its icon
                    horizontalAlignment: Text.AlignLeft
                }
            }
            M3EWavyProgressBar {
                id: bar
                // The bar places its parts by hand, which mirroring misses: flip the whole of it
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true
                transform: Scale {
                    origin.x: bar.width / 2
                    xScale: Translation.isRtl ? -1 : 1
                }
                visible: root.active && root.job.status !== "queued"
                Layout.fillWidth: true
                Layout.topMargin: ClockStyle.gapTiny
                value: root.job.status === "processing" ? 1 : Math.max(0, Math.min(100, root.job.percent ?? 0)) / 100
                running: root.running || root.job.status === "processing"
            }
        }

        StyledText {
            visible: root.running && !root.compact
            Layout.preferredWidth: 72
            horizontalAlignment: Text.AlignRight
            text: `${Math.floor(root.job.percent ?? 0)}%`
            color: ClockStyle.colOnBackground
            font.family: ClockStyle.fontNumbers
            font.pixelSize: 26
            font.features: ({ "tnum": 1 })
        }

        ClockButton {
            visible: !root.active
            variant: "tonal"
            symbol: "refresh"
            label: Translation.tr("Retry")
            iconOnly: root.compact
            onClicked: DownloadsService.retry(root.job.id)
        }
        ClockIconButton {
            symbol: "close"
            tooltip: root.active ? Translation.tr("Cancel") : Translation.tr("Remove from the list")
            onClicked: root.active ? DownloadsService.cancel(root.job.id) : DownloadsService.remove(root.job.id)
        }
    }
}
