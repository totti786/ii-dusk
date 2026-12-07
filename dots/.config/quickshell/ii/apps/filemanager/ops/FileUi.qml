pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.modules.ii.fileManager
import ".."
import "../git"

/**
 * The window side of FileOps: context menus, keyboard handling, dialogs, name clashes and the
 * transfer cards. It draws over the whole window and acts on whichever FolderView asks.
 * The dialogs are the fork's Files app's own.
 */
Item {
    id: root

    required property var store
    required property var panes     // PanesHost
    property Item toolbar: null

    /// The view the open menu or dialog belongs to
    property var view: null
    property var dialogItem: null
    property var customActions: []
    property var places: []       // the standard folders
    property var bookmarks: []    // shared with the Files app and GTK file choosers
    property var devices: []      // disks and partitions, mounted or not
    property var netMounts: []    // network shares and phones over USB
    property var phones: []       // KDE Connect
    readonly property var iiPhones: iiPhoneFiles.phones   // ii tools
    property bool windowActive: true
    property string typeBuffer: ""
    property bool typeMiss: false

    readonly property bool modal: root.dialogItem !== null || menu.visible || (root.store?.openWithOpen ?? false)

    z: 90

    Component.onCompleted: {
        root.loadActions();
        root.refreshSide();
    }

    // ───────────────────────── sidebar data ─────────────────────────

    /// Replaces a list only when it changed, so the sidebar's rows are not rebuilt on every poll
    function _assign(name: string, value: var): void {
        if (JSON.stringify(root[name]) !== JSON.stringify(value))
            root[name] = value;
    }

    function refreshSide(): void {
        FileOps.request("places", {}, { done: m => {
            root._assign("places", m.places ?? []);
            root._assign("bookmarks", m.bookmarks ?? []);
        } });
        root.refreshDevices();
    }

    function refreshDevices(): void {
        FileOps.request("devices", {}, { done: m => root._assign("devices", m.devices ?? []) });
        FileOps.request("net_places", {}, { done: m => root._assign("netMounts", m.mounts ?? []), error: () => root._assign("netMounts", []) });
        FileOps.request("kdc_devices", {}, { done: m => root._assign("phones", m.devices ?? []), error: () => root._assign("phones", []) });
        iiPhoneFiles.refresh();
    }

    IiPhoneFiles {
        id: iiPhoneFiles
        onOpened: path => {
            FileManagerService.loadRoots(null);
            root.store.navigate(path);
        }
        onReleased: phone => {
            FileManagerService.loadRoots(null);
            root.toast(Translation.tr("%1 was unmounted").arg(phone.name), "eject");
        }
        onProblem: text => root.toast(text, "error")
    }

    // Something plugged in later shows up without reopening the window
    Timer {
        interval: 6000
        repeat: true
        running: root.windowActive
        onTriggered: root.refreshDevices()
    }

    Connections {
        target: root.store
        function onBookmarksChanged() { root.refreshSide(); }
    }

    function mountDevice(device: var): void {
        FileOps.request("mount", { dev: device.dev }, {
            done: m => {
                root.refreshDevices();
                FileManagerService.loadRoots(null);
                if (m.mount)
                    root.store.navigate(m.mount);
            },
            error: msg => root.toast(msg, "error")
        });
    }

    function unmountNet(mount: var): void {
        FileOps.request("net_unmount", { uri: mount.uri }, {
            done: () => {
                root.refreshDevices();
                FileManagerService.loadRoots(null);
                if (mount.path.length > 0 && root.store.currentLocation.startsWith(mount.path))
                    root.store.navigate("home");
                root.toast(Translation.tr("Disconnected"), "eject");
            },
            error: msg => root.toast(msg, "error")
        });
    }

    function openPhone(device: var): void {
        root.toast(Translation.tr("Connecting to %1…").arg(device.name), "smartphone");
        FileOps.request("kdc_mount", { device: device.id }, {
            done: m => {
                if (m.mount)
                    root.store.navigate(m.mount);
            },
            error: msg => root.toast(msg, "error")
        });
    }

    function openIiPhone(phone: var): void {
        if (!phone.mounted)
            root.toast(Translation.tr("Connecting to %1…").arg(phone.name), "smartphone");
        iiPhoneFiles.open(phone);
    }

    function unmountIiPhone(phone: var): void {
        const inside = path => path === phone.dir || String(path).startsWith(phone.dir + "/");
        if (FileOps.jobs.some(j => j.state === "running" && (j.paths ?? []).some(inside))) {
            root.toast(Translation.tr("A transfer is still using the phone"), "error");
            return;
        }
        if (inside(root.store.currentLocation))
            root.store.navigate("home");
        iiPhoneFiles.release(phone);
    }

    function pingPhone(device: var): void {
        FileOps.request("kdc_ping", { device: device.id }, {
            done: () => root.toast(Translation.tr("Ping sent"), "notifications_active"),
            error: msg => root.toast(msg, "error")
        });
    }

    function loadActions(): void {
        FileOps.request("actionsAll", {}, { done: m => root.customActions = m.actions });
    }

    function activeView(): var {
        return root.panes.activeFolderView();
    }

    function toast(text: string, icon: string): void {
        root.store.showToast(text, icon, "", null);
    }

    Connections {
        target: FileOps
        function onNotify(text, icon, undoable) {
            root.store.showToast(text, icon, undoable ? Translation.tr("Undo") : "", undoable ? () => FileOps.undo() : null);
        }
        function onAsk(spec) {
            root.openDialog(promptComp, {
                title: spec.title, message: spec.message ?? "", label: spec.label ?? "", text: spec.text ?? "",
                confirmText: spec.confirmText, input: spec.input === true, danger: spec.danger === true,
                secret: spec.secret === true, selectBase: false
            }, dialog => {
                let answered = false;
                dialog.accepted.connect(text => {
                    answered = true;
                    root.closeDialog();
                    spec.accept(text);
                });
                dialog.Component.destruction.connect(() => {
                    if (!answered && spec.cancel)
                        spec.cancel();
                });
            });
        }
        function onConflictsChanged() {
            Qt.callLater(root.showNextConflict);
        }
    }

    // ───────────────────────── dialogs ─────────────────────────

    function openDialog(component: Component, props: var, wire: var): var {
        root.closeDialog(true);
        const item = component.createObject(dialogHost, props);
        if (!item) {
            console.warn("[FileUi] dialog failed:", component.errorString());
            return null;
        }
        root.dialogItem = item;
        // A name clash is closed only by answering it
        item.closed.connect(() => {
            if (item.resolved === undefined)
                root.closeDialog();
        });
        if (wire)
            wire(item);
        item.forceActiveFocus();
        // A menu closing or a row losing its delegate can hand focus back in the same tick
        Qt.callLater(() => {
            if (root.dialogItem === item && !item.activeFocus)
                item.forceActiveFocus();
        });
        return item;
    }

    function closeDialog(quiet = false): void {
        if (root.dialogItem) {
            const old = root.dialogItem;
            root.dialogItem = null;
            old.destroy();
        }
        if (quiet)
            return;
        root.refocus();
        Qt.callLater(root.showNextConflict);
    }

    function refocus(): void {
        const v = root.view ?? root.activeView();
        if (v)
            v.forceActiveFocus();
    }

    function showNextConflict(): void {
        if (root.dialogItem || FileOps.conflictQueue.length === 0)
            return;
        const c = FileOps.conflictQueue[0];
        root.openDialog(conflictComp, { src: c.src, dst: c.dst, mismatch: c.mismatch }, dialog => {
            dialog.resolved.connect((action, all) => {
                root.closeDialog(true);
                FileOps.resolveConflict(action, all);
                root.refocus();
            });
        });
    }

    // A cancelled job takes its open question with it
    Connections {
        target: FileOps
        function onConflictQueueChanged() {
            if (root.dialogItem && root.dialogItem.resolved !== undefined && FileOps.conflictQueue.length === 0)
                root.closeDialog();
        }
    }

    // ───────────────────────── what the view holds ─────────────────────────

    function selection(v: var): var {
        const map = v.selMap;
        return v.visibleItems.filter(e => map[e.path]);
    }

    function paths(v: var): var {
        return root.selection(v).map(e => e.path);
    }

    /// The pane across from `v` when it shows a real folder, else ""
    function peerDir(v: var): string {
        const tab = root.store.activeTab;
        if (!tab || tab.panes.length !== 2)
            return "";
        const other = tab.panes[v.paneIndex === 0 ? 1 : 0];
        const loc = other.history[other.idx];
        return root.store.isVirtual(loc) ? "" : loc;
    }

    function homeIfVirtual(v: var): string {
        return v.canWrite ? v.loc : root.store.homePath;
    }

    // ───────────────────────── actions ─────────────────────────

    function copy(v: var, cut: bool): void {
        const list = root.paths(v);
        if (list.length === 0 || v.isTrash)
            return;
        root.store.setClip(list, cut ? "cut" : "copy");
    }

    function paste(v: var, destDir: string): void {
        const dest = destDir.length > 0 ? destDir : (v.canWrite ? v.loc : "");
        if (dest.length === 0)
            return;
        FileOps.paste(dest, root.store.clip, res => {
            if (res.cut && res.ok)
                root.store.clearClip();
            if (res.ok && v.canWrite && v.loc === dest)
                root.store.setSel(res.destPaths, res.destPaths[0] ?? "", v.paneIndex);
        });
    }

    function trash(v: var): void {
        const list = root.paths(v);
        if (list.length === 0)
            return;
        if (v.isTrash)
            root.deleteForever(v);
        else
            v.trashSelection(list);
    }

    function deleteForever(v: var): void {
        const list = root.paths(v);
        if (list.length === 0)
            return;
        v.expectRemoval(list);
        FileOps.remove(list, res => {
            if (!res.ok)
                v.expectRemoval([]);
        });
    }

    function rename(v: var): void {
        const sel = root.selection(v);
        if (sel.length === 0 || !v.canWrite)
            return;
        if (sel.length === 1)
            root.store.setPane({ renaming: sel[0].path }, v.paneIndex);
        else
            root.openDialog(bulkComp, { entries: sel }, dialog => dialog.accepted.connect(pairs => {
                root.closeDialog();
                FileOps.bulkRename(pairs);
            }));
    }

    function duplicate(v: var): void {
        const list = root.paths(v);
        if (list.length > 0 && v.canWrite)
            FileOps.transfer("copy", list.filter(p => FileOps.dirname(p) === v.loc), v.loc, null);
    }

    function copyPathText(v: var): void {
        const list = root.paths(v);
        const text = (list.length > 0 ? list : [root.homeIfVirtual(v)]).join("\n");
        Quickshell.execDetached(["wl-copy", "--", text]);
        root.toast(Translation.tr("Path copied"), "link");
    }

    function toggleStar(v: var): void {
        const list = root.paths(v);
        if (list.length > 0)
            root.store.toggleStar(list);
    }

    function toggleBookmark(path: string): void {
        const have = root.bookmarks.some(b => b.path === path);
        FileOps.request("bookmark", have ? { path: path, remove: true } : { path: path }, {
            done: () => {
                root.store.bookmarksChanged();
                root.toast(have ? Translation.tr("Bookmark removed") : Translation.tr("Bookmarked"), "bookmark");
            },
            error: m => root.toast(m, "error")
        });
    }

    function bookmarkTarget(v: var): string {
        const sel = root.selection(v);
        return sel.length === 1 && sel[0].isDir ? sel[0].path : (v.canWrite ? v.loc : "");
    }

    function terminal(v: var): void {
        const sel = root.selection(v);
        let dir = root.homeIfVirtual(v);
        if (sel.length === 1 && sel[0].isDir && !v.isTrash)
            dir = sel[0].path;
        else if (sel.length > 0 && !v.isTrash)
            dir = FileOps.dirname(sel[0].path);
        FileOps.openTerminal(dir);
    }

    function newWindow(v: var): void {
        const sel = root.selection(v);
        const dir = sel.length === 1 && sel[0].isDir ? sel[0].path : root.homeIfVirtual(v);
        Quickshell.execDetached(["env", "II_FILEMANAGER_INITIAL_PATH=" + dir, "qs", "-p", Quickshell.shellPath("filemanager.qml")]);
    }

    function properties(v: var): void {
        const list = root.paths(v);
        root.openProperties(list.length > 0 ? list : [root.homeIfVirtual(v)]);
    }

    function openProperties(list: var): void {
        root.openDialog(propertiesComp, { paths: list, backend: FileOps.backend },
            dialog => dialog.changed.connect(() => FileOps.mutated(list.map(p => FileOps.dirname(p)))));
    }

    /// Recommended and all apps, with the type's default marked
    function openWithDialog(v: var): void {
        const sel = root.selection(v);
        if (sel.length === 0)
            return;
        root.store.openOpenWith(sel[0], sel.map(e => e.path));
    }

    function mountIso(v: var): void {
        const sel = root.selection(v);
        if (sel.length !== 1)
            return;
        const pane = v.paneIndex;
        FileManagerService.mountIso(sel[0].path, res => {
            if (res && res.ok) {
                root.store.showToast(res.mount ? `${Translation.tr("Mounted")} → ${res.mount}` : Translation.tr("ISO attached"), "album", "", null);
                if (res.mount)
                    root.store.navigate(res.mount, pane);
            } else {
                root.store.showToast(String(res?.error ?? Translation.tr("Failed to mount ISO")), "error", "", null);
            }
        });
    }

    function checksums(v: var): void {
        const sel = root.selection(v);
        if (sel.length !== 1 || sel[0].isDir) {
            root.toast(Translation.tr("Checksums are for files"), "fingerprint");
            return;
        }
        root.openDialog(checksumComp, { backend: FileOps.backend, path: sel[0].path }, null);
    }

    function diskUsage(path: string): void {
        root.openDialog(duComp, { backend: FileOps.backend, path: path }, dialog => dialog.openFolder.connect(p => {
            root.closeDialog();
            root.store.navigate(p);
        }));
    }

    function compare(a: string, b: string, result: var, filter: string): void {
        const props = { backend: FileOps.backend, a: a, b: b, canOpenDiff: true };
        if (result)
            Object.assign(props, { result: result, filter: filter });
        root.openDialog(compareComp, props, dialog => {
            dialog.transferRequested.connect((srcs, dest) => FileOps.transfer("copy", srcs, dest, null));
            dialog.diffRequested.connect(rel => {
                const seen = dialog.result, chip = dialog.filter;
                root.compareFiles(a + "/" + rel, b + "/" + rel, () => root.compare(a, b, seen, chip));
            });
        });
    }

    /// `back` returns to wherever the two files were picked from
    function compareFiles(a: string, b: string, back: var): void {
        root.openDialog(fileDiffComp, { backend: FileOps.backend, a: a, b: b, hasBack: !!back }, dialog => {
            if (back)
                dialog.closed.connect(() => Qt.callLater(back));
        });
    }

    function comparePrompt(v: var): void {
        const here = v.loc, peer = root.peerDir(v);
        root.openDialog(promptComp, {
            title: Translation.tr("Compare directories"),
            message: Translation.tr("Compare this directory (%1) with another directory.").arg(FileOps.basename(here) || "/"),
            label: Translation.tr("Other directory"), text: peer.length > 0 ? peer : here.replace(/\/[^/]*$/, "") + "/",
            confirmText: Translation.tr("Compare"), selectBase: false
        }, dialog => dialog.accepted.connect(text => {
            root.closeDialog();
            root.compare(here, root.store.normalizePath(text), null, "");
        }));
    }

    function duplicatesIn(v: var): void {
        const sel = root.selection(v);
        const path = sel.length === 1 && sel[0].isDir ? sel[0].path : (v.canWrite ? v.loc : "");
        if (path.length === 0)
            return;
        root.openDialog(dupesComp, { backend: FileOps.backend, path: path }, dialog => {
            dialog.trashRequested.connect(list => {
                root.closeDialog();
                FileOps.trash(list, null);
            });
            dialog.revealRequested.connect(p => {
                root.closeDialog();
                root.reveal(p);
            });
        });
    }

    /// Shows the folder holding `path` with the item selected
    function reveal(path: string): void {
        root.store.navigate(FileOps.dirname(path));
        root.store.setSel([path], path);
    }

    function pickDestination(v: var, mode: string): void {
        const srcs = root.paths(v);
        if (srcs.length === 0)
            return;
        root.openDialog(folderPickerComp, {
            backend: FileOps.backend, mode: mode, srcs: srcs, path: root.homeIfVirtual(v),
            places: root.places.concat(root.bookmarks)
        }, dialog => dialog.destinationPicked.connect(dest => {
            root.closeDialog();
            FileOps.transfer(mode, srcs, dest, null);
        }));
    }

    function toPeer(v: var, mode: string): void {
        const peer = root.peerDir(v), list = root.paths(v);
        if (peer.length > 0 && list.length > 0)
            FileOps.transfer(mode, list, peer, null);
    }

    function selectPatternPrompt(v: var): void {
        root.openDialog(promptComp, {
            title: Translation.tr("Select by pattern"),
            message: Translation.tr("* matches any text and ? one character, so *.png picks every PNG here. A name without them selects names containing it."),
            label: Translation.tr("Pattern"), text: "*.", confirmText: Translation.tr("Select"), selectBase: false
        }, dialog => dialog.accepted.connect(text => {
            root.closeDialog();
            root.selectPattern(v, text);
        }));
    }

    function selectPattern(v: var, pattern: string): void {
        const p = pattern.trim();
        if (p.length === 0)
            return;
        const esc = s => s.replace(/[.+^${}()|[\]\\]/g, "\\$&");
        const wild = /[*?]/.test(p);
        const re = new RegExp(wild ? "^" + p.split("").map(c => c === "*" ? ".*" : (c === "?" ? "." : esc(c))).join("") + "$" : esc(p), "i");
        const hits = v.visibleItems.filter(e => re.test(e.name)).map(e => e.path);
        root.store.setSel(hits, hits[0] ?? "", v.paneIndex);
        root.toast(hits.length === 0 ? Translation.tr("Nothing matches") : Translation.tr("%1 selected").arg(hits.length), "filter_alt");
    }

    function sendToPhone(device: var, list: var): void {
        FileOps.request("kdc_send", { device: device.id, paths: list }, {
            done: m => root.toast(Translation.tr("Sent %1 to %2").arg(m.sent === 1 ? Translation.tr("1 file") : Translation.tr("%1 files").arg(m.sent)).arg(device.name), "send_to_mobile"),
            error: msg => root.toast(msg, "error")
        });
    }

    function quickShare(list: var): void {
        // Quick Share lives in the shell, and shares files only
        const folders = list.filter(p => FileOps.known[p]?.isDir);
        if (folders.length > 0) {
            root.toast(Translation.tr("Directories can’t be shared; compress them first"), "folder_zip");
            return;
        }
        Quickshell.execDetached(["qs", "-c", "ii", "ipc", "call", "quickshare", "shareList", JSON.stringify({ paths: list })]);
        root.toast(Translation.tr("Pick a device to send to"), "send_to_mobile");
    }

    function isBrowsableArchive(path: string): bool {
        return /\.(zip|7z|rar|tar|tgz|tbz2|txz|tzst|tar\.(gz|bz2|xz|zst))$/i.test(path);
    }

    function browseArchive(path: string): void {
        const folder = FileOps.dirname(path);
        root.openDialog(archiveComp, { path: path, dest: folder }, dialog => {
            dialog.extractedTo.connect(where => FileOps.mutated([where]));
            dialog.openRequested.connect(file => {
                if (root.isBrowsableArchive(file))
                    root.browseArchive(file);
                else
                    FileManagerService.openWithDefault(file);
            });
            dialog.extractAllRequested.connect(() => {
                root.closeDialog();
                FileOps.extract(path, false, folder, "", null);
            });
        });
    }

    function openSelection(v: var): void {
        const sel = root.selection(v);
        if (sel.length === 1)
            v.openItem(sel[0]);
        else if (sel.length > 1) {
            if (sel.every(e => e.isDir)) {
                for (const e of sel)
                    root.store.newTab(e.path);
            } else {
                for (const e of sel.filter(x => !x.isDir))
                    v.openItem(e);
            }
        }
    }

    // ───────────────────────── quick preview ─────────────────────────

    function _previewProps(e: var): var {
        const raw = Object.assign({}, e, { mtime: Math.round(e.mtime / 1000) });
        const thumbs = {};
        const thumb = FileManagerService.thumbFor(e.path);
        if (thumb.length > 0)
            thumbs[raw.path + "|" + raw.mtime] = thumb;
        const info = [e.mime, root.bytes(e.size), Translation.formatDate(new Date(e.mtime), "d MMM yyyy, HH:mm")].filter(x => x).join("  ·  ");
        return { entry: raw, info: info, thumbs: thumbs };
    }

    function bytes(s: real): string {
        if (s < 1024)
            return s + " B";
        const u = ["KiB", "MiB", "GiB", "TiB"];
        let n = s / 1024, i = 0;
        while (n >= 1024 && i < u.length - 1) {
            n /= 1024;
            i++;
        }
        return n.toFixed(n < 10 ? 1 : 0) + " " + u[i];
    }

    function preview(v: var): void {
        const sel = root.selection(v);
        if (sel.length !== 1)
            return;
        if (sel[0].isDir) {
            root.properties(v);
            return;
        }
        root.openDialog(previewComp, root._previewProps(sel[0]), dialog => dialog.stepRequested.connect(direction => {
            const files = v.visibleItems.filter(x => !x.isDir);
            if (files.length === 0)
                return;
            const cur = files.findIndex(x => x.path === dialog.entry.path);
            const next = files[(cur + direction + files.length) % files.length];
            root.store.setSel([next.path], next.path, v.paneIndex);
            const props = root._previewProps(next);
            dialog.entry = props.entry;
            dialog.info = props.info;
            dialog.thumbs = props.thumbs;
        }));
    }

    // ───────────────────────── custom actions ─────────────────────────

    function runAction(v: var, action: var): void {
        FileOps.runAction(action, root.paths(v), root.homeIfVirtual(v));
    }

    function tryActionShortcut(v: var, ev: var): bool {
        const mods = [];
        if (ev.modifiers & Qt.ControlModifier) mods.push("Ctrl");
        if (ev.modifiers & Qt.AltModifier) mods.push("Alt");
        if (ev.modifiers & Qt.ShiftModifier) mods.push("Shift");
        if (ev.modifiers & Qt.MetaModifier) mods.push("Meta");
        let key = "";
        if (ev.key >= Qt.Key_F1 && ev.key <= Qt.Key_F12)
            key = "F" + (ev.key - Qt.Key_F1 + 1);
        else if ((ev.key >= Qt.Key_A && ev.key <= Qt.Key_Z) || (ev.key >= Qt.Key_0 && ev.key <= Qt.Key_9))
            key = String.fromCharCode(ev.key);
        if (key.length === 0)
            return false;
        const combo = mods.concat([key]).join("+");
        const action = root.customActions.find(a => a.shortcut === combo);
        if (!action)
            return false;
        const list = root.paths(v);
        FileOps.request("actions", { paths: list, dir: v.isTrash ? "" : root.homeIfVirtual(v) }, { done: m => {
            if (m.actions.some(a => a.id === action.id))
                root.runAction(v, action);
        } });
        return true;
    }

    // ───────────────────────── context menus ─────────────────────────

    function _actionItems(actions: var): var {
        const out = [], groups = ({});
        for (const a of actions) {
            const item = { id: "uca:" + a.id, text: a.name, icon: "bolt", themeIcon: a.icon, shortcut: a.shortcut, act: a };
            if (a.submenu.length > 0) {
                if (!groups[a.submenu]) {
                    groups[a.submenu] = { text: a.submenu, icon: "bolt", themeIcon: a.icon, submenu: [] };
                    out.push(groups[a.submenu]);
                }
                groups[a.submenu].submenu.push(item);
            } else {
                out.push(item);
            }
        }
        return out;
    }

    function sortItems(v: var): var {
        const items = [["name", Translation.tr("Name")], ["size", Translation.tr("Size")], ["date", Translation.tr("Modified")], ["type", Translation.tr("Type")]]
            .map(([k, t]) => ({ id: "sort:" + k, text: t, checked: v.sortKey === k }));
        items.push({ separator: true });
        items.push({ id: "sortDir", text: v.sortDir === 1 ? Translation.tr("Reverse order") : Translation.tr("Normal order"), icon: "swap_vert" });
        return items;
    }

    /// The menu for the selection, or for the folder itself when `entry` is null
    /// The right-click menu: upstream's groups and entries, with the rest added to them
    function buildMenu(v: var, entry: var, actions: var, apps: var): var {
        const sep = { separator: true };
        const m = [];
        const sel = root.selection(v);
        const n = sel.length;
        if (v.isTrash) {
            if (entry) {
                m.push({ id: "restore", text: n > 1 ? Translation.tr("Restore %1 items").arg(n) : Translation.tr("Restore"), icon: "restore_from_trash" });
                m.push(sep);
                m.push({ id: "properties", text: Translation.tr("Properties"), icon: "info" });
                m.push(sep);
                m.push({ id: "delete", text: Translation.tr("Delete permanently"), icon: "delete_forever", danger: true, shortcut: "Del" });
            } else {
                m.push({ id: "selectAll", text: Translation.tr("Select all"), icon: "select_all", shortcut: "Ctrl+A" });
                m.push(sep);
                m.push({ id: "emptyTrash", text: Translation.tr("Empty trash"), icon: "delete_forever", danger: true, disabled: v.rawItems.length === 0 });
            }
            return m;
        }
        const peer = root.peerDir(v);
        // "Open in terminal" is built in, so Thunar's stock terminal action would be a second one
        const custom = root._actionItems(actions.filter(a => !/--launch\s+TerminalEmulator/.test(String(a.command ?? ""))));
        if (entry) {
            const single = n === 1;
            m.push({ id: "open", text: Translation.tr("Open"), icon: "open_in_new", shortcut: "Enter" });
            if (single && !entry.isDir) {
                const list = apps.map(a => ({ id: "app:" + a.id, text: a.name + (a.default ? Translation.tr("  (default)") : ""), icon: "apps", themeIcon: a.icon }));
                if (list.length > 0)
                    list.push(sep);
                list.push({ id: "openWith", text: Translation.tr("Other application…"), icon: "more_horiz" });
                m.push({ text: Translation.tr("Open with"), icon: "apps", submenu: list });
            }
            if (single && !entry.isDir && !v.isTrash && /\.iso$/i.test(entry.name))
                m.push({ id: "mountIso", text: Translation.tr("Mount ISO image"), icon: "album" });
            if (single && entry.isDir) {
                m.push({ id: "newTab", text: Translation.tr("Open in new tab"), icon: "tab" });
                if (peer.length > 0)
                    m.push({ id: "otherPane", text: Translation.tr("Open in other pane"), icon: "view_column_2" });
                m.push({ id: "terminal", text: Translation.tr("Open in terminal"), icon: "terminal", shortcut: "F4" });
            }
            // chmod leaves links alone, so they get no entry
            if (sel.every(e => e.name.length > 0 && e.path.toLowerCase().endsWith(".desktop") && !e.isLink)) {
                const off = sel.every(e => FileOps.isExecutable(e));
                m.push({ id: off ? "execOff" : "execOn", text: off ? Translation.tr("Remove executable permission") : Translation.tr("Make executable"), icon: off ? "block" : "rocket_launch" });
            }
            m.push(sep);
            m.push({ id: "cut", text: Translation.tr("Cut"), icon: "content_cut", shortcut: "Ctrl+X" });
            m.push({ id: "copy", text: Translation.tr("Copy"), icon: "content_copy", shortcut: "Ctrl+C" });
            if (single && entry.isDir)
                m.push({ id: "pasteInto", text: Translation.tr("Paste into directory"), icon: "content_paste" });
            m.push({ id: "rename", text: single ? Translation.tr("Rename") : Translation.tr("Rename %1 items…").arg(n), icon: "drive_file_rename_outline", shortcut: "F2" });
            m.push(sep);

            const csub = ["zip", "7z", "tar.gz", "tar.xz", "tar.zst"].map(f => ({ id: "compress:" + f, text: "." + f, icon: "folder_zip" }));
            csub.push(sep);
            csub.push({ id: "compressEnc:zip", text: Translation.tr(".zip with a password…"), icon: "lock" });
            csub.push({ id: "compressEnc:7z", text: Translation.tr(".7z with a password…"), icon: "lock" });
            m.push({ text: Translation.tr("Compress"), icon: "folder_zip", submenu: csub });
            if (sel.some(e => e.kind === "archive")) {
                m.push({ id: "extractHere", text: Translation.tr("Extract here"), icon: "unarchive" });
                m.push({ id: "extractTo", text: Translation.tr("Extract to directory"), icon: "drive_folder_upload" });
            }
            if (single && entry.kind === "image" && entry.mime !== "image/svg+xml")
                m.push({ id: "wallpaper", text: Translation.tr("Set as wallpaper"), icon: "wallpaper" });
            if (sel.some(e => e.kind === "image")) {
                const img = [75, 50, 25].map(pct => ({ id: "img:resize:" + pct, text: Translation.tr("Resize to %1%").arg(pct), icon: "photo_size_select_large" }));
                img.push(sep);
                for (const f of ["png", "jpg", "webp"])
                    img.push({ id: "img:convert:" + f, text: Translation.tr("Convert to %1").arg(f.toUpperCase()), icon: "transform" });
                img.push(sep);
                img.push({ id: "img:rotate:90", text: Translation.tr("Rotate right"), icon: "rotate_right" });
                img.push({ id: "img:rotate:-90", text: Translation.tr("Rotate left"), icon: "rotate_left" });
                m.push({ text: Translation.tr("Image tools"), icon: "image", submenu: img });
            }
            if (root.phones.length > 0)
                m.push({ text: Translation.tr("Send to phone"), icon: "send_to_mobile", submenu: root.phones.map(d => ({ id: "kdcSend:" + d.id, text: d.name, icon: "smartphone" })) });

            // Everything less common sits one level down so the menu stays short
            const more = [];
            more.push({ id: "copyPath", text: Translation.tr("Copy path"), icon: "link", shortcut: "Ctrl+Shift+C" });
            more.push({ id: "duplicate", text: Translation.tr("Duplicate"), icon: "difference", disabled: !v.canWrite });
            more.push({ id: "link", text: Translation.tr("Create link"), icon: "add_link", disabled: !v.canWrite });
            if (v.searchQuery.length > 0 || v.loc === "recent" || v.loc === "starred")
                more.push({ id: "showInFolder", text: Translation.tr("Show in directory"), icon: "folder_open" });
            more.push(sep);
            more.push({ id: "copyTo", text: Translation.tr("Copy to…"), icon: "file_copy" });
            more.push({ id: "moveTo", text: Translation.tr("Move to…"), icon: "drive_file_move" });
            if (peer.length > 0) {
                more.push({ id: "toPaneCopy", text: Translation.tr("Copy to the other pane"), icon: "keyboard_double_arrow_right", shortcut: "Shift+F5" });
                more.push({ id: "toPaneMove", text: Translation.tr("Move to the other pane"), icon: "drive_file_move", shortcut: "Shift+F6" });
            }
            more.push(sep);
            if (sel.every(e => !e.isDir))
                more.push({ id: "quickShare", text: Translation.tr("Share with Quick Share"), icon: "share" });
            if (single && !entry.isDir)
                more.push({ id: "checksums", text: Translation.tr("Checksums…"), icon: "fingerprint" });
            if (single && entry.isDir) {
                more.push({ id: "bookmark", text: root.bookmarks.some(b => b.path === entry.path) ? Translation.tr("Remove bookmark") : Translation.tr("Add to bookmarks"), icon: "bookmark_add", shortcut: "Ctrl+D" });
                more.push({ id: "newWindow", text: Translation.tr("Open in new window"), icon: "filter_none", shortcut: "Ctrl+Alt+N" });
                more.push({ id: "diskUsage", text: Translation.tr("Disk usage…"), icon: "pie_chart" });
                more.push({ id: "duplicates", text: Translation.tr("Find duplicate files…"), icon: "content_copy" });
            }
            if (n === 2 && sel.every(e => e.isDir))
                more.push({ id: "compareSel", text: Translation.tr("Compare these directories…"), icon: "compare_arrows" });
            if (n === 2 && !v.isTrash && sel.every(e => !e.isDir))
                more.push({ id: "compareFiles", text: Translation.tr("Compare these files…"), icon: "difference" });
            const git = root.gitEntryItems(v, sel);
            if (git.length > 0)
                m.push({ text: "Git", icon: "account_tree", submenu: git });
            m.push({ text: Translation.tr("More"), icon: "more_horiz", submenu: more });
            if (custom.length > 0)
                m.push(sep, ...custom);
            m.push(sep);
            const starred = sel.every(e => root.store.isStarred(e.path));
            m.push({ id: "star", text: starred ? Translation.tr("Remove from starred") : Translation.tr("Add to starred"), icon: "star" });
            m.push({ id: "properties", text: Translation.tr("Properties"), icon: "info", shortcut: "Alt+Enter" });
            m.push(sep);
            m.push({ id: "trash", text: Translation.tr("Move to trash"), icon: "delete", shortcut: "Del", danger: true });
        } else {
            m.push({ id: "newFolder", text: Translation.tr("New directory"), icon: "create_new_folder", shortcut: "Ctrl+Shift+N", disabled: !v.canWrite });
            m.push({ id: "newFile", text: Translation.tr("New document"), icon: "note_add", shortcut: "Ctrl+N", disabled: !v.canWrite });
            m.push({ id: "paste", text: Translation.tr("Paste"), icon: "content_paste", shortcut: "Ctrl+V", disabled: !v.canWrite });
            m.push(sep);
            m.push({ id: "selectAll", text: Translation.tr("Select all"), icon: "select_all", shortcut: "Ctrl+A" });
            m.push({ id: "view", text: v.viewMode === "grid" ? Translation.tr("View as list") : Translation.tr("View as grid"), icon: v.viewMode === "grid" ? "view_list" : "grid_view" });
            m.push({ id: "terminal", text: Translation.tr("Open in terminal"), icon: "terminal", shortcut: "F4" });
            m.push(sep);
            m.push({ text: Translation.tr("Sort by"), icon: "sort", submenu: root.sortItems(v) });
            m.push({ id: "hidden", text: Translation.tr("Show hidden files"), icon: "visibility", checked: root.store.showHidden, shortcut: "Ctrl+H" });
            m.push({ id: "folderSizes", text: Translation.tr("Show directory sizes"), icon: "straighten", checked: root.store.showFolderSizes });
            const more = [];
            more.push({ id: "selectPattern", text: Translation.tr("Select by pattern…"), icon: "filter_alt", shortcut: "Ctrl+S" });
            more.push({ id: "invertSel", text: Translation.tr("Invert selection"), icon: "flip", shortcut: "Ctrl+I" });
            more.push(sep);
            more.push({ id: "copyPath", text: Translation.tr("Copy directory path"), icon: "link" });
            more.push({ id: "bookmark", text: root.bookmarks.some(b => b.path === v.loc) ? Translation.tr("Remove bookmark") : Translation.tr("Bookmark this directory"), icon: "bookmark_add", shortcut: "Ctrl+D", disabled: !v.canWrite });
            more.push({ id: "split", text: Translation.tr("Split view"), icon: "vertical_split", checked: root.store.splitActive, shortcut: "F3" });
            if (peer.length > 0)
                more.push({ id: "comparePanes", text: Translation.tr("Compare the two panes"), icon: "compare_arrows" });
            more.push(sep);
            more.push({ id: "diskUsageHere", text: Translation.tr("Disk usage of this directory…"), icon: "pie_chart", disabled: !v.canWrite });
            more.push({ id: "duplicates", text: Translation.tr("Find duplicate files…"), icon: "content_copy", disabled: !v.canWrite });
            more.push({ id: "compareHere", text: Translation.tr("Compare with another directory…"), icon: "compare_arrows", disabled: !v.canWrite });
            more.push({ id: "newWindow", text: Translation.tr("New window"), icon: "filter_none", shortcut: "Ctrl+Alt+N" });
            more.push(sep);
            if (v.hasOwnView)
                more.push({ id: "forgetView", text: Translation.tr("Use the default view here"), icon: "restart_alt" });
            more.push({ id: "connect", text: Translation.tr("Connect to server…"), icon: "lan" });
            more.push({ id: "actionsEditor", text: Translation.tr("Custom actions…"), icon: "bolt" });
            more.push({ id: "shortcuts", text: Translation.tr("Keyboard shortcuts"), icon: "keyboard" });
            if (v.canWrite)
                m.push({ text: "Git", icon: "account_tree", submenu: root.gitHereItems(v) });
            m.push({ text: Translation.tr("More"), icon: "more_horiz", submenu: more });
            if (custom.length > 0)
                m.push(sep, ...custom);
            m.push(sep);
            m.push({ id: "properties", text: Translation.tr("Properties"), icon: "info", shortcut: "Alt+Enter" });
        }
        return m;
    }

    /// The Git submenu for the selection: states come from what the view already asked Git
    function gitEntryItems(v: var, sel: var): var {
        const info = v.gitDir;
        const items = [];
        const add = (text, icon, run, extra) => items.push(Object.assign({ text: text, icon: icon, run: run }, extra ?? {}));
        const single = sel.length === 1 ? sel[0] : null;
        // Search results and other lists hold files from elsewhere, which `info` says nothing about
        if (!v.canWrite || v.searching || !sel.every(e => FileOps.dirname(e.path) === v.loc))
            return items;
        const nested = single !== null && v.isRepoDir(single);
        if (nested) {
            add(Translation.tr("Open repository"), "account_tree", () => Git.show(root.store, single.path, v.paneIndex));
            if (Git.isTracked(root.store, single.path))
                add(Translation.tr("Stop tracking"), "bookmark_remove", () => Git.untrack(root.store, single.path));
            else
                add(Translation.tr("Track repository"), "bookmark_add", () => Git.track(root.store, single.path));
        }
        if (v.inRepo) {
            const repo = info.root;
            const changed = sel.filter(e => v.gitStateOf(e).length > 0);
            const paths = changed.map(e => info.prefix + e.name);
            const mayStage = changed.some(e => e.isDir || v.gitStateOf(e) !== "staged");
            const mayUnstage = changed.some(e => e.isDir || ["staged", "modified"].includes(v.gitStateOf(e)));
            const mayDiscard = changed.some(e => ["modified", "deleted", "untracked"].includes(v.gitStateOf(e)));
            if (items.length > 0 && changed.length > 0)
                items.push({ separator: true });
            if (single && changed.length === 1)
                add(Translation.tr("Show changes"), "difference", () => Git.showFile(root.store, repo, "changes", paths[0], v.paneIndex));
            if (mayStage)
                add(Translation.tr("Stage"), "add", () => Git.stage(repo, paths));
            if (mayUnstage)
                add(Translation.tr("Unstage"), "remove", () => Git.unstage(repo, paths));
            if (mayDiscard)
                add(Translation.tr("Discard changes…"), "undo", () => Git.confirmDiscard(repo, paths), { danger: true });
            if (single && v.gitStateOf(single) !== "untracked" && !nested) {
                if (items.length > 0)
                    items.push({ separator: true });
                add(Translation.tr("History"), "history", () => Git.showFile(root.store, repo, "history", info.prefix + single.name, v.paneIndex));
            }
        } else if (single && single.isDir && !nested) {
            add(Translation.tr("Create a repository here"), "add_circle", () => Git.initHere(root.store, single.path));
            add(Translation.tr("Clone into this directory…"), "download", () => Git.clonePrompt(root.store, single.path));
        }
        return items;
    }

    /// The Git submenu for the directory being shown
    function gitHereItems(v: var): var {
        const items = [];
        const add = (text, icon, run) => items.push({ text: text, icon: icon, run: run });
        if (v.inRepo) {
            const repo = v.gitDir.root;
            add(Translation.tr("Open repository"), "account_tree", () => Git.show(root.store, repo, v.paneIndex));
            if (!Git.isTracked(root.store, repo))
                add(Translation.tr("Track repository"), "bookmark_add", () => Git.track(root.store, repo));
            items.push({ separator: true });
            add(Translation.tr("Fetch"), "sync", () => Git.fetch(repo));
            add(Translation.tr("Pull"), "download", () => Git.pull(repo));
            add(Translation.tr("Push"), "upload", () => Git.push(repo));
            items.push({ separator: true });
            add(Translation.tr("Stage all"), "add", () => Git.stage(repo, null));
            add(Translation.tr("New branch…"), "account_tree", () => Git.newBranchPrompt(repo, Git.branchText(v.gitDir)));
        } else {
            add(Translation.tr("Create a repository here"), "add_circle", () => Git.initHere(root.store, v.loc));
        }
        items.push({ separator: true });
        add(Translation.tr("Clone a repository here…"), "download", () => Git.clonePrompt(root.store, v.loc));
        add(Translation.tr("All repositories"), "commit", () => Git.show(root.store, "", v.paneIndex));
        return items;
    }

    /// A flat item list with separators, as the grouped menu takes it
    function menuGroups(items: var): var {
        const groups = [[]];
        for (const it of items ?? []) {
            if (it.separator) {
                groups.push([]);
                continue;
            }
            const sub = it.submenu ? root.menuGroups(it.submenu) : [];
            groups[groups.length - 1].push({
                label: it.text, icon: it.icon ?? "", themeIcon: it.themeIcon ?? "", shortcut: it.shortcut ?? "",
                danger: !!it.danger, disabled: !!it.disabled, checked: it.checked === true,
                submenu: sub, onClick: sub.length > 0 ? null : () => root.onMenu(it)
            });
        }
        return groups.filter(g => g.length > 0);
    }

    /// gx, gy: screen coordinates of the pointer
    function showMenu(v: var, entry: var, gx: real, gy: real): void {
        const p = root.mapFromGlobal(gx, gy);
        root.showMenuAt(v, entry, p.x, p.y);
    }

    function showMenuAt(v: var, entry: var, x: real, y: real): void {
        root.view = v;
        const list = entry ? root.paths(v) : [];
        let actions = [], apps = [], pending = 2;
        const build = () => {
            if (--pending > 0)
                return;
            root.popup(root.buildMenu(v, entry, actions, apps), x, y);
        };
        FileOps.request("actions", { paths: list, dir: entry || v.isTrash ? "" : root.homeIfVirtual(v) }, { done: m => { actions = m.actions; build(); }, error: () => build() });
        if (entry && !entry.isDir && !v.isTrash && list.length === 1)
            FileOps.request("apps", { mime: entry.mime }, { done: m => { apps = m.apps; build(); }, error: () => build() });
        else
            build();
    }

    /// For menus built elsewhere (sidebar, search filters): items carry their own `run`
    function popup(items: var, x: real, y: real): void {
        menu.openAtPoint(x, y, root.menuGroups(items), { width: 264, subWidth: 320, align: Translation.isRtl ? "right" : "left" });
    }

    function onMenu(item: var): void {
        if (item.run) {
            item.run();
            return;
        }
        const v = root.view ?? root.activeView();
        if (!v)
            return;
        const id = String(item.id ?? "");
        if (id.startsWith("uca:"))
            root.runAction(v, item.act);
        else if (id.startsWith("app:"))
            FileOps.openWith(root.paths(v), id.slice(4));
        else if (id.startsWith("kdcSend:")) {
            const device = root.phones.find(d => d.id === id.slice(8));
            if (device)
                root.sendToPhone(device, root.paths(v));
        } else if (id.startsWith("compressEnc:"))
            FileOps.compressEncrypted(root.paths(v), id.slice(12));
        else if (id.startsWith("compress:"))
            FileOps.compress(root.paths(v), id.slice(9), "", null, null);
        else if (id.startsWith("img:")) {
            const [, tool, arg] = id.split(":");
            FileOps.imageTool(root.selection(v).filter(e => e.kind === "image").map(e => e.path), tool,
                tool === "resize" ? { percent: Number(arg) } : (tool === "convert" ? { format: arg } : { degrees: Number(arg) }));
        } else if (id.startsWith("sort:"))
            root.store.setPane({ sort: id.slice(5), dir: 1 }, v.paneIndex);
        else
            root.dispatch(v, id);
    }

    function dispatch(v: var, id: string): void {
        const sel = root.selection(v);
        switch (id) {
        case "open": root.openSelection(v); break;
        case "newTab": root.store.newTab(sel[0].path); break;
        case "otherPane": root.store.navigate(sel[0].path, v.paneIndex === 0 ? 1 : 0); break;
        case "openWith": root.openWithDialog(v); break;
        case "mountIso": root.mountIso(v); break;
        case "execOn": FileOps.setExecutable(root.paths(v), true); break;
        case "execOff": FileOps.setExecutable(root.paths(v), false); break;
        case "quickShare": root.quickShare(root.paths(v)); break;
        case "cut": root.copy(v, true); break;
        case "copy": root.copy(v, false); break;
        case "paste": root.paste(v, ""); break;
        case "pasteInto": root.paste(v, sel[0].path); break;
        case "rename": root.rename(v); break;
        case "trash": root.trash(v); break;
        case "delete": root.deleteForever(v); break;
        case "restore": FileOps.restore(root.paths(v), res => root.store.setSel([], "", v.paneIndex)); break;
        case "emptyTrash": FileOps.emptyTrash(null); break;
        case "extractHere":
        case "extractTo":
            for (const e of sel.filter(x => x.kind === "archive"))
                FileOps.extract(e.path, id === "extractHere", v.canWrite ? v.loc : "", "", null);
            break;
        case "copyPath": root.copyPathText(v); break;
        case "duplicate": root.duplicate(v); break;
        case "link": FileOps.link(root.paths(v), v.loc); break;
        case "showInFolder": root.reveal(sel[0].path); break;
        case "copyTo": root.pickDestination(v, "copy"); break;
        case "moveTo": root.pickDestination(v, "move"); break;
        case "toPaneCopy": root.toPeer(v, "copy"); break;
        case "toPaneMove": root.toPeer(v, "move"); break;
        case "bookmark": {
            const target = root.bookmarkTarget(v);
            if (target.length > 0)
                root.toggleBookmark(target);
            break;
        }
        case "wallpaper": FileOps.setWallpaper(sel[0].path); break;
        case "checksums": root.checksums(v); break;
        case "terminal": root.terminal(v); break;
        case "newWindow": root.newWindow(v); break;
        case "diskUsage": root.diskUsage(sel[0].path); break;
        case "diskUsageHere": root.diskUsage(v.loc); break;
        case "duplicates": root.duplicatesIn(v); break;
        case "compareSel": root.compare(sel[0].path, sel[1].path, null, ""); break;
        case "compareFiles": root.compareFiles(sel[0].path, sel[1].path, null); break;
        case "comparePanes": root.compare(v.loc, root.peerDir(v), null, ""); break;
        case "compareHere": root.comparePrompt(v); break;
        case "star": root.toggleStar(v); break;
        case "newFolder": v.createNewFolder(); break;
        case "newFile": v.createNewFile("New document.txt"); break;
        case "selectAll": v.selectAll(); break;
        case "selectPattern": root.selectPatternPrompt(v); break;
        case "invertSel": v.invertSelection(); break;
        case "sortDir": root.store.setPane({ dir: -v.sortDir }, v.paneIndex); break;
        case "view": root.store.setPane({ view: v.viewMode === "grid" ? "list" : "grid" }, v.paneIndex); break;
        case "forgetView": root.store.forgetFolderView(v.loc, v.paneIndex); break;
        case "hidden": root.store.setShowHidden(!root.store.showHidden); break;
        case "folderSizes": root.store.setShowFolderSizes(!root.store.showFolderSizes); break;
        case "split": root.store.toggleSplit(); break;
        case "connect": root.connectServer(); break;
        case "actionsEditor": root.openDialog(actionsComp, { backend: FileOps.backend }, dialog => dialog.saved.connect(() => root.loadActions())); break;
        case "shortcuts": root.openDialog(helpComp, {}, null); break;
        case "properties": root.properties(v); break;
        }
    }

    function connectServer(): void {
        root.store.connectServerOpen = true;
    }

    function mountNet(uri: string): void {
        root.toast(Translation.tr("Connecting…"), "lan");
        FileOps.request("net_mount", { uri: uri }, {
            done: m => {
                root.store.bookmarksChanged();
                root.store.navigate(m.path);
            },
            error: msg => root.toast(msg, "error")
        });
    }

    // ───────────────────────── keyboard ─────────────────────────

    /// One letter jumps to the next name starting with it (repeat it to cycle); more letters
    /// narrow the match; Backspace edits, Escape clears.
    function typeAhead(v: var, ch: string): void {
        if (ch.length === 0 || v.visibleItems.length === 0)
            return;
        root.typeBuffer += ch.toLocaleLowerCase();
        root.typeMatch(v, false);
    }

    function typeClear(): void {
        root.typeBuffer = "";
        root.typeMiss = false;
        typeTimer.stop();
    }

    function typeMatch(v: var, editing: bool): void {
        typeTimer.restart();
        const names = v.visibleItems.map(e => e.name.toLocaleLowerCase());
        const n = names.length;
        const first = Array.from(root.typeBuffer)[0];
        const repeated = root.typeBuffer.length > 1 && Array.from(root.typeBuffer).every(c => c === first);
        const cursor = root.cursorIndex(v);
        const from = (query, includeCurrent) => {
            for (let k = includeCurrent ? 0 : 1; k <= n; k++) {
                const i = (cursor + k + n) % n;
                if (names[i].startsWith(query))
                    return i;
            }
            return -1;
        };
        let i;
        if (root.typeBuffer.length === 1) {
            i = from(root.typeBuffer, false);
        } else {
            i = from(root.typeBuffer, true);
            if (i < 0 && repeated && !editing) {
                // "ss": no name starts with that, so cycle through the "s" names instead
                root.typeBuffer = first;
                i = from(first, false);
            }
        }
        root.typeMiss = i < 0;
        if (i >= 0)
            root.selectIndex(v, i, false);
    }

    function cursorIndex(v: var): int {
        const map = v.selMap, items = v.visibleItems;
        const cursor = String(v.pane?.cursor ?? "");
        let i = map[cursor] ? items.findIndex(e => e.path === cursor) : -1;
        if (i < 0)
            i = items.findIndex(e => map[e.path]);
        return i;
    }

    function selectIndex(v: var, i: int, extend: bool): void {
        const items = v.visibleItems;
        if (i < 0 || i >= items.length)
            return;
        const target = items[i].path;
        let anchor = String(v.pane?.anchor ?? "");
        let picked = [target];
        if (extend) {
            let a = items.findIndex(e => e.path === anchor);
            if (a < 0) {
                a = Math.max(0, root.cursorIndex(v));
                anchor = items[a].path;
            }
            picked = items.slice(Math.min(a, i), Math.max(a, i) + 1).map(e => e.path);
        } else {
            anchor = target;
        }
        root.store.setSel(picked, anchor, v.paneIndex);
        root.store.setPane({ cursor: target }, v.paneIndex);
        v.ensureVisible(i);
    }

    function moveCursor(v: var, delta: int, mods: int): void {
        const n = v.visibleItems.length;
        if (n === 0 || delta === 0)
            return;
        const cur = root.cursorIndex(v);
        let next = cur + delta;
        if (cur < 0) {
            // After a delete the rows behind it have moved up one: Left takes the one before
            // the gap, Right the one that slid into it
            if (v.lostIndex >= 0)
                next = v.lostIndex + delta - (delta > 0 ? 1 : 0);
            else
                next = delta > 0 ? 0 : n - 1;
        }
        root.selectIndex(v, Math.max(0, Math.min(n - 1, next)), cur >= 0 && (mods & Qt.ShiftModifier) !== 0);
    }

    function showMenuAtCursor(v: var): void {
        const i = root.cursorIndex(v);
        const entry = i >= 0 ? v.visibleItems[i] : null;
        if (entry && !v.selMap[entry.path])
            root.store.setSel([entry.path], entry.path, v.paneIndex);
        const r = v.itemRect(i);
        const p = v.mapToItem(root, r.x + Math.min(r.width / 2, 160), r.y + r.height / 2);
        root.showMenuAt(v, entry, p.x, p.y);
    }

    function zoom(v: var, direction: int): void {
        root.store.setPane({ tile: Math.max(88, Math.min(240, v.tileSize + direction * 16)) }, v.paneIndex);
    }

    /// Returns true when the key was used
    function handleKey(v: var, ev: var): bool {
        const ctrl = (ev.modifiers & Qt.ControlModifier) !== 0, alt = (ev.modifiers & Qt.AltModifier) !== 0, shift = (ev.modifiers & Qt.ShiftModifier) !== 0;
        const type = () => {
            if (ev.text.length === 1 && !ctrl && !alt && !(ev.modifiers & Qt.MetaModifier) && ev.text >= " " && ev.text !== "\x7f") {
                root.typeAhead(v, ev.text);
                return true;
            }
            return false;
        };
        const either = (when, run) => {
            if (!when)
                return type();
            run();
            return true;
        };
        // A mirrored window lays items out from the right, so Left and Right trade places
        let key = ev.key;
        if (Translation.isRtl && !alt && (key === Qt.Key_Left || key === Qt.Key_Right))
            key = key === Qt.Key_Left ? Qt.Key_Right : Qt.Key_Left;
        const grid = v.viewMode === "grid";
        switch (key) {
        case Qt.Key_Up: if (alt) return false; root.moveCursor(v, grid ? -v.columns : -1, ev.modifiers); return true;
        case Qt.Key_Down: if (alt) return false; root.moveCursor(v, grid ? v.columns : 1, ev.modifiers); return true;
        case Qt.Key_Left: if (alt) return false; root.moveCursor(v, grid ? -1 : 0, ev.modifiers); return true;
        case Qt.Key_Right: if (alt) return false; root.moveCursor(v, grid ? 1 : 0, ev.modifiers); return true;
        case Qt.Key_Home: root.selectIndex(v, 0, shift); return true;
        case Qt.Key_End: root.selectIndex(v, v.visibleItems.length - 1, shift); return true;
        case Qt.Key_PageUp: root.moveCursor(v, -v.pageStep, ev.modifiers); return true;
        case Qt.Key_PageDown: root.moveCursor(v, v.pageStep, ev.modifiers); return true;
        case Qt.Key_Return:
        case Qt.Key_Enter: alt ? root.properties(v) : root.openSelection(v); return true;
        case Qt.Key_Backspace:
            if (root.typeBuffer.length > 0) {
                root.typeBuffer = Array.from(root.typeBuffer).slice(0, -1).join("");
                if (root.typeBuffer.length > 0)
                    root.typeMatch(v, true);
                else
                    root.typeMiss = false;
            } else {
                root.store.back(v.paneIndex);
            }
            return true;
        case Qt.Key_Delete: shift ? root.deleteForever(v) : root.trash(v); return true;
        case Qt.Key_F2: root.rename(v); return true;
        case Qt.Key_F5: shift ? root.toPeer(v, "copy") : v.reload(true); return true;
        case Qt.Key_F6: root.toPeer(v, "move"); return true;
        case Qt.Key_F3: root.store.toggleSplit(); return true;
        case Qt.Key_F4: root.terminal(v); return true;
        case Qt.Key_Menu: root.showMenuAtCursor(v); return true;
        case Qt.Key_F10: if (!shift) return false; root.showMenuAtCursor(v); return true;
        case Qt.Key_Escape:
            if (root.typeBuffer.length > 0)
                root.typeClear();
            else if (v.selList.length > 0)
                root.store.setSel([], "", v.paneIndex);
            else if (v.searchQuery.length > 0)
                root.store.setPane({ query: "" }, v.paneIndex);
            else
                return false;
            return true;
        case Qt.Key_Space:
            if (root.typeBuffer.length > 0 && !ctrl)
                root.typeAhead(v, " ");
            else
                root.preview(v);
            return true;
        case Qt.Key_Tab:
        case Qt.Key_Backtab: {
            if (ctrl || !root.store.splitActive)
                return false;
            const other = v.paneIndex === 0 ? 1 : 0;
            root.store.focusPane(other);
            root.panes.focusPaneView(other);
            return true;
        }
        case Qt.Key_R: return either(ctrl, () => v.reload(true));
        case Qt.Key_A: return either(ctrl, () => v.selectAll());
        case Qt.Key_S: return either(ctrl, () => root.selectPatternPrompt(v));
        case Qt.Key_I: return either(ctrl, () => v.invertSelection());
        case Qt.Key_C: return either(ctrl, () => shift ? root.copyPathText(v) : root.copy(v, false));
        case Qt.Key_X: return either(ctrl, () => root.copy(v, true));
        case Qt.Key_V: return either(ctrl, () => root.paste(v, ""));
        case Qt.Key_Z: return either(ctrl, () => FileOps.undo());
        case Qt.Key_N: return either(ctrl, () => alt ? root.newWindow(v) : (shift ? v.createNewFolder() : v.createNewFile("New document.txt")));
        case Qt.Key_H: return either(ctrl, () => root.store.setShowHidden(!root.store.showHidden));
        case Qt.Key_T: return either(ctrl && alt, () => root.terminal(v));
        case Qt.Key_D: return either(ctrl, () => root.dispatch(v, "bookmark"));
        case Qt.Key_1: return either(ctrl, () => root.store.setPane({ view: "grid" }, v.paneIndex));
        case Qt.Key_2: return either(ctrl, () => root.store.setPane({ view: "list" }, v.paneIndex));
        case Qt.Key_Plus:
        case Qt.Key_Equal: return either(ctrl, () => root.zoom(v, 1));
        case Qt.Key_Minus: return either(ctrl, () => root.zoom(v, -1));
        }
        if (root.tryActionShortcut(v, ev))
            return true;
        return type();
    }

    Timer {
        id: typeTimer
        interval: 1300
        onTriggered: root.typeClear()
    }

    // ───────────────────────── layers ─────────────────────────

    // What type-to-find is looking for
    Rectangle {
        visible: root.typeBuffer.length > 0
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.margins: 24
        implicitWidth: Math.min(360, typeText.implicitWidth + 32)
        implicitHeight: 40
        radius: 20
        color: ClockStyle.colSheet
        StyledText {
            id: typeText
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width - 24)
            elide: Text.ElideLeft
            text: Translation.tr("Find: %1").arg(root.typeBuffer)
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.DemiBold
            color: root.typeMiss ? ClockStyle.colError : ClockStyle.colPrimary
        }
    }

    TransferPanel {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: 24
        anchors.bottomMargin: 96
        width: 340
        jobs: FileOps.jobs
        canPause: true
        onPauseRequested: (id, paused) => FileOps.pauseJob(id, paused)
        onCancelRequested: id => FileOps.cancelJob(id)
        onDismissRequested: id => FileOps.dismissJob(id)
    }

    Item {
        id: dialogHost
        anchors.fill: parent
        z: 2
    }

    M3EGroupedMenu {
        id: menu
        z: 3
        mirrored: Translation.isRtl
        onClosed: if (!root.dialogItem) root.refocus()
    }

    Component { id: promptComp; PromptDialog {} }
    Component { id: conflictComp; ConflictDialog {} }
    Component { id: propertiesComp; PropertiesDialog {} }
    Component { id: actionsComp; ActionsEditor {} }
    Component { id: previewComp; FilePreview {} }
    Component { id: checksumComp; ChecksumDialog {} }
    Component { id: folderPickerComp; FolderPickerDialog {} }
    Component { id: dupesComp; DuplicatesDialog {} }
    Component { id: duComp; DiskUsageDialog {} }
    Component { id: compareComp; CompareDialog {} }
    Component { id: fileDiffComp; FileDiffDialog {} }
    Component { id: archiveComp; ArchiveDialog {} }
    Component { id: bulkComp; BulkRenameDialog {} }
    Component {
        id: helpComp
        FmDialog {
            id: help
            title: Translation.tr("Keyboard shortcuts")
            cardWidth: 560
            Repeater {
                model: [
                    ["Enter", Translation.tr("Open")], ["Space", Translation.tr("Quick look")], ["F2", Translation.tr("Rename")], ["Delete", Translation.tr("Move to Trash")],
                    ["Shift+Delete", Translation.tr("Delete permanently")], ["Ctrl+C / X / V", Translation.tr("Copy / cut / paste")], ["Ctrl+Z", Translation.tr("Undo")],
                    ["F5 / Ctrl+R", Translation.tr("Refresh")], ["F3", Translation.tr("Split view; Tab switches pane")], ["Shift+F5 / F6", Translation.tr("Copy / move to the other pane")],
                    ["Ctrl+A", Translation.tr("Select all")], ["Ctrl+S", Translation.tr("Select by pattern")], ["Ctrl+I", Translation.tr("Invert selection")],
                    ["Middle click", Translation.tr("Open a directory in a new tab")], ["Ctrl+Shift+N", Translation.tr("New directory")], ["Ctrl+N", Translation.tr("New empty file")],
                    ["Ctrl+T / W", Translation.tr("New tab / close tab")], ["Alt+1 … 9", Translation.tr("Switch to a tab (9 is the last)")], ["Ctrl+B", Translation.tr("Show or hide the sidebar labels")], ["Ctrl+L", Translation.tr("Edit the path")], ["Ctrl+F", Translation.tr("Search")],
                    ["Ctrl+H", Translation.tr("Show hidden files")], ["Ctrl+1 / 2", Translation.tr("Icon / list view")], ["Alt+← → ↑", Translation.tr("Back, forward, up")],
                    ["Alt+Enter", Translation.tr("Properties")], ["F4 / Ctrl+Alt+T", Translation.tr("Open a terminal here")], ["Ctrl+Alt+N", Translation.tr("New window")],
                    ["Menu / Shift+F10", Translation.tr("Context menu")], ["Ctrl+D", Translation.tr("Bookmark")], ["Ctrl++ / −", Translation.tr("Zoom icons")],
                    [Translation.tr("Type a name"), Translation.tr("Jump to a file")]
                ]
                delegate: RowLayout {
                    id: line
                    required property var modelData
                    Layout.fillWidth: true
                    StyledText { Layout.preferredWidth: 180; text: line.modelData[0]; font.pixelSize: Appearance.font.pixelSize.smallie; font.weight: Font.DemiBold; color: ClockStyle.colPrimary }
                    StyledText { Layout.fillWidth: true; text: line.modelData[1]; font.pixelSize: Appearance.font.pixelSize.smallie; color: ClockStyle.colOnSurface }
                }
            }
            actions: [FmButton { text: Translation.tr("Close"); kind: "tonal"; onClicked: help.close() }]
        }
    }
}
