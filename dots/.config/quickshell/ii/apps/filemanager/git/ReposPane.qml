pragma ComponentBehavior: Bound

import QtQuick
import ".."

/// The Repositories page of a pane: the overview, or one repository
Item {
    id: root

    required property var store
    required property var ui
    property int paneIndex: 0

    readonly property string repo: String(root.store?.repoSel ?? "")

    Loader {
        anchors.fill: parent
        sourceComponent: root.repo.length > 0 ? repoPage : overview
    }

    Component {
        id: overview
        ReposOverview {
            store: root.store
            ui: root.ui
            paneIndex: root.paneIndex
        }
    }

    Component {
        id: repoPage
        RepoView {
            store: root.store
            ui: root.ui
            paneIndex: root.paneIndex
            repo: root.repo
        }
    }
}
