pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common
import qs.modules.common.functions
import ".."

/**
 * Git for the File Manager, through scripts/filemanager/dusk_git_helper.py. Nothing runs until a
 * directory is shown or a repository page is opened.
 */
Singleton {
    id: root

    readonly property string script: `${Directories.scriptPath}/filemanager/dusk_git_helper.py`

    /// What each shown directory knows about its repository, by path
    property var dirs: ({})
    /// The action running in each repository, by root
    property var busy: ({})
    /// Repository summaries by path, kept so the overview opens filled
    property var summaries: ({})
    /// Something in this repository changed
    signal changed(string repo)
    /// Half-written commit messages, by root, so leaving the page does not lose them
    property var drafts: ({})
    /// What the next repository page should open on: { repo, tab, path }
    property var intent: null

    // Added, removed and failing must never look alike, and some themes make the error colour
    // the same as the accent: these keep the theme's lightness with a fixed hue
    readonly property color colAdded: ColorUtils.colorWithHueOf(FileManagerStyle.colPrimary, "#3fae52")
    readonly property color colRemoved: ColorUtils.colorWithHueOf(FileManagerStyle.colPrimary, "#e5484d")
    readonly property color colRemovedContainer: ColorUtils.colorWithHueOf(FileManagerStyle.colPrimaryContainer, "#e5484d")
    readonly property color colOnRemovedContainer: ColorUtils.colorWithHueOf(FileManagerStyle.colOnPrimaryContainer, "#e5484d")

    // ── Requests ────────────────────────────────────────────────────────
    property var _queue: []
    property int _running: 0

    function request(command: string, args: var, done: var): void {
        root._queue.push({ command: command, args: args, done: done });
        root._pump();
    }

    function _pump(): void {
        while (root._running < 4 && root._queue.length > 0) {
            const job = root._queue.shift();
            root._running++;
            const proc = processComponent.createObject(root, { job: job });
            proc.command = ["python3", root.script, job.command, JSON.stringify(job.args)];
            proc.running = true;
        }
    }

    Component {
        id: processComponent
        Process {
            id: proc
            property var job: null
            property string output: ""
            stdout: StdioCollector {
                onStreamFinished: proc.output = text
            }
            onExited: {
                let result;
                try {
                    result = JSON.parse(proc.output);
                } catch (e) {
                    result = { ok: false, error: Translation.tr("Git could not be run"), kind: "internal" };
                }
                const done = proc.job.done;
                root._running--;
                // First, so a callback whose view has since closed cannot stall the queue
                root._pump();
                proc.destroy();
                if (done)
                    done(result);
            }
        }
    }

    // ── Directory state ─────────────────────────────────────────────────
    property var _asking: ({})      // path -> true while asking, "again" when it changed meanwhile

    function requestDir(path: string): void {
        if (path.length === 0 || path[0] !== "/")
            return;
        if (root._asking[path]) {
            root._asking[path] = "again";
            return;
        }
        root._asking[path] = true;
        root.request("dir", { path: path }, result => {
            const again = root._asking[path] === "again";
            delete root._asking[path];
            const keys = Object.keys(root.dirs);
            const next = {};
            // Enough for every open pane and tab; older directories are asked again when shown
            for (const k of keys.slice(Math.max(0, keys.length - 40)))
                next[k] = root.dirs[k];
            delete next[path];
            if (result.ok && (result.root.length > 0 || result.repos.length > 0))
                next[path] = result;
            root.dirs = next;
            if (again)
                root.requestDir(path);
        });
    }

    // ── Actions ─────────────────────────────────────────────────────────
    /// Runs something that changes a repository, says how it went, and tells every view
    function action(repo: string, command: string, args: var, labels: var, done: var): void {
        if (root.busy[repo]) {
            FileOps.notify(Translation.tr("Git is still working on this repository"), "hourglass_top", false);
            return;
        }
        root.busy = Object.assign({}, root.busy, { [repo]: labels.busy ?? command });
        root.request(command, Object.assign({ repo: repo }, args), result => {
            const next = Object.assign({}, root.busy);
            delete next[repo];
            root.busy = next;
            if (result.ok) {
                if (labels.ok)
                    FileOps.notify(labels.ok, "check_circle", false);
            } else {
                FileOps.notify(result.error.split("\n")[0], "error", false);
            }
            root.changed(repo);
            if (done)
                done(result);
        });
    }

    function stage(repo: string, paths: var): void {
        root.action(repo, "stage", paths ? { paths: paths } : { all: true }, { busy: Translation.tr("Staging…") }, null);
    }

    function unstage(repo: string, paths: var): void {
        root.action(repo, "unstage", paths ? { paths: paths } : { all: true }, { busy: Translation.tr("Unstaging…") }, null);
    }

    function confirmDiscard(repo: string, paths: var): void {
        FileOps.ask({
            title: Translation.tr("Discard changes?"),
            message: (paths.length === 1 ? Translation.tr("Unstaged changes to “%1” will be lost.").arg(paths[0])
                    : Translation.tr("Unstaged changes to %1 items will be lost.").arg(paths.length))
                + " " + Translation.tr("New files move to the trash."),
            confirmText: Translation.tr("Discard"),
            danger: true,
            accept: () => root.action(repo, "discard", { paths: paths }, { busy: Translation.tr("Discarding…"), ok: Translation.tr("Changes discarded") }, null)
        });
    }

    function fetch(repo: string): void {
        root.action(repo, "fetch", {}, { busy: Translation.tr("Fetching…"), ok: Translation.tr("Fetched") }, null);
    }

    function pull(repo: string): void {
        root.action(repo, "pull", {}, { busy: Translation.tr("Pulling…"), ok: Translation.tr("Pulled") }, null);
    }

    function push(repo: string): void {
        root.action(repo, "push", {}, { busy: Translation.tr("Pushing…"), ok: Translation.tr("Pushed") }, null);
    }

    function stash(repo: string): void {
        root.action(repo, "stash", {}, { busy: Translation.tr("Stashing…"), ok: Translation.tr("Changes stashed") }, null);
    }

    function stashPop(repo: string): void {
        root.action(repo, "stash-pop", {}, { busy: Translation.tr("Restoring the stash…"), ok: Translation.tr("Stash restored") }, null);
    }

    function switchBranch(repo: string, name: string, remote: bool, changes: int): void {
        const run = () => root.action(repo, "switch", { branch: name, remote: remote },
            { busy: Translation.tr("Switching…"), ok: Translation.tr("Switched to %1").arg(remote ? name.slice(name.indexOf("/") + 1) : name) }, null);
        if (changes <= 0) {
            run();
            return;
        }
        FileOps.ask({
            title: Translation.tr("Switch branch?"),
            message: Translation.tr("Uncommitted changes come with you to “%1”. Git stops if they would be overwritten.").arg(name),
            confirmText: Translation.tr("Switch"),
            accept: run
        });
    }

    function newBranchPrompt(repo: string, from: string): void {
        FileOps.ask({
            title: Translation.tr("New branch"),
            message: from.length > 0 ? Translation.tr("It starts from “%1”.").arg(from) : "",
            label: Translation.tr("Branch name"),
            input: true,
            confirmText: Translation.tr("Create"),
            accept: name => root.action(repo, "branch-new", { branch: name }, { busy: Translation.tr("Creating…"), ok: Translation.tr("Switched to %1").arg(name.trim()) }, null)
        });
    }

    function confirmDeleteBranch(repo: string, name: string): void {
        FileOps.ask({
            title: Translation.tr("Delete branch?"),
            message: Translation.tr("“%1” is deleted only if its commits are merged.").arg(name),
            confirmText: Translation.tr("Delete"),
            danger: true,
            accept: () => root.action(repo, "branch-delete", { branch: name }, { busy: Translation.tr("Deleting…"), ok: Translation.tr("Branch deleted") }, null)
        });
    }

    // ── Repositories ────────────────────────────────────────────────────
    function isTracked(store: var, path: string): bool {
        return (store?.trackedRepos ?? []).indexOf(path) >= 0;
    }

    // These replace the lists and pages their own buttons sit on, so they wait for the click to
    // finish: a button destroyed in its handler logs errors when it is released
    function track(store: var, path: string): void {
        root.trackAll(store, [path]);
    }

    function trackAll(store: var, paths: var): void {
        Qt.callLater(() => {
            const known = store.trackedRepos ?? [];
            const fresh = paths.filter(p => p.length > 0 && known.indexOf(p) < 0);
            if (fresh.length === 0)
                return;
            store.trackedRepos = known.concat(fresh);
            store.scheduleSave();
        });
    }

    function untrack(store: var, path: string): void {
        Qt.callLater(() => {
            store.trackedRepos = (store.trackedRepos ?? []).filter(p => p !== path);
            if (store.repoSel === path)
                store.repoSel = "";
            store.scheduleSave();
        });
    }

    /// The repository page, or the overview for an empty path
    function show(store: var, path: string, paneIndex: var): void {
        Qt.callLater(() => {
            store.repoSel = path;
            store.navigate("repos", paneIndex);
        });
    }

    /// The repository page opened on one file's changes or history
    function showFile(store: var, repo: string, tab: string, path: string, paneIndex: var): void {
        root.intent = { repo: repo, tab: tab, path: path };
        root.show(store, repo, paneIndex);
    }

    function initHere(store: var, path: string): void {
        root.request("init", { path: path }, result => {
            if (!result.ok) {
                FileOps.notify(result.error, "error", false);
                return;
            }
            root.track(store, result.root);
            FileOps.notify(Translation.tr("Git repository created"), "check_circle", false);
            root.changed(result.root);
            root.requestDir(path);
        });
    }

    function clonePrompt(store: var, into: string): void {
        FileOps.ask({
            title: Translation.tr("Clone a repository"),
            message: Translation.tr("It is cloned into “%1”.").arg(into),
            label: Translation.tr("Address (HTTPS or SSH)"),
            input: true,
            confirmText: Translation.tr("Clone"),
            accept: url => {
                FileOps.notify(Translation.tr("Cloning…"), "download", false);
                root.request("clone", { url: url, into: into }, result => {
                    if (!result.ok) {
                        FileOps.notify(result.error.split("\n")[0], "error", false);
                        return;
                    }
                    root.track(store, result.root);
                    FileOps.notify(Translation.tr("Repository cloned"), "check_circle", false);
                    FileManagerService.directoryMutated(into);
                });
            }
        });
    }

    function openUrl(url: string): void {
        if (url.startsWith("https://"))
            Qt.openUrlExternally(url);
    }

    // ── Words and symbols for file states ───────────────────────────────
    function stateLetter(state: string): string {
        return state === "conflict" ? "!" : state === "untracked" ? "U" : state === "staged" ? "S"
            : state === "deleted" ? "D" : state === "modified" ? "M" : "";
    }

    /// "↑2 ↓1", or nothing when level with the upstream
    function syncText(info: var): string {
        const parts = [];
        if ((info?.ahead ?? 0) > 0)
            parts.push("↑" + info.ahead);
        if ((info?.behind ?? 0) > 0)
            parts.push("↓" + info.behind);
        return parts.join(" ");
    }

    function branchText(info: var): string {
        if (info?.detached)
            return Translation.tr("Detached at %1").arg(String(info.head ?? "").slice(0, 7));
        return String(info?.branch ?? "");
    }

    function changesText(n: int): string {
        return n === 0 ? Translation.tr("No changes") : n === 1 ? Translation.tr("1 change") : Translation.tr("%1 changes").arg(n);
    }
}
