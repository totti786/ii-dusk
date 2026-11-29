pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.functions

/**
 * Filesystem service for the standalone File Manager app. In this fork, listing, search and
 * all changes to files go through FileOps; the helper below still serves drives, details,
 * disk usage, folder previews and thumbnails.
 *
 * Prefers the native C++17 binary (`scripts/filemanager/fs_helper`) for <2ms
 * latency and minimal RAM, and transparently falls back to `fs_helper.py`
 * whenever the C++ binary is missing, ABI-incompatible, or fails.
 * Exposes `rebuildHelper()` so an in-app UI button can recompile the C++ binary
 * on Arch, Fedora, and derivatives.
 *
 * Zero background daemons stay alive when idle (`pgrep -P <pid> == 0`).
 */
Singleton {
    id: root

    readonly property string helperBinPath: `${Directories.scriptPath}/filemanager/fs_helper`
    readonly property string helperPyPath: `${Directories.scriptPath}/filemanager/fs_helper.py`
    readonly property string buildScriptPath: `${Directories.scriptPath}/filemanager/build_helper.sh`
    readonly property string thumbScriptPath: `${Directories.scriptPath}/filemanager/thumb_helper.py`

    // ── Cached disk thumbnail map (path -> cached 320px jpg path) ───────
    property var thumbMap: ({})
    property int thumbRev: 0
    property var _thumbPending: []
    property var _thumbInFlight: ({})

    function thumbFor(path: string): string {
        return String(root.thumbMap[String(path ?? "")] ?? "");
    }

    function requestThumbs(items): void {
        if (!Array.isArray(items) || items.length === 0)
            return;
        const batch = [];
        for (let i = 0; i < items.length; i++) {
            const it = items[i];
            if (!it || !it.path)
                continue;
            const k = String(it.kind ?? "");
            if (k !== "image" && k !== "video") {
                if (!it.isDir && FileOps.thumbable[it.mime] && !root.thumbMap[it.path] && !root._thumbInFlight[it.path])
                    root._systemThumb(it);
                continue;
            }
            if (root.thumbMap[it.path] || root._thumbInFlight[it.path])
                continue;
            root._thumbInFlight[it.path] = true;
            batch.push({ path: String(it.path), kind: k });
        }
        if (batch.length === 0)
            return;
        // Chunk in groups of 32 so first screen appears almost immediately.
        for (let i = 0; i < batch.length; i += 32)
            root._thumbPending.push(batch.slice(i, i + 32));
        root._pumpThumbs();
    }

    function _systemThumb(item): void {
        root._thumbInFlight[item.path] = true;
        FileOps.request("thumb", { path: item.path, mime: item.mime, size: 320 }, {
            done: m => {
                delete root._thumbInFlight[item.path];
                if (!m.thumb)
                    return;
                const next = Object.assign({}, root.thumbMap);
                next[item.path] = m.thumb;
                root.thumbMap = next;
                root.thumbRev += 1;
            },
            error: () => delete root._thumbInFlight[item.path]
        });
    }

    function cancelPendingThumbs(): void {
        root._thumbPending = [];
        root._thumbInFlight = ({});
    }

    function _pumpThumbs(): void {
        if (thumbProc.running || root._thumbPending.length === 0)
            return;
        const chunk = root._thumbPending.shift();
        thumbProc.command = ["python3", root.thumbScriptPath, "--items-json", JSON.stringify(chunk), "--size", "320"];
        thumbProc.running = true;
    }

    // ── Native C++ accelerator state (UI rebuild button hooks into these) ─
    property bool helperReady: false
    property bool helperChecked: false
    property bool helperCanBuild: false
    property bool helperBuilding: false
    property string helperBuildError: ""
    property string helperCompiler: ""
    property string helperDistro: ""
    readonly property string activeBackend: helperReady ? "cpp" : "python"

    // ── Cached live roots (shared by Sidebar, Home, Details) ────────────
    property var roots: []
    property bool loadingRoots: false

    // ── Internal FIFO queue (bounded: 1 active worker, 0 idle children) ─
    property var _queue: []
    property var _activeJob: null
    property var _rebuildCallback: null

    signal helperStatusChanged()
    signal rootsUpdated()
    signal directoryMutated(string dirPath)

    function checkHelper(): void {
        if (checkProc.running)
            return;
        checkProc.command = ["bash", root.buildScriptPath, "check"];
        checkProc.running = true;
    }

    function rebuildHelper(callback): void {
        if (buildProc.running)
            return;
        root.helperBuilding = true;
        root.helperBuildError = "";
        root._rebuildCallback = callback || null;
        buildProc.command = ["bash", root.buildScriptPath, "rebuild"];
        buildProc.running = true;
    }

    function _enqueue(args, cb, allowFallback): void {
        root._queue.push({
            args: args,
            cb: cb || null,
            usedCpp: root.helperReady,
            allowFallback: allowFallback !== false
        });
        root._pumpQueue();
    }

    function _pumpQueue(): void {
        if (workerProc.running || root._queue.length === 0)
            return;
        const job = root._queue.shift();
        root._activeJob = job;
        const cmd = job.usedCpp
            ? [root.helperBinPath].concat(job.args)
            : ["python3", root.helperPyPath].concat(job.args);
        workerProc.command = cmd;
        workerProc.running = true;
    }

    function _finishActiveJob(exitCode: int, stdoutText: string): void {
        const job = root._activeJob;
        root._activeJob = null;
        if (!job) {
            root._pumpQueue();
            return;
        }

        let parsed = null;
        const trimmed = String(stdoutText ?? "").trim();
        if (trimmed.length > 0) {
            try {
                parsed = JSON.parse(trimmed);
            } catch (e) {
                parsed = null;
            }
        }

        // If native C++ binary failed to exec or produced non-JSON, seamlessly fall back to Python.
        if (job.usedCpp && job.allowFallback && (parsed === null || (exitCode !== 0 && !parsed.error))) {
            root.helperReady = false;
            root.helperStatusChanged();
            root._queue.unshift({
                args: job.args,
                cb: job.cb,
                usedCpp: false,
                allowFallback: false
            });
            root._pumpQueue();
            return;
        }

        if (!parsed) {
            parsed = { ok: false, error: `Helper exited with code ${exitCode}` };
        }
        if (job.cb) {
            try {
                job.cb(parsed);
            } catch (e) {
                console.warn("[FileManagerService] callback error:", e);
            }
        }
        root._pumpQueue();
    }

    // ── High-level filesystem API ───────────────────────────────────────
    // Listing, search and every operation that changes files go to FileOps (the fork's
    // long-lived helper), so a running copy never holds up browsing.
    Connections {
        target: FileOps
        function onMutated(dirs) {
            for (const d of dirs)
                root.directoryMutated(d);
        }
    }

    /// Returns a ticket for FileOps.cancel(). `partial(items)` shows a huge folder as it is read.
    function listDir(path: string, showHidden: bool, cb, partial): var {
        return FileOps.list(path, showHidden, res => {
            const dirs = res.ok && !res.streamed ? res.items.filter(i => i.isDir).slice(0, 300) : [];
            if (dirs.length === 0) {
                cb(res);
                return;
            }
            root._peek(dirs.map(i => i.path), showHidden, peeks => {
                for (const item of dirs)
                    Object.assign(item, peeks[item.path] ?? {});
                cb(res);
            });
        }, partial);
    }

    /// filters: {kind, days, minMb, content}
    function searchDir(rootPath: string, query: string, showHidden: bool, filters, partial, cb): var {
        return FileOps.search(rootPath, query, showHidden, filters, partial, cb);
    }

    function loadRoots(cb): void {
        root.loadingRoots = true;
        root._enqueue(["roots"], res => {
            root.loadingRoots = false;
            if (res && res.ok && Array.isArray(res.roots)) {
                root.roots = res.roots;
                root.rootsUpdated();
            }
            if (cb)
                cb(res);
        }, true);
    }

    function loadTrash(cb): void {
        FileOps.list("trash", true, cb, null);
    }

    function loadRecent(limit: int, cb): void {
        const lim = limit > 0 ? limit : 36;
        FileOps.list("recent", true, res => cb(Object.assign({}, res, { items: res.items.slice(0, lim) })), null);
    }

    function loadMeta(path: string, cb): void {
        root._enqueue(["meta", "--path", String(path ?? "")], cb, true);
    }

    function loadDu(path: string, limit: int, cb): void {
        const lim = limit > 0 ? limit : 6;
        root._enqueue(["du", "--path", String(path ?? ""), "--limit", String(lim)], cb, true);
    }

    function createFolder(parentPath: string, name: string, cb): void {
        FileOps.createFolder(parentPath, name, cb);
    }

    function createFile(parentPath: string, name: string, cb): void {
        FileOps.createFile(parentPath, name, cb);
    }

    function renameItem(path: string, newName: string, cb): void {
        FileOps.rename(path, newName, cb);
    }

    function trashItems(paths, cb): void {
        FileOps.trash(paths, cb);
    }

    // A trashed item's `trashName` is its path inside the Trash (FileOps.adapt)
    function restoreTrash(trashPaths, cb): void {
        FileOps.restore(trashPaths, cb);
    }

    function deleteTrash(trashPaths, cb): void {
        FileOps.remove(trashPaths, cb);
    }

    function emptyTrash(cb): void {
        FileOps.emptyTrash(cb);
    }

    function ejectMount(mountPoint: string, cb): void {
        root._enqueue(["eject", "--mount", String(mountPoint ?? "")], cb, true);
    }

    function compressItems(paths, destArchive: string, cb): void {
        const name = FileOps.basename(destArchive).replace(/\.zip$/i, "");
        FileOps.compress(paths, "zip", "", { name: name, dest: FileOps.dirname(destArchive) }, cb);
    }

    function extractArchive(archivePath: string, destDir: string, cb): void {
        FileOps.extract(archivePath, false, destDir, "", cb);
    }

    function moveItems(paths, destDir: string, cb): void {
        FileOps.transfer("move", paths, destDir, cb);
    }

    function copyItems(paths, destDir: string, cb): void {
        FileOps.transfer("copy", paths, destDir, cb);
    }

    function rootMountOf(path: string): string {
        const p = String(path ?? "");
        const list = root.roots ?? [];
        let best = "/";
        for (let i = 0; i < list.length; i++) {
            const m = String(list[i]?.mount ?? "");
            if (!m)
                continue;
            if ((p === m || p.startsWith(m === "/" ? "/" : (m + "/"))) && m.length >= best.length)
                best = m;
        }
        return best;
    }

    function openWithDefault(path: string): void {
        const p = String(path ?? "").trim();
        if (p.length > 0)
            FileOps.open(p);
    }

    function openInTerminal(dirPath: string): void {
        FileOps.openTerminal(String(dirPath ?? "").trim() || FileUtils.trimFileProtocol(Directories.home));
    }

    // ── Folder previews: how many items each holds and a picture or two ──
    property var _peekQueue: []

    function _peek(paths, showHidden: bool, cb): void {
        root._peekQueue.push({ paths: paths, hidden: showHidden, cb: cb });
        root._pumpPeek();
    }

    function _pumpPeek(): void {
        if (peekProc.running || root._peekQueue.length === 0)
            return;
        peekProc.job = root._peekQueue.shift();
        peekProc.command = ["python3", root.helperPyPath, "peek", "--paths-json", JSON.stringify(peekProc.job.paths), "--hidden", peekProc.job.hidden ? "1" : "0"];
        peekProc.running = true;
    }

    Process {
        id: peekProc
        property var job: null
        property string _buf: ""
        stdout: StdioCollector {
            onStreamFinished: peekProc._buf = text
        }
        onExited: {
            let peeks = {};
            try {
                peeks = JSON.parse(peekProc._buf).peeks ?? {};
            } catch (e) {}
            peekProc._buf = "";
            const job = peekProc.job;
            peekProc.job = null;
            // First, so a callback whose view has since closed cannot stall the queue
            root._pumpPeek();
            if (job)
                job.cb(peeks);
        }
    }

    // ── Processes (one-shot only, 0 idle children) ──────────────────────
    Process {
        id: checkProc
        stdout: StdioCollector {
            onStreamFinished: {
                let parsed = null;
                try {
                    parsed = JSON.parse(text.trim());
                } catch (e) {
                    parsed = null;
                }
                root.helperChecked = true;
                if (parsed && parsed.ok) {
                    root.helperReady = !!parsed.ready;
                    root.helperCanBuild = !!parsed.canBuild;
                    root.helperCompiler = String(parsed.compiler ?? "");
                    root.helperDistro = String(parsed.distro ?? "");
                } else {
                    root.helperReady = false;
                }
                root.helperStatusChanged();
            }
        }
    }

    Process {
        id: buildProc
        stdout: StdioCollector {
            onStreamFinished: {
                let parsed = null;
                try {
                    parsed = JSON.parse(text.trim());
                } catch (e) {
                    parsed = null;
                }
                root.helperBuilding = false;
                if (parsed && parsed.ok && parsed.ready) {
                    root.helperReady = true;
                    root.helperBuildError = "";
                    root.helperCompiler = String(parsed.compiler ?? root.helperCompiler);
                    root.helperDistro = String(parsed.distro ?? root.helperDistro);
                } else {
                    root.helperReady = false;
                    root.helperBuildError = String(parsed?.error ?? "Build failed");
                }
                root.helperStatusChanged();
                const cb = root._rebuildCallback;
                root._rebuildCallback = null;
                if (cb)
                    cb(root.helperReady, root.helperBuildError);
            }
        }
    }

    Process {
        id: workerProc
        property string _buf: ""
        stdout: StdioCollector {
            onStreamFinished: workerProc._buf = text
        }
        onExited: (exitCode, exitStatus) => {
            const out = workerProc._buf;
            workerProc._buf = "";
            root._finishActiveJob(exitCode, out);
        }
    }

    Process {
        id: thumbProc
        property string _buf: ""
        stdout: StdioCollector {
            onStreamFinished: thumbProc._buf = text
        }
        onExited: (exitCode, exitStatus) => {
            const raw = thumbProc._buf.trim();
            thumbProc._buf = "";
            if (exitCode === 0 && raw.length > 0) {
                try {
                    const parsed = JSON.parse(raw);
                    if (parsed && parsed.ok && parsed.thumbs) {
                        const next = Object.assign({}, root.thumbMap, parsed.thumbs);
                        root.thumbMap = next;
                        root.thumbRev += 1;
                    }
                } catch (e) {}
            }
            root._pumpThumbs();
        }
    }

    Component.onCompleted: root.checkHelper()
}
