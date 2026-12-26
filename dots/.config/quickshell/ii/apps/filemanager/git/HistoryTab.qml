pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.fileManager
import ".."
import "../FileManagerFormat.js" as Fmt

/// Commits, newest first, and what each one changed
Item {
    id: root

    required property var view     // RepoView

    readonly property string repo: root.view.repoRoot
    readonly property string path: root.view.filePath
    readonly property bool wide: root.width >= 620

    property var commits: []
    property bool more: false
    property bool loading: false
    property int _token: 0
    property var selected: null
    property var detail: null
    property int _detailToken: 0

    /// The first page again, or the next one added below
    function load(append: bool): void {
        const token = ++root._token;
        root.loading = true;
        const args = { repo: root.repo, limit: 60, skip: append ? root.commits.length : 0 };
        if (root.path.length > 0)
            args.path = root.path;
        Git.request("log", args, result => {
            if (!root || token !== root._token)
                return;
            root.loading = false;
            if (!result.ok) {
                FileOps.notify(result.error, "error", false);
                return;
            }
            const kept = list.contentY - list.originY;
            root.commits = append ? root.commits.concat(result.commits) : result.commits;
            root.more = result.more;
            // A longer list is a new model, which would jump back to the top
            if (append)
                Qt.callLater(() => {
                    if (root)
                        list.contentY = list.originY + kept;
                });
            if (!root.selected && root.wide && root.commits.length > 0)
                root.select(root.commits[0]);
        });
    }

    function select(commit: var): void {
        root.selected = commit;
        root.detail = null;
        const token = ++root._detailToken;
        if (!commit)
            return;
        Git.request("show", { repo: root.repo, commit: commit.hash }, result => {
            if (!root || token !== root._detailToken)
                return;
            root.detail = result.ok ? result : { body: result.error, lines: [] };
        });
    }

    Component.onCompleted: root.load(false)
    onPathChanged: {
        root.selected = null;
        root.commits = [];
        root.load(false);
    }
    // A commit, pull or switch moves HEAD; a plain re-read leaves the list alone
    readonly property string headKey: `${root.view.info?.head}|${root.view.info?.branch}|${root.view.info?.ahead}`
    onHeadKeyChanged: if (root.commits.length > 0) root.load(false)

    M3EEmptyState {
        anchors.centerIn: parent
        width: parent.width
        visible: root.commits.length === 0 && !root.loading
        icon: "history"
        title: Translation.tr("No commits yet")
    }

    RowLayout {
        anchors.fill: parent
        spacing: 12

        ColumnLayout {
            Layout.fillWidth: !root.wide
            Layout.fillHeight: true
            Layout.preferredWidth: root.wide ? Math.min(400, root.width * 0.44) : root.width
            Layout.maximumWidth: root.wide ? Math.min(400, root.width * 0.44) : root.width
            visible: root.wide || root.selected === null
            spacing: 8

            M3EChip {
                visible: root.path.length > 0
                Layout.maximumWidth: parent.width
                label: Translation.tr("Only %1").arg(root.path.split("/").pop())
                symbol: "close"
                onClicked: root.view.filePath = ""
            }

            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 2
                boundsBehavior: Flickable.StopAtBounds
                model: root.commits
                WheelScroll {}
                ScrollBar.vertical: StyledScrollBar {}

                delegate: GitRow {
                    id: row
                    required property var modelData
                    width: list.width
                    symbol: modelData.merge ? "merge" : "commit"
                    symbolColor: modelData.unpushed ? FileManagerStyle.colPrimary : FileManagerStyle.colOnSurfaceVariant
                    title: modelData.subject
                    detail: [modelData.unpushed ? Translation.tr("Not pushed") : "", modelData.author,
                             Fmt.fmtAgo(modelData.time * 1000, Translation.tr), modelData.short,
                             modelData.refs.join(", ")].filter(s => s.length > 0).join("  ·  ")
                    selected: root.selected?.hash === modelData.hash
                    onClicked: root.select(modelData)
                }

                footer: Item {
                    width: list.width
                    height: root.more ? 52 : 0
                    FmButton {
                        anchors.centerIn: parent
                        visible: root.more
                        text: root.loading ? Translation.tr("Loading…") : Translation.tr("Show older commits")
                        kind: "tonal"
                        enabled2: !root.loading
                        onClicked: {
                            root.load(true);
                        }
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.commits.length > 0 && (root.wide || root.selected !== null)
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                visible: root.selected !== null
                spacing: 6
                GitIconButton {
                    visible: !root.wide
                    symbol: Translation.isRtl ? "arrow_forward" : "arrow_back"
                    tip: Translation.tr("Back to the commits")
                    onClicked: root.select(null)
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    StyledText {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        maximumLineCount: 6
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: root.detail?.body ?? root.selected?.subject ?? ""
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: FileManagerStyle.colOnSurface
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: root.selected ? `${root.selected.author} · ${Fmt.fmtDate(root.selected.time * 1000, Translation.formatDate)} · ${root.selected.short}` : ""
                        font.pixelSize: 11
                        color: FileManagerStyle.colSubtext
                    }
                }
                GitIconButton {
                    symbol: "content_copy"
                    tip: Translation.tr("Copy the commit hash")
                    onClicked: {
                        Quickshell.clipboardText = root.selected.hash;
                        FileOps.notify(Translation.tr("Copied"), "content_copy", false);
                    }
                }
            }

            DiffView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                lines: root.detail?.lines ?? []
                truncated: root.detail?.truncated === true
                loading: root.selected !== null && root.detail === null
                emptyText: root.selected === null ? Translation.tr("Choose a commit to see its changes") : Translation.tr("No text changes to show")
            }
        }
    }
}
