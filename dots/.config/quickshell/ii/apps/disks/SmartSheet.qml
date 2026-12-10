import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/** What the drive says about its own health: summary first, the raw attributes after. */
ClockSheet {
    id: root

    property var drive: null
    property var report: null
    property bool loading: true
    property string problem: ""

    title: Translation.tr("Drive health")
    subtitle: DiskFormat.driveTitle(root.drive)

    function reload(): void {
        root.loading = true;
        DisksService.call(["smart", root.drive.id], "", (code, result) => {
            root.loading = false;
            if (code !== 0 || result.error) {
                root.problem = result?.error ?? Translation.tr("The drive did not answer.");
                return;
            }
            root.problem = "";
            root.report = result;
        });
    }

    function rawText(attr: var): string {
        if (attr.unit === "bytes")
            return DiskFormat.size(attr.raw);
        if (attr.unit === "%")
            return `${attr.raw}%`;
        if (attr.unit === "min")
            return Translation.tr("%1 min").arg(attr.raw);
        return String(attr.raw);
    }

    function testState(): string {
        const test = root.report?.selftest;
        if (!test || !test.status)
            return "";
        const names = { success: Translation.tr("Last test passed"), inprogress: Translation.tr("Test running"),
            "in-progress": Translation.tr("Test running"), aborted: Translation.tr("Last test was stopped"),
            fatal: Translation.tr("Last test found a fault"), "error_unknown": Translation.tr("Last test found a fault") };
        const label = names[test.status] ?? test.status;
        return test.percentRemaining >= 0 && test.percentRemaining < 100
            ? Translation.tr("%1, %2% to go").arg(label).arg(test.percentRemaining) : label;
    }

    Component.onCompleted: root.reload()

    // The verdict.
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: verdict.implicitHeight + ClockStyle.gapLarge * 2
        radius: ClockStyle.radiusNormal
        color: root.report?.health === "failing" ? ClockStyle.colErrorContainer : ClockStyle.colSurfaceHigh

        RowLayout {
            id: verdict
            anchors.fill: parent
            anchors.margins: ClockStyle.gapLarge
            spacing: ClockStyle.gap

            MaterialSymbol {
                text: root.loading ? "hourglass_top" : root.report?.health === "failing" ? "heart_broken"
                    : root.report?.health === "ok" ? "favorite" : "help"
                iconSize: 32
                fill: 1
                color: root.report?.health === "failing" ? ClockStyle.colOnErrorContainer
                    : root.report?.health === "ok" ? ClockStyle.colPrimary : ClockStyle.colSubtext
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                StyledText {
                    Layout.fillWidth: true
                    text: root.loading ? Translation.tr("Reading the drive…")
                        : root.report?.health === "failing" ? Translation.tr("The drive reports a failure")
                        : root.report?.health === "ok" ? Translation.tr("The drive reports it is healthy")
                        : Translation.tr("No health data")
                    font.weight: Font.DemiBold
                    font.pixelSize: ClockStyle.textLarge
                    wrapMode: Text.Wrap
                    color: root.report?.health === "failing" ? ClockStyle.colOnErrorContainer : ClockStyle.colOnBackground
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: root.report?.health === "failing"
                    text: Translation.tr("Copy what matters off it now.")
                    wrapMode: Text.Wrap
                    color: ClockStyle.colOnErrorContainer
                    font.pixelSize: ClockStyle.textSmall
                }
            }
        }
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.problem.length > 0
        wrapMode: Text.Wrap
        text: root.problem
        color: ClockStyle.colError
        font.pixelSize: ClockStyle.textSmall
    }

    // Headline numbers.
    GridLayout {
        Layout.fillWidth: true
        visible: root.report !== null && root.report.kind !== "none"
        columns: 2
        columnSpacing: ClockStyle.gapSmall
        rowSpacing: ClockStyle.gapSmall

        Repeater {
            model: {
                const d = root.report;
                if (!d)
                    return [];
                const rows = [];
                if (d.temperatureC !== null && d.temperatureC !== undefined)
                    rows.push({ label: Translation.tr("Temperature"), value: `${d.temperatureC} °C` });
                rows.push({ label: Translation.tr("Powered on"), value: d.powerOnHours >= 48
                    ? Translation.tr("%1 days").arg(Math.round(d.powerOnHours / 24)) : Translation.tr("%1 hours").arg(d.powerOnHours) });
                const wear = (d.attributes ?? []).find(a => a.id === "percent_used");
                if (wear)
                    rows.push({ label: Translation.tr("Life used"), value: `${wear.raw}%` });
                if (d.kind === "ata")
                    rows.push({ label: Translation.tr("Bad sectors"), value: String(d.badSectors ?? 0) });
                return rows;
            }

            delegate: Rectangle {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 58
                radius: ClockStyle.radiusNormal
                color: ClockStyle.colSurfaceHigh

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 0
                    StyledText {
                        Layout.alignment: Qt.AlignHCenter
                        text: modelData.value
                        font.pixelSize: ClockStyle.textLarge
                        font.weight: Font.DemiBold
                        color: ClockStyle.colOnBackground
                    }
                    StyledText {
                        Layout.alignment: Qt.AlignHCenter
                        text: modelData.label
                        font.pixelSize: ClockStyle.textSmall
                        color: ClockStyle.colSubtext
                    }
                }
            }
        }
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.testState().length > 0
        text: root.testState()
        font.pixelSize: ClockStyle.textSmall
        color: ClockStyle.colSubtext
    }

    StyledText {
        Layout.fillWidth: true
        Layout.topMargin: ClockStyle.gapSmall
        visible: (root.report?.attributes ?? []).length > 0
        text: Translation.tr("Details")
        font.pixelSize: ClockStyle.textSmall
        font.weight: Font.DemiBold
        color: ClockStyle.colSubtext
    }

    Repeater {
        model: root.report?.attributes ?? []

        delegate: RowLayout {
            required property var modelData
            Layout.fillWidth: true
            spacing: ClockStyle.gapSmall

            StyledText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: modelData.name
                font.pixelSize: ClockStyle.textSmall
                color: modelData.failing ? ClockStyle.colError : ClockStyle.colOnBackground
            }
            StyledText {
                text: root.rawText(modelData)
                font.pixelSize: ClockStyle.textSmall
                font.family: ClockStyle.fontNumbers
                color: modelData.failing ? ClockStyle.colError : ClockStyle.colSubtext
            }
        }
    }

    actions: [
        ClockSheetAction {
            visible: root.report !== null && root.report.kind !== "none"
            label: Translation.tr("Quick test")
            symbol: "bolt"
            enabled: !root.loading
            onClicked: DisksService.call(["smart-test", root.drive.id, "short"], "", () => root.reload())
        },
        ClockSheetAction {
            label: Translation.tr("Refresh")
            symbol: "refresh"
            enabled: !root.loading
            onClicked: root.reload()
        },
        ClockSheetAction {
            primary: true
            label: Translation.tr("Close")
            symbol: "check"
            onClicked: root.close()
        }
    ]
}
