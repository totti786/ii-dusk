pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import "DownloadsFormat.js" as Fmt

/**
 * The Downloads app inside its window, built from the clock app's parts so it reads as
 * one of the family: top bar, rail on the left (Settings at its foot) and the page.
 */
FocusScope {
    id: root

    signal closeRequested()

    readonly property bool compact: root.width < ClockStyle.compactMax
    readonly property bool canExpandRail: root.width >= ClockStyle.railExpandMin
    property bool railExpanded: true
    readonly property bool railOpen: root.canExpandRail && root.railExpanded
    readonly property real railWidth: root.railOpen ? ClockStyle.railExpandedWidth : ClockStyle.railCollapsedWidth
    readonly property real pageLayoutWidth: Math.max(0, root.width - ClockStyle.paneGap * 2
        - (root.compact ? 0 : root.railWidth + ClockStyle.paneGap))

    readonly property var tabs: [
        { id: "all", icon: "apps", label: Translation.tr("All") },
        { id: "active", icon: "downloading", label: Translation.tr("Downloading") },
        { id: "videos", icon: "movie", label: Translation.tr("Videos") },
        { id: "shows", icon: "live_tv", label: Translation.tr("Movies and TV") },
        { id: "music", icon: "music_note", label: Translation.tr("Music") },
        { id: "files", icon: "draft", label: Translation.tr("Files") }
    ]
    readonly property var tabIds: root.tabs.map(tab => tab.id)
    // The tabs of the earlier layout, still what the IPC and old callers may ask for
    readonly property var oldTabs: ({ download: "all", queue: "active", history: "all" })
    readonly property var badges: ({
        active: DownloadsService.activeJobs.length > 0 ? String(DownloadsService.activeJobs.length) : ""
    })
    readonly property string summary: {
        const active = DownloadsService.activeJobs;
        if (active.length > 0) {
            const speed = active.reduce((sum, j) => sum + (j.speed ?? 0), 0);
            return [Translation.tr("%1 in progress").arg(active.length), speed > 0 ? `${Fmt.bytes(speed)}/s` : ""].filter(s => s).join(" · ");
        }
        const done = DownloadsService.finishedJobs.filter(j => j.status === "done");
        const size = Fmt.bytes(done.reduce((sum, j) => sum + (j.size ?? 0), 0));
        return [Translation.tr("%1 downloaded").arg(done.length), size].filter(s => s).join(" · ");
    }

    property string currentTab: "all"
    property bool settingsOpen: false
    readonly property bool shown: root.Window.window?.visible ?? true

    function selectTab(tabId: string): void {
        const id = root.oldTabs[tabId] ?? tabId;
        if (!root.tabIds.includes(id))
            return;
        root.settingsOpen = false;
        root.currentTab = id;
    }

    function consumePendingTab(): void {
        const pending = GlobalStates.downloadsPendingTab;
        GlobalStates.downloadsPendingTab = "";
        root.selectTab(pending);
    }

    Component.onCompleted: {
        root.consumePendingTab();
        DownloadsService.loadSettings();
    }

    onShownChanged: {
        if (root.shown) {
            root.consumePendingTab();
            DownloadsService.loadSettings();
            Qt.callLater(() => root.forceActiveFocus());
        } else {
            root.settingsOpen = false;
        }
    }

    Connections {
        target: GlobalStates
        function onDownloadsPendingTabChanged() {
            if (GlobalStates.downloadsPendingTab.length > 0)
                root.consumePendingTab();
        }
    }

    // A field that held the keys is destroyed or hidden on close; take them back
    Connections {
        target: root.Window.window
        function onActiveFocusItemChanged() {
            if (root.Window.window && !root.Window.window.activeFocusItem)
                Qt.callLater(() => root.forceActiveFocus());
        }
    }

    Keys.onPressed: event => {
        const ctrl = event.modifiers & Qt.ControlModifier;
        if (ctrl && event.key >= Qt.Key_1 && event.key < Qt.Key_1 + root.tabIds.length) {
            root.selectTab(root.tabIds[event.key - Qt.Key_1]);
            event.accepted = true;
        } else if (ctrl && (event.key === Qt.Key_W || event.key === Qt.Key_Q)) {
            root.closeRequested();
            event.accepted = true;
        } else if (ctrl && event.key === Qt.Key_Comma) {
            root.settingsOpen = !root.settingsOpen;
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.settingsOpen) {
            root.settingsOpen = false;
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && page.openGroup !== "") {
            page.openGroup = "";
            event.accepted = true;
        } else if (ctrl && event.key === Qt.Key_V && !root.settingsOpen) {
            page.paste();
            event.accepted = true;
        } else if (ctrl && event.key === Qt.Key_F && !root.settingsOpen) {
            page.focusSearch();
            event.accepted = true;
        }
    }

    Rectangle {
        anchors.fill: parent
        color: ClockStyle.colBackground
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: ClockStyle.paneGap
        spacing: ClockStyle.gapTiny

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            ClockRail {
                Layout.fillHeight: true
                Layout.preferredWidth: root.railWidth
                Layout.rightMargin: ClockStyle.paneGap
                brandTitle: Translation.tr("Downloads")
                brandSymbol: "download"
                canToggle: root.canExpandRail
                onToggleRequested: root.railExpanded = !root.railExpanded
                visible: !root.compact
                tabs: root.tabs
                currentTab: root.currentTab
                expanded: root.railOpen
                settingsOpen: root.settingsOpen
                settingsTooltip: Translation.tr("Download settings")
                badges: root.badges
                onSelected: tabId => root.selectTab(tabId)
                onSettingsRequested: root.settingsOpen = !root.settingsOpen

                Behavior on Layout.preferredWidth {
                    enabled: !ClockStyle.reducedMotion
                    animation: ClockStyle.motionFast.numberAnimation.createObject(this)
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: ClockStyle.paneGap

                ClockTopBar {
                    Layout.fillWidth: true
                    title: root.settingsOpen ? Translation.tr("Download settings")
                        : (root.tabs.find(tab => tab.id === root.currentTab)?.label ?? "")
                    subtitle: root.settingsOpen ? "" : root.summary
                    showBack: root.settingsOpen
                    onBackRequested: root.settingsOpen = false
                    onCloseRequested: root.closeRequested()
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true

                    LibraryPage {
                        id: page
                        anchors.fill: parent
                        visible: !root.settingsOpen
                        compact: root.compact
                        filter: root.currentTab
                    }

                    Loader {
                        anchors.fill: parent
                        active: root.settingsOpen
                        visible: active
                        sourceComponent: DownloadsSettingsPage {
                            compact: root.compact
                            layoutWidth: root.pageLayoutWidth
                        }
                    }
                }

                ClockNavigation {
                    Layout.fillWidth: true
                    visible: root.compact && root.tabs.length > 1
                    tabs: root.tabs
                    currentTab: root.currentTab
                    onSelected: tabId => root.selectTab(tabId)
                }
            }
        }
    }
}
