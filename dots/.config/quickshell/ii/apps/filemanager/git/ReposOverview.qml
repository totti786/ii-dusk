pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.fileManager
import ".."
import "../FileManagerFormat.js" as Fmt

/// Every tracked repository at a glance, and the ones found on this computer
Item {
    id: root

    required property var store
    required property var ui
    property int paneIndex: 0

    readonly property var tracked: root.store?.trackedRepos ?? []
    readonly property var cards: root.tracked.map(p => Git.summaries[p] ?? ({ path: p, name: p.replace(/\/+$/, "").split("/").pop(), pending: true }))
    property var found: []
    property bool scanning: false
    property bool scanned: false
    readonly property var untracked: root.found.filter(r => root.tracked.indexOf(r.path) < 0)

    function refresh(): void {
        if (root.tracked.length === 0)
            return;
        Git.request("overview", { repos: root.tracked }, result => {
            if (!result.ok)
                return;
            const next = Object.assign({}, Git.summaries);
            for (const r of result.repos)
                next[r.path] = r;
            Git.summaries = next;
        });
    }

    function scan(): void {
        if (root.scanning)
            return;
        root.scanning = true;
        const home = root.store.homePath;
        Git.request("scan", { roots: [home + "/Projects", home], depth: 3 }, result => {
            // The page may be gone by the time a large home directory has been walked
            if (!root)
                return;
            root.scanning = false;
            root.scanned = true;
            root.found = result.ok ? result.repos : [];
        });
    }

    function cardMenu(card: var, item: Item, x: real, y: real): void {
        const at = item.mapToItem(root.ui, x, y);
        root.ui.popup([
            { text: Translation.tr("Open directory"), icon: "folder_open", run: () => root.store.navigate(card.path, root.paneIndex) },
            { text: Translation.tr("Open in new tab"), icon: "tab", run: () => root.store.newTab(card.path) },
            { text: Translation.tr("Open in terminal"), icon: "terminal", run: () => FileOps.openTerminal(card.path) },
            { separator: true },
            { text: Translation.tr("Stop tracking"), icon: "bookmark_remove", run: () => Git.untrack(root.store, card.path) }
        ], at.x, at.y);
    }

    onTrackedChanged: root.refresh()
    Component.onCompleted: {
        root.refresh();
        if (root.tracked.length === 0 && root.store.prefsLoaded)
            root.scan();
    }
    readonly property bool windowActive: Window.active
    onWindowActiveChanged: if (root.windowActive) root.refresh()
    Connections {
        target: Git
        function onChanged(repo) { root.refresh(); }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: column.implicitHeight + 48
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}
        ScrollBar.vertical: StyledScrollBar {}

        ColumnLayout {
            id: column
            x: 24
            y: 22
            width: flick.width - 48
            spacing: 16

            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: Translation.tr("Repositories")
                        font.family: FileManagerStyle.fontTitle
                        font.pixelSize: 40
                        font.variableAxes: FileManagerStyle.axesDisplay
                        color: FileManagerStyle.colOnSurface
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        visible: root.tracked.length > 0
                        text: {
                            const dirty = root.cards.filter(c => (c.changes ?? 0) > 0).length;
                            const unpushed = root.cards.filter(c => (c.ahead ?? 0) > 0).length;
                            return [Translation.tr("%1 tracked").arg(root.tracked.length),
                                    Translation.tr("%1 with changes").arg(dirty),
                                    Translation.tr("%1 to push").arg(unpushed)].join(" · ");
                        }
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: FileManagerStyle.colSubtext
                    }
                }
                FmButton {
                    visible: root.tracked.length > 0
                    text: root.scanning ? Translation.tr("Searching…") : Translation.tr("Find more")
                    icon: "search"
                    kind: "tonal"
                    enabled2: !root.scanning
                    onClicked: root.scan()
                }
            }

            GridLayout {
                Layout.fillWidth: true
                visible: root.tracked.length > 0
                columns: Math.max(1, Math.floor(width / 320))
                columnSpacing: 10
                rowSpacing: 10
                uniformCellWidths: true

                Repeater {
                    model: root.cards
                    delegate: RippleButton {
                        id: card
                        required property var modelData
                        readonly property bool missing: modelData.missing === true
                        Layout.fillWidth: true
                        implicitHeight: 128
                        buttonRadius: 24
                        padding: 0
                        colBackground: FileManagerStyle.colSurfaceContainer
                        colBackgroundHover: FileManagerStyle.colSurfaceHigh
                        onClicked: {
                            if (card.missing)
                                return;
                            Git.show(root.store, modelData.path, root.paneIndex);
                        }
                        altAction: event => root.cardMenu(card.modelData, card, event.x, event.y)

                        contentItem: Item {
                            anchors.fill: parent
                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 16
                                spacing: 4
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    StyledText {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        textFormat: Text.PlainText
                                        text: card.modelData.name
                                        font.family: FileManagerStyle.fontTitle
                                        font.pixelSize: 20
                                        font.weight: Font.Bold
                                        color: FileManagerStyle.colOnSurface
                                    }
                                    Rectangle {
                                        visible: (card.modelData.changes ?? 0) > 0
                                        implicitWidth: count.implicitWidth + 18
                                        implicitHeight: 24
                                        radius: 12
                                        color: (card.modelData.conflicts ?? 0) > 0 ? Git.colRemovedContainer : FileManagerStyle.colPrimaryContainer
                                        StyledText {
                                            id: count
                                            anchors.centerIn: parent
                                            text: (card.modelData.conflicts ?? 0) > 0 ? Translation.tr("Conflicts") : Git.changesText(card.modelData.changes ?? 0)
                                            font.pixelSize: 11
                                            font.weight: Font.Bold
                                            color: (card.modelData.conflicts ?? 0) > 0 ? Git.colOnRemovedContainer : FileManagerStyle.colOnPrimaryContainer
                                        }
                                    }
                                    GitIconButton {
                                        visible: card.missing
                                        symbol: "close"
                                        tip: Translation.tr("Stop tracking")
                                        onClicked: Git.untrack(root.store, card.modelData.path)
                                    }
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: card.modelData.pending ? Translation.tr("Reading…")
                                        : card.missing ? (card.modelData.error || Translation.tr("Not found"))
                                        : [Git.branchText(card.modelData), Git.syncText(card.modelData),
                                           (card.modelData.changes ?? 0) === 0 ? Translation.tr("clean") : ""].filter(s => s.length > 0).join("  ·  ")
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: card.missing ? Git.colRemoved : FileManagerStyle.colPrimary
                                }
                                Item { Layout.fillHeight: true }
                                StyledText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: card.missing ? card.modelData.path : (card.modelData.last?.subject ?? (card.modelData.pending ? "" : Translation.tr("No commits yet")))
                                    font.pixelSize: 13
                                    color: FileManagerStyle.colOnSurface
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: card.modelData.last ? `${card.modelData.last.author} · ${Fmt.fmtAgo(card.modelData.last.time * 1000, Translation.tr)}` : " "
                                    font.pixelSize: 11
                                    color: FileManagerStyle.colSubtext
                                }
                            }
                        }
                    }
                }
            }

            M3EEmptyState {
                Layout.fillWidth: true
                Layout.topMargin: 24
                visible: root.tracked.length === 0 && root.scanned && root.found.length === 0
                icon: "account_tree"
                title: Translation.tr("No repositories found")
                subtitle: Translation.tr("Right-click any directory and choose Git to track or create one.")
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 6
                visible: root.untracked.length > 0 || (root.scanning && root.tracked.length === 0)
                spacing: 12
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: root.scanning ? Translation.tr("Searching…") : Translation.tr("On this computer")
                    font.pixelSize: 15
                    font.weight: Font.Bold
                    color: FileManagerStyle.colOnSurface
                }
                FmButton {
                    visible: root.untracked.length > 1
                    text: Translation.tr("Track all %1").arg(root.untracked.length)
                    kind: "tonal"
                    onClicked: Git.trackAll(root.store, root.untracked.map(r => r.path))
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                visible: root.untracked.length > 0
                spacing: 2
                Repeater {
                    model: root.untracked
                    delegate: GitRow {
                        id: row
                        required property var modelData
                        Layout.fillWidth: true
                        symbol: "folder"
                        title: modelData.name
                        detail: modelData.path.startsWith(root.store.homePath) ? "~" + modelData.path.slice(root.store.homePath.length) : modelData.path
                        onClicked: Git.show(root.store, modelData.path, root.paneIndex)
                        FmButton {
                            text: Translation.tr("Track")
                            kind: "text"
                            onClicked: Git.track(root.store, row.modelData.path)
                        }
                    }
                }
            }
        }
    }
}
