pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import ".."
import "../git"

/**
 * Material 3 Expressive responsive collapsible sidebar (ClockRail + Sidebar.tsx).
 *
 * Composes shared shell widgets (`M3ERailGroup`, `M3ERailItem`, `M3ECollapsibleSection`)
 * with 100% real system data (XDG places, /proc/mounts & GVFS drives/devices, XDG Trash count,
 * real OS user/host, and tracked Git repositories). Zero hardcoded mock data.
 */
Item {
    id: root

    required property var store
    required property var ui
    property Item dragSurface: null
    property bool forceCollapsed: false
    property int trashCount: 0
    property string dragOverKey: ""

    function indexOfKey(rows, key: string): int {
        if (!key || !Array.isArray(rows))
            return -1;
        for (let i = 0; i < rows.length; i++) {
            if (String(rows[i]?.key ?? "") === key)
                return i;
        }
        return -1;
    }

    /// The row under a point of the window, as a drop target
    function rowAt(winX: real, winY: real): var {
        if (!root.dragSurface) {
            root.dragOverKey = "";
            return null;
        }
        const groups = [placesGroup, bookmarksGroup, drivesGroup, devicesGroup, networkGroup, phonesGroup, trashGroup];
        for (let g = 0; g < groups.length; g++) {
            const grp = groups[g];
            if (!grp || !grp.visible)
                continue;
            const hit = grp.hitTestRow(root.dragSurface, winX, winY);
            if (!hit || !hit.row)
                continue;
            // A drop here would move files into the phone's storage root
            if (hit.row.iiPhone)
                continue;
            if (hit.row.phone) {
                root.dragOverKey = String(hit.row.key ?? "");
                return { kind: "phone", dest: "", phone: hit.row.phone, label: String(hit.row.label ?? "") };
            }
            const loc = String(hit.row.loc ?? "");
            if (loc.length > 0 && (loc === "trash" || !root.store.isVirtual(loc))) {
                root.dragOverKey = String(hit.row.key ?? "");
                return {
                    kind: loc === "trash" ? "trash" : "sidebar",
                    dest: loc,
                    label: String(hit.row.label ?? loc)
                };
            }
        }
        root.dragOverKey = "";
        return null;
    }

    function hitTestDrop(winX: real, winY: real): var {
        if (!root.store?.dragActive) {
            root.dragOverKey = "";
            return null;
        }
        return root.rowAt(winX, winY);
    }

    function clearDropHover(): void {
        root.dragOverKey = "";
    }

    // Files dragged in from other programs
    DropArea {
        id: externalDrop
        anchors.fill: parent
        keys: ["text/uri-list"]
        enabled: !root.store?.dragActive
        z: 20

        function hit(x: real, y: real): var {
            const p = mapToItem(root.dragSurface, x, y);
            return root.rowAt(p.x, p.y);
        }

        onPositionChanged: drag => externalDrop.hit(drag.x, drag.y)
        onExited: root.clearDropHover()
        onDropped: drop => {
            const to = externalDrop.hit(drop.x, drop.y);
            root.clearDropHover();
            const paths = FileOps.urlsToPaths(drop.urls);
            if (!to || paths.length === 0)
                return;
            if (to.kind === "phone")
                root.ui.sendToPhone(to.phone, paths);
            else if (to.kind === "trash")
                FileOps.trash(paths, null);
            else
                FileOps.transfer(drop.proposedAction === Qt.CopyAction ? "copy" : "move", paths, to.dest, null);
            drop.accept(Qt.CopyAction);
        }
    }

    function showRowMenu(row, gx: real, gy: real): void {
        const at = root.ui.mapFromGlobal(gx, gy);
        const items = root.rowMenu(row);
        if (items.length > 0)
            root.ui.popup(items, at.x, at.y);
    }

    function rowMenu(row): var {
        const m = [];
        const item = (text, icon, run, extra) => m.push(Object.assign({ text: text, icon: icon, run: run }, extra ?? {}));
        if (row.connect) {
            item(Translation.tr("Connect to server…"), "add_link", () => root.ui.connectServer());
        } else if (row.iiPhone) {
            const phone = row.iiPhone;
            item(Translation.tr("Open"), "folder_open", () => root.ui.openIiPhone(phone));
            if (row.loc)
                item(Translation.tr("Open in new tab"), "tab", () => root.store.newTab(String(row.loc)));
            if (phone.mounted || phone.leftover)
                item(Translation.tr("Unmount"), "eject", () => root.ui.unmountIiPhone(phone));
        } else if (row.phone) {
            item(Translation.tr("Browse files"), "folder_open", () => root.ui.openPhone(row.phone));
            item(Translation.tr("Send a ping"), "notifications_active", () => root.ui.pingPhone(row.phone));
        } else if (row.repoPath) {
            item(Translation.tr("Open repository"), "account_tree", () => root.handleRowClick(row));
            item(Translation.tr("Open directory"), "folder_open", () => root.store.navigate(row.repoPath));
            item(Translation.tr("Open in terminal"), "terminal", () => FileOps.openTerminal(row.repoPath));
            item(Translation.tr("Stop tracking"), "bookmark_remove", () => Git.untrack(root.store, row.repoPath));
        } else if (row.loc === "trash") {
            item(Translation.tr("Open"), "folder_open", () => root.handleRowClick(row));
            item(Translation.tr("Empty Trash"), "delete_forever", () => FileOps.emptyTrash(null), { danger: true, disabled: root.trashCount === 0 });
        } else if (row.run) {
            item(Translation.tr("Mount"), "play_circle", row.run);
        } else if (row.loc) {
            const loc = String(row.loc);
            item(Translation.tr("Open"), "folder_open", () => root.handleRowClick(row));
            item(Translation.tr("Open in new tab"), "tab", () => root.store.newTab(loc));
            if (!root.store.isVirtual(loc)) {
                item(Translation.tr("Open in terminal"), "terminal", () => FileOps.openTerminal(loc));
                if (row.bookmark)
                    item(Translation.tr("Remove bookmark"), "bookmark_remove", () => root.ui.toggleBookmark(loc));
                if (row.net)
                    item(Translation.tr("Disconnect"), "eject", () => root.ui.unmountNet(row.net));
                if (row.ejectMount && !row.rcloneUnmount)
                    item(Translation.tr("Eject"), "eject", () => root.handleTrailingClick(row));
                if (row.rcloneUnmount)
                    item(Translation.tr("Disconnect"), "cloud_off", () => root.handleTrailingClick(row));
                item(Translation.tr("Properties"), "info", () => root.ui.openProperties([loc]));
            }
        }
        return m;
    }

    Connections {
        target: FileOps
        function onMutated(dirs) {
            if (dirs.indexOf("trash") >= 0)
                root.refreshTrashCount();
        }
    }

    readonly property bool collapsed: root.forceCollapsed || (root.store?.railCollapsed ?? false)
    readonly property string currentLoc: root.store?.currentLocation ?? "home"
    readonly property string userName: String(Quickshell.env("USER") ?? "user")
    property string hostName: "linux"

    implicitWidth: root.collapsed
        ? FileManagerStyle.railWidthCollapsed
        : FileManagerStyle.railWidthExpanded

    Behavior on implicitWidth {
        enabled: !FileManagerStyle.reducedMotion
        animation: FileManagerStyle.motionDefault.numberAnimation.createObject(this)
    }

    FileView {
        path: "/etc/hostname"
        blockLoading: true
        printErrors: false
        onLoaded: {
            const h = text().trim();
            if (h.length > 0)
                root.hostName = h;
        }
    }

    function refreshTrashCount(): void {
        FileManagerService.loadTrash(res => {
            if (res && res.ok && Array.isArray(res.items))
                root.trashCount = res.items.length;
        });
    }

    Component.onCompleted: {
        root.refreshTrashCount();
        FileManagerService.loadRcloneRemotes(null);
    }

    function handleRowClick(row): void {
        if (!row)
            return;
        if (row.run) {
            row.run();
            return;
        }
        if (row.isRepoOverview) {
            root.store.repoSel = "";
            root.store.navigate("repos");
            return;
        }
        if (row.iiLinkDev) {
            const dev = String(row.iiLinkDev);
            const lbl = String(row.label ?? dev);
            root.store.showToast(Translation.tr("Connecting to %1…").arg(lbl), "smartphone", "", null);
            FileManagerService.mountIiLinkPhone(dev, res => {
                if (res && res.ok && res.mount) {
                    root.store.navigate(String(res.mount));
                    root.store.showToast(Translation.tr("Connected to %1").arg(lbl), "smartphone", "", null);
                } else {
                    root.store.showToast(String(res?.error ?? Translation.tr("Could not connect to %1").arg(lbl)), "error", "", null);
                }
            });
            return;
        }
        if (row.unmountedDevice) {
            const dev = String(row.unmountedDevice);
            const lbl = String(row.label ?? dev);
            root.store.showToast(Translation.tr("Mounting %1…").arg(lbl), "hard_drive", "", null);
            FileManagerService.mountDevice(dev, res => {
                if (res && res.ok && res.mount) {
                    root.store.navigate(String(res.mount));
                    root.store.showToast(Translation.tr("Mounted %1").arg(lbl), "check_circle", "", null);
                } else {
                    root.store.showToast(String(res?.error ?? Translation.tr("Failed to mount %1").arg(lbl)), "error", "", null);
                }
            });
            return;
        }
        if (row.repoPath) {
            root.store.repoSel = String(row.repoPath);
            root.store.navigate("repos");
            return;
        }
        if (row.loc)
            root.store.navigate(String(row.loc));
    }

    function handleTrailingClick(row): void {
        if (row?.iiPhone) {
            root.ui.unmountIiPhone(row.iiPhone);
            return;
        }
        if (row?.rcloneUnmount) {
            root.disconnectRclone(String(row.rcloneUnmount), String(row.label));
            return;
        }
        if (!row || !row.ejectMount)
            return;
        const mnt = String(row.ejectMount);
        const lbl = String(row.label ?? mnt);
        FileManagerService.ejectMount(mnt, res => {
            if (res && res.ok) {
                root.store.showToast(Translation.tr("%1 can be safely removed").arg(lbl), "eject", "", null);
                if (root.currentLoc === mnt || root.currentLoc.startsWith(mnt + "/"))
                    root.store.navigate("home");
                FileManagerService.loadRoots(null);
            } else {
                root.store.showToast(String(res?.error ?? Translation.tr("Failed to eject %1").arg(lbl)), "error", "", null);
            }
        });
    }

    // ── Cloud accounts set up in rclone ─────────────────────────────────
    function mountRclone(name: string, label: string): void {
        root.store.showToast(Translation.tr("Mounting %1…").arg(label), "cloud", "", null);
        FileManagerService.mountRcloneRemote(name, res => {
            if (res && res.ok && res.mount) {
                root.store.navigate(String(res.mount));
                root.store.showToast(Translation.tr("Connected to %1").arg(label), "cloud_done", "", null);
                FileManagerService.loadRoots(null);
            } else {
                root.store.showToast(String(res?.error ?? Translation.tr("Failed to mount %1").arg(label)), "error", "", null);
            }
        });
    }

    function disconnectRclone(mount: string, label: string): void {
        FileManagerService.unmountRcloneRemote(mount, res => {
            if (res && res.ok) {
                root.store.showToast(Translation.tr("Disconnected %1").arg(label), "cloud_off", "", null);
                if (root.currentLoc === mount || root.currentLoc.startsWith(mount + "/"))
                    root.store.navigate("home");
                FileManagerService.loadRoots(null);
            } else {
                root.store.showToast(String(res?.error ?? Translation.tr("Failed to disconnect %1").arg(label)), "error", "", null);
            }
        });
    }

    // A mounted account that the volume list already shows gets its row there
    readonly property var _rcloneRows: (FileManagerService.rcloneRemotes ?? [])
        .filter(r => r?.name && !(r.mounted && root._mountPaths.indexOf(String(r.mount)) >= 0))
        .map(r => {
            const mount = r.mounted ? String(r.mount ?? "") : "";
            const label = String(r.label || r.name);
            return {
                key: "rclone:" + r.name,
                label: label,
                icon: mount ? "cloud_done" : "cloud",
                loc: mount,
                trailingIcon: mount ? "eject" : "play_circle",
                trailingClickable: mount.length > 0,
                trailingTooltip: Translation.tr("Disconnect"),
                rcloneUnmount: mount,
                run: mount ? undefined : () => root.mountRclone(String(r.name), label)
            };
        })

    // ── Real Places model (XDG user dirs) ───────────────────────────────
    readonly property var placesRows: {
        const home = FileUtils.trimFileProtocol(Directories.home);
        const desktop = FileUtils.trimFileProtocol(Directories.desktop);
        const docs = FileUtils.trimFileProtocol(Directories.documents);
        const dl = FileUtils.trimFileProtocol(Directories.downloads);
        const pics = FileUtils.trimFileProtocol(Directories.pictures);
        const music = FileUtils.trimFileProtocol(Directories.music);
        const videos = FileUtils.trimFileProtocol(Directories.videos);
        return [
            { key: "home-dir", label: Translation.tr("Home directory"), icon: "home", loc: home },
            { key: "desktop", label: Translation.tr("Desktop"), icon: "desktop_windows", loc: desktop },
            { key: "documents", label: Translation.tr("Documents"), icon: "description", loc: docs },
            { key: "downloads", label: Translation.tr("Downloads"), icon: "download", loc: dl },
            { key: "pictures", label: Translation.tr("Pictures"), icon: "image", loc: pics },
            { key: "music", label: Translation.tr("Music"), icon: "music_note", loc: music },
            { key: "videos", label: Translation.tr("Videos"), icon: "movie", loc: videos },
            { key: "projects", label: Translation.tr("Projects"), icon: "code_blocks", loc: home + "/Projects" }
        ];
    }

    // ── Real GitHub / Tracked repos rows ────────────────────────────────
    readonly property var githubRows: {
        const tracked = root.store?.trackedRepos ?? [];
        const rows = [
            {
                key: "repos",
                label: Translation.tr("Repositories"),
                icon: "commit",
                active: root.currentLoc === "repos" && String(root.store?.repoSel ?? "").length === 0,
                badge: String(tracked.length),
                badgeTone: "plain",
                isRepoOverview: true
            }
        ];
        for (let i = 0; i < tracked.length; i++) {
            const p = String(tracked[i] ?? "");
            if (!p)
                continue;
            const trimmed = p.replace(/\/+$/, "");
            const slash = trimmed.lastIndexOf("/");
            const name = slash >= 0 ? trimmed.slice(slash + 1) : trimmed;
            rows.push({
                key: "repo-" + p,
                label: name,
                icon: "book_2",
                active: root.currentLoc === "repos" && root.store?.repoSel === p,
                repoPath: p
            });
        }
        return rows;
    }

    // ── Real Drives, Devices, and Network/Cloud from FileManagerService ─
    readonly property var driveRows: root._mountedDrives.concat(root._unmounted(false))
    readonly property var deviceRows: root._mountedDevices.concat(root._cabledRows, root._unmounted(true))
    readonly property var networkRows: root._mountedNetwork.concat(root._shareRows, root._rcloneRows,
        [{ key: "connect", label: Translation.tr("Connect to server"), icon: "add_link", connect: true, run: () => root.ui.connectServer() }])

    function _isIiPhone(r: var): bool {
        if (r.iiLinkDev)
            return true;
        const mount = String(r.mount ?? "");
        return (root.ui?.iiPhones ?? []).some(p => String(p.dir ?? "").length > 0 && (mount === p.dir || mount.startsWith(p.dir + "/")));
    }

    readonly property var _mountPaths: (FileManagerService.roots ?? []).map(r => String(r.mount))

    function _unmounted(removable: bool): var {
        return (root.ui?.devices ?? []).filter(d => d.mount.length === 0 && !d.system && d.removable === removable).map(d => ({
            key: "dev-" + d.dev,
            label: String(d.name),
            icon: removable ? "usb" : "hard_drive",
            trailingIcon: "play_circle",
            run: () => root.ui.mountDevice(d)
        }));
    }

    function _usb(n): bool {
        return n.scheme === "mtp" || n.scheme === "gphoto2" || n.scheme === "afc";
    }

    function _netRow(n, usb: bool): var {
        const waiting = n.mounted === false;
        return {
            key: "net-" + n.uri,
            label: String(n.name),
            icon: usb ? "smartphone" : "lan",
            loc: waiting ? "" : String(n.path),
            net: n,
            trailingIcon: waiting ? "play_circle" : "",
            run: waiting ? () => root.ui.mountNet(n.uri) : undefined
        };
    }

    readonly property var _cabledRows: (root.ui?.netMounts ?? []).filter(n => root._usb(n) && root._mountPaths.indexOf(n.path) < 0).map(n => root._netRow(n, true))
    readonly property var _shareRows: (root.ui?.netMounts ?? []).filter(n => !root._usb(n) && root._mountPaths.indexOf(n.path) < 0).map(n => root._netRow(n, false))

    // Folders bookmarked here, in the Files app or in a GTK file chooser
    readonly property var bookmarkRows: {
        const have = root.placesRows.map(r => r.loc);
        return (root.ui?.bookmarks ?? []).filter(b => have.indexOf(b.path) < 0)
            .map(b => ({ key: "bm-" + b.path, label: String(b.name), icon: "bookmark", loc: String(b.path), bookmark: true }));
    }

    readonly property var _iiPhoneRows: (root.ui?.iiPhones ?? []).map(p => {
        const held = p.mounted || p.leftover;
        return {
            key: "iit-" + p.id,
            label: String(p.name),
            icon: "smartphone",
            iiPhone: p,
            loc: p.mounted ? String(p.open || p.dir) : "",
            active: p.mounted && (root.currentLoc === p.dir || root.currentLoc.startsWith(p.dir + "/")),
            trailingText: !held && p.battery >= 0 ? p.battery + "%" : "",
            trailingIcon: held ? "eject" : "",
            trailingClickable: held,
            trailingTooltip: held ? Translation.tr("Unmount") : "",
            run: () => root.ui.openIiPhone(p)
        };
    })

    readonly property var phoneRows: root._iiPhoneRows.concat((root.ui?.phones ?? []).map(p => ({
        key: "kdc-" + p.id,
        label: String(p.name),
        icon: p.type === "tablet" ? "tablet_android" : "smartphone",
        phone: p,
        trailingText: p.battery >= 0 ? p.battery + "%" : "",
        run: () => root.ui.openPhone(p)
    })))

    readonly property var _mountedDrives: {
        const list = FileManagerService.roots ?? [];
        const out = [];
        for (let i = 0; i < list.length; i++) {
            const r = list[i];
            if (r.type !== "disk" || r.mounted === false)
                continue;
            const isMounted = r.mounted !== false && String(r.mount ?? "").length > 0;
            const ratio = isMounted && r.total > 0 ? (r.used / r.total) : -1;
            out.push({
                key: isMounted ? r.mount : String(r.id ?? r.device ?? ""),
                label: String(r.label ?? r.mount ?? r.device),
                icon: String(r.icon ?? "hard_drive_2"),
                loc: isMounted ? String(r.mount) : "",
                unmountedDevice: isMounted ? "" : String(r.device ?? ""),
                usageRatio: ratio,
                usageColor: ratio > 0.8 ? FileManagerStyle.colAmber : FileManagerStyle.colPrimary,
                trailingText: isMounted ? `${Math.round(ratio * 100)}%` : Translation.tr("Mount")
            });
        }
        return out;
    }

    readonly property var _mountedDevices: {
        const list = FileManagerService.roots ?? [];
        const out = [];
        for (let i = 0; i < list.length; i++) {
            const r = list[i];
            if (r.type !== "external" && r.type !== "phone")
                continue;
            // Unmounted drives have their own rows (_unmounted), ii tools phones theirs (Phone)
            if (r.mounted === false || root._isIiPhone(r))
                continue;
            const isMounted = r.mounted !== false && String(r.mount ?? "").length > 0;
            const ratio = r.total > 0 ? (r.used / r.total) : -1;
            if (r.type === "phone") {
                const bat = (r.battery !== undefined && r.battery !== null) ? Number(r.battery) : -1;
                let batIcon = "";
                if (bat >= 0) {
                    if (r.charging) batIcon = "battery_charging_full";
                    else if (bat >= 90) batIcon = "battery_full";
                    else if (bat >= 65) batIcon = "battery_5_bar";
                    else if (bat >= 40) batIcon = "battery_3_bar";
                    else if (bat >= 20) batIcon = "battery_2_bar";
                    else batIcon = "battery_1_bar";
                }
                out.push({
                    key: r.iiLinkDev ? ("phone:" + r.iiLinkDev) : (isMounted ? r.mount : String(r.id ?? "")),
                    label: String(r.label ?? r.mount ?? "Phone"),
                    icon: String(r.icon ?? "smartphone"),
                    loc: isMounted ? String(r.mount) : "",
                    iiLinkDev: isMounted ? "" : String(r.iiLinkDev ?? ""),
                    usageRatio: ratio,
                    usageColor: FileManagerStyle.colTertiary,
                    trailingIcon: isMounted ? batIcon : "",
                    trailingText: isMounted
                        ? (bat >= 0 ? `${Math.round(bat)}%` : (ratio >= 0 ? `${Math.round(ratio * 100)}%` : ""))
                        : (r.mounting ? Translation.tr("Connecting…") : Translation.tr("Mount")),
                    trailingClickable: false
                });
            } else {
                out.push({
                    key: isMounted ? r.mount : String(r.id ?? r.device ?? ""),
                    label: String(r.label ?? r.mount ?? r.device),
                    icon: String(r.icon ?? "usb"),
                    loc: isMounted ? String(r.mount) : "",
                    unmountedDevice: isMounted ? "" : String(r.device ?? ""),
                    usageRatio: ratio,
                    usageColor: FileManagerStyle.colBlue,
                    trailingIcon: isMounted ? "eject" : "",
                    trailingText: isMounted ? "" : Translation.tr("Mount"),
                    trailingClickable: isMounted,
                    trailingTooltip: Translation.tr("Eject"),
                    ejectMount: isMounted ? String(r.mount) : ""
                });
            }
        }
        return out;
    }

    readonly property var _mountedNetwork: {
        const list = FileManagerService.roots ?? [];
        const out = [];
        for (let i = 0; i < list.length; i++) {
            const r = list[i];
            if (r.type !== "network" && r.type !== "cloud")
                continue;
            if (root._isIiPhone(r))
                continue;
            const lbl = String(r.label ?? r.mount);
            out.push({
                key: r.mount,
                label: lbl,
                icon: String(r.icon ?? (r.type === "cloud" ? "cloud" : "lan")),
                loc: String(r.mount),
                trailingIcon: "eject",
                trailingClickable: true,
                trailingTooltip: Translation.tr("Unmount"),
                ejectMount: String(r.mount),
                rcloneUnmount: (FileManagerService.rcloneRemotes ?? []).some(c => c.mounted && c.mount === r.mount) ? String(r.mount) : ""
            });
        }
        return out;
    }

    readonly property int locationCount: (FileManagerService.roots?.length ?? 0) + root.placesRows.length

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ── Brand Header (56px) ─────────────────────────────────────────
        Item {
            id: brandHeader
            Layout.fillWidth: true
            implicitHeight: 56

            HoverHandler {
                id: brandHover
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: root.collapsed ? 0 : 4
                anchors.rightMargin: root.collapsed ? 0 : 4
                spacing: 12

                MaterialShapeWrappedMaterialSymbol {
                    visible: !root.collapsed
                    shape: brandHover.hovered ? MaterialShape.Shape.Sunny : MaterialShape.Shape.Cookie9Sided
                    text: "folder_open"
                    iconSize: 22
                    padding: 11
                    color: FileManagerStyle.colPrimary
                    colSymbol: FileManagerStyle.colOnPrimary
                }

                ColumnLayout {
                    visible: !root.collapsed
                    Layout.fillWidth: true
                    spacing: 2

                    StyledText {
                        text: Translation.tr("Files")
                        font.family: FileManagerStyle.fontTitle
                        font.pixelSize: 23
                        font.variableAxes: FileManagerStyle.axesDisplay
                        color: FileManagerStyle.colOnSurface
                    }

                    StyledText {
                        Layout.fillWidth: true
                        text: `${root.userName}@${root.hostName} · ${root.locationCount} ${Translation.tr("locations")}`
                        elide: Text.ElideRight
                        font.pixelSize: 11
                        font.variableAxes: FileManagerStyle.axesCondensed
                        color: FileManagerStyle.colSubtext
                    }
                }

                RippleButton {
                    Layout.alignment: root.collapsed ? Qt.AlignHCenter : Qt.AlignVCenter
                    Layout.fillWidth: root.collapsed
                    implicitWidth: 38
                    implicitHeight: 38
                    buttonRadius: 19
                    padding: 0
                    enabled: !root.forceCollapsed
                    opacity: enabled ? 1.0 : 0.4
                    colBackground: "transparent"
                    colBackgroundHover: Qt.alpha(FileManagerStyle.colOnSurface, 0.08)
                    onClicked: root.store.setRail(!root.store.railCollapsed)

                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: root.collapsed ? "left_panel_open" : "left_panel_close"
                        iconSize: 20
                        color: FileManagerStyle.colOnSurfaceVariant
                    }

                    StyledToolTip {
                        text: root.collapsed ? Translation.tr("Expand sidebar") : Translation.tr("Collapse sidebar")
                    }
                }
            }
        }

        // ── Scrollable Rail Sections ────────────────────────────────────
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            Flickable {
                id: railFlick
                anchors.fill: parent
                contentWidth: width
                contentHeight: railCol.implicitHeight + 12
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                WheelScroll {}

                ColumnLayout {
                    id: railCol
                    width: railFlick.width
                    spacing: 0

                    // Top virtual destinations (Home / Recent / Starred)
                    M3ERailGroup {
                        Layout.fillWidth: true
                        Layout.topMargin: 4
                        collapsed: root.collapsed
                        currentLoc: root.currentLoc
                        rows: [
                            { key: "home", label: Translation.tr("Home"), icon: "space_dashboard", loc: "home" },
                            { key: "recent", label: Translation.tr("Recent"), icon: "schedule", loc: "recent" },
                            { key: "starred", label: Translation.tr("Starred"), icon: "star", loc: "starred" }
                        ]
                        onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                    }

                    M3ECollapsibleSection {
                        Layout.fillWidth: true
                        title: Translation.tr("Git")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.githubRows
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                        }
                    }

                    // Places section
                    M3ECollapsibleSection {
                        Layout.fillWidth: true
                        title: Translation.tr("Places")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: placesGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.placesRows
                            dragOverIdx: root.indexOfKey(root.placesRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                        }
                    }

                    // Bookmarks section
                    M3ECollapsibleSection {
                        visible: root.bookmarkRows.length > 0
                        Layout.fillWidth: true
                        title: Translation.tr("Bookmarks")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: bookmarksGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.bookmarkRows
                            dragOverIdx: root.indexOfKey(root.bookmarkRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => root.store.newTab(String(row.loc))
                        }
                    }

                    // Drives section
                    M3ECollapsibleSection {
                        visible: root.driveRows.length > 0
                        Layout.fillWidth: true
                        title: Translation.tr("Drives")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: drivesGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.driveRows
                            dragOverIdx: root.indexOfKey(root.driveRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                        }
                    }

                    // Devices section (external USB / phones)
                    M3ECollapsibleSection {
                        visible: root.deviceRows.length > 0
                        Layout.fillWidth: true
                        title: Translation.tr("Devices")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: devicesGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.deviceRows
                            dragOverIdx: root.indexOfKey(root.deviceRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                            onTrailingTriggered: row => root.handleTrailingClick(row)
                        }
                    }

                    // Network & cloud section
                    M3ECollapsibleSection {
                        Layout.fillWidth: true
                        title: Translation.tr("Network & cloud")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: networkGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.networkRows
                            dragOverIdx: root.indexOfKey(root.networkRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                        }
                    }

                    // Phones linked with ii tools or paired with KDE Connect
                    M3ECollapsibleSection {
                        visible: root.phoneRows.length > 0
                        Layout.fillWidth: true
                        title: Translation.tr("Phone")
                        collapsed: root.collapsed

                        M3ERailGroup {
                            id: phonesGroup
                            Layout.fillWidth: true
                            collapsed: root.collapsed
                            currentLoc: root.currentLoc
                            rows: root.phoneRows
                            dragOverIdx: root.indexOfKey(root.phoneRows, root.dragOverKey)
                            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
                            onTrailingTriggered: row => root.handleTrailingClick(row)
                        }
                    }
                }
            }
        }

        // ── Pinned Trash row ────────────────────────────────────────────
        M3ERailGroup {
            id: trashGroup
            Layout.fillWidth: true
            Layout.topMargin: 8
            collapsed: root.collapsed
            currentLoc: root.currentLoc
            dragOverIdx: root.dragOverKey === "trash" ? 0 : -1
            rows: [
                {
                    key: "trash",
                    label: Translation.tr("Trash"),
                    icon: root.trashCount > 0 ? "delete" : "delete_outline",
                    loc: "trash",
                    badge: String(root.trashCount),
                    badgeTone: "plain"
                }
            ]
            onRowTriggered: row => root.handleRowClick(row)
                            onRowContextRequested: (row, gx, gy) => root.showRowMenu(row, gx, gy)
                            onRowMiddleClicked: row => { if (row.loc) root.store.newTab(String(row.loc)); }
        }
    }
}
