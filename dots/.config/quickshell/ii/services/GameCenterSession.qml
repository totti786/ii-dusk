pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * The game Games started and that is still running, for the island's "Now
 * playing". Two kinds of record in ~/.local/share/ii-gamecenter/run/:
 *
 *   <id>.json   written by gc_run for games it launches itself; alive while its pid is.
 *   <id>.steam  written by the helper when it hands a game to Steam. Steam starts the game,
 *               so there is no pid: the game counts as running while a steam_app_<appid>
 *               window exists, and for two minutes after launch while Steam gets it going.
 *               Native Linux Steam games keep their own window class and are only shown
 *               for those two minutes (a known gap).
 *
 * A Steam launch ends for good once its window closes, or once the grace period passes with
 * no window, so playing the game from Steam later does not bring an old marker back. When
 * a Steam game the user watched closes after a minute or more, this sends the playtime
 * notification (gc_run sends it for its own games); Steam keeps the playtime itself.
 *
 * No polling: the directory is read once at start and again whenever Games pings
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
                if (root.ended[`${r.id}@${r.start}`])
                    continue;
                const win = root.steamClasses[String(r.steamAppId)] === true;
                if (!win && root.now - r.start > root.steamGraceSec)
                    continue;
            }
            if (!best || r.start > best.start)
                best = r;
        }
        return best;
    }
    readonly property bool active: root.current !== null
    readonly property int elapsedSec: root.current ? Math.max(0, Math.round(root.now - root.current.start)) : 0

    /// A Steam marker still waiting for its window
    readonly property bool steamPending: {
        for (const r of root.records)
            if (r.steamAppId && !root.ended[`${r.id}@${r.start}`] && root.now - r.start <= root.steamGraceSec)
                return true;
        return false;
    }

    onSteamClassesChanged: root.sweep()
    onRecordsChanged: root.sweep()
    onNowChanged: root.sweep()

    /// Ends Steam launches whose window closed, or that never got one within the grace period
    function sweep(): void {
        const seen = Object.assign({}, root._seen);
        const ended = Object.assign({}, root.ended);
        let changed = false;
        for (const r of root.records) {
            if (!r.steamAppId)
                continue;
            const key = `${r.id}@${r.start}`;
            if (ended[key])
                continue;
            if (root.steamClasses[String(r.steamAppId)]) {
                seen[key] = true;
            } else if (seen[key] || root.now - r.start > root.steamGraceSec) {
                ended[key] = true;
                changed = true;
                const played = Math.round(Date.now() / 1000 - r.start);
                if (seen[key] && r.notify !== false && played >= 60)
                    Quickshell.execDetached(["notify-send", "-a", "Games", "-i", "input-gaming",
                        r.title || Translation.tr("Game"), Translation.tr("Played for %1").arg(root.durationText(played))]);
            }
        }
        root._seen = seen;
        if (changed)
            root.ended = ended;
    }

    /// "1 h 5 min", as gc_run words it
    function durationText(sec: int): string {
        const h = Math.floor(sec / 3600);
        const m = Math.floor((sec % 3600) / 60);
        if (h > 0)
            return m > 0 ? Translation.tr("%1 h %2 min").arg(h).arg(m) : Translation.tr("%1 h").arg(h);
        return Translation.tr("%1 min").arg(Math.max(1, m));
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

    /// Ends a game Games launched itself (its launcher stops the whole session).
    /// Steam games are Steam's to stop.
    function stop(): void {
        const pid = root.current?.pid ?? 0;
        if (pid > 0)
            Quickshell.execDetached(["kill", "-TERM", String(pid)]);
    }

    function openInGameCenter(): void {
        if (!root.current)
            return;
        Quickshell.execDetached(["sh", "-c", 'qs -p "$1" ipc call gamecenter openGame "$2" >/dev/null 2>&1 || exec ii-games', "sh",
            Quickshell.shellPath("apps/gamecenter.qml"), root.current.id]);
    }

    Component.onCompleted: root.rescan()

    // Ticks only while a game shows or a Steam launch waits for its window
    Timer {
        interval: 15000
        repeat: true
        running: root.current !== null || root.steamPending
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
    out.append({k: r.get(k) for k in ("id", "title", "start", "cover", "pid", "steamAppId", "notify") if r.get(k) is not None})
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
