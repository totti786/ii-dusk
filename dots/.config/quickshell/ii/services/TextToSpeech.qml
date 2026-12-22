pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * Text to speech for the whole shell. Anything that talks goes through here: read-aloud in the AI chat,
 * the voice orb, session alerts, `qs -c ii ipc call speech say "..."`. It belongs to no one feature.
 *
 * `scripts/speech/speak.py` picks the engine from the script of the text: Kokoro (local) for English,
 * Phonon (local) for Arabic, Edge (cloud) only for what neither can say and only while `cloudAllowed`.
 * Options come from `Config.options.speech`; a caller may override some for one utterance.
 *
 * Two shapes of speaking, both one helper process:
 *   speak(text, id)                         one piece of text
 *   beginStream(id) / pushText / endStream  a reply spoken as it is written, one player for all of it
 *
 * Dictation is the other direction (speech to text) and is `DictationService`.
 */
Singleton {
    id: root

    // ── what is happening ───────────────────────────────────────────────────────
    readonly property bool speaking: speaker.running || root.streamOpen || root.queue.length > 0
    property bool streamOpen: false
    property var queue: []
    property string messageId: ""
    property string errorText: ""
    property string pendingText: ""
    property bool streaming: false
    property bool streamReady: false
    property bool streamEnded: false
    property string phase: ""
    property real level: 0
    // The engine that is speaking ("kokoro", "phonon" or "edge"), once the first audio starts.
    property string engine: ""
    signal finished(bool ok)

    // ── settings ────────────────────────────────────────────────────────────────
    readonly property var options: Config.options.speech
    readonly property bool enabled: root.options.enabled ?? true
    // Edge sends text to Microsoft: the speech setting and the AI policy (Settings > AI) must both allow it.
    readonly property bool cloudAllowed: (root.options.cloud ?? true) && Number(Config.options?.policies?.ai ?? 1) === 1
    function engineOptions(extra): var {
        const o = root.options;
        const base = {
            speed: Math.max(0.5, Math.min(2, Number(o.speed ?? 1.25))),
            gapMs: Math.max(0, Math.min(600, Number(o.gapMs ?? 50))),
            englishVoice: String(o.englishVoice ?? "af_heart"),
            arabicEngine: String(o.arabicEngine ?? "phonon"),
            arabicVoice: String(o.arabicVoice ?? "default"),
            edgeVoice: String(o.edgeVoice ?? "en-US-EmmaMultilingualNeural"),
            cloud: root.cloudAllowed
        };
        if (extra) for (const key in extra) base[key] = extra[key];
        // An override can only narrow the cloud, never widen what the settings and the policy allow.
        base.cloud = base.cloud && root.cloudAllowed;
        return base;
    }
    property var callOptions: ({})

    function clean(text: string): string {
        return String(text).replace(/<think>[\s\S]*?<\/think>/g, "")
            .replace(/```[\s\S]*?```/g, " Code block omitted. ")
            .replace(/!\[[^\]]*\]\([^)]*\)/g, "")
            .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1")
            .replace(/[#*_`>]/g, "").trim().slice(0, 4000);
    }

    // ── speaking ────────────────────────────────────────────────────────────────
    function beginStream(id: string, extra): bool {
        if (!root.enabled || speaker.running || root.streamOpen)
            return false;
        root.callOptions = extra ?? ({});
        root.messageId = id;
        root.errorText = "";
        root.queue = [];
        root.streamOpen = true;
        root.streaming = true;
        root.streamReady = false;
        root.streamEnded = false;
        root.phase = "preparing";
        root.level = 0;
        root.engine = "";
        speaker.stdinEnabled = true;
        speaker.running = true;
        return true;
    }
    function sendLine(object) {
        speaker.write(JSON.stringify(object) + "\n");
    }
    function pushText(text: string) {
        const plain = root.clean(text);
        if (!root.streamOpen || !plain.length)
            return;
        if (root.streamReady)
            root.sendLine({text: plain});
        else
            root.queue = root.queue.concat([plain]);
    }
    function endStream() {
        root.streamOpen = false;
        root.streamEnded = true;
        if (root.streamReady)
            root.sendLine({end: true});
        else if (!speaker.running && root.queue.length === 0)
            root.finish(root.errorText.length === 0);
    }
    function next() {
        if (speaker.running || root.queue.length === 0)
            return;
        root.pendingText = root.queue[0];
        root.queue = root.queue.slice(1);
        speaker.stdinEnabled = true;
        speaker.running = true;
    }
    function finish(ok: bool) {
        root.messageId = "";
        root.phase = "";
        root.level = 0;
        root.engine = "";
        root.finished(ok);
    }

    /** Speak `text` once. `extra` overrides options for this utterance ({voice, cloud: false, ...}). */
    function speak(text: string, id: string, extra) {
        if (!root.enabled || speaker.running || root.streamOpen)
            return;
        const plain = root.clean(text);
        if (!plain.length)
            return;
        root.callOptions = extra ?? ({});
        root.messageId = id;
        root.errorText = "";
        root.pendingText = plain;
        root.phase = "preparing";
        root.level = 0;
        root.engine = "";
        speaker.stdinEnabled = true;
        speaker.running = true;
    }

    function stop() {
        root.streamOpen = false;
        root.streamEnded = true;
        root.queue = [];
        if (!speaker.running && root.messageId.length > 0) {
            root.messageId = "";
            root.phase = "";
            root.level = 0;
        }
        if (speaker.running)
            speaker.signal(15);
    }

    property Process speaker: Process {
        id: speaker
        command: ["python3", Directories.scriptPath + "/speech/speak.py"].concat(root.streaming ? ["--stream"] : [])
        stdinEnabled: true
        onStarted: {
            if (root.streaming) {
                root.sendLine(root.engineOptions(root.callOptions));
                for (const line of root.queue)
                    root.sendLine({text: line});
                root.queue = [];
                root.streamReady = true;
                if (root.streamEnded)
                    root.sendLine({end: true});
                return;
            }
            speaker.write(JSON.stringify(Object.assign({text: root.pendingText}, root.engineOptions(root.callOptions))) + "\n");
            speaker.stdinEnabled = false;
        }
        stdout: SplitParser {
            onRead: line => {
                try {
                    const result = JSON.parse(line);
                    if (result.event === "phase") {
                        root.phase = String(result.phase);
                        if (result.backend) root.engine = String(result.backend);
                    }
                    if (result.event === "level") root.level = Number(result.level);
                    if (result.isError)
                        root.errorText = String(result.text);
                } catch (e) {}
            }
        }
        onExited: (code, status) => {
            if (code !== 0 && root.errorText.length === 0)
                root.errorText = Translation.tr("Speech could not play. Check Settings > Text to Speech and the audio output.");
            const ok = code === 0 && root.errorText.length === 0;
            if (root.streaming) {
                root.streaming = false;
                root.streamReady = false;
                root.streamOpen = false;
                root.queue = [];
                root.finish(ok);
                return;
            }
            if (ok && (root.queue.length > 0 || root.streamOpen)) {
                // The next sentence, or the writer still going: hold the phase.
                root.next();
                return;
            }
            root.streamOpen = false;
            root.queue = [];
            root.finish(ok);
        }
    }

    // ── the English voice's lifetime ────────────────────────────────────────────
    // Kokoro holds ~440 MiB, so it is loaded while something can need it: anything that called
    // `hold()` (the voice orb while it is on screen), a reply being read, or always when the setting
    // says so. Speaking starts it on demand anyway; this only decides how long it is kept.
    property var holders: ({})
    function hold(owner: string, on: bool) {
        const next = Object.assign({}, root.holders);
        if (on) next[owner] = true; else delete next[owner];
        root.holders = next;
    }
    readonly property bool englishWanted: root.enabled && root.setup.kokoro === true
        && ((root.options.keepEnglishLoaded ?? false) || root.speaking || Object.keys(root.holders).length > 0)
    Timer {
        interval: 60000; repeat: true; triggeredOnStart: true
        running: root.englishWanted
        onTriggered: Quickshell.execDetached([Directories.scriptPath + "/speech/daemons.sh", "start-kokoro"])
    }
    Timer {
        interval: 90000
        running: !root.englishWanted
        onTriggered: Quickshell.execDetached([Directories.scriptPath + "/speech/daemons.sh", "stop-kokoro"])
    }

    // ── what is installed ───────────────────────────────────────────────────────
    // scripts/speech/tts_setup.py status: engines, the Arabic voices, downloads in progress.
    property var setup: ({})
    readonly property bool setupKnown: root.setup.hasOwnProperty("kokoro")
    readonly property var arabicVoices: root.setup.phononVoices ?? []
    readonly property bool englishReady: root.setup.kokoro === true
    readonly property bool arabicReady: root.setup.phonon === true && root.setup.phononRuntime === true
    function percent(kind: string): int {
        const d = (root.setup.downloading ?? {})[kind];
        return d ? Math.min(99, Math.round(d.bytes * 100 / Math.max(1, d.total))) : -1;
    }
    function recheck() { if (!setupProc.running) setupProc.running = true; }
    function download(kind: string) {
        Quickshell.execDetached(["python3", Directories.scriptPath + "/speech/tts_setup.py", "get", kind]);
        setupPoll.idle = 0;
        setupPoll.start();
        recheckSoon.restart();
    }
    Timer { id: recheckSoon; interval: 1200; onTriggered: root.recheck() }
    Timer {
        id: setupPoll
        property int idle: 0
        interval: 1500
        repeat: true
        onTriggered: {
            root.recheck();
            if (Object.keys(root.setup.downloading ?? {}).length === 0 && ++setupPoll.idle > 3) { setupPoll.idle = 0; setupPoll.stop(); }
        }
    }
    Component.onCompleted: { root.recheck(); root.migrate(); }
    property Process setupProc: Process {
        id: setupProc
        command: ["python3", Directories.scriptPath + "/speech/tts_setup.py", "status"]
        stdout: StdioCollector {
            onStreamFinished: { try { root.setup = JSON.parse(text); } catch (e) {} }
        }
    }

    // ── "read it to me": selection, clipboard, or OCR of a window / region ───────
    // Pressing the key again while it is speaking stops it.
    property string grabKind: ""
    function readAloud(kind: string) {
        if (root.speaking) { root.stop(); return; }
        if (grabProc.running) return;
        root.grabKind = kind;
        grabProc.command = ["python3", "-I", Directories.scriptPath + "/speech/reader/grab_text.py", kind];
        grabProc.running = true;
    }
    property Process grabProc: Process {
        id: grabProc
        stdout: StdioCollector {
            onStreamFinished: { if (text.trim().length > 0) root.speak(text, "read:" + root.grabKind); }
        }
        stderr: StdioCollector {
            onStreamFinished: { if (text.trim().length > 0) root.errorText = text.trim(); }
        }
    }

    // ── carried over from the AI settings, once ─────────────────────────────────
    Connections {
        target: Config
        function onReadyChanged() { root.migrate(); }
    }
    function migrate() {
        if (!Config.ready || (root.options.migrated ?? false))
            return;
        const voice = Config.options.ai.voice;
        root.options.speed = Number(voice.speechSpeed ?? root.options.speed);
        root.options.gapMs = Number(voice.speechGapMs ?? root.options.gapMs);
        root.options.migrated = true;
    }

    IpcHandler {
        target: "speech"
        function say(text: string): void { root.speak(text, "ipc"); }
        function sayStream(text: string): void {
            if (!root.beginStream("ipc-stream"))
                return;
            for (const sentence of String(text).split(/(?<=[.!?؟])\s+/))
                root.pushText(sentence);
            root.endStream();
        }
        function stop(): void { root.stop(); }
        function readSelection(): void { root.readAloud("selection"); }
        function readClipboard(): void { root.readAloud("clipboard"); }
        function readWindow(): void { root.readAloud("window"); }
        function readRegion(): void { root.readAloud("region"); }
        function status(): string {
            return JSON.stringify({speaking: root.speaking, engine: root.engine, error: root.errorText,
                                   english: root.englishReady, arabic: root.arabicReady, cloud: root.cloudAllowed});
        }
    }
}
