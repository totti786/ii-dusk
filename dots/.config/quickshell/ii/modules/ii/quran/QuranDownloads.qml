pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

import qs.services
import qs.modules.common
import "QuranCore.js" as Core

/**
 * Everything the reader fetches and keeps: recitation audio, the Madani page fonts, translations,
 * tafsirs and the two recitation-checking models. One download runs at a time, the rest wait.
 * Lives with the app, not the reader, so closing the reader does not stop a download.
 * The disk work is scripts/quran/storage.py (and pages.py, translation.py).
 */
Item {
    id: root
    visible: false

    /// What storage.py found on disk
    property var inventory: ({ fonts: { present: false, bytes: 0 }, models: {}, translations: {}, tafsir: {}, audio: {}, total: 0 })
    /// The first inventory has arrived
    property bool ready: false
    /// [{ key, kind, arg, surahs, title, state: "queued"|"running"|"error", progress, detail, error }]
    property var tasks: []
    /// Reciter code to the size of the whole Quran in their voice, once asked
    property var wholeSizes: ({})

    signal finished(string kind, string arg)
    signal failed(string kind, string arg, string error)
    signal removed(string kind, string arg)
    /// Audio of a reciter changed on disk: cached sources are out of date
    signal audioChanged(string code)

    readonly property string storage: Quickshell.shellPath("scripts/quran/storage.py")
    readonly property int activeCount: root.tasks.filter(t => t.state !== "error").length
    readonly property var current: root.tasks.find(t => t.state === "running") ?? null

    function sizeText(bytes: real): string {
        if (bytes >= 1e9)
            return (bytes / 1e9).toFixed(1) + " GB";
        if (bytes >= 1e6)
            return Math.round(bytes / 1e6) + " MB";
        return bytes > 0 ? Math.max(1, Math.round(bytes / 1e3)) + " KB" : "0 MB";
    }

    /// The first task of this kind (and argument, unless "") that is still wanted
    function find(kind: string, arg: string): var {
        return root.tasks.find(t => t.kind === kind && (arg === "" || t.arg === arg)) ?? null;
    }
    function busy(kind: string, arg: string): bool {
        return root.tasks.some(t => t.state !== "error" && t.kind === kind && (arg === "" || t.arg === arg));
    }
    function surahStored(code: string, surah: int): bool {
        return (root.inventory.audio[code]?.surahs ?? []).indexOf(surah) >= 0;
    }
    function modelPresent(name: string): bool {
        return root.inventory.models[name]?.present === true;
    }

    /// surahs: for audio only, a list of numbers or ["all"]
    function add(kind: string, arg: string, title: string, surahs: var): void {
        const list = surahs ? surahs.map(String) : [];
        const key = kind + ":" + arg + ":" + list.join(",");
        const old = root.tasks.find(t => t.key === key);
        if (old && old.state !== "error")
            return;
        root.tasks = root.tasks.filter(t => t.key !== key).concat([{
            key: key, kind: kind, arg: arg, surahs: list, title: title,
            state: "queued", progress: 0, detail: "", error: ""
        }]);
        root.pump();
    }

    /// The person called it off: whatever asked for it must not ask again by itself
    function cancel(key: string): void {
        const t = root.tasks.find(x => x.key === key);
        if (!t)
            return;
        root.drop(key);
        if (t.kind === "fonts" && !root.inventory.fonts.present)
            Config.options.quran.pageFonts = false;
        else if (t.kind === "model" && t.arg === "tajweed" && !root.modelPresent("tajweed"))
            Config.options.quran.tajweedCheck = false;
        else if (t.kind === "translation" && t.arg === String(Config.options.quran.translation) && root.inventory.translations[t.arg] === undefined)
            Config.options.quran.translation = 20;
    }

    function drop(key: string): void {
        const t = root.tasks.find(x => x.key === key);
        if (!t)
            return;
        root.tasks = root.tasks.filter(x => x.key !== key);
        if (t.state === "running") {
            job.cancelled = true;
            job.running = false;
        }
    }

    function retry(key: string): void {
        root.update(key, { state: "queued", progress: 0, detail: "", error: "" });
        root.pump();
    }

    /// surah 0: everything of that kind and argument
    function remove(kind: string, arg: string, surah: int): void {
        for (const t of root.tasks.filter(x => x.kind === kind && x.arg === arg && (surah === 0 || x.surahs.indexOf(String(surah)) >= 0)))
            root.drop(t.key);
        const args = kind === "model" ? ["model", arg] : kind === "fonts" ? ["fonts"] : [kind, arg];
        if (surah > 0)
            args.push(String(surah));
        eraser.queue = eraser.queue.concat([{ kind: kind, arg: arg, args: args }]);
        eraser.next();
    }

    function refresh(): void {
        if (lister.running)
            lister.again = true;
        else
            lister.running = true;
    }

    function askWholeSize(code: string): void {
        if (root.wholeSizes[code] !== undefined || sizer.running)
            return;
        sizer.code = code;
        sizer.command = ["python3", root.storage, "size", code];
        sizer.running = true;
    }

    function update(key: string, patch: var): void {
        root.tasks = root.tasks.map(t => t.key === key ? Object.assign({}, t, patch) : t);
    }

    function commandFor(t: var): var {
        switch (t.kind) {
        case "fonts": return ["python3", Quickshell.shellPath("scripts/quran/pages.py")];
        case "translation": return ["python3", Quickshell.shellPath("scripts/quran/translation.py"), t.arg];
        case "audio": return ["python3", root.storage, "audio", t.arg].concat(t.surahs);
        }
        return ["python3", root.storage, t.kind, t.arg];
    }

    function pump(): void {
        if (job.running)
            return;
        const t = root.tasks.find(x => x.state === "queued");
        if (!t)
            return;
        job.key = t.key;
        job.cancelled = false;
        job.lastError = "";
        job.command = root.commandFor(t);
        root.update(t.key, { state: "running" });
        job.running = true;
    }

    function progressLine(line: string): void {
        const t = root.tasks.find(x => x.key === job.key);
        if (!t || job.cancelled)
            return;
        const pages = line.match(/^(\d+)\/(\d+)$/);
        if (pages) {
            root.update(t.key, { progress: pages[1] / pages[2], detail: Translation.tr("Page %1 of %2").arg(pages[1]).arg(pages[2]) });
            return;
        }
        let m;
        try {
            m = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (!(m.total > 0))
            return;
        let detail = root.sizeText(m.done) + " / " + root.sizeText(m.total);
        if (t.kind === "tafsir")
            detail = Translation.tr("Surah %1 of %2").arg(m.done).arg(m.total);
        else if (t.kind === "audio" && m.surah)
            detail = Core.SURAH_NAMES_AR[m.surah] + " · " + (m.count > 1 ? m.index + "/" + m.count + " · " : "") + detail;
        root.update(t.key, { progress: m.done / m.total, detail: detail });
        if (m.stored !== undefined) {
            root.audioChanged(t.arg);
            root.refresh();
        }
    }

    Process {
        id: job
        property string key: ""
        property bool cancelled: false
        property string lastError: ""
        stdout: SplitParser {
            onRead: line => root.progressLine(String(line))
        }
        stderr: SplitParser {
            onRead: line => {
                if (String(line).trim() !== "")
                    job.lastError = String(line).trim();
            }
        }
        onExited: code => {
            const t = job.cancelled ? null : root.tasks.find(x => x.key === job.key);
            if (t) {
                if (code === 0) {
                    root.tasks = root.tasks.filter(x => x.key !== t.key);
                    if (t.kind === "audio")
                        root.audioChanged(t.arg);
                    root.finished(t.kind, t.arg);
                } else {
                    console.warn("[Quran] download failed:", t.key, job.lastError);
                    root.update(t.key, { state: "error", error: job.lastError || Translation.tr("Download failed, check the connection") });
                    // A first font download that failed leaves the switch off, so nothing starts again by itself
                    if (t.kind === "fonts" && !root.inventory.fonts.present)
                        Config.options.quran.pageFonts = false;
                    root.failed(t.kind, t.arg, job.lastError);
                }
            }
            job.cancelled = false;
            root.refresh();
            Qt.callLater(root.pump);
        }
    }

    Process {
        id: eraser
        property var queue: []
        property var item: null
        function next(): void {
            if (eraser.running || eraser.queue.length === 0)
                return;
            eraser.item = eraser.queue[0];
            eraser.queue = eraser.queue.slice(1);
            eraser.command = ["python3", root.storage, "remove"].concat(eraser.item.args);
            eraser.running = true;
        }
        onExited: code => {
            if (code === 0) {
                if (eraser.item.kind === "audio")
                    root.audioChanged(eraser.item.arg);
                root.removed(eraser.item.kind, eraser.item.arg);
            } else {
                console.warn("[Quran] could not remove", eraser.item.args.join(" "));
            }
            root.refresh();
            Qt.callLater(eraser.next);
        }
    }

    Process {
        id: lister
        property bool again: false
        command: ["python3", root.storage, "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.inventory = JSON.parse(this.text);
                    root.ready = true;
                } catch (e) {
                    console.warn("[Quran] could not read the storage list");
                }
            }
        }
        onExited: {
            if (lister.again) {
                lister.again = false;
                Qt.callLater(root.refresh);
            }
        }
    }

    Process {
        id: sizer
        property string code: ""
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.wholeSizes = Object.assign({}, root.wholeSizes, { [sizer.code]: JSON.parse(this.text).bytes });
                } catch (e) {}
            }
        }
    }

    Component.onCompleted: root.refresh()
}
