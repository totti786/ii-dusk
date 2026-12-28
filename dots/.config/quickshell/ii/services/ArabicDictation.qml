pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.functions
import qs.services

/**
 * Arabic dictation, through TinyASR on this machine.
 *
 * Hex only knows English, and Whisper's small models are poor at Arabic, so a dictation started
 * while the keyboard is set to Arabic comes here instead. `DictationService` owns the shortcuts and
 * the indicators; it asks `wanted` before starting, and shows `phase` as its own state.
 *
 * `ii-dictate` lives for one dictation: it records, loads its model meanwhile, and writes the text
 * back once told to stop. Nothing stays in memory between two dictations.
 */
Singleton {
    id: root

    readonly property string scripts: FileUtils.trimFileProtocol(`${Directories.scriptPath}/dictation`)
    readonly property string modelDir: `${Quickshell.env("HOME")}/.local/share/quickshell-ii/tinyasr`

    readonly property bool enabled: Config.options?.dictation?.arabic ?? true
    readonly property bool installed: root.setup.helper === true && root.setup.model === true
    readonly property bool keyboardIsArabic: /^(ara|sy|iq|eg|ma|dz)$/.test(HyprlandXkb.currentLayoutCode)
    /** Whether a dictation started now belongs here. */
    readonly property bool wanted: root.enabled && root.installed && root.keyboardIsArabic

    /** idle | starting | recording | transcribing */
    property string phase: "idle"
    readonly property bool active: root.phase !== "idle"

    /** One level frame, as a JSON line, for the waveform. */
    signal levelFrame(string line)
    signal failed(string message)

    // ── One dictation ─────────────────────────────────────────────────────
    function start(): void {
        if (root.active || turnProc.running)
            return;
        turnProc.reported = false;
        root.phase = "starting";
        turnProc.running = true;
    }

    /** Transcribes what has been said and types it. */
    function stop(): void {
        if (root.phase === "starting" || root.phase === "recording")
            turnProc.write("stop\n");
    }

    /** Throws the recording away. */
    function cancel(): void {
        if (root.phase === "starting" || root.phase === "recording")
            turnProc.write("cancel\n");
    }

    function handle(line: string): void {
        if (line.startsWith('{"rms"')) {
            root.levelFrame(line);
            return;
        }
        let event;
        try {
            event = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (event.state !== undefined) {
            root.phase = event.state;
        } else if (event.error !== undefined) {
            console.warn("[ArabicDictation]", event.error, event.detail);
            turnProc.reported = true;
            root.failed(event.error === "microphone"
                ? Translation.tr("Dictation could not use the microphone.")
                : Translation.tr("The Arabic speech model could not be loaded."));
        } else if ((event.text ?? "").length > 0) {
            Quickshell.execDetached(["bash", `${root.scripts}/insert_text.sh`, event.text]);
        }
    }

    Process {
        id: turnProc
        property bool reported: false
        stdinEnabled: true
        command: ProcUtils.pdeath([`${root.scripts}/ii-dictate`, "record", "--models", root.modelDir, "--lang", "ar", "--threads", "4"])
        stdout: SplitParser {
            onRead: line => root.handle(line)
        }
        onExited: code => {
            if (code !== 0 && !turnProc.reported)
                root.failed(Translation.tr("Arabic dictation stopped unexpectedly."));
            root.phase = "idle";
        }
    }

    // ── What is installed ─────────────────────────────────────────────────
    /** arabic_setup.py status: helper, model, bytes, total, running, failed. */
    property var setup: ({})
    readonly property bool setupKnown: root.setup.model !== undefined
    readonly property bool downloading: root.setup.running === true
    readonly property int percent: Math.min(99, Math.round((root.setup.bytes ?? 0) * 100 / Math.max(1, root.setup.total ?? 1)))

    function recheck(): void {
        if (!setupProc.running)
            setupProc.running = true;
    }

    /** Detached, so the download outlives a reload of the shell. */
    function download(): void {
        Quickshell.execDetached(["python3", "-I", `${root.scripts}/arabic_setup.py`, "get"]);
        setupPoll.quiet = 0;
        setupPoll.restart();
    }

    Component.onCompleted: root.recheck()

    Process {
        id: setupProc
        command: ["python3", "-I", `${root.scripts}/arabic_setup.py`, "status"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.setup = JSON.parse(text);
                } catch (e) {}
                if (root.downloading)
                    setupPoll.start();
            }
        }
    }

    Timer {
        id: setupPoll
        property int quiet: 0
        interval: 1000
        repeat: true
        onTriggered: {
            root.recheck();
            quiet = root.downloading ? 0 : quiet + 1;
            if (quiet > 3)
                stop();
        }
    }
}
