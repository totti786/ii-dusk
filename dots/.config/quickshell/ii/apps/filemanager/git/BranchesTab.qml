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

/// Local branches, and the remote ones that have no local copy
Item {
    id: root

    required property var view     // RepoView

    readonly property string repo: root.view.repoRoot
    property var local: []
    property var remote: []
    property int _token: 0

    readonly property var rows: {
        const out = [];
        if (root.local.length > 0)
            out.push({ header: Translation.tr("On this computer") });
        for (const b of root.local)
            out.push({ branch: b, remote: false });
        if (root.remote.length > 0)
            out.push({ header: Translation.tr("Only on the remote") });
        for (const b of root.remote)
            out.push({ branch: b, remote: true });
        return out;
    }

    function load(): void {
        const token = ++root._token;
        Git.request("branches", { repo: root.repo }, result => {
            if (!root || token !== root._token || !result.ok)
                return;
            root.local = result.local;
            root.remote = result.remote;
        });
    }

    Component.onCompleted: root.load()
    Connections {
        target: root.view
        function onRevisionChanged() { root.load(); }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 8

        FmButton {
            visible: !(root.view.info?.unborn ?? false)
            text: Translation.tr("New branch")
            icon: "add"
            kind: "tonal"
            enabled2: root.view.busy.length === 0
            onClicked: Git.newBranchPrompt(root.repo, Git.branchText(root.view.info))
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
                sourceComponent: modelData.header !== undefined ? header : branch

                Component {
                    id: header
                    StyledText {
                        leftPadding: 12
                        rightPadding: 12
                        topPadding: 8
                        bottomPadding: 2
                        text: entry.modelData.header
                        font.pixelSize: 12
                        font.weight: Font.Bold
                        color: FileManagerStyle.colSubtext
                    }
                }

                Component {
                    id: branch
                    GitRow {
                        id: row
                        readonly property var b: entry.modelData.branch
                        symbol: b.current ? "check_circle" : entry.modelData.remote ? "cloud" : "account_tree"
                        symbolColor: b.current ? FileManagerStyle.colPrimary : FileManagerStyle.colOnSurfaceVariant
                        title: b.name
                        detail: [b.current ? Translation.tr("Current") : "", Git.syncText(b),
                                 b.gone ? Translation.tr("Remote branch deleted") : "",
                                 Fmt.fmtAgo(b.time * 1000, Translation.tr), b.subject].filter(s => s.length > 0).join("  ·  ")
                        selected: b.current
                        FmButton {
                            visible: !row.b.current
                            text: entry.modelData.remote ? Translation.tr("Check out") : Translation.tr("Switch")
                            enabled2: root.view.busy.length === 0
                            onClicked: Git.switchBranch(root.repo, row.b.name, entry.modelData.remote, root.view.changes)
                        }
                        GitIconButton {
                            visible: !row.b.current && !entry.modelData.remote
                            symbol: "delete"
                            tip: Translation.tr("Delete branch")
                            onClicked: Git.confirmDeleteBranch(root.repo, row.b.name)
                        }
                    }
                }
            }
        }
    }
}
