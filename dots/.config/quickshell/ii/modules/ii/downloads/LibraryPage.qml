pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import "DownloadsFormat.js" as Fmt

/**
 * The whole app on one page: the link bar, what is downloading, what stopped short, and
 * everything saved. The sidebar picks which part of it shows.
 */
Item {
    id: root

    /// all, active, videos, shows, music or files
    property string filter: "all"
    property bool compact: false
    property string openGroup: ""
    property string query: ""

    readonly property var activeJobs: DownloadsService.activeJobs
    readonly property var stopped: DownloadsService.finishedJobs.filter(j => j.status !== "done")
    readonly property bool showsDownloads: root.filter === "all" || root.filter === "active"
    // Closed, the list still shows what failed within the hour; the Downloading place opens it
    property var stoppedChosen: null
    readonly property bool stoppedOpen: root.stoppedChosen ?? (root.filter === "active")
    function justFailed(job: var): bool {
        return job?.status === "error" && Date.now() / 1000 - job.finished < 3600;
    }

    // The saved ones are copied only when one of them changes, not on every progress tick
    property var library: []
    property string libraryKey: ""

    readonly property var shown: {
        const q = root.query.trim().toLowerCase();
        return root.library.filter(j => (root.filter === "all" || Fmt.category(j) === root.filter)
            && (q === "" || String(j.title).toLowerCase().includes(q)));
    }
    readonly property var tiles: Fmt.tiles(root.shown)
    readonly property var group: root.tiles.find(t => t.key === root.openGroup && t.jobs.length > 1) ?? null
    readonly property var sections: root.group
        ? [{ title: "", items: root.group.jobs.map(job => ({ key: String(job.id), name: root.episodeName(job), season: -1, jobs: [job], finished: job.finished })) }]
        : Fmt.byAge(root.tiles, Translation.tr)

    readonly property real tileMin: root.compact ? 150 : 230
    readonly property int columns: Math.max(1, Math.floor((column.width + ClockStyle.gap) / (root.tileMin + ClockStyle.gap)))
    readonly property real tileWidth: Math.floor((column.width - (root.columns - 1) * ClockStyle.gap) / root.columns)

    onFilterChanged: {
        root.openGroup = "";
        root.stoppedChosen = null;
        flick.contentY = 0;
        menu.close();
    }

    function paste(): void {
        addLink.pasteFromClipboard();
    }

    function focusSearch(): void {
        search.forceActiveFocus();
    }

    function episodeName(job: var): string {
        const p = Fmt.parts(job);
        return p.episode >= 0 ? Translation.tr("Episode %1").arg(p.episode) : p.name;
    }

    function tileTitle(tile: var): string {
        return tile.name;
    }

    /// The newest one with a picture stands for the tile
    function faceOf(tile: var): var {
        const jobs = tile.jobs.slice().reverse();
        return jobs.find(j => !j.missing && (j.poster || j.thumbnail)) ?? jobs.find(j => !j.missing) ?? jobs[0];
    }

    function tileMeta(tile: var): string {
        const bytes = tile.jobs.reduce((sum, j) => sum + (j.size ?? j.total ?? 0), 0);
        const out = [];
        if (tile.jobs.length > 1) {
            if (tile.season > 0)
                out.push(Translation.tr("Season %1").arg(tile.season));
        } else if (!root.group) {
            const label = Fmt.parts(tile.jobs[0]).label;
            // A film needs no word for it: only an episode has something to add
            if (label && label !== "Movie")
                out.push(label);
        }
        if (tile.jobs.every(j => j.missing)) {
            out.push(tile.jobs.length > 1 ? Translation.tr("Files moved or deleted") : Translation.tr("File moved or deleted"));
        } else {
            if (bytes)
                out.push(Fmt.whole(Fmt.bytes(bytes)));
            out.push(Fmt.ago(tile.finished, Translation.tr));
        }
        return out.join(" · ");
    }

    function directoryOf(job: var): string {
        const file = job.file ?? "";
        return job.kind === "gallery" || job.missing || file === "" ? job.dir : file.slice(0, file.lastIndexOf("/"));
    }

    function showMenu(job: var, anchor: Item): void {
        const rows = [];
        if (job.missing)
            rows.push({ icon: "refresh", label: Translation.tr("Download again"), onClick: () => DownloadsService.retry(job.id) });
        else
            rows.push({ icon: "play_arrow", label: Translation.tr("Open the file"), onClick: () => DownloadsService.openFile(job) });
        rows.push({ icon: "folder_open", label: Translation.tr("Show in directory"), onClick: () => DownloadsService.openFolder(root.directoryOf(job)) });
        // A stream's address is signed and short lived: nothing to hand on
        if (!job.tag)
            rows.push({ icon: "link", label: Translation.tr("Copy link"), onClick: () => Quickshell.clipboardText = job.url });
        menu.openAtItem(anchor, [rows, [
            { icon: "delete", label: Translation.tr("Remove from the list"), onClick: () => DownloadsService.remove(job.id) }
        ]], { align: "right" });
    }

    function syncLibrary(): void {
        const done = DownloadsService.finishedJobs.filter(j => j.status === "done");
        const key = done.map(j => [j.id, j.finished, j.missing, j.poster, j.size].join()).join("|");
        if (key === root.libraryKey)
            return;
        root.libraryKey = key;
        root.library = done;
        if (done.some(j => !j.missing && !j.poster && !j.thumbnail))
            DownloadsService.makePosters();
    }

    function jobById(id: string): var {
        return DownloadsService.jobs.find(j => String(j.id) === id) ?? null;
    }

    JobModel { id: activeModel }
    JobModel { id: stoppedModel }

    onActiveJobsChanged: activeModel.sync(root.activeJobs)
    onStoppedChanged: stoppedModel.sync(root.stopped)
    Component.onCompleted: {
        activeModel.sync(root.activeJobs);
        stoppedModel.sync(root.stopped);
        root.syncLibrary();
    }

    Connections {
        target: DownloadsService
        function onJobsChanged() { root.syncLibrary(); }
    }

    component SectionTitle: StyledText {
        font.family: ClockStyle.fontTitle
        font.variableAxes: ClockStyle.axesTitle
        font.pixelSize: ClockStyle.textLarge
        color: ClockStyle.colOnBackground
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight + ClockStyle.gapHuge
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        onMovementStarted: menu.close()

        WheelScroll {}

        ColumnLayout {
            id: column
            width: flick.width
            spacing: ClockStyle.paneGap

            AddLink {
                id: addLink
                Layout.fillWidth: true
                compact: root.compact
            }

            // ── Under way ───────────────────────────────────────────────
            SectionTitle {
                visible: root.showsDownloads && root.activeJobs.length > 0
                Layout.topMargin: ClockStyle.gapSmall
                Layout.leftMargin: ClockStyle.gapTiny
                text: Translation.tr("Downloading")
            }
            Repeater {
                model: activeModel
                delegate: DownloadRow {
                    required property string jobId
                    readonly property var current: root.jobById(jobId)
                    visible: root.showsDownloads && current !== null
                    compact: root.compact
                    job: current ?? ({ status: "", percent: 0 })
                }
            }

            // ── Stopped short ───────────────────────────────────────────
            RowLayout {
                visible: root.showsDownloads && root.stopped.length > 0
                Layout.fillWidth: true
                Layout.topMargin: ClockStyle.gapSmall
                spacing: ClockStyle.gapSmall
                ClockButton {
                    variant: "text"
                    symbol: root.stoppedOpen ? "expand_less" : "expand_more"
                    label: Translation.tr("Did not finish (%1)").arg(root.stopped.length)
                    onClicked: root.stoppedChosen = !root.stoppedOpen
                }
                Item { Layout.fillWidth: true }
                ClockButton {
                    visible: root.stoppedOpen
                    variant: "text"
                    symbol: "delete_sweep"
                    label: Translation.tr("Clear")
                    onClicked: root.stopped.forEach(j => DownloadsService.remove(j.id))
                }
            }
            Repeater {
                model: stoppedModel
                delegate: DownloadRow {
                    required property string jobId
                    readonly property var current: root.jobById(jobId)
                    visible: root.showsDownloads && current !== null && (root.stoppedOpen || root.justFailed(current))
                    compact: root.compact
                    job: current ?? ({ status: "", percent: 0 })
                }
            }

            // ── Saved ───────────────────────────────────────────────────
            RowLayout {
                visible: root.filter !== "active" && root.library.length > 0
                Layout.fillWidth: true
                Layout.topMargin: ClockStyle.gapSmall
                spacing: ClockStyle.gapSmall

                ClockIconButton {
                    visible: root.group !== null
                    symbol: "arrow_back"
                    tooltip: Translation.tr("Back")
                    onClicked: root.openGroup = ""
                }
                SectionTitle {
                    Layout.fillWidth: true
                    Layout.leftMargin: root.group ? 0 : ClockStyle.gapTiny
                    elide: Text.ElideRight
                    text: !root.group ? Translation.tr("Downloaded")
                        : root.group.season > 0 ? `${root.group.name} · ${Translation.tr("Season %1").arg(root.group.season)}` : root.group.name
                }
                Rectangle {
                    visible: !root.group
                    Layout.preferredWidth: root.compact ? 140 : 260
                    implicitHeight: 40
                    radius: 20
                    color: search.activeFocus ? ClockStyle.colFieldHover : ClockStyle.colField

                    MaterialSymbol {
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        text: "search"
                        iconSize: 18
                        color: ClockStyle.colSubtext
                    }
                    StyledTextInput {
                        id: search
                        anchors.fill: parent
                        anchors.leftMargin: 38
                        anchors.rightMargin: 14
                        verticalAlignment: Text.AlignVCenter
                        clip: true
                        color: ClockStyle.colOnSurface
                        onTextChanged: root.query = text
                        Keys.onEscapePressed: event => {
                            event.accepted = text !== "";
                            text = "";
                        }

                        StyledText {
                            anchors.fill: parent
                            visible: search.text.length === 0
                            verticalAlignment: Text.AlignVCenter
                            text: Translation.tr("Search")
                            color: ClockStyle.colSubtext
                        }
                    }
                }
                ClockIconButton {
                    symbol: "folder_open"
                    tooltip: Translation.tr("Open the download directory")
                    onClicked: DownloadsService.openFolder(DownloadsService.settings.dir ?? "")
                }
                ClockIconButton {
                    id: listMore
                    symbol: "more_vert"
                    tooltip: Translation.tr("More")
                    onClicked: menu.openAtItem(listMore, [[{
                        icon: "delete_sweep", label: Translation.tr("Clear the whole list"),
                        onClick: () => DownloadsService.clearFinished()
                    }]], { align: "right" })
                }
            }

            Repeater {
                model: root.filter === "active" ? [] : root.sections
                delegate: ColumnLayout {
                    id: section
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: ClockStyle.gapSmall

                    StyledText {
                        visible: section.modelData.title !== ""
                        Layout.leftMargin: ClockStyle.gapTiny
                        text: section.modelData.title
                        color: ClockStyle.colSubtext
                        font.pixelSize: ClockStyle.textSmall
                        font.weight: Font.DemiBold
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: ClockStyle.gap
                        Repeater {
                            model: section.modelData.items
                            delegate: MediaTile {
                                id: tile
                                required property var modelData
                                width: root.tileWidth
                                job: root.faceOf(modelData)
                                missing: modelData.jobs.every(j => j.missing)
                                count: modelData.jobs.length
                                title: root.tileTitle(modelData)
                                meta: root.tileMeta(modelData)
                                onOpened: {
                                    if (tile.group) {
                                        root.openGroup = tile.modelData.key;
                                        flick.contentY = 0;
                                    } else {
                                        DownloadsService.openFile(tile.job);
                                    }
                                }
                                onMenuRequested: anchor => root.showMenu(tile.job, anchor)
                            }
                        }
                    }
                }
            }

            ClockEmptyState {
                readonly property bool nothing: root.filter === "active"
                    ? root.activeJobs.length === 0 && root.stopped.length === 0
                    : root.shown.length === 0 && !(root.filter === "all" && (root.activeJobs.length > 0 || root.stopped.length > 0))
                visible: nothing && !addLink.hasInfo
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: ClockStyle.gapHuge * 2
                shapeSize: ClockStyle.emptyShapeSmall
                symbol: root.query !== "" ? "search_off" : root.filter === "active" ? "downloading" : "download"
                title: root.query !== "" ? Translation.tr("No matches")
                    : root.filter === "active" ? Translation.tr("Nothing downloading") : Translation.tr("Nothing saved yet")
                subtitle: root.query === "" && root.filter === "all" ? Translation.tr("Paste a link above to download it") : ""
            }
        }
    }

    M3EGroupedMenu {
        id: menu
    }
}
