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

/// Pull requests and workflow runs, read through `gh`
Item {
    id: root

    required property var view     // RepoView

    readonly property string repo: root.view.repoRoot
    property var remote: null   // not "data": that is Item's list of children
    property string error: ""
    property string errorKind: ""
    property bool loading: false

    function load(refresh: bool): void {
        if (root.loading)
            return;
        root.loading = true;
        Git.request("github", { repo: root.repo, refresh: refresh }, result => {
            if (!root)
                return;
            root.loading = false;
            if (result.ok) {
                root.remote = result;
                root.error = "";
                root.errorKind = "";
            } else {
                root.error = result.error;
                root.errorKind = result.kind;
            }
        });
    }

    function ago(iso: string): string {
        const t = Date.parse(iso);
        return isNaN(t) ? "" : Fmt.fmtAgo(t, Translation.tr);
    }

    function checkLabel(state: string): string {
        return state === "passing" ? Translation.tr("Checks passing") : state === "failing" ? Translation.tr("Checks failing")
            : state === "running" ? Translation.tr("Checks running") : "";
    }

    function checkIcon(state: string): string {
        return state === "passing" ? "check_circle" : state === "failing" ? "cancel" : state === "running" ? "pending" : "radio_button_unchecked";
    }

    function checkColor(state: string): color {
        return state === "failing" ? Git.colRemoved : state === "passing" ? Git.colAdded : FileManagerStyle.colSubtext;
    }

    readonly property var rows: {
        if (!root.remote)
            return [];
        const out = [{ header: Translation.tr("Open pull requests") }];
        for (const p of root.remote.pulls)
            out.push({ url: p.url, state: p.checks, symbol: "merge", title: `#${p.number}  ${p.title}`,
                       detail: [p.draft ? Translation.tr("Draft") : "", root.checkLabel(p.checks), p.branch, p.author, root.ago(p.updated)] });
        if (root.remote.pulls.length === 0)
            out.push({ note: Translation.tr("None") });
        out.push({ header: Translation.tr("Recent workflow runs") });
        for (const r of root.remote.runs)
            out.push({ url: r.url, state: r.state, symbol: root.checkIcon(r.state), title: r.title,
                       detail: [root.checkLabel(r.state), r.workflow, r.branch, root.ago(r.updated)] });
        if (root.remote.runs.length === 0)
            out.push({ note: Translation.tr("None") });
        return out;
    }

    Component.onCompleted: root.load(false)

    M3EEmptyState {
        anchors.centerIn: parent
        width: parent.width
        visible: root.remote === null
        icon: root.loading ? "hourglass_top" : "cloud_off"
        title: root.loading ? Translation.tr("Asking GitHub…")
            : root.errorKind === "auth" ? Translation.tr("Sign in to GitHub")
            : root.errorKind === "missing" ? Translation.tr("GitHub CLI is not installed") : Translation.tr("GitHub did not answer")
        subtitle: root.loading ? "" : root.errorKind === "auth" ? Translation.tr("Run “gh auth login” in a terminal, then try again.") : root.error
        actionLabel: root.loading ? "" : Translation.tr("Try again")
        onActionTriggered: root.load(true)
    }

    ColumnLayout {
        anchors.fill: parent
        visible: root.remote !== null
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                StyledText {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: root.remote?.description ?? ""
                    font.pixelSize: 13
                    color: FileManagerStyle.colOnSurface
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: root.remote ? [root.remote.slug, Translation.tr(root.remote.visibility === "private" ? "Private" : "Public"),
                                       Translation.tr("Stars: %1").arg(root.remote.stars), Translation.tr("Forks: %1").arg(root.remote.forks),
                                       root.error.length > 0 ? root.error : ""].filter(s => s.length > 0).join("  ·  ") : ""
                    font.pixelSize: 12
                    color: FileManagerStyle.colSubtext
                }
            }
            GitIconButton {
                symbol: "refresh"
                tip: Translation.tr("Refresh")
                enabled: !root.loading
                opacity: root.loading ? 0.4 : 1
                onClicked: root.load(true)
            }
            FmButton {
                text: Translation.tr("Open on GitHub")
                icon: "open_in_new"
                kind: "tonal"
                onClicked: Git.openUrl(root.remote?.url ?? "")
            }
        }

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

            delegate: Loader {
                id: entry
                required property var modelData
                width: list.width
                sourceComponent: modelData.url !== undefined ? link : label

                Component {
                    id: label
                    StyledText {
                        leftPadding: 12
                        rightPadding: 12
                        topPadding: 8
                        bottomPadding: 2
                        text: entry.modelData.header ?? entry.modelData.note
                        font.pixelSize: 12
                        font.weight: entry.modelData.header ? Font.Bold : Font.Normal
                        color: FileManagerStyle.colSubtext
                    }
                }

                Component {
                    id: link
                    GitRow {
                        symbol: entry.modelData.symbol
                        symbolColor: root.checkColor(entry.modelData.state)
                        title: entry.modelData.title
                        detail: entry.modelData.detail.filter(s => s.length > 0).join("  ·  ")
                        onClicked: Git.openUrl(entry.modelData.url)
                    }
                }
            }
        }
    }
}
