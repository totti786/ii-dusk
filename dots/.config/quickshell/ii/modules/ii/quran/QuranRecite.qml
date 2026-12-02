pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.modules.common.functions

import "QuranCore.js" as Core

/**
 * Recitation tracking: your own voice, on the mushaf. The Tilawa helper
 * (scripts/quran/ii-tilawa, a Rust program on ONNX Runtime; its assets are in
 * scripts/quran/tilawa) runs the engine and the microphone on this machine and
 * reports where the reciter is; this turns those events into the same keys the
 * player drives, so the page lights up word by word as you recite.
 */
Item {
    id: root
    visible: false

    /// idle (no process) | needs-install | loading (engine or model) | ready | listening | error
    /// ("phase", not "state": the base Item owns that name)
    property string phase: "idle"
    /// 0..1 while the model downloads or the engine installs
    property real progress: 0
    property string error: ""
    readonly property bool listening: root.phase === "listening"
    /// "surah:ayah" the reciter is on, "" until the engine has picked an ayah
    property string currentKey: ""
    /// "surah:ayah:localIndex" of the recited word, "" while it is unsure
    property string activeWordKey: ""
    /// Confirmed mistakes: [{ id, key, wordKey, errorClass }]
    property var mistakes: []
    /// Page keys tinted per class: { "2:255": "omitted_word", "2:255:3": "omitted_word" }
    readonly property var mistakeKeys: {
        const out = {};
        for (const m of root.mistakes) {
            out[m.key] = m.errorClass;
            if (m.wordKey !== "")
                out[m.wordKey] = m.errorClass;
        }
        return out;
    }
    /// Lent by the reader: the words of an ayah on screen, for the word alignment
    property var localWordsFor: null

    signal ayahStarted(int surah, int ayah)

    /// A start asked for but not sent yet: the helper may still be coming up
    property bool wanted: false
    property string lastFollowed: ""

    readonly property string helper: FileUtils.trimFileProtocol(Quickshell.shellPath("scripts/quran/ii-tilawa"))
    readonly property string assets: FileUtils.trimFileProtocol(Quickshell.shellPath("scripts/quran/tilawa/assets"))
    property var alignCache: ({})
    property var wordsCache: ({})

    function start(): void {
        root.error = "";
        root.currentKey = "";
        root.activeWordKey = "";
        root.mistakes = [];
        root.alignCache = ({});
        root.wordsCache = ({});
        root.lastFollowed = "";
        root.wanted = true;
        // Answer the click now: the helper needs a moment to set up a session.
        root.phase = "loading";
        root.progress = 0;
        if (!proc.running) {
            proc.running = true;
            return;
        }
        root.send({ cmd: "start", mode: "free" });
    }

    function stop(): void {
        root.wanted = false;
        root.send({ cmd: "stop" });
    }

    /// Bring the engine up before it is needed: the reader calls this when it
    /// opens, so pressing Recite later starts instantly. No microphone yet.
    function preload(): void {
        if (root.phase === "idle" && !proc.running)
            proc.running = true;
    }

    /// First use only: the model (68 MB) is a runtime download, the shell asks
    /// before it lands. The helper answers with "needs-install".
    function confirmInstall(): void {
        root.send({ cmd: "install" });
    }

    function dismiss(): void {
        root.wanted = false;
        root.send({ cmd: "dismiss" });
    }

    function toggle(): void {
        if (root.listening)
            root.stop();
        else
            root.start();
    }

    function send(obj: var): void {
        if (proc.running && proc.stdinEnabled) {
            proc.write(JSON.stringify(obj) + "\n");
            
        }
    }

    /// The local index of the engine's word w in the ayah on screen: the reference
    /// words align to the page's own text, the same way the player aligns the API's.
    function localIndex(key: string, w: int): int {
        const local = root.localWordsFor ? root.localWordsFor(key) : null;
        if (!local || local.length === 0)
            return w - 1;
        let map = root.alignCache[key];
        if (map === undefined) {
            const ref = root.wordsCache[key];
            map = ref ? Core.alignWordIndexes(local, ref) : null;
            root.alignCache[key] = map;
        }
        if (!map)
            return w - 1;
        const i = map[w - 1];
        return i === undefined ? w - 1 : i;
    }

    function dispatch(line: string): void {
        let e;
        try {
            e = JSON.parse(line);
        } catch (err) {
            return;
        }
        switch (e.type) {
        case "status":
            if (e.state === "booting" || e.state === "installing" || e.state === "loading") {
                root.phase = "loading";
                // No number when the helper has nothing to count (a model loading from disk): the pill says "Loading…", not "0%".
                root.progress = e.progress ?? 0;
            } else if (e.state === "needs-install") {
                root.phase = "needs-install";
            } else if (e.state === "ready") {
                root.phase = "ready";
                root.progress = 1;
            } else if (e.state === "listening") {
                root.phase = "listening";
            } else if (e.state === "error") {
                root.phase = "error";
                root.error = e.error ?? "";
            }
            break;
        case "words":
            root.wordsCache[e.surah + ":" + e.ayah] = e.words;
            break;
        case "position": {
            const o = e.observed && e.observed[0] ? e.observed[0] : null;
            if (!o)
                break;
            const w = o.word;
            const key = w.surah + ":" + w.ayah;
            root.currentKey = key;
            root.activeWordKey = root.listening ? key + ":" + root.localIndex(key, w.word) : "";
            if (e.state === "locked" && key !== root.lastFollowed) {
                root.lastFollowed = key;
                root.ayahStarted(w.surah, w.ayah);
            }
            break;
        }
        case "checker": {
            const loc = e.location;
            const key = loc.surah + ":" + loc.ayah;
            if (e.state === "confirmed") {
                const list = root.mistakes.filter(m => m.id !== e.id);
                list.push({
                    id: e.id,
                    key: key,
                    wordKey: root.listening ? key + ":" + root.localIndex(key, loc.word) : "",
                    errorClass: e.errorClass,
                });
                root.mistakes = list;
            } else if (e.state === "resolved" || e.state === "uncertain") {
                root.mistakes = root.mistakes.filter(m => m.id !== e.id);
            }
            break;
        }
        case "session":
            if (e.event === "ended") {
                root.phase = "ready";
                root.activeWordKey = "";
            }
            break;
        }
    }

    Process {
        id: proc
        // The helper is built or downloaded by rust-helpers.sh; without it, say so instead of failing silently.
        command: ["sh", "-c", `[ -x "$1" ] || { printf '%s\\n' '{"type":"status","state":"error","error":"The recitation helper is not installed. Run: ${Directories.rustHelpersScriptPath} install ii-tilawa"}'; cat >/dev/null; exit 0; }; exec "$@"`, "sh", root.helper, "serve", "--assets", root.assets]
        stdinEnabled: true
        onRunningChanged: {
            if (running && root.wanted)
                root.send({ cmd: "start", mode: "free" });
            if (!running)
                root.phase = "idle";
        }
        stdout: SplitParser {
            onRead: line => root.dispatch(String(line))
        }
        stderr: SplitParser {
            onRead: line => console.warn("[Quran] tilawa:", String(line))
        }
    }

    Component.onDestruction: {
        root.wanted = false;
        proc.running = false;
    }
}
