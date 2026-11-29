pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * The game the Game Center started and that is still running, for the island's "Now
 * playing". Two kinds of record in ~/.local/share/ii-gamecenter/run/:
 *
 *   <id>.json   written by gc_run for games it launches itself; alive while its pid is.
 *   <id>.steam  written by the helper when it hands a game to Steam. Steam starts the game,
 *               so there is no pid: the game counts as running while a steam_app_<appid>
 *               window exists, and for two minutes after launch while Steam gets it going.
 *               Native Linux Steam games keep their own window class and are only shown
 *               for those two minutes (a known gap).
 *
 * No polling: the directory is read once at start and again whenever the Game Center pings
 * (`qs -c ii ipc call gamecenter runningChanged`). This never deletes the app's files.
 */
Singleton {
    id: root

    readonly property string runDir: `${Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")}/ii-gamecenter/run`
    readonly property int steamGraceSec: 120

    /// [{id, title, start, cover, pid?, steamAppId?}] as last read, with dead pids left out
    property var records: []
    /// "id@start" of Steam launches whose window was seen and then closed
    property var ended: ({})
    property var _seen: ({})
    property double now: Date.now() / 1000

    readonly property var steamClasses: {
        const out = {};
        for (const w of (HyprlandData.windowList ?? [])) {
            const m = String(w["class"] || w.initialClass || "").match(/^steam_app_(\d+)$/);
            if (m)
                out[m[1]] = true;
        }
        return out;
    }

    readonly property var current: {
        let best = null;
        for (const r of root.records) {
            if (r.steamAppId) {
                const key = `${r.id}@${r.start}`;
                const win = root.steamClasses[String(r.steamAppId)] === true;
                if (!win && (root.ended[key] || root.now - r.start > root.steamGraceSec))
                    continue;
            }
            if (!best || r.start > best.start)
                best = r;
        }
        return best;
    }
    readonly property bool active: root.current !== null
    readonly property int elapsedSec: root.current ? Math.max(0, Math.round(root.now - root.current.start)) : 0

    // A Steam window that closes ends that launch for good, even inside the grace period
    onSteamClassesChanged: {
        const seen = Object.assign({}, root._seen);
        const ended = Object.assign({}, root.ended);
        let changed = false;
        for (const r of root.records) {
            if (!r.steamAppId)
                continue;
            const key = `${r.id}@${r.start}`;
            if (root.steamClasses[String(r.steamAppId)])
                seen[key] = true;
            else if (seen[key] && !ended[key]) {
                ended[key] = true;
                changed = true;
            }
        }
        root._seen = seen;
        if (changed)
            root.ended = ended;
    }

    function elapsedText(sec: int): string {
        const h = Math.floor(sec / 3600);
        const m = Math.floor((sec % 3600) / 60);
        if (h > 0)
            return `${h}:${String(m).padStart(2, "0")}`;
        return Translation.tr("%1 min").arg(Math.max(1, m));
    }

    function rescan(): void {
        scan.running = false;
        scan.running = true;
    }

    /// Ends a game the Game Center launched itself (its launcher stops the whole session).
    /// Steam games are Steam's to stop.
    function stop(): void {
        const pid = root.current?.pid ?? 0;
        if (pid > 0)
            Quickshell.execDetached(["kill", "-TERM", String(pid)]);
    }

    function openInGameCenter(): void {
        if (!root.current)
            return;
        Quickshell.execDetached(["sh", "-c", 'qs -p "$1" ipc call gamecenter openGame "$2" >/dev/null 2>&1 || exec ii-game-center', "sh",
            Quickshell.shellPath("apps/gamecenter.qml"), root.current.id]);
    }

    Component.onCompleted: root.rescan()

    // Ticks only while there are records, for the elapsed time and the Steam grace period
    Timer {
        interval: 15000
        repeat: true
        running: root.records.length > 0
        triggeredOnStart: true
        onTriggered: root.now = Date.now() / 1000
    }

    Process {
        id: scan
        command: ["python3", "-I", "-c", `
import glob, json, os, sys
out = []
for f in glob.glob(os.path.join(sys.argv[1], "*.json")) + glob.glob(os.path.join(sys.argv[1], "*.steam")):
    try:
        r = json.load(open(f))
    except (OSError, ValueError):
        continue
    if f.endswith(".json"):
        pid = int(r.get("pid") or 0)
        if pid <= 0 or not os.path.exists("/proc/%d" % pid):
            continue
    out.append({k: r.get(k) for k in ("id", "title", "start", "cover", "pid", "steamAppId") if r.get(k) is not None})
print(json.dumps(out))
`, root.runDir]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const list = JSON.parse(this.text || "[]");
                    root.records = Array.isArray(list) ? list.filter(r => r && r.id && r.start > 0) : [];
                } catch (e) {
                    root.records = [];
                }
                root.now = Date.now() / 1000;
            }
        }
    }
}
