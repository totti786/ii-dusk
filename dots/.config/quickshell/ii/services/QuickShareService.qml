pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

import qs
import qs.modules.common
import qs.modules.ii.dynamicIsland.core

/**
 * Quick Share (Android's Nearby Share) behind the Quick Share window.
 *
 * The protocol runs in `scripts/quickshare/ii-quickshare` (built here from its _src), a detached daemon (mDNS, BLE nudge, UKEY2
 * handshake, AES/HMAC channel) that talks JSON lines on $XDG_RUNTIME_DIR/ii-quickshare.sock.
 * It is detached on purpose, so a shell reload never drops a transfer. This service starts
 * it when Quick Share is enabled, mirrors its state, and sends commands.
 *
 * The PC is invisible until the user says otherwise: "visible" and "10 minutes" are the only
 * ways anybody else can send here.
 */
Singleton {
    id: root

    readonly property string binary: Quickshell.shellPath("scripts/quickshare/ii-quickshare")
    readonly property string sockPath: `${Quickshell.env("XDG_RUNTIME_DIR")}/ii-quickshare.sock`
    readonly property bool enabled: Config.options?.quickShare?.enable ?? false

    // ── The daemon binary: compiled here, like the shell's other Rust helpers ─────────
    // Nothing compiled is shipped. The source sits in scripts/quickshare/ii-quickshare_src and
    // rust-helpers.sh builds it (stamped, installed through a rename). Turning Quick Share on
    // is the request for it, so a missing binary is built then, with progress in Settings;
    // a failed build is not retried by itself, only by the Retry button.
    property bool binaryExists: false
    readonly property bool building: root.helperBuild.building
    readonly property bool needsBuild: root.enabled && !root.binaryExists
    readonly property RustHelperBuild helperBuild: RustHelperBuild {
        id: build
        label: "QuickShare"
        sourceDir: Quickshell.shellPath("scripts/quickshare/ii-quickshare_src")
        crateName: "ii-quickshare"
        onFinished: ok => root.checkBinary(ok)
        onCargoAvailableChanged: if (root.enabled) root.ensureRunning()
    }
    Process {
        id: binaryCheck
        property bool restartAfter: false
        command: ["test", "-x", root.binary]
        onExited: code => {
            root.binaryExists = (code === 0);
            // A rebuilt daemon replaces the running one, but never under a transfer.
            if (binaryCheck.restartAfter && root.binaryExists && root.linked) {
                restartDebounce.restart();
            }
            binaryCheck.restartAfter = false;
            if (root.enabled)
                root.ensureRunning();
        }
    }
    function checkBinary(rebuilt: bool): void {
        binaryCheck.restartAfter = rebuilt === true;
        binaryCheck.running = true;
    }

    // The daemon outlives the shell, and so the updates that replace its binary. One still
    // running an older file (rebuilt by the updater or from Settings, or left from a tree an
    // update moved away) is restarted, once it is idle. With no binary installed it is left
    // alone: the old one still works.
    Process {
        id: exeCheck
        command: ["sh", "-c", `[ -x "$1" ] || exit 0; for p in $(pgrep -u "$(id -u)" -x ii-quickshare); do ` +
            `readlink "/proc/$p/exe" >/dev/null || continue; [ "/proc/$p/exe" -ef "$1" ] || exit 3; done`, "sh", root.binary]
        onExited: code => {
            if (code === 3)
                restartDebounce.restart();
        }
    }
    // Written after the new binary is in place, by every build.
    FileView {
        path: Quickshell.shellPath("scripts/quickshare/.ii-quickshare.stamp")
        watchChanges: true
        printErrors: false
        onFileChanged: exeCheck.running = true
    }

    // The window, or anything that watches, asks for device discovery.
    property int discoverers: 0
    function discover(): void { root.discoverers++; }
    function stopDiscover(): void { root.discoverers = Math.max(0, root.discoverers - 1); }

    property bool linked: false
    property string visibility: "invisible"       // invisible | temporarily | visible
    property bool discovering: false
    property var transfers: []                    // newest first
    property var pending: []                      // files chosen to send, waiting for a device
    property var endpoints: []                    // nearby devices, when discovering
    property string errorText: ""
    property int port: 0

    // Visibility "10 minutes" is the daemon's; the countdown is only for display.
    property real tempSince: 0
    onVisibilityChanged: root.tempSince = root.visibility === "temporarily" ? Date.now() : 0
    readonly property real tempMs: 10 * 60 * 1000

    // Files waiting for a device (from Files, a drop, the clipboard, IPC) hold discovery open.
    // The device is picked on the island's card; where no island draws one (switched off,
    // Quick Share hidden from it, another panel family) the window opens instead.
    readonly property bool islandShows: PanelFamily.isIi && IslandPolicy.enabled && IslandPolicy.widgetEnabled("quickShare")
    function stage(files: var): void {
        root.pending = files;
        if (files.length === 0)
            return;
        if (!root.enabled)
            Config.options.quickShare.enable = true;
        if (!root.islandShows)
            GlobalStates.openQuickShareApp();
    }
    // Without the island, closing the window is the end of the share: files left staged would
    // keep the search for devices running with nothing to show it.
    Connections {
        target: GlobalStates
        function onQuickShareAppOpenChanged(): void {
            if (GlobalStates.quickShareAppOpen || root.islandShows)
                return;
            root.pending = [];
            root.wantName = "";
            wantTimer.stop();
        }
    }
    readonly property bool wantDiscover: root.discoverers > 0 || root.pending.length > 0

    // Why the island shows it: someone can send here, something is moving, or files wait for a target.
    readonly property bool present: root.linked && (root.visibility !== "invisible" || root.busy
        || root.pending.length > 0 || root.incoming.length > 0)

    readonly property var incoming: root.transfers.filter(t => t.rtype === "inbound" && t.state === "WaitingForUserConsent")
    readonly property var active: root.transfers.filter(t => !t.done)
    readonly property bool busy: root.active.length > 0

    // ── Commands ─────────────────────────────────────────────────────────────
    function send(msg: var): void {
        if (!sock.connected)
            return;
        sock.write(JSON.stringify(msg) + "\n");
        sock.flush();
    }
    function setVisibility(v: string): void { root.send({ cmd: "visibility", value: v }); }

    // The tile: hidden <-> ten minutes. The first tap also turns Quick Share on, and the
    // visibility is applied once the daemon is up.
    property string afterLink: ""
    function toggleVisible(): void {
        if (!root.enabled) {
            root.afterLink = "temporarily";
            Config.options.quickShare.enable = true;
            return;
        }
        root.setVisibility(root.visibility === "invisible" ? "temporarily" : "invisible");
    }
    function accept(id: string): void { root.send({ cmd: "accept", id: id }); }
    function reject(id: string): void { root.send({ cmd: "reject", id: id }); }
    function cancel(id: string): void { root.send({ cmd: "cancel", id: id }); }
    function sendFiles(endpoint: var, files: var): void {
        root.send({ cmd: "send", name: endpoint.name ?? "", addr: endpoint.id, files: files,
            asText: root.isClipboardText(files) });
        root.remember(endpoint.name ?? "");
        root.wantName = "";
        wantTimer.stop();
        root.pending = [];
    }

    // ── Devices we have sent to ──────────────────────────────────────────────
    readonly property var recent: Config.options?.quickShare?.recent ?? []
    function remember(name: string): void {
        if (name === "")
            return;
        const next = [name].concat(root.recent.filter(n => n !== name)).slice(0, 5);
        if (JSON.stringify(next) !== JSON.stringify(root.recent))
            Config.options.quickShare.recent = next;
    }
    // Live phones first, then remembered ones that are not in range right now.
    readonly property var devices: {
        const live = root.endpoints.map(e => ({ name: e.name ?? e.id, live: true, ep: e }));
        const rank = n => { const i = root.recent.indexOf(n); return i < 0 ? 99 : i; };
        live.sort((a, b) => rank(a.name) - rank(b.name));
        const seenNames = live.map(d => d.name);
        const away = root.recent.filter(n => !seenNames.includes(n)).map(n => ({ name: n, live: false, ep: null }));
        return live.concat(away);
    }

    // Send to a device by name: now if it is in range, otherwise as soon as it shows up,
    // and if it never does, the files stay staged for a manual pick.
    property string wantName: ""
    function sendTo(name: string, files: var): void {
        const ep = root.endpoints.find(e => e.name === name);
        if (ep) {
            root.sendFiles(ep, files);
            return;
        }
        root.stage(files);
        root.wantName = name;
        wantTimer.restart();
    }
    function checkWanted(): void {
        if (root.wantName === "" || root.pending.length === 0)
            return;
        const ep = root.endpoints.find(e => e.name === root.wantName);
        if (ep)
            root.sendFiles(ep, root.pending);
    }
    Timer {
        id: wantTimer
        interval: 20000
        onTriggered: {
            notifyProc.command = ["notify-send", "-a", "Quick Share", "-i", "send_to_mobile",
                Translation.tr("Couldn't find %1").arg(root.wantName),
                Translation.tr("Open Quick Share on the phone and let it receive from everyone, then pick it from the device list.")];
            notifyProc.running = true;
            root.wantName = "";
        }
    }
    Process { id: notifyProc }

    // Start looking for phones a moment before they are needed (a menu opening, a drag).
    property bool warmed: false
    function warm(): void {
        if (!root.enabled)
            return;
        if (!root.warmed) {
            root.warmed = true;
            root.discover();
        }
        warmTimer.restart();
    }
    Timer {
        id: warmTimer
        interval: 25000
        onTriggered: {
            if (root.warmed) {
                root.warmed = false;
                root.stopDiscover();
            }
        }
    }

    // ── Things to send that are not files yet ────────────────────────────────
    // The clipboard (an image, or text as a .txt) and the newest screenshot become files in a
    // private cache folder, then wait for a device like any other.
    readonly property string stash: `${Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")}/quickshare-out`
    // Text from the clipboard reaches the other device as text or a link, not as a .txt file.
    function isClipboardText(files: var): bool {
        if (files.length !== 1)
            return false;
        const f = String(files[0]);
        return f.startsWith(`${root.stash}/clipboard-`) && f.endsWith(".txt");
    }
    function shareClipboard(): void { clipProc.running = true; }
    function shareLastScreenshot(): void { shotProc.running = true; }

    Process {
        id: clipProc
        // Private, and copies older than a day are cleared away.
        command: ["sh", "-c", `umask 077; d='${root.stash}'; mkdir -p "$d"; chmod 700 "$d"; ` +
            `find "$d" -maxdepth 1 -type f -name 'clipboard-*' -mmin +1440 -delete; t=$(wl-paste --list-types 2>/dev/null); ` +
            `if printf '%s' "$t" | grep -q '^image/png'; then f="$d/clipboard-$(date +%H%M%S).png"; wl-paste --type image/png > "$f"; ` +
            `elif [ -n "$t" ]; then f="$d/clipboard-$(date +%H%M%S).txt"; wl-paste --no-newline > "$f"; fi; [ -s "$f" ] && printf '%s' "$f"`]
        stdout: StdioCollector { id: clipOut }
        onExited: {
            const f = clipOut.text.trim();
            if (f !== "")
                root.stage([f]);
        }
    }
    Process {
        id: shotProc
        command: ["sh", "-c", `ls -t "$HOME/Pictures/Screenshots"/* 2>/dev/null | head -n1`]
        stdout: StdioCollector { id: shotOut }
        onExited: {
            const f = shotOut.text.trim();
            if (f !== "")
                root.stage([f]);
        }
    }

    // ── State ────────────────────────────────────────────────────────────────
    // Names come from other devices and end up in labels that would read markup.
    function label(s: var): string {
        return String(s ?? "").replace(/</g, "\u2039").replace(/>/g, "\u203a").replace(/[\r\n]+/g, " ");
    }
    function cleanTransfer(t: var): var {
        const m = t.meta;
        if (m?.source)
            m.source.name = root.label(m.source.name);
        if (m?.text_description) {
            if (m.text_type === "Wifi")
                m.ssid = m.text_description;
            m.text_description = root.label(m.text_description);
        }
        return t;
    }
    function cleanEndpoint(e: var): var {
        if (e.name)
            e.name = root.label(e.name);
        return e;
    }
    function applyTransfer(raw: var): void {
        const ev = root.cleanTransfer(raw);
        const before = root.transfers.find(t => t.id === ev.id)?.state ?? "";
        const rest = root.transfers.filter(t => t.id !== ev.id);
        if (ev.done && !(ev.id in root.seen))
            root.finished(ev, before);
        root.transfers = [ev].concat(rest).sort((a, b) => (a.done ? 1 : 0) - (b.done ? 1 : 0));
    }
    property var seen: ({})
    signal finished(var ev, string before)

    function applySnapshot(s: var): void {
        root.visibility = s.visibility ?? "invisible";
        root.discovering = s.discovering === true;
        root.transfers = (s.transfers ?? []).map(t => root.cleanTransfer(t));
        root.endpoints = (s.endpoints ?? []).map(e => root.cleanEndpoint(e));
        root.port = s.port ?? 0;
        root.checkWanted();
        for (const t of root.transfers)
            if (t.done)
                root.seen[t.id] = true;
        if (root.afterLink !== "") {
            root.setVisibility(root.afterLink);
            root.afterLink = "";
        }
    }

    function applyEndpoint(ev: var): void {
        const rest = root.endpoints.filter(e => e.id !== ev.id);
        root.endpoints = ev.present ? rest.concat([root.cleanEndpoint(ev)]) : rest;
        root.checkWanted();
    }

    Socket {
        id: sock
        path: root.sockPath
        connected: false
        parser: SplitParser {
            onRead: line => {
                let msg = null;
                try { msg = JSON.parse(line); } catch (e) { return; }
                switch (msg.ev) {
                case "snapshot": root.applySnapshot(msg); break;
                case "transfer": root.applyTransfer(msg); break;
                case "endpoint": root.applyEndpoint(msg); break;
                case "visibility": root.visibility = msg.value; break;
                case "discovering": root.discovering = msg.on === true; break;
                case "pong": root.missedPings = 0; break;
                case "error": root.errorText = msg.error ?? ""; break;
                }
            }
        }
        onConnectedChanged: {
            root.linked = sock.connected;
            if (sock.connected) {
                root.syncDiscover();
                exeCheck.running = true;
            } else {
                root.transfers = [];
                root.endpoints = [];
                root.discovering = false;
                root.visibility = "invisible";
            }
        }
        onError: root.linked = false
    }

    function syncDiscover(): void {
        if (sock.connected && root.wantDiscover !== root.discovering)
            root.send({ cmd: "discover", on: root.wantDiscover });
    }
    onWantDiscoverChanged: syncDiscover()

    // ── Daemon lifecycle ─────────────────────────────────────────────────────
    // Start it when enabled and absent (setsid: it outlives the shell), then attach.
    Process {
        id: startProc
        onExited: attachTimer.restart()
    }

    function ensureRunning(): void {
        if (!root.enabled || sock.connected || startProc.running)
            return;
        if (!root.binaryExists) {
            if (!build.building && build.buildResult !== "failed" && build.cargoAvailable)
                build.build();
            return;
        }
        const dir = root.downloadDir;
        const port = Number(Config.options?.quickShare?.port ?? 0);
        const name = root.deviceName;
        const args = (dir !== "" ? ` --download-dir '${dir.replace(/'/g, "'\\''")}'` : "")
            + (port > 0 ? ` --port ${port}` : "");
        // A daemon from before --name exits on it, and one is still installed until the
        // rebuild an update asks for: the name is passed only to a binary that lists it.
        startProc.command = ["sh", "-c",
            `pgrep -x ii-quickshare >/dev/null && exit 0; rm -f "$XDG_RUNTIME_DIR/ii-quickshare.sock"; ` +
            `l="\${XDG_STATE_HOME:-$HOME/.local/state}/quickshell"; mkdir -p "$l"; ` +
            `[ -f "$l/ii-quickshare.log" ] && mv -f "$l/ii-quickshare.log" "$l/ii-quickshare.log.1"; ` +
            `if [ -n "$1" ] && '${root.binary}' --help 2>/dev/null | grep -q -e --name; then set -- --name "$1"; else set --; fi; ` +
            `setsid '${root.binary}'${args} "$@" >"$l/ii-quickshare.log" 2>&1 &`, "sh", name];
        startProc.running = true;
    }

    Timer {
        id: attachTimer
        interval: 700
        onTriggered: sock.connected = root.enabled
    }

    onEnabledChanged: {
        if (root.enabled) {
            root.checkBinary(false);
        } else {
            root.stopDaemon();
        }
    }

    // Disabled means gone: ask it to quit, and end any that is still there (one left from before
    // a shell restart, or one the shell was not attached to).
    // It waits for the daemon to be gone: starting the next one sooner would find the old one
    // still shutting down and start nothing.
    Process {
        id: killProc
        command: ["sh", "-c", "pkill -x ii-quickshare; " +
            "for i in $(seq 40); do pgrep -x ii-quickshare >/dev/null || exit 0; sleep 0.1; done; " +
            "pkill -KILL -x ii-quickshare; exit 0"]
        // Also the "restart" half of a changed option: once it is gone, bring it back.
        onExited: if (root.enabled) root.ensureRunning()
    }

    // The daemon reads the download directory and the device name once at startup, so a change
    // restarts it, but never under a transfer in flight; that waits until it is idle.
    // The values the service starts with, and those arriving as the config first loads, are not
    // changes: a daemon left running across a shell restart is kept.
    property bool settled: false
    readonly property string downloadDir: String(Config.options?.quickShare?.downloadDir ?? "").trim()
    onDownloadDirChanged: if (root.settled && Config.ready) restartDebounce.restart()
    readonly property string deviceName: String(Config.options?.quickShare?.deviceName ?? "").trim()
    onDeviceNameChanged: if (root.settled && Config.ready) restartDebounce.restart()
    Timer {
        id: restartDebounce
        interval: 1500
        onTriggered: {
            if (!root.enabled || !root.linked)
                return;
            if (root.busy) {
                restartDebounce.restart();
                return;
            }
            root.send({ cmd: "quit" });
            sock.connected = false;
            killProc.running = true;
        }
    }
    function stopDaemon(): void {
        root.send({ cmd: "quit" });
        sock.connected = false;
        killProc.running = true;
    }
    Component.onCompleted: {
        root.settled = true;
        if (root.enabled)
            root.checkBinary(false);
        else
            killProc.running = true;
    }

    // Watchdog: a daemon that is alive but not answering (the socket looks connected) is
    // restarted after about 30 s, instead of leaving Quick Share dead without any sign.
    property int missedPings: 0
    Timer {
        interval: 10000
        repeat: true
        running: root.linked
        onTriggered: {
            if (root.missedPings >= 3) {
                root.missedPings = 0;
                sock.connected = false;
                killProc.running = true;
                return;
            }
            root.missedPings++;
            root.send({ cmd: "ping" });
        }
    }

    // "Can't see my phone": the usual causes, checked without root.
    property string diagText: ""
    property bool diagRunning: false
    function diagnose(): void {
        if (diagProc.running)
            return;
        root.diagRunning = true;
        const p = root.port > 0 ? root.port : Number(Config.options?.quickShare?.port ?? 0);
        diagProc.command = ["sh", "-c",
            `p=${p}; ` +
            `if [ "$p" -gt 0 ] && ss -tln | grep -q ":$p "; then echo "OK   Receiver is listening on port $p"; else echo "FAIL Nothing is listening on port $p (the service is not running)"; fi; ` +
            `r=$(ip -4 route get 1.1.1.1 2>/dev/null | head -n1); ` +
            `set -- $(printf '%s' "$r" | awk '{for(i=1;i<NF;i++){if($i=="dev")d=$(i+1); if($i=="src")a=$(i+1)}} END{print d, a}'); d=$1; a=$2; ` +
            `if [ -n "$a" ]; then echo "OK   Network: $d, $a (phones must be on the same network)"; else echo "FAIL No network route"; fi; ` +
            `if [ "$(systemctl is-active ufw 2>/dev/null)" = active ]; then echo "WARN Firewall (ufw) is on. If phones cannot send here: sudo ufw allow proto tcp from 192.168.0.0/16 to any port $p"; else echo "OK   No ufw firewall active"; fi; ` +
            `b=$(bluetoothctl show 2>/dev/null | awk '/Powered:/{print $2}'); ` +
            `if [ "$b" = yes ]; then echo "OK   Bluetooth is on (helps phones notice this PC)"; else echo "WARN Bluetooth is off or missing"; fi; ` +
            `echo "INFO Phone must have Quick Share open and be set to receive from everyone; this PC must be visible to be found by the phone."`];
        diagProc.running = true;
    }
    Process {
        id: diagProc
        stdout: StdioCollector { id: diagOut }
        onExited: {
            root.diagText = diagOut.text.trim() + "\n" + (root.endpoints.length > 0
                ? `OK   ${root.endpoints.length} phone(s) in range right now`
                : "INFO No phones seen right now (the list fills while the picker is open)");
            root.diagRunning = false;
        }
    }

    // Reattach if the daemon dies and comes back, or was never up.
    Timer {
        interval: 8000
        repeat: true
        running: root.enabled && !root.linked
        // Re-check the binary too: it may have been built, or deleted, since the last look.
        onTriggered: root.checkBinary(false)
    }

    // ── Incoming: a notification with Accept / Decline ───────────────────────
    // notify-send waits for the action and prints its key, so no extra UI is needed for the
    // common case; the window shows the same request for anyone who missed it.
    property var prompted: ({})
    onIncomingChanged: {
        for (const t of root.incoming) {
            if (t.id in root.prompted)
                continue;
            root.prompted[t.id] = true;
            root.prompt(t);
        }
    }

    // What a transfer is about, in a few words.
    function describe(t: var): string {
        const m = t.meta ?? {};
        if (m.text_type === "Wifi")
            return Translation.tr("Wi-Fi network %1").arg(m.text_description ?? "");
        if (m.text_type === "Url")
            return m.text_description || Translation.tr("A link");
        if (m.text_type === "Text")
            return m.text_description || Translation.tr("Text");
        if (m.files && m.files.length > 0)
            return m.files.length === 1 ? root.label(String(m.files[0]).split("/").pop()) : Translation.tr("%1 files").arg(m.files.length);
        return m.text_description ?? "";
    }

    // The same for a notification, which stays in the history: text and links are not quoted.
    function headline(t: var): string {
        const type = t.meta?.text_type;
        if (type === "Url")
            return Translation.tr("A link");
        if (type === "Text")
            return Translation.tr("Text");
        return root.describe(t);
    }

    // The daemon says why with a short code.
    function reason(code: var): string {
        switch (code) {
        case "unreachable": return Translation.tr("Couldn't reach it. Check that it's still receiving and on the same network.");
        case "timeout": return Translation.tr("It stopped responding.");
        case "stalled": return Translation.tr("It stopped receiving.");
        case "no_space": return Translation.tr("It doesn't have enough free space.");
        case "unsupported": return Translation.tr("It can't receive this.");
        case "refused": return Translation.tr("It didn't accept the transfer.");
        case "missing": return Translation.tr("A file no longer exists.");
        case "directory": return Translation.tr("Directories can't be sent.");
        case "unreadable": return Translation.tr("A file couldn't be read.");
        case "file_changed": return Translation.tr("A file changed while it was being sent.");
        case "no_files": return Translation.tr("There was nothing to send.");
        case "save_failed": return Translation.tr("Couldn't save here. Check the download directory.");
        case "incomplete": return Translation.tr("A file arrived incomplete.");
        case "peer_cancelled": return Translation.tr("The other device cancelled.");
        default: return Translation.tr("The connection was lost.");
        }
    }

    // Notification bodies are read as markup, and names come from other devices.
    function plain(s: string): string {
        return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function notify(icon: string, summary: string, body: string): void {
        Quickshell.execDetached(["notify-send", "-a", "Quick Share", "-i", icon, "--", summary, root.plain(body)]);
    }

    function prompt(t: var): void {
        const who = t.meta?.source?.name || Translation.tr("A nearby device");
        const pin = t.meta?.pin_code ? ` · PIN ${t.meta.pin_code}` : "";
        const p = promptComponent.createObject(root, {
            transferId: t.id,
            summary: `${Translation.tr("%1 wants to share").arg(who)}${pin}`,
            body: root.plain(root.headline(t)),
        });
        p.running = true;
    }

    Component {
        id: promptComponent
        Process {
            id: p
            property string transferId: ""
            property string summary: ""
            property string body: ""
            command: ["notify-send", "-a", "Quick Share", "-i", "send_to_mobile", "-u", "critical",
                "-A", `accept=${Translation.tr("Accept")}`, "-A", `reject=${Translation.tr("Decline")}`, "-t", "60000", "--", p.summary, p.body]
            stdout: StdioCollector { id: out }
            onExited: {
                const key = out.text.trim();
                if (key === "accept")
                    root.accept(p.transferId);
                else if (key === "reject")
                    root.reject(p.transferId);
                p.destroy();
            }
        }
    }

    // ── How a transfer ended ─────────────────────────────────────────────────
    // Reasons after which the same files are worth offering again.
    readonly property var retryable: ["unreachable", "timeout", "lost", "stalled", "refused", "no_space"]

    onFinished: (ev, before) => {
        root.seen[ev.id] = true;
        const m = ev.meta ?? {};
        const inbound = ev.rtype === "inbound";
        const who = m.source?.name || Translation.tr("A nearby device");
        const what = root.headline(ev);

        if (ev.state === "Finished") {
            if (inbound && m.text_type)
                root.offerText(ev);
            else if (inbound)
                root.notify("check_circle", Translation.tr("Received %1").arg(what),
                    m.destination ? Translation.tr("Saved to %1").arg(m.destination) : what);
            else
                root.notify("check_circle", Translation.tr("Sent"), what);
            return;
        }
        // Your own cancel or decline needs no telling.
        if (ev.state === "Rejected") {
            if (!inbound)
                root.notify("block", Translation.tr("%1 declined").arg(who), what);
            return;
        }
        if (ev.state === "Cancelled") {
            if (ev.error === "peer_cancelled")
                root.notify("cancel", Translation.tr("%1 cancelled").arg(who), what);
            return;
        }
        if (inbound) {
            // A request that vanished before it was accepted is not news.
            if (before === "ReceivingFiles")
                root.notify("error", Translation.tr("Couldn't receive from %1").arg(who), root.reason(ev.error));
            return;
        }
        root.notify("error", Translation.tr("Couldn't send to %1").arg(who), root.reason(ev.error));
        // Keep the files ready for another try, unless something else is waiting already.
        if (root.retryable.includes(ev.error) && root.pending.length === 0 && (m.files?.length ?? 0) > 0
                && (root.islandShows || GlobalStates.quickShareAppOpen))
            root.pending = m.files;
    }

    // ── Received text, links and Wi-Fi details ───────────────────────────────
    // The content stays out of the notification (and its history); the buttons act on it.
    function offerText(ev: var): void {
        const m = ev.meta ?? {};
        const who = m.source?.name || Translation.tr("A nearby device");
        const text = String(m.text_payload ?? "");
        const wifi = m.text_type === "Wifi";
        // Only a bare web address is ever opened.
        const link = m.text_type === "Url" && /^https?:\/\/\S+$/i.test(text.trim()) ? text.trim() : "";
        const actions = [];
        if (link !== "")
            actions.push(`open=${Translation.tr("Open")}`);
        if (text !== "")
            actions.push(`copy=${wifi ? Translation.tr("Copy password") : Translation.tr("Copy")}`);
        // Not offered for a network already saved: connecting would replace its password.
        const ssid = m.ssid ?? m.text_description ?? "";
        if (wifi && m.wifi_security === "wpa" && text !== "" && NetworkState.wifiInterface !== ""
                && Network.savedProfileFor(ssid) === "")
            actions.push(`join=${Translation.tr("Join")}`);

        const summary = wifi ? Translation.tr("%1 shared a Wi-Fi network").arg(who)
            : link !== "" ? Translation.tr("%1 sent a link").arg(who) : Translation.tr("%1 sent text").arg(who);
        // For a link, where it leads; never the whole of it.
        const body = wifi ? (m.text_description ?? "") : link !== "" ? link.split("/")[2] : "";
        const p = textComponent.createObject(root, {
            actions: actions, summary: summary, body: root.plain(body), content: text,
            link: link, ssid: ssid, hidden: m.wifi_hidden === true, secret: wifi,
        });
        p.running = true;
    }

    Component {
        id: textComponent
        Process {
            id: offer
            property var actions: []
            property string summary: ""
            property string body: ""
            property string content: ""
            property string link: ""
            property string ssid: ""
            property bool hidden: false
            property bool secret: false
            // No timeout of its own: the popup shows, then it stays in the history with its
            // buttons until dealt with.
            command: ["notify-send", "-a", "Quick Share", "-i", "content_paste"]
                .concat(...offer.actions.map(a => ["-A", a]), ["--", offer.summary, offer.body])
            stdout: StdioCollector { id: chosen }
            onExited: {
                const key = chosen.text.trim();
                if (key === "open" && offer.link !== "") {
                    Quickshell.execDetached(["xdg-open", offer.link]);
                } else if (key === "copy") {
                    root.copy(offer.content, offer.secret);
                } else if (key === "join") {
                    Network.connectWithPassword(offer.ssid, offer.content, "", offer.hidden);
                }
                offer.destroy();
            }
        }
    }

    // Through standard input, so the content never shows in a process list. A password is
    // marked sensitive, which clipboard history tools can honour.
    function copy(text: string, secret: bool): void {
        const p = copyComponent.createObject(root, {
            content: text,
            command: secret ? ["wl-copy", "--sensitive"] : ["wl-copy"],
        });
        p.running = true;
    }

    Component {
        id: copyComponent
        Process {
            id: copier
            property string content: ""
            stdinEnabled: true
            onStarted: {
                copier.write(copier.content);
                copier.stdinEnabled = false;
            }
            onExited: copier.destroy()
        }
    }
}
