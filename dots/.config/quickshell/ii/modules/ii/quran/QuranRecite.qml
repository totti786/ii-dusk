pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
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
    /// Mistakes the checker has flagged: [{ id, key, wordKey, errorClass, text, confirmed, shown, since }].
    /// A suspicion is drawn at once, faintly, once it has held for a moment; confirmation makes it solid.
    property var mistakes: []
    /// Ayahs already recited this session: { "2:255": true }; they stay tinted on the page
    property var recitedKeys: ({})
    /// Pronunciation remarks from the second, slower check (Config.options.quran.tajweedCheck)
    property var tajweed: []
    /// The checker's word mistakes, then the pronunciation remarks on words it did not already flag
    readonly property var allMistakes: root.mistakes.concat(root.tajweed.filter(t => !root.mistakes.some(m => m.shown && m.wordKey === t.wordKey)))
    /// Only the confirmed ones: the feedback cards
    readonly property var confirmedMistakes: root.allMistakes.filter(m => m.confirmed).sort((a, b) => a.since - b.since)
    /// Page keys marked per class: { "2:255": "omitted_word", "2:255:3": "omitted_word" }
    readonly property var mistakeKeys: {
        const out = {};
        for (const m of root.allMistakes) {
            if (!m.shown)
                continue;
            if (m.errorClass !== "tajweed")
                out[m.key] = m.errorClass;
            if (m.wordKey !== "")
                out[m.wordKey] = m.errorClass;
        }
        return out;
    }
    /// The same keys, for the marks that are still only suspected
    readonly property var provisionalKeys: {
        const out = {};
        for (const m of root.mistakes) {
            if (m.shown && !m.confirmed) {
                out[m.key] = true;
                if (m.wordKey !== "")
                    out[m.wordKey] = true;
            }
        }
        return out;
    }
    // A suspicion that clears within a moment never reaches the page, so it cannot flicker
    Timer {
        interval: 200
        repeat: true
        running: root.mistakes.some(m => !m.shown)
        onTriggered: {
            const now = Date.now();
            root.mistakes = root.mistakes.map(m => m.shown || now - m.since < 700 ? m : Object.assign({}, m, { shown: true }));
        }
    }
    /// Lent by the reader: the words of an ayah on screen, for the word alignment
    property var localWordsFor: null

    // ── Memorize: the passage stays hidden and each word shows as it is recited ──
    property bool memorize: false
    property int memSurah: 0
    property int memFrom: 0
    property int memTo: 0
    /// The ayahs of the passage: { "2:255": true }
    property var memKeys: ({})
    /// Per ayah, the last local word index heard (every word up to it is shown): { "2:255": 7 }
    property var revealedUpTo: ({})
    /// Hints given: "2:255:8" is 1 (a faint ghost of the word) or 2 (the word itself)
    property var hintLevels: ({})
    /// Words that needed the second hint, for the review: [{ key, i }]
    property var hintLog: []
    property double lastAdvanceAt: 0
    /// What the tracker last reported, for the strip under the page: "locked 2:255:9 · 1.00"
    property string debugText: ""
    /// Seconds without progress before the first and the second hint
    readonly property int ghostAfterMs: 4000
    readonly property int revealAfterMs: 8000

    /// The first word of the passage that is still hidden and has not been hinted: { key, i }, or
    /// null when all are shown or an ayah's words are not on screen to count
    function nextHidden(): var {
        if (!root.localWordsFor)
            return null;
        for (let a = root.memFrom; a <= root.memTo; a++) {
            const key = root.memSurah + ":" + a;
            if (root.recitedKeys[key] === true)
                continue;
            const words = root.localWordsFor(key);
            if (!words)
                return null;
            const heard = root.revealedUpTo[key] ?? -1;
            for (let i = heard + 1; i < words.length; i++) {
                if (words[i] === undefined)
                    return null;
                if (root.hintLevels[key + ":" + i] !== 2)
                    return { key: key, i: i };
            }
        }
        return null;
    }

    function hintTick(): void {
        const idle = Date.now() - root.lastAdvanceAt;
        if (idle < root.ghostAfterMs)
            return;
        const word = root.nextHidden();
        if (!word)
            return;
        const id = word.key + ":" + word.i;
        const level = root.hintLevels[id] ?? 0;
        if (idle >= root.revealAfterMs) {
            if (level < 2) {
                root.hintLevels = Object.assign({}, root.hintLevels, { [id]: 2 });
                root.hintLog = root.hintLog.concat([{ key: word.key, i: word.i }]);
                // the next word gets its own wait
                root.lastAdvanceAt = Date.now();
            }
        } else if (level < 1) {
            root.hintLevels = Object.assign({}, root.hintLevels, { [id]: 1 });
        }
    }

    Timer {
        interval: 500
        repeat: true
        running: root.listening && root.memorize
        onTriggered: root.hintTick()
    }

    signal ayahStarted(int surah, int ayah)

    /// A start asked for but not sent yet: the helper may still be coming up
    property bool wanted: false
    property string lastFollowed: ""

    readonly property string helper: FileUtils.trimFileProtocol(Quickshell.shellPath("scripts/quran/ii-tilawa"))
    readonly property string assets: FileUtils.trimFileProtocol(Quickshell.shellPath("scripts/quran/tilawa/assets"))
    property var alignCache: ({})
    property var wordsCache: ({})

    function start(): void {
        root.begin(false, 0, 0, 0);
    }

    /// Recite a passage of one surah with the text hidden until it is said
    function startMemorize(surah: int, from: int, to: int): void {
        root.begin(true, surah, from, to);
    }

    /// What to tell the helper when it is ready for a session
    property var startMessage: ({ cmd: "start", mode: "free", confirmMs: 1000 })

    function begin(memo: bool, surah: int, from: int, to: int): void {
        root.memorize = memo;
        root.memSurah = surah;
        root.memFrom = from;
        root.memTo = to;
        const keys = ({});
        if (memo)
            for (let a = from; a <= to; a++)
                keys[surah + ":" + a] = true;
        root.memKeys = keys;
        root.revealedUpTo = ({});
        root.hintLevels = ({});
        root.hintLog = [];
        root.lastAdvanceAt = Date.now();
        root.startMessage = memo ? { cmd: "start", mode: "passage", surah: surah, from: from, to: to, confirmMs: 600 }
            : { cmd: "start", mode: "free", confirmMs: 1000 };
        root.error = "";
        root.currentKey = "";
        root.activeWordKey = "";
        root.mistakes = [];
        root.tajweed = [];
        root.debugText = "";
        if (Config.options.quran.tajweedCheck && !root.tajweedHeld)
            root.startMessage = Object.assign({}, root.startMessage, { tajweed: true });
        root.recitedKeys = ({});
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
        root.send(root.startMessage);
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

    /// The pronunciation model is being downloaded elsewhere: the helper must not fetch it too
    property bool tajweedHeld: false

    function clearMistakes(): void {
        root.mistakes = [];
        root.tajweed = [];
    }

    /// A model arrived or went: start the helper afresh so it looks again
    property bool reloading: false
    function reload(): void {
        if (root.listening)
            return;
        if (!proc.running) {
            root.preload();
            return;
        }
        root.reloading = true;
        proc.running = false;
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
        let map = root.alignCache[key];
        // an ayah aligned while it was on screen keeps its map after the page has turned
        if (map === undefined) {
            const local = root.localWordsFor ? root.localWordsFor(key) : null;
            if (!local || local.length === 0)
                return w - 1;
            const ref = root.wordsCache[key];
            // the helper sends an ayah's words when it first leads; until then, count along
            if (!ref)
                return w - 1;
            map = Core.alignWordIndexes(local, ref);
            root.alignCache[key] = map;
        }
        if (!map)
            return w - 1;
        const i = map[w - 1];
        return i === undefined ? w - 1 : i;
    }

    /// The words of a judged stretch replace whatever was said about them before
    function takeTajweed(e: var): void {
        const key = e.surah + ":" + e.ayah;
        const list = root.tajweed.filter(t => t.key !== key || t.word < e.from || t.word > e.to);
        for (const w of e.words) {
            const notes = w.notes.slice().sort((a, b) => (a.severity === "jali" ? 0 : 1) - (b.severity === "jali" ? 0 : 1));
            const first = Translation.isRtl ? notes[0].ar : notes[0].en;
            list.push({
                id: "tj:" + key + ":" + w.word,
                key: key,
                word: w.word,
                wordKey: key + ":" + root.localIndex(key, w.word),
                errorClass: "tajweed",
                text: String(w.text ?? ""),
                notes: notes.map(n => ({ text: Translation.isRtl ? n.ar : n.en, severity: n.severity })),
                hint: notes.length > 1 ? first + " (+" + (notes.length - 1) + ")" : first,
                confirmed: true,
                shown: true,
                since: Date.now()
            });
        }
        root.tajweed = list;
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
        case "tajweed":
            root.takeTajweed(e);
            break;
        case "tajweed-status":
            if (e.state === "downloading")
                root.debugText = Translation.tr("Downloading the pronunciation model…");
            else if (e.state === "ready" && root.debugText === Translation.tr("Downloading the pronunciation model…"))
                root.debugText = "";
            else if (e.state === "error") {
                root.debugText = "";
                console.warn("[Quran] tajweed:", e.error);
            }
            break;
        case "tajweed-error":
            console.warn("[Quran] tajweed:", e.error);
            break;
        case "words":
            root.wordsCache[e.surah + ":" + e.ayah] = e.words;
            break;
        case "position": {
            let o = e.observed && e.observed[0] ? e.observed[0] : null;
            if (!o)
                break;
            // Memorize: the passage is known, so of the candidates the tracker is still weighing take the one inside it
            let inPassage = false;
            if (root.memorize) {
                let best = null;
                for (const c of e.observed)
                    if (root.memKeys[c.word.surah + ":" + c.word.ayah] === true && (!best || c.confidence > best.confidence))
                        best = c;
                if (best) {
                    o = best;
                    inPassage = true;
                }
                root.debugText = e.state + " · " + (best ? best.word.surah + ":" + best.word.ayah + ":" + best.word.word + " · " + best.confidence.toFixed(2) : "outside the passage") + " · " + e.observed.length + " candidates";
            } else if (e.state !== "locked" && root.localWordsFor) {
                // Until the tracker is sure, follow along on the open page
                const shown = ({});
                o = Core.pickOnScreen(e.observed, word => {
                    const k = word.surah + ":" + word.ayah;
                    return shown[k] ?? (shown[k] = !!root.localWordsFor(k));
                });
            }
            const w = o.word;
            const key = w.surah + ":" + w.ayah;
            root.currentKey = key;
            root.activeWordKey = root.listening ? key + ":" + root.localIndex(key, w.word) : "";
            if (e.state === "locked" && root.memorize && !inPassage) {
                // locked outside the passage: leave the reveal alone
            } else if (e.state === "locked" && key !== root.lastFollowed) {
                if (root.lastFollowed !== "")
                    root.recitedKeys = Object.assign({}, root.recitedKeys, { [root.lastFollowed]: true });
                root.lastFollowed = key;
                root.ayahStarted(w.surah, w.ayah);
            }
            // Memorize: everything up to the word just heard is shown
            if (root.memorize && inPassage && (e.state === "locked" || o.confidence >= 0.5)) {
                const idx = root.localIndex(key, w.word);
                const known = root.revealedUpTo[key];
                // a guess may only step a few words at a time; a lock may jump
                const ok = e.state === "locked" || known === undefined || idx <= known + 6;
                if (idx >= 0 && ok && (known === undefined || idx > known)) {
                    root.revealedUpTo = Object.assign({}, root.revealedUpTo, { [key]: idx });
                    root.lastAdvanceAt = Date.now();
                }
            }
            break;
        }
        case "checker": {
            const loc = e.location;
            const key = loc.surah + ":" + loc.ayah;
            if (e.state === "confirmed" || e.state === "suspected") {
                const before = root.mistakes.find(m => m.id === e.id);
                const confirmed = e.state === "confirmed";
                const list = root.mistakes.filter(m => m.id !== e.id);
                list.push({
                    id: e.id,
                    key: key,
                    wordKey: root.listening ? key + ":" + root.localIndex(key, loc.word) : "",
                    errorClass: e.errorClass,
                    text: String(loc.text ?? ""),
                    confirmed: confirmed,
                    // memorizing is strict: a suspicion shows at once
                    shown: confirmed || root.memorize || (before?.shown ?? false),
                    since: before?.since ?? Date.now(),
                });
                root.mistakes = list;
                if (root.memorize)
                    root.debugText = e.state + " " + e.errorClass + " · word " + loc.word;
            } else if (e.state === "resolved" || e.state === "uncertain") {
                root.mistakes = root.mistakes.filter(m => m.id !== e.id);
            }
            break;
        }
        case "session":
            if (e.event === "ended") {
                root.phase = "ready";
                root.activeWordKey = "";
                // what stays on the page afterwards is only what was confirmed
                root.mistakes = root.mistakes.filter(m => m.confirmed);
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
                root.send(root.startMessage);
            if (!running) {
                root.phase = "idle";
                if (root.reloading) {
                    root.reloading = false;
                    Qt.callLater(() => {
                        if (root.wanted)
                            proc.running = true;
                        else
                            root.preload();
                    });
                }
            }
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
