pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.fileManager
import ".."

/// Staged and unstaged files, their patches, and the commit box
Item {
    id: root

    required property var view     // RepoView

    readonly property var info: root.view.info
    readonly property string repo: root.view.repoRoot
    readonly property bool wide: root.width >= 620
    readonly property int stagedCount: root.info?.staged?.length ?? 0

    property var selected: null    // { path, staged, untracked }
    property var diffLines: []
    property bool diffTruncated: false
    property bool diffBinary: false
    property bool diffLoading: false
    property int _diffToken: 0
    property bool amend: false

    readonly property var rows: {
        const out = [];
        const add = (key, title, files, staged) => {
            if (files.length === 0)
                return;
            out.push({ header: key, title: title, count: files.length });
            for (const f of files)
                out.push({ file: f, section: key, staged: staged });
        };
        add("conflicts", Translation.tr("Conflicts"), root.info?.conflicts ?? [], false);
        add("staged", Translation.tr("Staged"), root.info?.staged ?? [], true);
        add("unstaged", Translation.tr("Not staged"), root.info?.unstaged ?? [], false);
        return out;
    }

    function stateOf(file: var, staged: bool): string {
        const s = file.status;
        return s === "U" ? "conflict" : s === "?" ? "untracked" : s === "D" ? "deleted" : s === "A" && staged ? "untracked" : staged ? "staged" : "modified";
    }

    function select(row: var): void {
        root.selected = row ? { path: row.file.path, staged: row.staged, untracked: row.file.status === "?" } : null;
        root.diffLines = [];
        root.loadDiff();
    }

    function loadDiff(): void {
        const token = ++root._diffToken;
        const sel = root.selected;
        if (!sel) {
            root.diffLines = [];
            root.diffLoading = false;
            return;
        }
        root.diffLoading = true;
        Git.request("diff", { repo: root.repo, path: sel.path, staged: sel.staged, untracked: sel.untracked }, result => {
            if (!root || token !== root._diffToken)
                return;
            root.diffLoading = false;
            root.diffBinary = result.binary === true;
            root.diffTruncated = result.truncated === true;
            root.diffLines = result.ok ? result.lines : [result.error];
        });
    }

    // After the repository was read again: keep the file chosen, even if it changed sections
    function follow(): void {
        const wanted = root.view.filePath;
        const files = root.rows.filter(r => r.file !== undefined);
        let next = null;
        if (root.selected)
            next = files.find(r => r.file.path === root.selected.path && r.staged === root.selected.staged)
                ?? files.find(r => r.file.path === root.selected.path);
        else if (wanted.length > 0)
            next = files.find(r => r.file.path === wanted || r.file.path.startsWith(wanted + "/"));
        // Beside the list there is room to show something straight away
        if (!next && root.wide)
            next = files[0];
        root.selected = next ? { path: next.file.path, staged: next.staged, untracked: next.file.status === "?" } : null;
        root.loadDiff();
    }

    function commit(): void {
        if (!commitButton.enabled2)
            return;
        const message = field.text;
        const amend = root.amend;
        const repo = root.repo;
        Git.action(repo, "commit", { message: message, amend: amend },
            { busy: Translation.tr("Committing…"), ok: amend ? Translation.tr("Commit amended") : Translation.tr("Committed") }, result => {
                if (!result.ok)
                    return;
                const next = Object.assign({}, Git.drafts);
                delete next[repo];
                Git.drafts = next;
                if (root) {
                    root.amend = false;
                    field.text = "";
                }
            });
    }

    function setAmend(on: bool): void {
        root.amend = on;
        if (on && field.text.trim().length === 0 && (root.info?.head ?? "").length > 0) {
            Git.request("show", { repo: root.repo, commit: root.info.head }, result => {
                if (root && root.amend && result.ok && field.text.trim().length === 0)
                    field.text = result.body;
            });
        }
    }

    Component.onCompleted: root.follow()
    // The width is not known yet when the tab is created
    onWideChanged: if (root.wide && root.selected === null) root.follow()
    Connections {
        target: root.view
        function onRevisionChanged() { root.follow(); }
        function onFilePathChanged() {
            if (root.view.filePath.length > 0) {
                root.selected = null;
                root.follow();
            }
        }
    }

    M3EEmptyState {
        anchors.centerIn: parent
        width: parent.width
        visible: root.rows.length === 0 && !root.amend
        icon: "task_alt"
        title: Translation.tr("No changes")
        subtitle: (root.info?.unborn ?? false) ? Translation.tr("Add files here to make the first commit.") : Translation.tr("Everything is committed.")
        actionLabel: (root.info?.ahead ?? 0) > 0 ? Translation.tr("Amend last commit") : ""
        onActionTriggered: root.setAmend(true)
    }

    RowLayout {
        anchors.fill: parent
        visible: root.rows.length > 0 || root.amend
        spacing: 12

        ColumnLayout {
            Layout.fillWidth: !root.wide
            Layout.fillHeight: true
            Layout.preferredWidth: root.wide ? Math.min(380, Math.max(300, root.width * 0.42)) : root.width
            Layout.maximumWidth: root.wide ? Math.min(380, Math.max(300, root.width * 0.42)) : root.width
            visible: root.wide || root.selected === null
            spacing: 10

            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 2
                boundsBehavior: Flickable.StopAtBounds
                model: root.rows
                WheelScroll {}
                ScrollBar.vertical: StyledScrollBar {}

                // The model is replaced after every action; the list stays where it was
                property real keptY: 0
                onContentYChanged: if (moving || dragging) keptY = contentY - originY

                delegate: Loader {
                    id: entry
                    required property var modelData
                    width: list.width
                    sourceComponent: modelData.header !== undefined ? header : file

                    Component {
                        id: header
                        RowLayout {
                            spacing: 4
                            StyledText {
                                Layout.fillWidth: true
                                Layout.leftMargin: 12
                                Layout.topMargin: 6
                                Layout.bottomMargin: 2
                                elide: Text.ElideRight
                                text: `${entry.modelData.title} · ${entry.modelData.count}`
                                font.pixelSize: 12
                                font.weight: Font.Bold
                                color: FileManagerStyle.colSubtext
                            }
                            FmButton {
                                implicitHeight: 30
                                visible: entry.modelData.header !== "conflicts"
                                text: entry.modelData.header === "staged" ? Translation.tr("Unstage all") : Translation.tr("Stage all")
                                enabled2: root.view.busy.length === 0
                                onClicked: entry.modelData.header === "staged" ? Git.unstage(root.repo, null) : Git.stage(root.repo, null)
                            }
                        }
                    }

                    Component {
                        id: file
                        GitRow {
                            id: fileRow
                            readonly property var f: entry.modelData.file
                            readonly property bool staged: entry.modelData.staged
                            readonly property int slash: f.path.replace(/\/$/, "").lastIndexOf("/")
                            title: f.path.slice(slash + 1)
                            detail: [slash > 0 ? f.path.slice(0, slash) : "",
                                     f.added >= 0 ? `+${f.added} −${f.removed}` : "",
                                     f.orig ? Translation.tr("renamed from %1").arg(f.orig) : ""].filter(s => s.length > 0).join("  ·  ")
                            selected: root.selected !== null && root.selected.path === f.path && root.selected.staged === staged
                            leading: GitBadge { state_: root.stateOf(fileRow.f, fileRow.staged) }
                            onClicked: root.select(entry.modelData)

                            GitIconButton {
                                visible: !fileRow.staged && entry.modelData.section !== "conflicts"
                                symbol: "undo"
                                tip: Translation.tr("Discard changes")
                                onClicked: Git.confirmDiscard(root.repo, [fileRow.f.path])
                            }
                            GitIconButton {
                                symbol: fileRow.staged ? "remove" : "add"
                                tip: fileRow.staged ? Translation.tr("Unstage")
                                    : entry.modelData.section === "conflicts" ? Translation.tr("Mark as resolved") : Translation.tr("Stage")
                                onClicked: fileRow.staged ? Git.unstage(root.repo, [fileRow.f.path]) : Git.stage(root.repo, [fileRow.f.path])
                            }
                        }
                    }
                }

                onModelChanged: {
                    const y = keptY;
                    Qt.callLater(() => {
                        if (y > 0)
                            list.contentY = list.originY + Math.min(y, Math.max(0, list.contentHeight - list.height));
                    });
                }
            }

            StyledText {
                visible: root.info?.truncated ?? false
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: Translation.tr("Too many files to list them all")
                font.pixelSize: 12
                color: FileManagerStyle.colSubtext
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: Math.max(64, Math.min(150, field.implicitHeight + 20))
                radius: 18
                color: FileManagerStyle.colSurfaceHighest

                Flickable {
                    id: messageFlick
                    anchors.fill: parent
                    anchors.margins: 10
                    clip: true
                    contentWidth: width
                    contentHeight: field.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    TextEdit {
                        id: field
                        width: messageFlick.width
                        height: Math.max(implicitHeight, messageFlick.height)
                        wrapMode: TextEdit.Wrap
                        textFormat: TextEdit.PlainText
                        selectByMouse: true
                        activeFocusOnTab: true
                        color: FileManagerStyle.colOnSurface
                        selectionColor: FileManagerStyle.colPrimaryContainer
                        selectedTextColor: FileManagerStyle.colOnPrimaryContainer
                        font.family: FileManagerStyle.fontMain
                        font.pixelSize: 13
                        Accessible.name: Translation.tr("Commit message")
                        Component.onCompleted: text = Git.drafts[root.repo] ?? ""
                        onTextChanged: {
                            if (text !== (Git.drafts[root.repo] ?? ""))
                                Git.drafts = Object.assign({}, Git.drafts, { [root.repo]: text });
                        }
                        onCursorRectangleChanged: {
                            const r = cursorRectangle;
                            if (r.y < messageFlick.contentY)
                                messageFlick.contentY = r.y;
                            else if (r.y + r.height > messageFlick.contentY + messageFlick.height)
                                messageFlick.contentY = r.y + r.height - messageFlick.height;
                        }
                        Keys.onPressed: event => {
                            if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && (event.modifiers & Qt.ControlModifier)) {
                                root.commit();
                                event.accepted = true;
                            }
                        }

                        StyledText {
                            width: parent.width
                            visible: field.text.length === 0
                            elide: Text.ElideRight
                            text: Translation.tr("Commit message")
                            font.pixelSize: 13
                            color: FileManagerStyle.colSubtext
                        }
                    }
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: (root.info?.identity?.name ?? "").length === 0 || (root.info?.identity?.email ?? "").length === 0
                wrapMode: Text.WordWrap
                text: Translation.tr("Git does not know your name and email yet. Set user.name and user.email to commit.")
                font.pixelSize: 12
                color: Git.colRemoved
            }

            Flow {
                Layout.fillWidth: true
                spacing: 8
                FmButton {
                    id: commitButton
                    text: root.amend ? Translation.tr("Amend") : root.stagedCount > 0 ? Translation.tr("Commit %1").arg(root.stagedCount) : Translation.tr("Commit")
                    icon: "check"
                    kind: "filled"
                    enabled2: root.view.busy.length === 0 && field.text.trim().length > 0
                        && (root.stagedCount > 0 || root.amend) && (root.info?.conflicts?.length ?? 0) === 0
                    onClicked: root.commit()
                }
                // Only a commit nobody else has yet can be rewritten safely
                M3EChip {
                    visible: root.amend || (root.info?.ahead ?? 0) > 0
                    label: Translation.tr("Amend last commit")
                    selected: root.amend
                    onClicked: root.setAmend(!root.amend)
                }
                StyledText {
                    visible: root.stagedCount === 0 && !root.amend
                    height: 40
                    verticalAlignment: Text.AlignVCenter
                    text: Translation.tr("Stage files to commit them")
                    font.pixelSize: 12
                    color: FileManagerStyle.colSubtext
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.wide || root.selected !== null
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                visible: !root.wide
                spacing: 6
                GitIconButton {
                    symbol: Translation.isRtl ? "arrow_forward" : "arrow_back"
                    tip: Translation.tr("Back to the files")
                    onClicked: root.select(null)
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                    text: root.selected?.path ?? ""
                    font.pixelSize: 13
                    font.weight: Font.Bold
                    color: FileManagerStyle.colOnSurface
                }
            }

            DiffView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                lines: root.diffLines
                truncated: root.diffTruncated
                loading: root.diffLoading
                emptyText: root.selected === null ? Translation.tr("Choose a file to see its changes")
                    : root.diffBinary ? Translation.tr("This is not a text file") : Translation.tr("No text changes to show")
            }
        }
    }
}
