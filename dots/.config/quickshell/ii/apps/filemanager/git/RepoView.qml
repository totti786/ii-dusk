pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.fileManager
import ".."

/// One repository: its state, the remote actions, and its changes, history, branches and GitHub
Item {
    id: root

    required property var store
    required property var ui
    required property string repo
    property int paneIndex: 0

    property var info: null
    property string error: ""
    property string tab: "changes"
    property string filePath: ""       // the file a tab was opened for
    property int revision: 0           // bumped whenever the repository was read again
    property int _token: 0

    readonly property string busy: Git.busy[root.info?.root ?? root.repo] ?? ""
    readonly property string repoRoot: root.info?.root ?? ""
    readonly property int changes: (root.info?.staged?.length ?? 0) + (root.info?.unstaged?.length ?? 0) + (root.info?.conflicts?.length ?? 0)

    function refresh(): void {
        const token = ++root._token;
        const repo = root.repo;
        Git.request("repo", { repo: repo }, result => {
            if (!root || token !== root._token)
                return;
            if (result.ok) {
                root.info = result;
                root.error = "";
                root.revision++;
            } else {
                root.info = null;
                root.error = result.error;
            }
        });
    }

    function takeIntent(): void {
        const intent = Git.intent;
        if (!intent || intent.repo !== root.repo)
            return;
        Git.intent = null;
        root.filePath = intent.path ?? "";
        root.tab = intent.tab;
    }

    function openMenu(anchor: Item): void {
        const at = anchor.mapToItem(root.ui, 0, anchor.height + 4);
        const items = [
            { text: Translation.tr("Open directory"), icon: "folder_open", run: () => root.store.navigate(root.repo, root.paneIndex) },
            { text: Translation.tr("Open in terminal"), icon: "terminal", run: () => FileOps.openTerminal(root.repo) }
        ];
        if (String(root.info?.github ?? "").length > 0)
            items.push({ text: Translation.tr("Open on GitHub"), icon: "open_in_new", run: () => Git.openUrl("https://github.com/" + root.info.github) });
        items.push({ separator: true });
        items.push({ text: Translation.tr("Refresh"), icon: "refresh", run: () => root.refresh() });
        items.push(Git.isTracked(root.store, root.repo)
            ? { text: Translation.tr("Stop tracking"), icon: "bookmark_remove", run: () => Git.untrack(root.store, root.repo) }
            : { text: Translation.tr("Track repository"), icon: "bookmark_add", run: () => Git.track(root.store, root.repo) });
        root.ui.popup(items, at.x, at.y);
    }

    onRepoChanged: {
        root.info = null;
        root.error = "";
        root.tab = "changes";
        root.filePath = "";
        root.takeIntent();
        root.refresh();
    }
    Component.onCompleted: {
        root.takeIntent();
        root.refresh();
    }
    readonly property bool windowActive: Window.active
    onWindowActiveChanged: if (root.windowActive) root.refresh()
    Connections {
        target: Git
        function onChanged(repo) {
            if (repo === root.repo || repo === root.repoRoot)
                root.refresh();
        }
        function onIntentChanged() { root.takeIntent(); }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 18
        spacing: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            GitIconButton {
                symbol: Translation.isRtl ? "arrow_forward" : "arrow_back"
                tip: Translation.tr("All repositories")
                onClicked: Git.show(root.store, "", root.paneIndex)
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: root.info?.name ?? root.repo.split("/").pop()
                    font.family: FileManagerStyle.fontTitle
                    font.pixelSize: 28
                    font.weight: Font.Bold
                    color: FileManagerStyle.colOnSurface
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                    text: root.repo.startsWith(root.store.homePath) ? "~" + root.repo.slice(root.store.homePath.length) : root.repo
                    font.pixelSize: 12
                    color: FileManagerStyle.colSubtext
                }
            }
            FmButton {
                visible: root.info !== null && !Git.isTracked(root.store, root.repo)
                text: Translation.tr("Track")
                icon: "bookmark_add"
                kind: "tonal"
                onClicked: Git.track(root.store, root.repo)
            }
            GitIconButton {
                id: moreButton
                symbol: "more_vert"
                tip: Translation.tr("More")
                onClicked: root.openMenu(moreButton)
            }
        }

        Flow {
            Layout.fillWidth: true
            visible: root.info !== null
            spacing: 8

            FmButton {
                text: Git.branchText(root.info) || Translation.tr("No branch")
                icon: "account_tree"
                kind: "tonal"
                onClicked: root.tab = "branches"
            }
            FmButton {
                visible: (root.info?.remotes?.length ?? 0) > 0
                text: Translation.tr("Fetch")
                icon: "sync"
                kind: "tonal"
                enabled2: root.busy.length === 0
                onClicked: Git.fetch(root.repoRoot)
            }
            FmButton {
                visible: String(root.info?.upstream ?? "").length > 0
                text: (root.info?.behind ?? 0) > 0 ? Translation.tr("Pull %1").arg(root.info.behind) : Translation.tr("Pull")
                icon: "download"
                kind: (root.info?.behind ?? 0) > 0 ? "filled" : "tonal"
                enabled2: root.busy.length === 0
                onClicked: Git.pull(root.repoRoot)
            }
            FmButton {
                readonly property bool publish: String(root.info?.upstream ?? "").length === 0
                visible: (root.info?.remotes?.length ?? 0) > 0 && !(root.info?.detached ?? false) && !(root.info?.unborn ?? false)
                text: publish ? Translation.tr("Publish branch") : (root.info?.ahead ?? 0) > 0 ? Translation.tr("Push %1").arg(root.info.ahead) : Translation.tr("Push")
                icon: "upload"
                kind: (root.info?.ahead ?? 0) > 0 ? "filled" : "tonal"
                enabled2: root.busy.length === 0
                onClicked: Git.push(root.repoRoot)
            }
            FmButton {
                visible: root.changes > 0 && !(root.info?.unborn ?? false)
                text: Translation.tr("Stash")
                icon: "inventory_2"
                enabled2: root.busy.length === 0
                onClicked: Git.stash(root.repoRoot)
            }
            FmButton {
                visible: (root.info?.stashes?.length ?? 0) > 0
                text: Translation.tr("Restore stash (%1)").arg(root.info?.stashes?.length ?? 0)
                icon: "unarchive"
                enabled2: root.busy.length === 0
                onClicked: Git.stashPop(root.repoRoot)
            }
            StyledText {
                visible: root.busy.length > 0
                height: 40
                verticalAlignment: Text.AlignVCenter
                text: root.busy
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: FileManagerStyle.colPrimary
            }
        }

        Rectangle {
            Layout.fillWidth: true
            visible: String(root.info?.operation ?? "").length > 0
            implicitHeight: operationRow.implicitHeight + 16
            radius: 18
            color: Git.colRemovedContainer
            RowLayout {
                id: operationRow
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 8
                spacing: 10
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: Translation.tr("A %1 is in progress. Finish or abort it in a terminal.").arg(root.info?.operation ?? "")
                    font.pixelSize: 13
                    color: Git.colOnRemovedContainer
                }
                FmButton {
                    text: Translation.tr("Open terminal")
                    kind: "filled"
                    onClicked: FileOps.openTerminal(root.repo)
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            visible: root.info !== null
            spacing: 8
            Repeater {
                model: [
                    { id: "changes", label: Translation.tr("Changes"), icon: "difference" },
                    { id: "history", label: Translation.tr("History"), icon: "history" },
                    { id: "branches", label: Translation.tr("Branches"), icon: "account_tree" }
                ].concat(String(root.info?.github ?? "").length > 0 ? [{ id: "github", label: "GitHub", icon: "merge" }] : [])
                delegate: M3EChip {
                    required property var modelData
                    label: modelData.label
                    symbol: modelData.icon
                    trailingCount: modelData.id === "changes" && root.changes > 0 ? String(root.changes) : ""
                    selected: root.tab === modelData.id
                    onClicked: {
                        root.filePath = "";
                        root.tab = modelData.id;
                    }
                }
            }
        }

        Loader {
            Layout.fillWidth: true
            Layout.fillHeight: true
            active: root.info !== null
            sourceComponent: root.tab === "history" ? historyTab : root.tab === "branches" ? branchesTab
                : root.tab === "github" ? githubTab : changesTab
        }

        M3EEmptyState {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.info === null
            icon: root.error.length > 0 ? "error" : "hourglass_top"
            title: root.error.length > 0 ? Translation.tr("Cannot read this repository") : Translation.tr("Reading…")
            subtitle: root.error
        }
    }

    Component {
        id: changesTab
        ChangesTab { view: root }
    }
    Component {
        id: historyTab
        HistoryTab { view: root }
    }
    Component {
        id: branchesTab
        BranchesTab { view: root }
    }
    Component {
        id: githubTab
        GithubTab { view: root }
    }
}
