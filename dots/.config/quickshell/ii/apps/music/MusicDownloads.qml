pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.services

/**
 * Songs kept for offline play, through `scripts/music/downloads.py`.
 *
 * The files land in one directory, tagged, and that directory is added to the app's local
 * sources, so downloads play from the Library like any other file.
 */
Singleton {
    id: root

    property var done: []
    property var busy: []
    property string directory: ""

    property var _queue: []
    property var _job: null
    property bool _started: false

    function stateOf(videoId: string): string {
        return root.done.includes(videoId) ? "done" : root.busy.includes(videoId) ? "busy" : "";
    }

    /** Reads what is downloaded; the first time it also tags files from before. */
    function refresh(): void {
        root._run(root._started ? "list" : "tag", null);
        root._started = true;
    }

    function download(track): void {
        if (!track?.videoId)
            return;
        root.busy = root.busy.concat([track.videoId]);
        root._run("add", track);
        MusicStore.toast(Translation.tr("Downloading"), "download", "info", "", null);
    }

    function remove(track): void {
        if (root.stateOf(track?.videoId ?? "") === "done")
            root._run("remove", track);
    }

    function _run(action: string, track): void {
        root._queue = root._queue.concat([{ action: action, track: track }]);
        root._next();
    }

    function _next(): void {
        if (helper.running || !root._queue.length)
            return;
        const job = root._queue[0];
        root._queue = root._queue.slice(1);
        root._job = job;
        const t = job.track;
        helper.environment = ({
            MUSIC_TRACK: t ? JSON.stringify({
                id: t.videoId, title: t.title ?? "",
                artist: t.artistsText ?? (t.artists ?? []).map(a => a?.name ?? a).join(", "),
                album: t.albumName ?? t.album?.name ?? t.album ?? "",
                duration: Math.round((t.durationMs ?? 0) / 1000) || Number(t.durationSeconds ?? 0),
                art: t.coverUrl ?? t.thumbnail ?? ""
            }) : null
        });
        helper.command = ["python3", "-I", `${Directories.scriptPath}/music/downloads.py`, job.action];
        helper.running = true;
    }

    function _apply(state): void {
        const before = root.done;
        const waiting = root.busy;
        root.done = state.done ?? [];
        // Ids asked for but not yet started by the helper stay busy.
        const queued = root._queue.filter(j => j.action === "add").map(j => j.track.videoId);
        root.busy = (state.busy ?? []).concat(queued);
        root.directory = state.dir ?? root.directory;

        const arrived = root.done.filter(id => !before.includes(id) && waiting.includes(id));
        const gone = before.filter(id => !root.done.includes(id));
        if (state.tagged > 0) { // downloads from before this app: show them in the Library too
            MusicSources.mutate({ op: "sourceAddFolder", path: root.directory });
        } else if (arrived.length) {
            MusicStore.toast(Translation.tr("Saved for offline, in your Library"), "download_done", "info", "", null);
            MusicSources.mutate({ op: "sourceAddFolder", path: root.directory }); // adds once, then scans
        } else if (gone.length) {
            MusicSources.mutate({ op: "sourceScan" });
        }
        const failed = waiting.filter(id => !root.busy.includes(id) && !root.done.includes(id));
        if (failed.length && root._job?.action === "list")
            MusicStore.toast(Translation.tr("Download failed"), "error", "error", "", null);
    }

    Timer {
        interval: 2000
        repeat: true
        running: root.busy.length > 0
        onTriggered: if (!helper.running && !root._queue.length) root._run("list", null)
    }

    Process {
        id: helper
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const state = JSON.parse(text);
                    if (state.ok)
                        root._apply(state);
                } catch (e) {
                    console.warn("[Music] download helper gave no answer");
                }
            }
        }
        onExited: Qt.callLater(root._next)
    }
}
