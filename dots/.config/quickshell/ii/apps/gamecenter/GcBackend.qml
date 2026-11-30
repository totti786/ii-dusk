import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * The connection to scripts/gamecenter/gc_helper.py: one process while the window lives,
 * JSON lines both ways. `request(op, payload, {done, error, progress})` returns the request id.
 * Payloads never carry an `id` key (it is the request id); games go by `gameId`.
 */
Item {
    id: root

    property bool ready: false
    property int serial: 0
    property var pending: ({})
    property var _queued: []

    signal unsolicited(var msg)

    /// Requests that would be cut short if the window closed
    readonly property var lastingOps: ["component_install", "install_tools", "run_installer", "store_install",
        "store_sync", "store_login_finish", "protondb_build", "prefix_tool", "steam_set_launch_options"]

    function busy(): bool {
        return Object.values(root.pending).some(h => root.lastingOps.indexOf(h.op) >= 0);
    }

    function request(op: string, payload: var, handlers: var): int {
        root.serial++;
        const rid = root.serial;
        if (handlers)
            root.pending[rid] = Object.assign({ op: op }, handlers);
        const msg = Object.assign({}, payload ?? {}, { id: rid, op: op });
        if (!root.ready) {
            root._queued.push(msg);
            return rid;
        }
        proc.write(JSON.stringify(msg) + "\n");
        return rid;
    }

    function cancel(rid: int): void {
        root.request("cancel", { target: rid }, null);
    }

    function handle(line: string): void {
        let m;
        try {
            m = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (m.id === undefined || m.id === null) {
            if (m.event === "ready") {
                root.ready = true;
                const q = root._queued;
                root._queued = [];
                for (const msg of q)
                    proc.write(JSON.stringify(msg) + "\n");
            }
            root.unsolicited(m);
            return;
        }
        const h = root.pending[m.id];
        if (!h)
            return;
        if (m.event === "result") {
            delete root.pending[m.id];
            if (h.done)
                h.done(m);
        } else if (m.event === "error") {
            delete root.pending[m.id];
            console.warn(`[GameCenter] request ${m.id} failed: ${m.message}`);
            if (h.error)
                h.error(String(m.message ?? ""));
        } else if (m.event === "progress" && h.progress) {
            h.progress(m);
        }
    }

    Process {
        id: proc
        command: ["python3", Directories.scriptPath + "/gamecenter/gc_helper.py"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.handle(line)
        }
        stderr: SplitParser {
            onRead: line => console.warn("[GameCenter helper] " + line)
        }
        onExited: {
            root.ready = false;
            const stale = root.pending;
            root.pending = ({});
            for (const k in stale)
                if (stale[k].error)
                    stale[k].error("The Games helper stopped");
            restart.start();
        }
    }

    Timer {
        id: restart
        interval: 1500
        onTriggered: proc.running = true
    }
}
