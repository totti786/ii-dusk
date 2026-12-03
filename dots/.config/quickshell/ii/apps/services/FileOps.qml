pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.ii.fileManager

/**
 * The fork's file operations for the standalone File Manager. Everything that touches files
 * goes to the long-lived helper behind the fork's Files app (scripts/files/fm_helper_run.sh),
 * so jobs run side by side: a large copy never holds up browsing. This singleton owns the
 * jobs, name clashes and undo; ops/FileUi.qml draws them and asks the questions.
 *
 * The helper may be the installed Rust binary, so only its existing operations are used.
 */
Singleton {
    id: root

    readonly property string home: backend.home.length > 0 ? backend.home : String(Quickshell.env("HOME") ?? "")
    readonly property alias backend: backend

    property var jobs: []
    property var conflictQueue: []
    property var undoStack: []
    /// path -> entry, for everything listed so far (menus and openers need the type and mode)
    property var known: ({})
    property var thumbable: ({})
    property var iconMap: ({})

    /// A watched folder changed on disk
    signal changed(string watchId)
    /// Folders whose contents an operation here changed ("trash" for the Trash)
    signal mutated(var dirs)
    signal notify(string text, string icon, bool undoable)
    /// A question for the window: {title, message, confirmText, danger, input, label, secret,
    /// accept(text), cancel()}
    signal ask(var spec)
    signal conflictsChanged()

    Component.onDestruction: backend.forceRun = false

    // ───────────────────────── the helper ─────────────────────────

    property var _waiting: []

    FileBackend {
        id: backend
        forceRun: true
        onReadyChanged: {
            if (!backend.ready)
                return;
            const queued = root._waiting;
            root._waiting = [];
            for (const q of queued)
                q.ticket.id = backend.request(q.op, q.payload, q.handlers);
        }
        onChanged: watchId => root.changed(watchId)
    }

    /// Returns a ticket for cancel(); requests made before the helper is up are sent when it is.
    function request(op: string, payload: var, handlers: var): var {
        const ticket = { id: -1, cancelled: false };
        if (backend.ready)
            ticket.id = backend.request(op, payload, handlers);
        else
            root._waiting = root._waiting.concat([{ op: op, payload: payload, handlers: handlers, ticket: ticket }]);
        return ticket;
    }

    function cancel(ticket: var): void {
        if (!ticket)
            return;
        ticket.cancelled = true;
        if (ticket.id >= 0)
            backend.cancel(ticket.id);
        else
            root._waiting = root._waiting.filter(q => q.ticket !== ticket);
    }

    // ───────────────────────── paths and entries ─────────────────────────

    function dirname(p: string): string {
        const i = p.lastIndexOf("/");
        return i <= 0 ? "/" : p.slice(0, i);
    }

    function basename(p: string): string {
        return p.slice(p.lastIndexOf("/") + 1);
    }

    function urlsToPaths(urls: var): var {
        return Array.from(urls ?? []).map(u => String(u)).filter(u => u.startsWith("file://")).map(u => decodeURIComponent(u.slice(7).replace(/[\r\n]+$/, "")));
    }

    function uriList(paths: var): string {
        return (paths ?? []).map(p => "file://" + String(p).split("/").map(encodeURIComponent).join("/")).join("\r\n");
    }

    readonly property var _extKinds: ({
        app: ["appimage", "deb", "rpm", "exe", "msi", "apk", "flatpakref"],
        design: ["fig", "psd", "xcf", "kra", "ai", "sketch", "blend"],
        iso: ["iso", "img"]
    })

    /// The helper's entry in the shape the app's views expect (milliseconds, their kind names).
    /// In the Trash, `trashName` is the path: restore and delete take paths.
    function adapt(e: var, inTrash: bool): var {
        const out = Object.assign({}, e);
        out.isSymlink = e.isLink === true;
        out.mtime = Math.round(Number(e.mtime ?? 0) * 1000);
        if (inTrash) {
            const orig = String(e.origPath ?? "");
            out.trashName = e.path;
            out.name = orig.length > 0 ? root.basename(orig) : e.name;
            out.origDir = orig.length > 0 ? root.dirname(orig) : "";
            out.deletedAt = String(e.deleted ?? "");
        }
        const dot = out.name.lastIndexOf(".");
        const ext = !e.isDir && dot > 0 ? out.name.slice(dot + 1) : "";
        out.ext = ext.toUpperCase();
        let kind = String(e.kind ?? "file");
        if (!e.isDir && (kind === "file" || kind === "exec" || kind === "font" || kind === "book")) {
            const lower = ext.toLowerCase();
            const byExt = Object.keys(root._extKinds).find(k => root._extKinds[k].indexOf(lower) >= 0);
            kind = byExt ?? (kind === "book" ? "doc" : kind === "exec" ? "app" : kind === "font" ? "design" : "text");
        }
        out.kind = kind;
        // Executable launchers show without their extension, so no badge repeats it
        if (root.displayName(out) !== out.name)
            out.ext = "";
        return out;
    }

    function _learn(items: var): void {
        const next = root.known;
        for (const it of items)
            next[it.path] = it;
    }

    function _adaptAll(list: var, inTrash: bool, hidden: bool): var {
        const out = [];
        for (const e of list ?? []) {
            if (!hidden && e.hidden && !inTrash)
                continue;
            out.push(root.adapt(e, inTrash));
        }
        root._learn(out);
        return out;
    }

    function _noteTypes(m: var): void {
        if (m.thumbable) {
            const t = root.thumbable;
            for (const mime of m.thumbable)
                t[mime] = true;
        }
        if (m.icons)
            Object.assign(root.iconMap, m.icons);
    }

    // ───────────────────────── listing and search ─────────────────────────

    /// done({ok, items, dir, writable, error, notFolder}); partial(items) for huge folders
    function list(path: string, hidden: bool, done: var, partial: var): var {
        const virtual = path === "trash" ? "trash:///" : path === "recent" ? "recent:///" : path === "starred" ? "starred:///" : path;
        const inTrash = path === "trash";
        const showAll = hidden || path === "recent" || path === "starred";
        let streamed = [];
        return root.request("list", { path: virtual }, {
            partial: m => {
                root._noteTypes(m);
                streamed = streamed.concat(root._adaptAll(m.entries, inTrash, showAll));
                if (partial)
                    partial(streamed);
            },
            done: m => {
                root._noteTypes(m);
                const items = streamed.concat(root._adaptAll(m.entries, inTrash, showAll));
                done({
                    ok: true, items: items, writable: m.writable !== false, streamed: m.streamed === true,
                    dir: { path: path, totalBytes: m.total ?? 0, freeBytes: m.free ?? 0 }
                });
            },
            error: msg => done({ ok: false, items: [], error: msg, notFolder: /Not a (folder|directory)/.test(msg) })
        });
    }

    /// Name or content search below `path`; results arrive in batches through partial(items)
    function search(path: string, query: string, hidden: bool, filters: var, partial: var, done: var): var {
        let found = [];
        const add = list => {
            found = found.concat(root._adaptAll(list, false, true));
        };
        return root.request("search", {
            path: path, query: query, hidden: hidden, kind: filters?.kind ?? "", days: filters?.days ?? 0,
            minMb: filters?.minMb ?? 0, content: filters?.content === true
        }, {
            partial: m => {
                add(m.entries);
                if (partial)
                    partial(found);
            },
            done: m => {
                add(m.entries ?? []);
                done({ ok: true, items: found });
            },
            error: msg => done({ ok: false, items: found, error: msg })
        });
    }

    // ───────────────────────── jobs ─────────────────────────

    /// Work is under way that ending the process would cut short
    readonly property bool busy: root.jobs.some(j => j.state === "running")

    function _addJob(job: var): void {
        root.jobs = root.jobs.concat([job]);
    }

    function _patchJob(id: int, changes: var): void {
        root.jobs = root.jobs.map(j => j.id === id ? Object.assign({}, j, changes) : j);
    }

    function dismissJob(id: int): void {
        root.jobs = root.jobs.filter(j => j.id !== id);
        root._doneJobs = root._doneJobs.filter(d => d.id !== id);
    }

    function cancelJob(id: int): void {
        backend.cancel(id);
        // A job waiting on a question is cancelled with it
        const asked = root.conflictQueue.some(c => c.job === id);
        root.conflictQueue = root.conflictQueue.filter(c => c.job !== id);
        if (asked) {
            backend.resolve(id, "cancel", true, "");
            root.conflictsChanged();
        }
    }

    /// A paused job stays "running", so closing the window and unmounting still wait for it
    function pauseJob(id: int, paused: bool): void {
        backend.pause(id, paused);
        root._patchJob(id, { paused: paused, speed: 0 });
    }

    property var _doneJobs: []

    function _finishJob(id: int, ok: bool, message: string): void {
        root._patchJob(id, { state: ok ? "done" : "error", message: message });
        if (ok)
            root._doneJobs = root._doneJobs.concat([{ id: id, at: Date.now() }]);
    }

    Timer {
        interval: 1000
        repeat: true
        running: root._doneJobs.length > 0
        onTriggered: {
            for (const d of root._doneJobs.filter(d => Date.now() - d.at > 3500))
                root.dismissJob(d.id);
        }
    }

    function _conflict(job: int, m: var): void {
        root.conflictQueue = root.conflictQueue.concat([{ job: job, src: m.src, dst: m.dst, mismatch: m.mismatch === true }]);
        root.conflictsChanged();
    }

    /// action: replace, skip, rename or cancel
    function resolveConflict(action: string, all: bool): void {
        const c = root.conflictQueue[0];
        if (!c)
            return;
        root.conflictQueue = root.conflictQueue.slice(1);
        backend.resolve(c.job, action, all, "");
        root.conflictsChanged();
    }

    /// A short operation: a job card while it runs, then `after(result)`
    function _run(op: string, payload: var, title: string, after: var): void {
        let ticket = null;
        ticket = root.request(op, payload, {
            progress: m => {
                if (m.total !== undefined)
                    root._patchJob(ticket.id, { done: m.done, total: m.total, current: m.current ?? "" });
            },
            conflict: m => root._conflict(ticket.id, m),
            done: m => {
                root.dismissJob(ticket.id);
                if (!m.cancelled && m.ok === false && (m.errors ?? []).length > 0)
                    root.notify(m.errors.join("; "), "error", false);
                after(m);
            },
            error: msg => {
                root._finishJob(ticket.id, false, msg);
                after({ ok: false, error: msg });
            }
        });
        const paths = [payload?.dest, payload?.src, payload?.path].concat(payload?.paths ?? [], payload?.srcs ?? []).filter(p => !!p);
        root._addJob({ id: ticket.id, title: title, state: "running", done: 0, total: 0, speed: 0, current: "", icon: "sync", paths: paths });
    }

    function _parents(paths: var): var {
        const out = ({});
        for (const p of paths ?? [])
            out[root.dirname(String(p))] = true;
        return Object.keys(out);
    }

    // ───────────────────────── copy and move ─────────────────────────

    /// done({ok, count, destPaths, error, cancelled})
    function transfer(mode: string, srcs: var, dest: string, done: var): void {
        const list = Array.from(srcs ?? []);
        if (list.length === 0)
            return;
        const verb = mode === "copy" ? Translation.tr("Copying") : Translation.tr("Moving");
        const title = list.length === 1 ? Translation.tr("%1 “%2”").arg(verb).arg(root.basename(list[0])) : Translation.tr("%1 %2 items").arg(verb).arg(list.length);
        const touched = () => root.mutated([dest].concat(mode === "move" ? root._parents(list) : []));
        let ticket = null;
        ticket = root.request("transfer", { mode: mode, srcs: list, dest: dest }, {
            progress: m => root._patchJob(ticket.id, { done: m.done, total: m.total, speed: m.speed, current: m.current }),
            conflict: m => root._conflict(ticket.id, m),
            done: m => {
                const pairs = m.results ?? [];
                if (pairs.length > 0)
                    root._pushUndo({ kind: mode, pairs: pairs, replaced: m.replaced ?? [], label: mode === "copy" ? Translation.tr("copy") : Translation.tr("move") });
                const error = m.cancelled ? Translation.tr("Cancelled") : (m.errors ?? []).join("; ");
                if (m.cancelled)
                    root._finishJob(ticket.id, false, error);
                else if (!m.ok)
                    root._finishJob(ticket.id, false, error);
                else
                    root._finishJob(ticket.id, true, mode === "copy" ? Translation.tr("Copied") : Translation.tr("Moved"));
                touched();
                if (done)
                    done({ ok: m.ok === true && !m.cancelled, cancelled: m.cancelled === true, error: error, count: pairs.length, destPaths: pairs.map(p => p.dst) });
            },
            error: msg => {
                root._finishJob(ticket.id, false, msg);
                touched();
                if (done)
                    done({ ok: false, error: msg, count: 0, destPaths: [] });
            }
        });
        root._addJob({ id: ticket.id, title: title, state: "running", done: 0, total: 0, speed: 0, current: "", icon: mode === "copy" ? "content_copy" : "drive_file_move", paths: [dest].concat(list), pausable: true, paused: false });
    }

    /// Files for other apps to paste, and for the next paste here
    function setClipboard(paths: var, cut: bool): void {
        root.request("clipSet", { paths: Array.from(paths ?? []), cut: cut }, null);
    }

    /// done({paths, cut}) of whatever files are on the system clipboard
    function readClipboard(done: var): void {
        root.request("clipGet", {}, { done: m => done({ paths: m.paths ?? [], cut: m.cut === true }), error: () => done({ paths: [], cut: false }) });
    }

    /// Pastes the system clipboard, or `fallback` ({paths, op}) when it holds no files
    function paste(dest: string, fallback: var, done: var): void {
        root.readClipboard(clip => {
            let paths = clip.paths, cut = clip.cut;
            if (paths.length === 0 && fallback) {
                paths = fallback.paths ?? [];
                cut = fallback.op === "cut";
            }
            if (paths.length === 0) {
                root.notify(Translation.tr("Nothing to paste"), "content_paste_off", false);
                return;
            }
            root.transfer(cut ? "move" : "copy", paths, dest, res => {
                if (done)
                    done(Object.assign({ cut: cut }, res));
            });
        });
    }

    // ───────────────────────── trash and delete ─────────────────────────

    /// done({ok, error, cancelled, trashed, deleted}). What no trash can take is offered
    /// for permanent deletion instead
    function trash(paths: var, done: var): void {
        const list = Array.from(paths ?? []);
        if (list.length === 0)
            return;
        root._run("trash", { paths: list, reportNoTrash: true }, Translation.tr("Moving to the Trash"), m => {
            const pairs = m.results ?? [];
            const kept = m.noTrash ?? [];
            const error = m.error ?? (m.errors ?? []).join("; ");
            if (pairs.length > 0)
                root._pushUndo({ kind: "trash", pairs: pairs, label: Translation.tr("move to Trash") });
            root.mutated(root._parents(list).concat(["trash"]));
            if (pairs.length > 0)
                root.notify(pairs.length === 1 ? Translation.tr("Moved “%1” to the Trash").arg(root.basename(pairs[0].src)) : Translation.tr("Moved %1 items to the Trash").arg(pairs.length), "delete", true);
            const finish = more => {
                if (done)
                    done(Object.assign({ ok: m.ok === true, error: error, trashed: pairs.length, deleted: 0 }, more));
            };
            if (kept.length === 0 || m.cancelled) {
                finish({});
                return;
            }
            root.remove(kept, res => {
                if (res.cancelled)
                    finish(pairs.length > 0 ? { ok: error.length === 0 } : { ok: false, cancelled: true });
                else
                    finish({ ok: res.ok && error.length === 0, error: [error, res.error].filter(e => !!e).join("; "), deleted: res.ok ? kept.length : 0 });
            }, Translation.tr("There is no Trash here."));
        });
    }

    function restore(paths: var, done: var): void {
        const list = Array.from(paths ?? []);
        if (list.length === 0)
            return;
        root._run("restore", { paths: list }, Translation.tr("Restoring"), m => {
            const pairs = m.results ?? [];
            root.mutated(root._parents(pairs.map(p => p.dst)).concat(["trash"]));
            if (done)
                done({ ok: m.ok === true, restored: pairs.length, error: m.error ?? (m.errors ?? []).join("; ") });
        });
    }

    /// Permanent deletion, always asked about first. done({ok, cancelled})
    function remove(paths: var, done: var, note: var): void {
        const list = Array.from(paths ?? []);
        if (list.length === 0)
            return;
        root.ask({
            title: Translation.tr("Delete permanently?"),
            message: (note ? note + " " : "") + (list.length === 1 ? Translation.tr("“%1” will be deleted for good. This can’t be undone.").arg(root.known[list[0]]?.name ?? root.basename(list[0]))
                : Translation.tr("%1 items will be deleted for good. This can’t be undone.").arg(list.length)),
            input: false, danger: true, confirmText: Translation.tr("Delete"),
            accept: () => root._run("delete", { paths: list }, Translation.tr("Deleting"), m => {
                root.mutated(root._parents(list).concat(["trash"]));
                if (done)
                    done({ ok: m.ok === true, error: m.error ?? (m.errors ?? []).join("; ") });
            }),
            cancel: () => {
                if (done)
                    done({ ok: false, cancelled: true });
            }
        });
    }

    function emptyTrash(done: var): void {
        root.ask({
            title: Translation.tr("Empty the Trash?"), message: Translation.tr("Everything in the Trash will be deleted for good."),
            input: false, danger: true, confirmText: Translation.tr("Empty Trash"),
            accept: () => root._run("emptyTrash", {}, Translation.tr("Emptying the Trash"), m => {
                root.mutated(["trash"]);
                if (done)
                    done({ ok: m.ok === true, error: m.error ?? (m.errors ?? []).join("; ") });
            }),
            cancel: () => {
                if (done)
                    done({ ok: false, cancelled: true });
            }
        });
    }

    // ───────────────────────── names ─────────────────────────

    function rename(path: string, name: string, done: var): void {
        root.request("rename", { path: path, name: name }, {
            done: m => {
                if (m.src !== m.dst)
                    root._pushUndo({ kind: "rename", pairs: [{ src: m.src, dst: m.dst }], label: Translation.tr("rename") });
                root.mutated([root.dirname(path)]);
                done({ ok: true, newPath: m.dst });
            },
            error: msg => done({ ok: false, error: msg })
        });
    }

    /// "New folder", "New folder 2", …: the helper refuses a taken name, so the next is tried
    function _create(op: string, dir: string, name: string, label: string, done: var, n: int): void {
        const dot = op === "newfile" ? name.lastIndexOf(".") : -1;
        const stem = dot > 0 ? name.slice(0, dot) : name, ext = dot > 0 ? name.slice(dot) : "";
        const attempt = n < 2 ? name : stem + " " + n + ext;
        root.request(op, { dir: dir, name: attempt }, {
            done: m => {
                root._pushUndo({ kind: "create", pairs: [{ dst: m.dst }], label: label });
                root.mutated([dir]);
                done({ ok: true, item: { path: m.dst, name: attempt } });
            },
            error: msg => {
                if (msg.indexOf("exists") >= 0 && n < 200)
                    root._create(op, dir, name, label, done, n + 1);
                else
                    done({ ok: false, error: msg });
            }
        });
    }

    function createFolder(dir: string, name: string, done: var): void {
        root._create("mkdir", dir, name.length > 0 ? name : Translation.tr("New Directory"), Translation.tr("new directory"), done, 1);
    }

    function createFile(dir: string, name: string, done: var): void {
        root._create("newfile", dir, name.length > 0 ? name : Translation.tr("New File.txt"), Translation.tr("new file"), done, 1);
    }

    function link(targets: var, dir: string): void {
        for (const target of targets ?? [])
            root.request("symlink", { target: target, dir: dir }, {
                done: () => root.mutated([dir]),
                error: msg => root.notify(msg, "error", false)
            });
    }

    /// pairs: [[path, newName], …]
    function bulkRename(pairs: var): void {
        root.request("bulkRename", { pairs: pairs }, {
            done: m => {
                root._pushUndo({ kind: "move", pairs: m.results, label: Translation.tr("rename") });
                root.mutated(root._parents(m.results.map(r => r.dst)));
            },
            error: msg => root._fail(msg)
        });
    }

    // ───────────────────────── archives ─────────────────────────

    /// format: zip, 7z, tar.gz, tar.xz, tar.zst. done({ok, dst, error})
    function compress(paths: var, format: string, password: string, extra: var, done: var): void {
        const list = Array.from(paths ?? []);
        if (list.length === 0)
            return;
        root._run("compress", Object.assign({ paths: list, format: format, password: password }, extra ?? {}), Translation.tr("Compressing"), m => {
            if (m.dst) {
                root.mutated([root.dirname(m.dst)]);
                root.notify(Translation.tr("Created “%1”").arg(root.basename(m.dst)), "folder_zip", false);
            }
            if (done)
                done({ ok: !!m.dst, dst: m.dst ?? "", error: m.error ?? "" });
        });
    }

    function compressEncrypted(paths: var, format: string): void {
        root.ask({
            title: Translation.tr("Protect with a password"),
            message: Translation.tr("Anyone opening the .%1 will need it. There is no way to recover it.").arg(format),
            input: true, secret: true, label: Translation.tr("Password"), confirmText: Translation.tr("Compress"),
            accept: text => {
                if (text.length > 0)
                    root.compress(paths, format, text, null, null);
            }
        });
    }

    /// here: into the archive's own folder instead of a folder named after it
    function extract(path: string, here: bool, dest: string, password: string, done: var): void {
        const payload = { path: path, here: here, password: password };
        if (dest.length > 0)
            payload.dest = dest;
        root._run("extract", payload, Translation.tr("Extracting “%1”").arg(root.basename(path)), m => {
            if (m.password) {
                root.ask({
                    title: Translation.tr("Password needed"),
                    message: (m.wrong ? Translation.tr("That password did not work for “%1”.") : Translation.tr("“%1” is protected.")).arg(root.basename(path)),
                    input: true, secret: true, label: Translation.tr("Password"), confirmText: Translation.tr("Extract"),
                    accept: text => {
                        if (text.length > 0)
                            root.extract(path, here, dest, text, done);
                    }
                });
                return;
            }
            if (m.dst) {
                root.mutated([root.dirname(m.dst), dest.length > 0 ? dest : root.dirname(path)]);
                if (m.ok !== false)
                    root.notify(Translation.tr("Extracted"), "unarchive", false);
            }
            if (done)
                done({ ok: m.ok !== false, dst: m.dst ?? "", error: m.error ?? "" });
        });
    }

    // ───────────────────────── undo ─────────────────────────

    function _pushUndo(step: var): void {
        root.undoStack = root.undoStack.concat([step]).slice(-30);
    }

    function undo(): void {
        if (root.undoStack.length === 0) {
            root.notify(Translation.tr("Nothing to undo"), "undo", false);
            return;
        }
        const step = root.undoStack[root.undoStack.length - 1];
        root.undoStack = root.undoStack.slice(0, -1);
        const all = (step.pairs ?? []).reduce((a, p) => a.concat([p.src ?? "", p.dst ?? ""]), []).filter(p => p.length > 0);
        const done = () => {
            root.mutated(root._parents(all).concat(["trash"]));
            root.notify(Translation.tr("Undid %1").arg(step.label), "undo", false);
        };
        const finish = () => {
            // Anything a "replace" moved to the Trash comes back last, once its place is free again
            const rep = step.replaced ?? [];
            if (rep.length === 0)
                done();
            else
                root.request("restore", { paths: rep.map(r => r.dst) }, { done: done, error: m => { done(); root.notify(m, "error", false); } });
        };
        const fail = m => root.notify(m, "error", false);
        if (step.kind === "trash") {
            root.request("restore", { paths: step.pairs.map(p => p.dst) }, { done: finish, error: fail });
        } else if (step.kind === "rename") {
            const p = step.pairs[0];
            root.request("rename", { path: p.dst, name: root.basename(p.src) }, { done: finish, error: fail });
        } else if (step.kind === "move") {
            // Put each item back where it came from, under the name it had
            let left = step.pairs.length;
            for (const p of step.pairs) {
                const names = {};
                names[p.dst] = root.basename(p.src);
                root.request("transfer", { mode: "move", srcs: [p.dst], dest: root.dirname(p.src), names: names }, {
                    done: () => { if (--left === 0) finish(); }, error: fail
                });
            }
        } else if (step.kind === "copy" || step.kind === "create") {
            // The copies go to the Trash rather than being erased, in case they were worked on since
            root.request("trash", { paths: step.pairs.map(p => p.dst) }, { done: finish, error: fail });
        }
    }

    // ───────────────────────── opening ─────────────────────────

    function _fail(msg: string): void {
        root.notify(msg, "error", false);
    }

    /// A launcher runs only if it is marked executable or installed in an applications folder:
    /// its Exec= can be any command, so one that was merely downloaded opens as text instead.
    function open(path: string): void {
        if (path.toLowerCase().endsWith(".desktop")) {
            const e = root.known[path];
            const dataDirs = [Quickshell.env("XDG_DATA_HOME") || root.home + "/.local/share"]
                .concat((Quickshell.env("XDG_DATA_DIRS") || "/usr/local/share:/usr/share").split(":"));
            const installed = dataDirs.some(d => d && path.startsWith(d.replace(/\/+$/, "") + "/applications/"));
            if (installed || (e !== undefined && root.isExecutable(e))) {
                // gio only launches Type=Application; links and malformed files still open
                Quickshell.execDetached(["sh", "-c", 'gio launch "$1" || exec xdg-open "$1"', "sh", path]);
                return;
            }
            root.notify(Translation.tr("Make it executable to launch it"), "rocket_launch", false);
        }
        root.request("open", { paths: [path] }, { error: m => root._fail(m) });
    }

    function openWith(paths: var, appId: string): void {
        root.request("open", { paths: Array.from(paths ?? []), app: appId }, { error: m => root._fail(m) });
    }

    function setDefaultApp(appId: string, mime: string): void {
        root.request("setDefaultApp", { app: appId, mime: mime }, { error: m => root._fail(m) });
    }

    function isExecutable(e: var): bool {
        return /[xst]/.test(String(e?.mode ?? "").slice(1));
    }

    /// Executable launchers read like the apps they are, without the extension
    function displayName(e: var): string {
        const name = String(e?.name ?? "");
        return e?.mime === "application/x-desktop" && !e.isDir && root.isExecutable(e) ? name.replace(/(.)\.desktop$/i, "$1") : name;
    }

    /// Like chmod +x / -x on each file: whoever may read it may run it
    function setExecutable(paths: var, on: bool): void {
        for (const path of paths ?? []) {
            const e = root.known[path];
            if (!e || e.isLink)
                continue;
            const mode = String(e.mode);
            let bits = 0;
            for (let i = 0; i < 9; i++)
                if (!"-ST".includes(mode[i + 1]))
                    bits |= 1 << (8 - i);
            bits = on ? bits | 0o100 | ((bits & 0o444) >> 2) : bits & ~0o111;
            root.request("chmod", { paths: [path], mode: bits.toString(8), recursive: false }, {
                done: m => {
                    if (m.errors?.length > 0)
                        root._fail(m.errors[0]);
                    root.mutated([root.dirname(path)]);
                },
                error: m => root._fail(m)
            });
        }
    }

    /// The terminal chosen in Settings, started in `dir`; the helper picks one when none is set
    function openTerminal(dir: string, command: var): void {
        const chosen = String(Config.options?.apps?.terminal ?? "").trim();
        const run = Array.from(command ?? []);
        if (chosen.length === 0 && run.length === 0) {
            root.request("terminal", { dir: dir }, { error: m => root._fail(m) });
            return;
        }
        // The setting may carry arguments ("kitty -1"), and a single-instance terminal
        // ignores the working directory it is started in, so each one is told where to open
        Quickshell.execDetached(["bash", "-c",
            'd=$1; [ -d "$d" ] || d=$(dirname -- "$d"); [ -d "$d" ] || d=$HOME; cd -- "$d" || exit 1\n'
            + 'read -r -a cmd <<< "$2"\n'
            + 'shift 2\n'
            + 'for t in "${cmd[0]}" alacritty kitty foot wezterm ghostty konsole gnome-terminal xterm; do\n'
            + '  command -v "$t" >/dev/null 2>&1 || continue\n'
            + '  [ "$t" = "${cmd[0]}" ] || cmd=("$t")\n'
            + '  run=()\n'
            + '  if [ $# -gt 0 ]; then\n'
            + '    case ${t##*/} in kitty|foot) run=("$@") ;; wezterm|gnome-terminal) run=(-- "$@") ;; *) run=(-e "$@") ;; esac\n'
            + '  fi\n'
            + '  case ${t##*/} in\n'
            + '    kitty) exec "${cmd[@]}" --directory "$d" "${run[@]}" ;;\n'
            + '    alacritty) exec "${cmd[@]}" --working-directory "$d" "${run[@]}" ;;\n'
            + '    foot|ghostty) exec "${cmd[@]}" "--working-directory=$d" "${run[@]}" ;;\n'
            + '    wezterm) exec "${cmd[@]}" start --cwd "$d" "${run[@]}" ;;\n'
            + '    konsole) exec "${cmd[@]}" --workdir "$d" "${run[@]}" ;;\n'
            + '    *) exec "${cmd[@]}" "${run[@]}" ;;\n'
            + '  esac\n'
            + 'done',
            "open-terminal", dir, chosen].concat(run));
    }

    /// A root shell in a directory this user may not read; polkit asks for the password
    function openTerminalAsRoot(dir: string): void {
        root.openTerminal(Quickshell.env("HOME"), ["pkexec", "sh", "-c", 'cd -- "$1" && exec "$(command -v bash || echo sh)"', "root-shell", dir]);
    }

    function setWallpaper(path: string): void {
        root.request("wallpaper", { path: path }, {
            done: () => root.notify(Translation.tr("Wallpaper set"), "wallpaper", false),
            error: m => root._fail(m)
        });
    }

    /// tool: resize {percent}, convert {format}, rotate {degrees}
    function imageTool(paths: var, tool: string, args: var): void {
        const list = Array.from(paths ?? []);
        root._run("image_tool", Object.assign({ paths: list, tool: tool }, args), Translation.tr("Processing images"), () => root.mutated(root._parents(list)));
    }

    function runAction(action: var, paths: var, dir: string): void {
        root.request("runAction", { actionId: action.id, paths: Array.from(paths ?? []), dir: dir }, {
            done: m => {
                if (!m.ok)
                    root._fail(Translation.tr("%1 failed (exit %2)%3").arg(m.name).arg(m.code).arg(m.stderr ? ": " + m.stderr.split("\n").pop() : ""));
                else
                    root.notify(m.background ? Translation.tr("%1 is running").arg(m.name) : Translation.tr("%1 done").arg(m.name), "bolt", false);
                root.mutated([dir]);
            },
            error: msg => root._fail(msg)
        });
    }

    // ───────────────────────── watching ─────────────────────────

    function watch(watchId: string, path: string): void {
        root.request("watch", { watchId: watchId, path: path === "trash" ? "trash:///" : path }, null);
    }

    function unwatch(watchId: string): void {
        root.request("unwatch", { watchId: watchId }, null);
    }
}
