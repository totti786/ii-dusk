pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * The Packages app inside its window, built from the clock app's parts so it reads as one
 * of the family: top bar, rail on the left and the page. A package's details slide in from
 * the right, questions come up over the page and the running change sits along the bottom.
 * The Programs app hosts it with its own page as the first tab (`programsPage`).
 */
FocusScope {
    id: root

    signal closeRequested()

    property Component programsPage: null
    readonly property bool withPrograms: root.programsPage !== null
    readonly property Item programs: programsLoader.item
    readonly property bool programsShown: root.currentTab === "programs"
    /// Off on a system without pacman: then the Programs tab is all there is.
    property bool pacman: true

    function openProgram(desktopId: string): void {
        if (desktopId.length === 0 || !root.programs)
            return;
        root.selectTab("programs");
        root.programs.openDesktopId(desktopId);
    }

    readonly property bool compact: root.width < ClockStyle.compactMax
    readonly property bool canExpandRail: root.width >= ClockStyle.railExpandMin
    // Collapsed beside the Programs page, which has a rail of its own
    property bool railExpanded: !root.withPrograms
    readonly property bool railOpen: root.canExpandRail && root.railExpanded
    readonly property real railWidth: root.railOpen ? ClockStyle.railExpandedWidth : ClockStyle.railCollapsedWidth
    readonly property bool wideDetail: root.width >= 1100
    readonly property real detailWidth: root.wideDetail ? 400 : Math.min(420, root.width - 48)
    readonly property real pageLayoutWidth: Math.max(0, root.width - ClockStyle.paneGap * 2
        - (root.compact ? 0 : root.railWidth + ClockStyle.paneGap)
        - (detail.open && root.wideDetail ? root.detailWidth + ClockStyle.paneGap : 0))

    readonly property var tabs: {
        const installed = { id: "installed", icon: "inventory_2",
            label: root.withPrograms ? Translation.tr("Packages") : Translation.tr("Installed") };
        const updates = { id: "updates", icon: "system_update_alt", label: Translation.tr("Updates") };
        const rest = [
            { id: "browse", icon: "storefront", label: Translation.tr("Browse") },
            { id: "maintenance", icon: "cleaning_services", label: Translation.tr("Maintenance") }
        ];
        if (!root.withPrograms)
            return [updates, installed].concat(rest);
        const programs = { id: "programs", icon: "apps", label: Translation.tr("Programs") };
        return root.pacman ? [programs, installed, rest[0], updates, rest[1]] : [programs];
    }
    readonly property var tabIds: root.tabs.map(tab => tab.id)
    readonly property var badges: ({
        updates: PackagesService.updateCount > 0 ? String(PackagesService.updateCount) : "",
        installed: "",
        browse: "",
        maintenance: PackagesService.orphans.names.length > 0 ? String(PackagesService.orphans.names.length) : ""
    })

    property string currentTab: root.withPrograms ? "programs" : "updates"
    readonly property bool shown: root.Window.window?.visible ?? true

    function selectTab(tabId: string): void {
        if (!root.tabIds.includes(tabId))
            return;
        root.currentTab = tabId;
        if (tabId === "programs") {
            detail.open = false;
            root.programs?.forceActiveFocus();
        } else {
            root.forceActiveFocus();
        }
    }

    function consumePendingTab(): void {
        const pending = GlobalStates.packagesPendingTab;
        GlobalStates.packagesPendingTab = "";
        if (root.tabIds.includes(pending))
            root.selectTab(pending);
    }

    function subtitleFor(tabId: string): string {
        switch (tabId) {
        case "updates": return Translation.tr("What is waiting to be installed");
        case "installed": return Translation.tr("Everything on this computer");
        case "browse": return Translation.tr("Find software in the repositories and the AUR");
        default: return Translation.tr("Clean up what is no longer needed");
        }
    }

    function showDetail(name: string): void {
        PackagesService.loadDetail(name);
        detail.open = true;
    }

    function ask(title, message, label, danger, callback): void {
        confirm.ask(title, message, label, danger, callback);
    }

    Component.onCompleted: {
        root.consumePendingTab();
        if (root.pacman)
            PackagesService.checkUpdates();
    }

    onShownChanged: {
        if (root.shown) {
            root.consumePendingTab();
            // A list older than half an hour is not worth showing as current
            if (Date.now() - PackagesService.lastChecked > 30 * 60 * 1000)
                PackagesService.checkUpdates();
            Qt.callLater(() => root.forceActiveFocus());
        } else {
            detail.open = false;
        }
    }

    Connections {
        target: GlobalStates
        function onPackagesPendingTabChanged() {
            if (GlobalStates.packagesPendingTab.length > 0)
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
        } else if (ctrl && event.key === Qt.Key_F) {
            root.selectTab("browse");
            event.accepted = true;
        } else if (ctrl && (event.key === Qt.Key_W || event.key === Qt.Key_Q)) {
            root.closeRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && detail.open) {
            detail.open = false;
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
                id: rail
                Layout.fillHeight: true
                Layout.preferredWidth: root.railWidth
                Layout.rightMargin: ClockStyle.paneGap
                brandTitle: root.withPrograms ? Translation.tr("Programs") : Translation.tr("Packages")
                brandSymbol: root.withPrograms ? "apps" : "package_2"
                canToggle: root.canExpandRail
                onToggleRequested: root.railExpanded = !root.railExpanded
                visible: !root.compact && root.tabs.length > 1
                tabs: root.tabs
                currentTab: root.currentTab
                expanded: root.railOpen
                showSettings: false
                badges: root.badges
                onSelected: tabId => root.selectTab(tabId)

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
                    visible: !root.programsShown
                    title: root.tabs.find(tab => tab.id === root.currentTab)?.label ?? ""
                    subtitle: root.subtitleFor(root.currentTab)
                    onCloseRequested: root.closeRequested()
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 0

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: ClockStyle.paneGap

                        Item {
                            id: pageHost
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true

                            // Kept alive across tabs: it holds the open program and its removal.
                            // It brings its own top bar and margins, hence the negative ones here.
                            Loader {
                                id: programsLoader
                                anchors.fill: parent
                                anchors.topMargin: -ClockStyle.gapTiny
                                anchors.leftMargin: -ClockStyle.paneGap
                                anchors.rightMargin: -ClockStyle.paneGap
                                anchors.bottomMargin: -ClockStyle.paneGap
                                visible: root.programsShown
                                sourceComponent: root.programsPage
                            }

                            Loader {
                                anchors.fill: parent
                                sourceComponent: root.programsShown ? null
                                    : root.currentTab === "updates" ? updatesComponent
                                    : root.currentTab === "installed" ? installedComponent
                                    : root.currentTab === "browse" ? browseComponent : maintenanceComponent
                            }

                            PackageTaskPanel {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                anchors.margins: ClockStyle.gap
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

                    // Beside the page when there is room; over it when there is not
                    PackageDetailPanel {
                        id: detail
                        property bool open: false
                        visible: open
                        Layout.fillHeight: true
                        Layout.preferredWidth: root.detailWidth
                        Layout.leftMargin: ClockStyle.paneGap
                        // Over the page in a narrow window
                        Layout.maximumWidth: root.wideDetail ? root.detailWidth : 0
                        onCloseRequested: open = false
                        onOpenRequested: name => root.showDetail(name)
                        onRemoveRequested: name => confirm.askRemoval(Translation.tr("Remove %1?").arg(name), [name], names => {
                            detail.open = false;
                            PackagesService.remove(names);
                        })
                        onInstallRequested: (name, aur) => {
                            if (aur)
                                root.ask(Translation.tr("Install %1 from the AUR?").arg(name),
                                    Translation.tr("A terminal opens where yay shows the recipe and asks before it builds and installs anything."),
                                    Translation.tr("Open terminal"), false, () => PackagesService.installAur(name));
                            else
                                PackagesService.installRepo([name]);
                        }
                    }
                }
            }
        }
    }

    // A narrow window shows the details over everything
    PackageDetailPanel {
        id: overlayDetail
        visible: detail.open && !root.wideDetail
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.margins: ClockStyle.paneGap
        width: root.detailWidth
        z: 15
        onCloseRequested: detail.open = false
        onOpenRequested: name => root.showDetail(name)
        onRemoveRequested: name => detail.removeRequested(name)
        onInstallRequested: (name, aur) => detail.installRequested(name, aur)
    }

    PackageConfirm {
        id: confirm
        anchors.fill: parent
    }

    Component {
        id: updatesComponent
        UpdatesPage {
            compact: root.compact
            layoutWidth: root.pageLayoutWidth
            onDetailRequested: name => root.showDetail(name)
            onConfirm: (title, message, label, danger, callback) => root.ask(title, message, label, danger, callback)
        }
    }

    Component {
        id: installedComponent
        InstalledPage {
            compact: root.compact
            layoutWidth: root.pageLayoutWidth
            active: root.shown
            onDetailRequested: name => root.showDetail(name)
            onConfirmRemoval: (title, names, callback) => confirm.askRemoval(title, names, callback)
        }
    }

    Component {
        id: browseComponent
        BrowsePage {
            compact: root.compact
            layoutWidth: root.pageLayoutWidth
            active: root.shown
            onDetailRequested: name => root.showDetail(name)
            onConfirm: (title, message, label, danger, callback) => root.ask(title, message, label, danger, callback)
        }
    }

    Component {
        id: maintenanceComponent
        MaintenancePage {
            compact: root.compact
            layoutWidth: root.pageLayoutWidth
            active: root.shown
            onConfirm: (title, message, label, danger, callback) => root.ask(title, message, label, danger, callback)
            onConfirmRemoval: (title, names, callback) => confirm.askRemoval(title, names, callback)
        }
    }
}
