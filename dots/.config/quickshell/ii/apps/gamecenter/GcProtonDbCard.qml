pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * ProtonDB's community reports for a Steam game: how many say it works, the Proton versions
 * and launch options that worked, and the latest reports with their notes. The reports come
 * from ProtonDB's monthly export (downloaded on request, ~70 MB, indexed for owned games).
 * "Use" turns a report's launch options into this game's settings; text that is not plain
 * variables, known wrappers and game arguments is only shown.
 */
GcCard {
    id: root

    required property var store
    required property var game
    property var data: null
    property bool loading: false
    property var buildPct: undefined
    property string buildText: ""
    property bool building: false
    property int shown: 4
    readonly property var app: root.data?.app ?? null

    title: Translation.tr("Community reports")
    subtitle: root.app ? Translation.tr("From ProtonDB · %1 reports, export of %2").arg(root.app.total).arg(root.monthOf(root.data.dump))
        : Translation.tr("What other players did to get it running, from ProtonDB")
    icon: "forum"
    headerExtra: GcButton {
        visible: (root.data?.dump ?? "").length > 0 && !root.building
        kind: "text"
        iconName: "refresh"
        label: Translation.tr("Update")
        onClicked: root.buildIndex()
    }

    function load(): void {
        if (!root.game)
            return;
        root.loading = true;
        root.store.backend.request("protondb_reports", { gameId: root.game.id }, {
            done: m => {
                root.loading = false;
                root.data = m;
            },
            error: () => root.loading = false
        });
    }

    function buildIndex(): void {
        root.building = true;
        root.buildPct = 0;
        root.buildText = Translation.tr("Starting…");
        root.store.backend.request("protondb_build", {}, {
            progress: m => {
                root.buildPct = m.percent;
                root.buildText = m.text ?? "";
            },
            done: m => {
                root.building = false;
                root.store.toast(Translation.tr("ProtonDB reports for %1 of your games").arg(m.games), "forum", "", null);
                root.load();
            },
            error: e => {
                root.building = false;
                root.store.toast(e, "error", "", null);
            }
        });
    }

    function use(launchOptions: string, flags: var): void {
        root.store.backend.request("protondb_apply", { gameId: root.game.id, launchOptions: launchOptions, flags: flags ?? [] }, {
            done: m => {
                const patch = m.patch ?? {};
                for (const k of Object.keys(patch))
                    root.store.setOption(root.game.id, k, patch[k]);
                const adjusted = m.adjusted ?? [];
                const said = [root.game.source === "steam"
                    ? Translation.tr("Settings changed. Apply them to Steam in the Steam card.")
                    : Translation.tr("Settings changed from the report")];
                if (adjusted.includes("screen"))
                    said.push(Translation.tr("gamescope was fitted to your screen."));
                if (adjusted.includes("gpu"))
                    said.push(Translation.tr("The graphics card follows your own hardware."));
                root.store.toast(said.join(" "), "check_circle", "", null);
            },
            error: e => root.store.toast(e, "info", "", null)
        });
    }

    readonly property var monthNames: ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    function monthOf(dump: string): string {
        const m = String(dump ?? "").match(/reports_([a-z]{3})\d+_(\d{4})/);
        if (!m)
            return "";
        return new Date(Number(m[2]), root.monthNames.indexOf(m[1]), 1).toLocaleDateString(Qt.locale(), "MMMM yyyy");
    }

    readonly property var flagLabels: ({ useWineD3d11: "WineD3D", enableNvapi: "NVAPI", disableEsync: Translation.tr("no esync"), disableFsync: Translation.tr("no fsync"),
        largeAddressAware: Translation.tr("large address aware"), disableD3d11: Translation.tr("no D3D11"), disableD3d10: Translation.tr("no D3D10"),
        hideNvidia: Translation.tr("hide NVIDIA"), heapDelayFree: Translation.tr("heap delay free"), oldGlString: Translation.tr("old GL string"),
        noWriteWatch: Translation.tr("no write watch"), noXim: Translation.tr("no XIM"), useSeccomp: "seccomp", gameDrive: Translation.tr("game drive"),
        fullscreenIntegerScaling: Translation.tr("integer scaling"), useWineD9vk: "D9VK" })
    readonly property var custLabels: ({ configChange: Translation.tr("edited config files"), protontricks: "protontricks", winetricks: "winetricks",
        customProton: Translation.tr("another Proton"), mediaFoundation: "Media Foundation", protonfixes: "protonfixes", lutris: "Lutris",
        customPrefix: Translation.tr("own prefix"), native2Proton: Translation.tr("Windows version instead of native"), notListed: Translation.tr("other") })

    Component.onCompleted: root.load()
    onGameChanged: {
        root.shown = 4;
        root.load();
    }

    // No index yet: offer the download
    ColumnLayout {
        visible: !root.loading && (root.data?.dump ?? "") === ""
        Layout.fillWidth: true
        spacing: 12
        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: Appearance.colors.colOnLayer2
            text: Translation.tr("ProtonDB publishes every report once a month. Download this month's export (about 70 MB) and the Game Center keeps the reports for the games you own.")
        }
        RowLayout {
            spacing: 12
            GcButton {
                kind: "tonal"
                iconName: "download"
                label: Translation.tr("Get reports")
                busy: root.building
                enabled: !root.building
                onClicked: root.buildIndex()
            }
            StyledText {
                visible: root.building
                text: root.buildText
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.small
            }
        }
    }

    StyledProgressBar {
        visible: root.building
        Layout.fillWidth: true
        value: Math.max(0, root.buildPct ?? 0) / 100
    }

    StyledText {
        visible: !root.loading && (root.data?.dump ?? "") !== "" && root.app === null
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Appearance.colors.colSubtext
        text: Translation.tr("No reports for this game in the %1 export.").arg(root.monthOf(root.data?.dump ?? ""))
    }

    // What the working reports have in common
    ColumnLayout {
        visible: root.app !== null
        Layout.fillWidth: true
        spacing: 10

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: Appearance.colors.colOnLayer2
            font.variableAxes: ({ "wght": 620 })
            text: Translation.tr("%1 of the last %2 reports say it works").arg(root.app?.summary?.working ?? 0).arg(root.app?.summary?.of ?? 0)
        }

        Flow {
            Layout.fillWidth: true
            visible: (root.app?.summary?.proton ?? []).length > 0
            spacing: 6
            StyledText {
                text: Translation.tr("Proton used:")
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.small
                height: 28
                verticalAlignment: Text.AlignVCenter
            }
            Repeater {
                model: root.app?.summary?.proton ?? []
                delegate: Rectangle {
                    id: pchip
                    required property var modelData
                    height: 28
                    width: plabel.implicitWidth + 20
                    radius: 14
                    color: Appearance.colors.colLayer3
                    StyledText {
                        id: plabel
                        anchors.centerIn: parent
                        text: pchip.modelData[0] + "  " + pchip.modelData[1]
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: Appearance.colors.colOnLayer3
                    }
                }
            }
        }

        Repeater {
            model: root.app?.summary?.launchOptions ?? []
            delegate: LaunchLine {
                required property var modelData
                text: modelData[0]
                note: modelData[1] === 1 ? Translation.tr("1 report") : Translation.tr("%1 reports").arg(modelData[1])
                flags: []
            }
        }
    }

    // The reports
    Repeater {
        model: (root.app?.reports ?? []).slice(0, root.shown)
        delegate: Rectangle {
            id: rep
            required property var modelData
            property bool open: false
            readonly property var notes: rep.modelData.notes ?? {}
            readonly property string noteText: ["verdict", "concludingNotes", "customizationsUsed", "extra", "significantBugs", "performanceFaults", "graphicalFaults", "stabilityFaults"]
                .map(k => rep.notes[k]).filter(x => x).join("\n\n")
            Layout.fillWidth: true
            implicitHeight: repCol.implicitHeight + 28
            radius: Appearance.rounding.normal
            color: Appearance.colors.colLayer3

            ColumnLayout {
                id: repCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 14
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    MaterialSymbol {
                        text: rep.modelData.works ? "check_circle" : "cancel"
                        fill: 1
                        iconSize: 18
                        color: rep.modelData.works ? Appearance.colors.colPrimary : Appearance.colors.colError
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        color: Appearance.colors.colOnLayer3
                        font.variableAxes: ({ "wght": 620 })
                        text: [rep.modelData.works ? Translation.tr("Works") : Translation.tr("Doesn't work"),
                            rep.modelData.proton, new Date(rep.modelData.at * 1000).toLocaleDateString(Qt.locale(), "d MMM yyyy")].filter(x => x).join(" · ")
                    }
                    StyledText {
                        Layout.maximumWidth: 260
                        elide: Text.ElideRight
                        text: rep.modelData.gpu
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                }

                LaunchLine {
                    visible: rep.modelData.launchOptions.length > 0 || rep.modelData.flags.length > 0
                    text: rep.modelData.launchOptions
                    flags: rep.modelData.flags
                    note: rep.modelData.flags.map(f => root.flagLabels[f] ?? f).join(", ")
                }

                StyledText {
                    visible: rep.modelData.customizations.length > 0 || rep.modelData.faults.length > 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    text: [rep.modelData.customizations.length ? Translation.tr("Used: %1").arg(rep.modelData.customizations.map(c => root.custLabels[c] ?? c).join(", ")) : "",
                        rep.modelData.faults.length ? Translation.tr("Problems: %1").arg(rep.modelData.faults.map(f => f.replace("Faults", "").replace("significantBugs", "bugs")).join(", ")) : ""].filter(x => x).join(" · ")
                }

                StyledText {
                    visible: rep.noteText.length > 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    maximumLineCount: rep.open ? 40 : 3
                    elide: Text.ElideRight
                    text: rep.noteText
                    color: Appearance.colors.colOnLayer3
                    font.pixelSize: Appearance.font.pixelSize.small
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: rep.open = !rep.open
                    }
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.app !== null
        GcButton {
            visible: (root.app?.reports?.length ?? 0) > root.shown
            kind: "text"
            iconName: "expand_more"
            label: Translation.tr("More reports")
            onClicked: root.shown += 6
        }
        Item { Layout.fillWidth: true }
        GcButton {
            kind: "text"
            iconName: "open_in_new"
            label: Translation.tr("Data: ProtonDB (ODbL)")
            onClicked: Qt.openUrlExternally("https://www.protondb.com/app/" + root.game.appid)
        }
    }

    /// A launch options line with "Use": monospace, as the reporter wrote it
    component LaunchLine: RowLayout {
        id: line
        property string text: ""
        property string note: ""
        property var flags: []
        Layout.fillWidth: true
        spacing: 10
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            StyledText {
                visible: line.text.length > 0
                Layout.fillWidth: true
                text: line.text
                wrapMode: Text.WrapAnywhere
                maximumLineCount: 3
                elide: Text.ElideRight
                font.family: Appearance.font.family.monospace
                font.pixelSize: Appearance.font.pixelSize.small
                color: Appearance.colors.colOnLayer3
            }
            StyledText {
                visible: line.note.length > 0
                text: line.note
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }
        GcButton {
            kind: "surface"
            iconName: "input"
            label: Translation.tr("Use")
            onClicked: root.use(line.text, line.flags)
        }
    }
}
