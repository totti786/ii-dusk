pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import "QuranCore.js" as Core
import "QuranText.js" as Verses
import "QuranQcf.js" as Qcf

/**
 * The Quran reader: a two-page Madina mushaf spread, an index (surah, juz, saved ayahs), a jump field ("2:255" or a page),
 * bookmarks and recitation that follows the page, or your own recitation tracked word by
 * word on it. Left/Right turn pages the way the book does
 * (Left is forward), Space plays or pauses, N and P step ayahs, B bookmarks, Ctrl+C copies the ayah, G jumps, Esc closes.
 */
FocusScope {
    id: root

    signal closeRequested()
    signal windowRequested()
    signal overlayRequested()

    /// True when hosted in a floating window rather than the full-screen overlay
    property bool windowed: false

    property bool loaded: Core.isReady()
    property string loadError: ""
    /// Kept here and saved to the config after a pause, so turning pages does not write it each time
    property int page: Math.max(1, Math.min(Core.TOTAL_PAGES, Config.options.quran.page))
    Timer {
        id: savePage
        interval: 800
        onTriggered: Config.options.quran.page = root.page
    }
    /// The spread: right-hand page (odd) and left-hand page (even), as in the printed book
    readonly property int spreadRight: page % 2 === 1 ? page : page - 1
    /// A window too small for two pages to read well shows one page at a time. Two pages are
    /// kept while each would be drawn at 80% or more of the size a single page would get.
    readonly property real sheetW: root.pageModel && root.pageModel.qcf ? 470 : 418
    readonly property real sheetH: 698
    readonly property real fitTwo: Math.min((pageArea.width - 176) / 2 / root.sheetW, pageArea.height / root.sheetH)
    readonly property real fitOne: Math.min((pageArea.width - 112) / root.sheetW, pageArea.height / root.sheetH)
    readonly property bool single: pageArea.width > 0 && root.fitTwo < 0.8 * root.fitOne
    /// The first page on show: the page itself when single, the right-hand page of the spread otherwise
    readonly property int leadPage: root.single ? root.page : root.spreadRight
    /// How much of the top bar fits: 0 everything, 1 no progress line, 2 no volume or follow
    /// toggle, 3 only the essentials. Measured, since labels differ by language and state.
    property int barLevel: 0
    /// The width each level was last found to need, once it did not fit
    property var barNeeds: ({})
    function fitBar(): void {
        const need = topRow.implicitWidth + controls.implicitWidth + 32;
        if (need > topRow.width && root.barLevel < 3) {
            root.barNeeds[root.barLevel] = need;
            root.barLevel++;
        } else if (root.barLevel > 0 && (root.barNeeds[root.barLevel - 1] ?? 0) <= topRow.width) {
            root.barLevel--;
        } else {
            return;
        }
        barFit.restart();
    }
    // after the layouts have settled at the level in force
    Timer {
        id: barFit
        interval: 40
        onTriggered: if (topRow.width > 0) root.fitBar()
    }
    readonly property var tView: tLoader.item
    FontLoader { id: hafsFont; source: Qt.resolvedUrl("../../../assets/quran/quran-hafs.ttf") }
    property var pageModel: null
    property var leftModel: null
    property string selectedKey: ""
    property bool contentsOpen: false
    property bool tafsirOpen: false
    property int tafsirSurah: 1
    property int tafsirAyah: 1
    property bool reciterOpen: false
    property bool jumpFailed: false

    readonly property var savedMap: {
        const out = {};
        for (const k of String(Config.options.quran.bookmarks).split(","))
            if (k !== "")
                out[k] = true;
        return out;
    }

    readonly property bool reading: Config.options.quran.mode === "reading"
    property bool searchOpen: false
    property bool settingsOpen: false
    property bool downloadsOpen: false
    property bool mistakesOpen: false
    /// The ayah the right-click menu is about, "" when closed, and where it was asked for (window coordinates)
    property string menuKey: ""
    property point menuAt: Qt.point(0, 0)
    required property var downloads

    // One menu at a time
    function closeMenus(except: string): void {
        if (except !== "settings") root.settingsOpen = false;
        if (except !== "contents") root.contentsOpen = false;
        if (except !== "reciter") root.reciterOpen = false;
        if (except !== "tafsir") root.tafsirOpen = false;
        if (except !== "downloads") root.downloadsOpen = false;
        if (except !== "mistakes") root.mistakesOpen = false;
        if (except !== "search") root.searchOpen = false;
        if (except !== "ayah") root.menuKey = "";
    }
    onSettingsOpenChanged: if (settingsOpen) closeMenus("settings")
    onContentsOpenChanged: if (contentsOpen) closeMenus("contents")
    onReciterOpenChanged: if (reciterOpen) closeMenus("reciter")
    onTafsirOpenChanged: if (tafsirOpen) closeMenus("tafsir")
    onDownloadsOpenChanged: if (downloadsOpen) closeMenus("downloads")
    onMistakesOpenChanged: if (mistakesOpen) closeMenus("mistakes")
    onSearchOpenChanged: if (searchOpen) closeMenus("search")
    onMenuKeyChanged: if (menuKey !== "") closeMenus("ayah")
    readonly property bool anyMenu: root.settingsOpen || root.contentsOpen || root.reciterOpen || root.tafsirOpen
        || root.searchOpen || root.downloadsOpen || root.mistakesOpen || root.menuKey !== ""
    property int dataRevision: 0
    readonly property bool downloading: root.downloads.busy("translation", String(Config.options.quran.translation))
    property string translationError: ""
    property var translationList: []
    /// Where the page was last left in the verse view, kept for switching to the mushaf and back
    property int topSurah: Math.max(1, Math.min(114, Config.options.quran.surah))
    property int topAyah: Math.max(1, Config.options.quran.ayah)
    readonly property string translationHome: Quickshell.env("HOME") + "/.local/share/ii-quran"
    readonly property var translationInfo: {
        for (const t of root.translationList)
            if (t[0] === Config.options.quran.translation)
                return t;
        return null;
    }
    readonly property string translationLabel: root.translationInfo ? root.translationInfo[2] : ""
    readonly property bool translationRtl: root.translationInfo ? ["arabic", "urdu", "persian"].indexOf(root.translationInfo[3]) >= 0 : false

    /// The page data is on its way (or not wanted): until then no page is built, so none is built twice
    property bool qcfChecked: !Config.options.quran.pageFonts || Qcf.ready()
    /// Set when the data was just fetched again, so the next load replaces the one in memory
    property bool qcfReload: false
    readonly property string qcfProgress: root.downloads.find("fonts", "")?.detail ?? ""
    property bool pageFontsPresent: false
    readonly property string qcfDir: root.translationHome + "/qcf"
    /// Starts the Madani page-font download (opt-in; remembered so the fonts load next start)
    /// Switches the Madani glyph font on or off. Turning it on fetches the data when it is missing.
    function setPageFonts(on: bool): void {
        Config.options.quran.pageFonts = on;
        if (on && !root.pageFontsPresent) {
            root.fetchPageFonts();
            return;
        }
        root.pageCache = ({});
        root.pageOrder = [];
        root.rebuild();
    }
    function fetchPageFonts(): void {
        root.downloads.add("fonts", "", Translation.tr("Madani mushaf font"), null);
    }
    /// The page fonts left the disk: the mushaf spread falls back to the Hafs font
    function dropPageFonts(): void {
        Qcf.clear();
        root.pageCache = ({});
        root.pageOrder = [];
        root.qcfReload = true;
        root.rebuild();
        fQcf.reload();
    }
    Connections {
        target: root.downloads
        function onFinished(kind, arg) {
            if (kind === "fonts") {
                root.qcfReload = true;
                fQcf.reload();
            } else if (kind === "translation" && arg === String(Config.options.quran.translation)) {
                fTr.reload();
            } else if (kind === "model") {
                recite.reload();
            }
        }
        function onFailed(kind, arg, error) {
            if (kind === "translation" && arg === String(Config.options.quran.translation))
                root.translationError = Translation.tr("Download failed, check the connection");
        }
        function onRemoved(kind, arg) {
            if (kind === "fonts") {
                root.dropPageFonts();
            } else if (kind === "translation" && arg === String(Config.options.quran.translation)) {
                Config.options.quran.translation = 20;
            } else if (kind === "model") {
                if (!recite.listening)
                    recite.wanted = false;
                recite.reload();
            }
        }
    }
    Connections {
        target: Config.options.quran
        function onTajweedCheckChanged() {
            if (Config.options.quran.tajweedCheck && root.downloads.ready && !root.downloads.modelPresent("tajweed"))
                root.downloads.add("model", "tajweed", Translation.tr("Pronunciation model (tajweed)"), null);
        }
    }
    FileView {
        id: fQcf
        path: root.qcfDir + "/pages.json"
        onLoaded: {
            root.pageFontsPresent = true;
            // The page data outlives the reader: parsing it again and throwing the built pages
            // away made every open draw the Hafs pages first and the Madani ones after
            if (Qcf.ready() && !root.qcfReload) {
                root.qcfChecked = true;
                return;
            }
            root.qcfReload = false;
            try {
                Qcf.set(fQcf.text(), root.qcfDir + "/fonts");
                root.pageCache = ({});
                root.pageOrder = [];
            } catch (e) {
                console.warn("[Quran] page data unreadable:", e);
            }
            root.qcfChecked = true;
            root.rebuild();
        }
        // Not downloaded: the Hafs pages show. Fetch only when the user has asked for the fonts.
        onLoadFailed: {
            root.pageFontsPresent = false;
            root.qcfChecked = true;
            root.rebuild();
            if (Config.options.quran.pageFonts)
                root.fetchPageFonts();
        }
    }
    FileView { id: fChapters; path: Quickshell.shellPath("assets/quran/chapters.json"); blockLoading: true }
    FileView {
        id: fSearchIndex
        path: Quickshell.shellPath("assets/quran/search-ar.json")
        onLoaded: Verses.setArabicIndex(fSearchIndex.text())
    }
    FileView { id: fTranslations; path: Quickshell.shellPath("assets/quran/translations.json"); blockLoading: true }

    // The chosen translation: the bundled one from the shell, any other from the local cache
    FileView {
        id: fTr
        path: Config.options.quran.translation === 20 ? Quickshell.shellPath("assets/quran/tr-20.json")
            : root.translationHome + "/tr-" + Config.options.quran.translation + ".json"
        onLoaded: {
            try {
                Verses.setTranslation(fTr.text(), root.translationLabel, Config.options.quran.translation);
                root.translationError = "";
                root.dataRevision++;
            } catch (e) {
                root.translationError = Translation.tr("Could not read the translation");
            }
        }
        onLoadFailed: {
            if (Config.options.quran.translation !== 20)
                root.fetchTranslation(Config.options.quran.translation);
        }
    }

    function fetchTranslation(id: int): void {
        root.translationError = "";
        const t = root.translationList.find(r => r[0] === id);
        root.downloads.add("translation", String(id), Translation.tr("Translation · %1").arg(t ? t[1] : id), null);
    }

    FileView { id: fTafsirs; path: Quickshell.shellPath("assets/quran/tafsirs.json"); blockLoading: true; watchChanges: true; onFileChanged: reload() }
    readonly property var tafsirList: {
        try {
            return JSON.parse(fTafsirs.text());
        } catch (e) {
            return [];
        }
    }

    function openTafsir(key: string): void {
        const p = String(key).split(":");
        if (p.length !== 2)
            return;
        root.tafsirSurah = +p[0];
        root.tafsirAyah = +p[1];
        root.searchOpen = false;
        root.settingsOpen = false;
        root.contentsOpen = false;
        root.reciterOpen = false;
        root.tafsirOpen = true;
    }

    function stepTafsir(delta: int): void {
        const next = Core.stepAyah(root.tafsirSurah, root.tafsirAyah, delta);
        if (!next)
            return;
        root.tafsirSurah = next.surah;
        root.tafsirAyah = next.ayah;
    }

    function pickTranslation(id: int): void {
        Config.options.quran.translation = id;
        root.settingsOpen = false;
        root.forceActiveFocus();
    }

    FileView { id: fManifest16; path: Quickshell.shellPath("assets/quran/manifest-16.json"); blockLoading: true }
    FileView { id: fManifest24; path: Quickshell.shellPath("assets/quran/manifest-24.json"); blockLoading: true }
    FileView { id: fUnified; path: Quickshell.shellPath("assets/quran/mushaf-unified.json"); blockLoading: true }

    function loadData(): void {
        // The page data is shared with every other reader, so it may already be there. The list of
        // translations is this reader's own: reading it after that early return left the settings empty.
        try {
            if (root.translationList.length === 0)
                root.translationList = JSON.parse(fTranslations.text());
        } catch (e) {
            root.translationError = Translation.tr("Could not read the list of translations");
        }
        if (Core.isReady()) {
            root.loaded = true;
            return;
        }
        try {
            Core.setData(fManifest16.text(), fManifest24.text(), fUnified.text());
            Verses.setChapters(fChapters.text());
            root.loaded = true;
        } catch (e) {
            root.loadError = String(e);
        }
    }

    /// Built pages, kept for the neighbouring spreads: a turn then only swaps models, and the
    /// next spreads are built one page at a time while the reader sits idle.
    property var pageCache: ({})
    property var pageOrder: []

    function builtPage(n: int): var {
        if (n < 1 || n > Core.TOTAL_PAGES)
            return null;
        let m = root.pageCache[n];
        if (!m) {
            m = Core.buildPage(n, 25);
            if (Config.options.quran.pageFonts && Qcf.ready())
                Qcf.attach(m, Core.SURAH_NAMES_AR);
            root.pageCache[n] = m;
            root.pageOrder.push(n);
            while (root.pageOrder.length > 14)
                delete root.pageCache[root.pageOrder.shift()];
        }
        return m;
    }

    function rebuild(): void {
        if (!root.loaded || !root.reading || !root.qcfChecked)
            return;
        root.pageModel = root.builtPage(root.leadPage);
        root.leftModel = root.single ? null : root.builtPage(root.spreadRight + 1);
        prefetch.restart();
    }

    Timer {
        id: prefetch
        interval: 150
        onTriggered: {
            // The spreads either side, nearest first, one page per tick
            if (!root.reading)
                return;
            const r = root.leadPage;
            const want = root.single ? [r + 1, r - 1, r + 2, r - 2, r + 3] : [r + 2, r + 3, r - 2, r - 1, r + 4, r + 5];
            for (const n of want) {
                if (n >= 1 && n <= Core.TOTAL_PAGES && !root.pageCache[n]) {
                    root.builtPage(n);
                    prefetch.restart();
                    return;
                }
            }
        }
    }

    onLeadPageChanged: {
        root.hoverWord = "";
        rebuild();
    }
    onSingleChanged: rebuild()
    onLoadedChanged: rebuild()
    onReadingChanged: rebuild()
    /// An ayah asked for from outside (IPC): go there, select it, and recite when asked
    function takePending(): void {
        const key = GlobalStates.quranPendingKey;
        if (key === "" || !root.loaded)
            return;
        const play = GlobalStates.quranPendingPlay;
        const tafsir = GlobalStates.quranPendingTafsir;
        GlobalStates.quranPendingKey = "";
        GlobalStates.quranPendingPlay = false;
        GlobalStates.quranPendingTafsir = false;
        if (root.jump(key) && play)
            root.playKey(root.selectedKey);
        if (tafsir)
            root.openTafsir(key);
    }

    // The layer surface is not focused yet when the reader is created, so ask again once it is
    Timer {
        interval: 200
        repeat: true
        running: !root.activeFocus
        property int tries: 0
        onTriggered: {
            root.forceActiveFocus();
            if (++tries >= 10)
                running = false;
        }
    }

    Connections {
        target: GlobalStates
        function onQuranPendingKeyChanged() { root.takePending(); }
    }

    Component.onCompleted: {
        root.loadData();
        root.player.localWordsFor = key => {
            // Both pages of a spread are on screen, and an ayah can run from one onto the other
            for (const m of [root.pageModel, root.leftModel]) {
                const w = m ? Core.pageWords(m)[key] : null;
                if (w)
                    return w;
            }
            return null;
        };
        recite.localWordsFor = root.player.localWordsFor;
        recite.preload();
        const asked = GlobalStates.quranPendingKey !== "";
        root.takePending();
        // Reopened while reciting: show the page being recited
        if (!asked && root.player.currentKey !== "") {
            const p = root.player.currentKey.split(":");
            root.goToPage(Core.findPageForAyah(+p[0], +p[1]));
        }
        root.forceActiveFocus();
    }

    function goToPage(p: int): void {
        const n = Math.max(1, Math.min(Core.TOTAL_PAGES, p));
        if (n !== root.page) {
            root.page = n;
            savePage.restart();
        }
    }

    /// One step through the book: dir 1 forward (to the left), -1 back. A spread turns two pages.
    function turn(dir: int): void {
        root.goToPage(root.single ? root.page + dir : root.spreadRight + 2 * dir);
    }
    readonly property bool canForward: root.single ? root.page < Core.TOTAL_PAGES : root.spreadRight + 1 < Core.TOTAL_PAGES
    readonly property bool canBack: root.single ? root.page > 1 : root.spreadRight > 1

    function jump(text: string): bool {
        const j = Core.parseJump(text);
        if (!j) {
            root.jumpFailed = true;
            jumpReset.restart();
            return false;
        }
        if (root.reading) {
            root.goToPage(j.page);
        } else if (j.key !== "") {
            const p = j.key.split(":");
            root.showVerse(+p[0], +p[1]);
        } else {
            const a = root.firstAyahOnPage(j.page);
            root.showVerse(a.surah, a.ayah);
        }
        root.selectedKey = j.key;
        return true;
    }

    /// First real ayah drawn on a mushaf page
    function firstAyahOnPage(page: int): var {
        const b = Core.manifests[16].pages[page - 1];
        if (!b)
            return { surah: 1, ayah: 1 };
        return { surah: b[0] + 1, ayah: b[1] >= 2 ? b[1] - 1 : 1 };
    }

    /// Show a verse in whichever mode is on
    function showVerse(s: int, a: int): void {
        root.selectedKey = s + ":" + a;
        if (root.reading) {
            root.goToPage(Core.findPageForAyah(s, a));
        } else {
            root.topSurah = s;
            root.topAyah = a;
            Config.options.quran.surah = s;
            Config.options.quran.ayah = a;
            root.tView?.goTo(s, a);
        }
    }

    function showSurah(s: int): void {
        if (root.reading) {
            root.goToPage(Core.surahStartPage(s));
        } else {
            root.selectedKey = "";
            root.showVerse(s, 1);
            root.selectedKey = "";
        }
    }

    function setMode(mode: string): void {
        if (Config.options.quran.mode === mode)
            return;
        if (mode === "reading") {
            const p = Core.findPageForAyah(root.topSurah, root.topAyah);
            if (p > 0)
                root.goToPage(p);
        } else {
            const a = root.firstAyahOnPage(root.leadPage);
            root.topSurah = a.surah;
            root.topAyah = a.ayah;
            Config.options.quran.surah = a.surah;
            Config.options.quran.ayah = a.ayah;
            Qt.callLater(() => root.tView?.goTo(a.surah, a.ayah));
        }
        Config.options.quran.mode = mode;
        root.searchOpen = false;
        root.settingsOpen = false;
        root.contentsOpen = false;
        root.forceActiveFocus();
    }

    Timer { id: jumpReset; interval: 1200; onTriggered: root.jumpFailed = false }

    function toggleBookmark(key: string): void {
        if (key === "")
            return;
        const set = Object.keys(root.savedMap);
        const i = set.indexOf(key);
        if (i >= 0)
            set.splice(i, 1);
        else
            set.push(key);
        Config.options.quran.bookmarks = set.join(",");
    }

    /// Copies the selected (or recited) ayah
    function copyAyah(): void {
        root.copyKey(root.selectedKey !== "" ? root.selectedKey : root.player.currentKey);
    }
    property bool copied: false
    Timer { id: copiedReset; interval: 1500; onTriggered: root.copied = false }

    function codeList(text: string): var {
        return String(text).split(",").filter(c => c !== "");
    }

    function toggleFavoriteReciter(code: string): void {
        const list = root.codeList(Config.options.quran.favoriteReciters);
        const i = list.indexOf(code);
        if (i >= 0)
            list.splice(i, 1);
        else
            list.push(code);
        Config.options.quran.favoriteReciters = list.join(",");
    }

    /// The last three reciters picked, newest first
    function noteRecentReciter(code: string): void {
        const list = root.codeList(Config.options.quran.recentReciters).filter(c => c !== code);
        list.unshift(code);
        Config.options.quran.recentReciters = list.slice(0, 3).join(",");
    }

    function playSelectedOrFirst(): void {
        if (player.currentKey !== "") {
            player.toggle();
            return;
        }
        let key = root.selectedKey;
        if (key === "" && root.pageModel) {
            for (const line of root.pageModel.lines)
                for (const part of line.parts)
                    if (key === "" && part.key !== "")
                        key = part.key;
        }
        root.playKey(key);
    }

    function playKey(key: string): void {
        const p = key.split(":");
        if (p.length === 2)
            player.playFrom(+p[0], +p[1]);
    }

    /// The player lives in QuranApp so the recitation carries on while the reader is hidden;
    /// the reader lends it the words on screen (for the word highlight) and follows its ayah.
    required property var player
    Connections {
        target: root.player
        function onAyahStarted(surah, ayah) {
            if (!Config.options.quran.followAudio)
                return;
            if (!root.reading) {
                root.tView?.goTo(surah, ayah);
                return;
            }
            const p = Core.findPageForAyah(surah, ayah);
            if (p > 0 && p !== root.page)
                root.goToPage(p);
        }
    }

    /// Your own voice on the same keys. The tracker lives with the reader: closing
    /// the reader stops the microphone.
    QuranRecite {
        id: recite
        tajweedHeld: root.downloads.busy("model", "tajweed")
    }
    readonly property bool tracking: recite.listening
    /// The first-use prompt once pushed aside stays away until the phase moves again
    property bool recitePromptDismissed: false
    Connections {
        target: recite
        function onAyahStarted(surah, ayah) {
            if (!Config.options.quran.followAudio)
                return;
            if (!root.reading) {
                root.tView?.goTo(surah, ayah);
                return;
            }
            const p = Core.findPageForAyah(surah, ayah);
            if (p > 0 && p !== root.page)
                root.goToPage(p);
        }
        function onPhaseChanged() {
            if (recite.phase !== "needs-install")
                root.recitePromptDismissed = false;
        }
    }
    Component.onDestruction: {
        recite.localWordsFor = null;
        recite.stop();
        root.player.localWordsFor = null;
    }

    /// Recite: your own voice follows the page. An audio recitation is stopped first —
    /// the microphone would otherwise track the player's own output. The first press
    /// only asks: the engine and its model are downloads, not shipped with the shell.
    /// The passage to memorize: the selected ayah (else the first on the page) to the end of that
    /// surah's ayahs on the open page or spread, at most 12
    function memorizeRange(): var {
        const seen = ({});
        for (const m of [root.pageModel, root.leftModel])
            if (m)
                for (const key of Object.keys(Core.pageWords(m)))
                    seen[key] = true;
        const list = Object.keys(seen).map(k => k.split(":").map(Number)).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
        if (list.length === 0)
            return null;
        const start = seen[root.selectedKey] === true ? root.selectedKey.split(":").map(Number) : list[0];
        const ayahs = list.filter(x => x[0] === start[0] && x[1] >= start[1]).map(x => x[1]).slice(0, 12);
        return { surah: start[0], from: ayahs[0], to: ayahs[ayahs.length - 1] };
    }

    property bool memReviewOpen: false

    function toggleMemorize(): void {
        if (recite.phase === "needs-install")
            return;
        if (recite.listening) {
            recite.stop();
            return;
        }
        const range = root.memorizeRange();
        if (!range)
            return;
        if (root.player.active)
            root.player.stop();
        root.memReviewOpen = false;
        root.selectedKey = "";
        recite.startMemorize(range.surah, range.from, range.to);
        root.forceActiveFocus();
    }

    onTrackingChanged: if (!root.tracking && recite.memorize && recite.memKeys && Object.keys(recite.memKeys).length > 0)
        root.memReviewOpen = true

    function toggleRecite(): void {
        if (recite.phase === "needs-install")
            return;
        if (recite.listening) {
            recite.stop();
            return;
        }
        if (root.player.active)
            root.player.stop();
        root.memReviewOpen = false;
        recite.start();
        root.forceActiveFocus();
    }

    function mistakeLabel(c: string): string {
        switch (c) {
        case "wrong_word": return Translation.tr("Different word");
        case "omitted_word": return Translation.tr("Missed word");
        case "added_word": return Translation.tr("Extra word");
        case "skipped_passage": return Translation.tr("Skipped passage");
        case "tajweed": return Translation.tr("Pronunciation");
        }
        return c;
    }

    /// What the mark means, in a sentence
    function mistakeHint(c: string): string {
        switch (c) {
        case "wrong_word": return Translation.tr("It sounded like a different word here.");
        case "omitted_word": return Translation.tr("This word seems to have been left out.");
        case "added_word": return Translation.tr("An extra word seems to have been added here.");
        case "skipped_passage": return Translation.tr("Part of the passage seems to have been skipped from here.");
        }
        return "";
    }

    /// One hue per mistake class, on the page and on the chips alike
    function mistakeColor(kind: int): color {
        if (kind === 5) return "#e2b25c";
        if (kind === 6) return "#6fc7b4";
        if (kind === 7) return "#c39bf0";
        if (kind === 10) return "#6aa9f0";
        return Appearance.m3colors.m3error;
    }

    /// A mistake as the card, the strip and the list show it
    function describe(m: var): var {
        const notes = m.notes ? m.notes.map(n => ({ text: n.text, tag: n.severity === "jali" ? Translation.tr("Clear mistake") : Translation.tr("Fine point") }))
            : [{ text: root.mistakeHint(m.errorClass), tag: "" }];
        return { key: m.key, wordKey: m.wordKey, word: m.text, label: root.mistakeLabel(m.errorClass), ref: root.mistakeRef(m.key),
            ink: String(root.mistakeColor(Core.mistakeKind(m.errorClass))), suspected: !m.confirmed, notes: notes };
    }
    readonly property var mistakeEntries: recite.confirmedMistakes.map(m => root.describe(m))
    onMistakeEntriesChanged: if (root.mistakeEntries.length === 0) root.mistakesOpen = false

    /// The marked word under the pointer, and its rectangle in the window
    property string hoverWord: ""
    property rect hoverRect: Qt.rect(0, 0, 0, 0)
    readonly property var hoverEntries: root.hoverWord === "" ? []
        : recite.allMistakes.filter(m => m.shown && (m.wordKey === root.hoverWord || m.key === root.hoverWord)).map(m => root.describe(m))

    function showAyah(key: string): void {
        const p = key.split(":");
        root.showVerse(+p[0], +p[1]);
    }

    // ── the right-click menu ──
    function openAyahMenu(key: string, x: real, y: real): void {
        root.selectedKey = key;
        root.menuAt = Qt.point(x, y);
        root.menuKey = key;
    }
    readonly property var menuActions: {
        if (root.menuKey === "")
            return [];
        const p = root.menuKey.split(":");
        const repeating = root.player.repeatAyah && root.player.repeatKey === root.menuKey;
        const stored = root.downloads.surahStored(Config.options.quran.recitation, +p[0]);
        const out = [
            { id: "play", icon: "play_arrow", text: Translation.tr("Play from here") },
            { id: "repeat", icon: "repeat_one", text: repeating ? Translation.tr("Stop repeating") : Translation.tr("Repeat this ayah") },
            { id: "tafsir", icon: "menu_book", text: Translation.tr("Tafsir") },
            { id: "copy", icon: "content_copy", text: Translation.tr("Copy") },
            { id: "bookmark", icon: "bookmark", text: root.savedMap[root.menuKey] === true ? Translation.tr("Remove bookmark") : Translation.tr("Bookmark") }
        ];
        if (!stored)
            out.push({ id: "download", icon: "download", text: Translation.tr("Download this surah's audio") });
        return out;
    }
    function ayahAction(id: string): void {
        const key = root.menuKey;
        const p = key.split(":");
        root.menuKey = "";
        root.forceActiveFocus();
        if (id === "play") {
            root.player.setRepeat(false);
            root.playKey(key);
        } else if (id === "repeat") {
            if (root.player.repeatAyah && root.player.repeatKey === key) {
                root.player.setRepeat(false);
            } else {
                root.player.repeatKey = "";
                root.player.repeatAyah = true;
                root.playKey(key);
            }
        } else if (id === "tafsir") {
            root.openTafsir(key);
        } else if (id === "copy") {
            root.copyKey(key);
        } else if (id === "bookmark") {
            root.toggleBookmark(key);
        } else if (id === "download") {
            const code = Config.options.quran.recitation;
            const name = Core.RECITATIONS.find(r => r.code === code)?.nameAr ?? code;
            root.downloads.add("audio", code, name + " · " + Core.SURAH_NAMES_AR[+p[0]], [+p[0]]);
            root.downloadsOpen = true;
        }
    }
    /// The ayah with its reference; in the verse view the shown translation goes with it
    function copyKey(key: string): void {
        const p = key.split(":");
        if (p.length !== 2)
            return;
        const text = Core.ayahText(+p[0], +p[1]);
        if (text === "")
            return;
        const tr = !root.reading && Config.options.quran.showTranslation ? Verses.translationFor(+p[0], +p[1]) : "";
        Quickshell.clipboardText = text + " ﴿" + Core.toArabicDigits(+p[1]) + "﴾" + (tr !== "" ? "\n" + tr + "\n" : " ")
            + "[" + Core.SURAH_NAMES_AR[+p[0]] + ": " + p[1] + "]";
        root.copied = true;
        copiedReset.restart();
    }

    function mistakeRef(key: string): string {
        const p = key.split(":");
        return Core.SURAH_NAMES_AR[+p[0]] + " " + Core.toArabicDigits(+p[1]);
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Escape) {
            if (root.menuKey !== "")
                root.menuKey = "";
            else if (root.downloadsOpen)
                root.downloadsOpen = false;
            else if (root.mistakesOpen)
                root.mistakesOpen = false;
            else if (root.searchOpen)
                root.searchOpen = false;
            else if (root.settingsOpen)
                root.settingsOpen = false;
            else if (root.reciterOpen)
                root.reciterOpen = false;
            else if (root.tafsirOpen)
                root.tafsirOpen = false;
            else if (root.contentsOpen)
                root.contentsOpen = false;
            else if (root.selectedKey !== "")
                root.selectedKey = "";
            else
                root.closeRequested();
        } else if (!root.reading && (event.key === Qt.Key_Down || event.key === Qt.Key_Up || event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp)) {
            const big = event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp;
            root.tView?.scrollBy((event.key === Qt.Key_Down || event.key === Qt.Key_PageDown ? 1 : -1) * (big ? root.tView.height * 0.85 : 90));
        } else if (!root.reading && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
            const next = root.topSurah + (event.key === Qt.Key_Left ? 1 : -1);
            if (next >= 1 && next <= 114)
                root.showSurah(next);
        } else if (!root.reading && event.key === Qt.Key_Home) {
            root.showVerse(root.topSurah, 1);
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_PageDown) {
            root.turn(1);
        } else if (event.key === Qt.Key_Right || event.key === Qt.Key_PageUp) {
            root.turn(-1);
        } else if (event.key === Qt.Key_Home) {
            root.goToPage(1);
        } else if (event.key === Qt.Key_End) {
            root.goToPage(Core.TOTAL_PAGES);
        } else if (event.key === Qt.Key_Space) {
            root.playSelectedOrFirst();
        } else if (event.key === Qt.Key_N) {
            player.step(1);
        } else if (event.key === Qt.Key_P) {
            player.step(-1);
        } else if (event.key === Qt.Key_R) {
            root.toggleRecite();
        } else if (event.key === Qt.Key_B) {
            root.toggleBookmark(root.selectedKey !== "" ? root.selectedKey : player.currentKey);
        } else if (event.key === Qt.Key_G || event.key === Qt.Key_Slash || (event.key === Qt.Key_F && (event.modifiers & Qt.ControlModifier))) {
            jumpField.forceActiveFocus();
        } else if (event.key === Qt.Key_D) {
            root.downloadsOpen = !root.downloadsOpen;
        } else if ((event.key === Qt.Key_M || event.key === Qt.Key_Menu) && root.selectedKey !== "") {
            const at = pageArea.mapToItem(null, pageArea.width / 2 - 140, pageArea.height / 3);
            root.openAyahMenu(root.selectedKey, at.x, at.y);
        } else if (event.key === Qt.Key_T) {
            root.setMode(root.reading ? "translation" : "reading");
        } else if (event.key === Qt.Key_C && (event.modifiers & Qt.ControlModifier)) {
            root.copyAyah();
        } else if (event.key === Qt.Key_C) {
            root.contentsOpen = !root.contentsOpen;
        } else {
            return;
        }
        event.accepted = true;
    }

    readonly property bool selectedSaved: root.selectedKey !== "" && root.savedMap[root.selectedKey] === true
    readonly property string selectedLabel: {
        if (root.selectedKey === "")
            return "";
        const p = root.selectedKey.split(":");
        return Core.SURAH_NAMES_AR[+p[0]] + " · " + p[1];
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 8

        // ── top bar: where you are, and ways to go elsewhere ──
        Item {
            Layout.fillWidth: true
            // The bar may overflow a narrow window, but it must not widen the reader: the book
            // below is centred on the reader's width
            Layout.minimumWidth: 0
            Layout.preferredHeight: 48

            // The transport sits dead centre of the window, whatever the sides hold
            QuranPlayerBar {
                id: controls
                anchors.verticalCenter: parent.verticalCenter
                // dead centre unless the buttons on either side need the room
                x: {
                    const lo = modeBox.x + modeBox.width + 16;
                    const hi = searchBox.x - 16 - controls.width;
                    return Math.max(lo, Math.min((parent.width - controls.width) / 2, hi));
                }
                player: root.player
                level: root.barLevel
                onImplicitWidthChanged: barFit.restart()
                reciterOpen: root.reciterOpen
                onPlayRequested: root.playSelectedOrFirst()
                onReciterToggled: root.reciterOpen = !root.reciterOpen
            }

        RowLayout {
            id: topRow
            anchors.fill: parent
            spacing: 10
            onWidthChanged: barFit.restart()
            onImplicitWidthChanged: barFit.restart()

            QuranButton { icon: "close"; onClicked: root.closeRequested() }
            QuranButton {
                icon: root.windowed ? "fullscreen" : "filter_none"
                onClicked: root.windowed ? root.overlayRequested() : root.windowRequested()
            }

            // quran.com's two ways to read: verse by verse with a translation, or the mushaf page
            Rectangle {
                id: modeBox
                Layout.leftMargin: 6
                implicitHeight: 40
                implicitWidth: modeRow.implicitWidth + 8
                radius: Appearance.rounding.full
                color: Appearance.colors.colLayer1
                RowLayout {
                    id: modeRow
                    anchors.centerIn: parent
                    spacing: 2
                    QuranPill {
                        implicitHeight: 32
                        icon: "translate"
                        text: root.barLevel >= 2 ? "" : Translation.tr("Translation")
                        active: !root.reading
                        onClicked: root.setMode("translation")
                    }
                    QuranPill {
                        implicitHeight: 32
                        icon: "auto_stories"
                        text: root.barLevel >= 2 ? "" : Translation.isEnglish ? "Reading" : Translation.tr("Mushaf")
                        active: root.reading
                        onClicked: root.setMode("reading")
                    }
                }
            }

            Item { Layout.fillWidth: true }

            // Go to an ayah ("2:255") or a page, the same pill as the Mediator's search
            Rectangle {
                id: searchBox
                Layout.preferredWidth: root.barLevel >= 2 ? 130 : 210
                Layout.minimumWidth: 100
                implicitHeight: 32
                radius: Appearance.rounding.full
                color: root.jumpFailed ? Appearance.colors.colErrorContainer
                    : jumpField.activeFocus ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 11
                    anchors.rightMargin: 11
                    spacing: 6
                    MaterialSymbol { text: "search"; iconSize: 17; color: Appearance.colors.colSubtext }
                    TextInput {
                        id: jumpField
                        horizontalAlignment: Translation.isRtl ? TextInput.AlignRight : TextInput.AlignLeft
                        Layout.fillWidth: true
                        color: Appearance.colors.colOnLayer0
                        selectByMouse: true
                        clip: true
                        font.pixelSize: Appearance.font.pixelSize.small
                        onTextChanged: if (activeFocus || text !== "") root.searchOpen = true
                        onActiveFocusChanged: {
                            if (activeFocus)
                                root.searchOpen = true;
                            else if (!searchPanel.hovered)
                                root.searchOpen = false;
                        }
                        onAccepted: {
                            if (searchPanel.pickable.length > 0) {
                                searchPanel.activate();
                            } else if (root.jump(text)) {
                                text = "";
                                root.searchOpen = false;
                            }
                        }
                        Keys.onDownPressed: searchPanel.move(1)
                        Keys.onUpPressed: searchPanel.move(-1)
                        Keys.onEscapePressed: {
                            text = "";
                            root.searchOpen = false;
                            root.forceActiveFocus();
                        }
                        StyledText {
                            width: parent.width
                            visible: !jumpField.text && !jumpField.activeFocus
                            anchors.verticalCenter: parent.verticalCenter
                            text: Translation.tr("Search · 2:255")
                            font.pixelSize: Appearance.font.pixelSize.small
                            color: Appearance.colors.colSubtext
                        }
                    }
                }
            }

            QuranButton {
                icon: "tune"
                active: root.settingsOpen
                onClicked: {
                    root.settingsOpen = !root.settingsOpen;
                    root.searchOpen = false;
                }
            }

            QuranPill {
                icon: "menu_book"
                text: root.barLevel >= 3 ? "" : Translation.tr("Contents")
                active: root.contentsOpen
                onClicked: root.contentsOpen = !root.contentsOpen
            }

            QuranPill {
                icon: "mic"
                text: root.barLevel >= 3 ? "" : root.tracking && !recite.memorize ? Translation.tr("Listening…")
                    : recite.phase === "loading" && recite.progress > 0 ? Math.round(recite.progress * 100) + "%"
                    : recite.phase === "loading" && recite.wanted ? Translation.tr("Loading…")
                    : Translation.tr("Recite")
                active: root.tracking && !recite.memorize
                onClicked: root.toggleRecite()
            }

            QuranPill {
                icon: "psychology"
                text: root.barLevel >= 3 ? "" : root.tracking && recite.memorize ? Translation.tr("Listening…") : Translation.tr("Memorize")
                active: root.tracking && recite.memorize
                enabled: root.reading && recite.phase !== "needs-install"
                onClicked: root.toggleMemorize()
            }
        }
        }

        // ── the book ──
        Item {
            id: pageArea
            Layout.fillWidth: true
            Layout.fillHeight: true

            StyledText {
                anchors.centerIn: parent
                visible: !root.pageModel
                text: root.loadError !== "" ? root.loadError : Translation.tr("Loading…")
                color: Appearance.colors.colSubtext
            }

            // The spread, right page first, both against the gutter
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 56
                anchors.rightMargin: 56
                visible: root.pageModel !== null && root.reading
                spacing: 64
                layoutDirection: Qt.RightToLeft

                Repeater {
                    // Two persistent views: a turn swaps their models instead of rebuilding them
                    model: root.reading ? 2 : 0
                    delegate: QuranPageView {
                        required property int index
                        // One page alone is centred; a pair sits against the gutter
                        sheetAlign: root.single ? Qt.AlignHCenter : index === 0 ? Qt.AlignLeft : Qt.AlignRight
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        pageModel: index === 0 ? root.pageModel : root.leftModel
                        visible: pageModel !== null && (index === 0 || !root.single)
                        selectedKey: root.selectedKey
                        playingKey: root.tracking ? recite.currentKey : player.currentKey
                        activeWordKey: root.tracking ? recite.activeWordKey : player.activeWordKey
                        // pronunciation remarks arrive a stretch behind, the last one after the microphone stops
                        mistakeKeys: recite.mistakeKeys
                        provisionalKeys: root.tracking ? recite.provisionalKeys : ({})
                        recitedKeys: root.tracking ? recite.recitedKeys : ({})
                        memorize: root.tracking && recite.memorize
                        memKeys: recite.memKeys
                        revealedUpTo: recite.revealedUpTo
                        hintLevels: recite.hintLevels
                        savedKeys: root.savedMap
                        onAyahClicked: key => {
                            root.selectedKey = key;
                            root.forceActiveFocus();
                        }
                        onAyahPlayRequested: key => {
                            root.selectedKey = key;
                            root.playKey(key);
                        }
                        onAyahMenuRequested: (key, x, y) => root.openAyahMenu(key, x, y)
                        onMistakeHovered: (wordKey, area) => {
                            root.hoverRect = area;
                            root.hoverWord = wordKey;
                        }
                    }
                }
            }

            Rectangle {
                visible: root.pageModel !== null && !root.single && root.reading
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1
                color: Qt.alpha(Appearance.colors.colOnLayer0, 0.18)
            }

            // First use: the engine and its model are downloads, and the shell asks first
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: selectionBar.visible ? 70 : 14
                z: 4
                visible: recite.phase === "needs-install" && !root.recitePromptDismissed
                radius: Appearance.rounding.small
                color: Appearance.colors.colLayer2
                implicitHeight: askRow.implicitHeight + 24
                implicitWidth: askRow.implicitWidth + 32

                Row {
                    id: askRow
                    anchors.centerIn: parent
                    spacing: 12

                    MaterialSymbol {
                        text: "cloud_download"
                        iconSize: 22
                        color: Appearance.colors.colPrimary
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Column {
                        width: 300
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        StyledText {
                            text: Translation.tr("Recite from memory")
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.weight: Font.Medium
                            color: Appearance.colors.colOnLayer0
                        }
                        StyledText {
                            text: root.downloads.find("model", "tilawa")?.error || root.downloads.find("model", "tilawa")?.detail
                                || Translation.tr("The word tracking model runs here: 68 MB, downloaded once, then offline. Your audio never leaves this machine.")
                            font.pixelSize: Appearance.font.pixelSize.small
                            color: Appearance.colors.colSubtext
                            wrapMode: Text.WordWrap
                            width: parent.width
                        }
                    }
                    QuranPill {
                        icon: "download"
                        text: Translation.tr("Download once")
                        onClicked: root.downloads.add("model", "tilawa", Translation.tr("Word tracking model (Tilawa)"), null)
                    }
                    QuranPill {
                        text: Translation.tr("Not now")
                        onClicked: {
                            root.recitePromptDismissed = true;
                            recite.dismiss();
                        }
                    }
                }
            }

            // What the tracker hears, while memorizing
            StyledText {
                visible: root.tracking && recite.debugText !== ""
                anchors.left: parent.left
                anchors.leftMargin: 72
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 18
                z: 4
                text: recite.debugText
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
                opacity: 0.8
            }

            // After a memorization session: what needed help
            Rectangle {
                id: memReview
                visible: root.memReviewOpen && !root.tracking
                anchors.right: parent.right
                anchors.rightMargin: 72
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 18
                z: 4
                radius: Appearance.rounding.large
                color: Appearance.colors.colLayer2
                implicitWidth: 340
                implicitHeight: reviewCol.implicitHeight + 28

                readonly property var weak: {
                    const out = [];
                    for (const h of recite.hintLog) {
                        const words = recite.localWordsFor ? recite.localWordsFor(h.key) : null;
                        out.push({ text: words && words[h.i] ? words[h.i] : "", cls: "" });
                    }
                    for (const m of recite.confirmedMistakes)
                        out.push({ text: m.text, cls: m.errorClass });
                    return out.filter(x => x.text !== "").slice(0, 12);
                }

                ColumnLayout {
                    id: reviewCol
                    anchors.fill: parent
                    anchors.margins: 14
                    spacing: 10

                    RowLayout {
                        Layout.fillWidth: true
                        StyledText {
                            Layout.fillWidth: true
                            text: Translation.tr("Memorization review")
                            color: Appearance.colors.colOnLayer0
                            font.weight: Font.Medium
                        }
                        QuranButton {
                            icon: "close"
                            onClicked: root.memReviewOpen = false
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.small
                        text: recite.confirmedMistakes.length === 0 && recite.hintLog.length === 0
                            ? Translation.tr("No mistakes and no hints. Well done.")
                            : Translation.tr("%1 mistakes · %2 hints").arg(recite.confirmedMistakes.length).arg(recite.hintLog.length)
                    }
                    Flow {
                        Layout.fillWidth: true
                        visible: memReview.weak.length > 0
                        spacing: 12
                        layoutDirection: Qt.RightToLeft
                        Repeater {
                            model: memReview.weak
                            delegate: Text {
                                required property var modelData
                                text: modelData.text
                                textFormat: Text.PlainText
                                font.family: hafsFont.name !== "" ? hafsFont.name : "serif"
                                font.pixelSize: 24
                                color: modelData.cls === "" ? Appearance.colors.colPrimary : root.mistakeColor(Core.mistakeKind(modelData.cls))
                            }
                        }
                    }
                    QuranPill {
                        icon: "replay"
                        text: Translation.tr("Try again")
                        onClicked: {
                            root.memReviewOpen = false;
                            recite.startMemorize(recite.memSurah, recite.memFrom, recite.memTo);
                        }
                    }
                }
            }

            // Left is forward in a right-to-left book
            QuranButton {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                visible: root.reading
                icon: "chevron_left"
                enabled: root.canForward
                onClicked: root.turn(1)
            }
            QuranButton {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: root.reading
                icon: "chevron_right"
                enabled: root.canBack
                onClicked: root.turn(-1)
            }

            MouseArea {
                anchors.fill: parent
                enabled: root.reading
                acceptedButtons: Qt.NoButton
                onWheel: wheel => {
                    root.turn(wheel.angleDelta.y < 0 ? 1 : -1);
                    wheel.accepted = true;
                }
            }

            // What you can do with the selected ayah
            Rectangle {
                id: selectionBar
                visible: root.reading && root.selectedKey !== ""
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 6
                implicitHeight: 52
                implicitWidth: selectionRow.implicitWidth + 24
                radius: Appearance.rounding.full
                color: Appearance.colors.colLayer2
                z: 5
                RowLayout {
                    id: selectionRow
                    anchors.centerIn: parent
                    spacing: 6
                    StyledText {
                        Layout.leftMargin: 8
                        Layout.rightMargin: 6
                        text: root.selectedLabel
                        font.weight: Font.DemiBold
                        color: Appearance.colors.colOnLayer0
                    }
                    QuranButton { icon: "play_arrow"; primary: true; onClicked: root.playKey(root.selectedKey) }
                    QuranButton {
                        icon: root.copied ? "check" : "content_copy"
                        active: root.copied
                        onClicked: root.copyAyah()
                    }
                    QuranButton {
                        icon: "bookmark"
                        active: root.selectedSaved
                        onClicked: root.toggleBookmark(root.selectedKey)
                    }
                    QuranButton {
                        icon: "menu_book"
                        active: root.tafsirOpen
                        onClicked: root.openTafsir(root.selectedKey)
                    }
                    QuranButton { icon: "close"; onClicked: root.selectedKey = "" }
                }
            }

            // Verse by verse, with the translation. Only built while that mode is on.
            Loader {
                id: tLoader
                anchors.fill: parent
                active: !root.reading
                sourceComponent: QuranTranslationView {
                    surah: root.topSurah
                    ready: root.loaded
                    savedKeys: root.savedMap
                    playingKey: root.tracking ? recite.currentKey : root.player.currentKey
                    selectedKey: root.selectedKey
                    arabicSize: Config.options.quran.arabicSize
                    transSize: Config.options.quran.translationSize
                    showTranslation: Config.options.quran.showTranslation
                    translationLabel: root.translationLabel
                    translationRtl: root.translationRtl
                    dataRevision: root.dataRevision
                    Component.onCompleted: Qt.callLater(() => goTo(root.topSurah, root.topAyah))
                    onSurahRequested: s => root.showSurah(s)
                    onVerseSelected: key => {
                        root.selectedKey = root.selectedKey === key ? "" : key;
                        root.searchOpen = false;
                        root.settingsOpen = false;
                        root.forceActiveFocus();
                    }
                    onPlayRequested: key => root.playKey(key)
                    onBookmarkRequested: key => root.toggleBookmark(key)
                    onTafsirRequested: key => root.openTafsir(key)
                    onCopyRequested: key => root.copyKey(key)
                    onMenuRequested: (key, x, y) => root.openAyahMenu(key, x, y)
                    onTopVerseChanged: (s, a) => {
                        if (!root.reading) {
                            root.topSurah = s;
                            root.topAyah = a;
                            saveTop.restart();
                        }
                    }
                }
            }
            Timer {
                id: saveTop
                interval: 800
                onTriggered: {
                    Config.options.quran.surah = root.topSurah;
                    Config.options.quran.ayah = root.topAyah;
                }
            }

            QuranSearchPanel {
                id: searchPanel
                property bool hovered: panelHover.hovered
                visible: root.searchOpen
                anchors.top: parent.top
                anchors.topMargin: 2
                anchors.right: parent.right
                anchors.rightMargin: 4
                width: Math.min(parent.width - 16, 540)
                height: Math.min(parent.height - 8, searchPanel.wantedHeight)
                z: 12
                query: jumpField.text
                dataRevision: root.dataRevision
                fontFamily: hafsFont.name !== "" ? hafsFont.name : "serif"
                HoverHandler { id: panelHover }
                onSurahPicked: s => {
                    root.searchOpen = false;
                    jumpField.text = "";
                    root.showSurah(s);
                    root.forceActiveFocus();
                }
                onVersePicked: (s, a) => {
                    root.searchOpen = false;
                    jumpField.text = "";
                    root.showVerse(s, a);
                    root.forceActiveFocus();
                }
            }

            // A click anywhere else closes the open menu (settings, contents, reciters, search) and is not passed
            // on: it only dismisses. Below every menu, above the pages.
            MouseArea {
                anchors.fill: parent
                visible: root.anyMenu || jumpField.activeFocus
                z: 9
                acceptedButtons: Qt.AllButtons
                onPressed: mouse => {
                    root.closeMenus("search");
                    // The search field keeps focus when the click lands on something that takes none,
                    // so it is closed and emptied here, like Escape does
                    if (root.searchOpen || jumpField.activeFocus) {
                        jumpField.text = "";
                        jumpField.focus = false;
                        root.searchOpen = false;
                    }
                    root.forceActiveFocus();
                    mouse.accepted = true;
                }
                onWheel: wheel => wheel.accepted = true
            }

            // Built the first time it is opened, then kept
            Loader {
                anchors.fill: parent
                z: 12
                active: root.settingsOpen || item !== null
                sourceComponent: Component {
 Item {
 anchors.fill: parent

                QuranSettingsPanel {
                    id: settingsPanel
                    visible: root.settingsOpen
                    onCloseRequested: {
                        root.settingsOpen = false;
                        root.forceActiveFocus();
                    }
                    anchors.top: parent.top
                    anchors.topMargin: 2
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    width: Math.min(parent.width - 16, 380)
                    height: Math.min(parent.height - 8, settingsPanel.wantedHeight)
                    z: 12
                    translations: root.translationList
                    translationId: Config.options.quran.translation
                    showTranslation: Config.options.quran.showTranslation
                    arabicSize: Config.options.quran.arabicSize
                    transSize: Config.options.quran.translationSize
                    downloading: root.downloading
                    error: root.translationError
                    pageFontsPresent: root.pageFontsPresent
                    pageFontsBusy: root.downloads.busy("fonts", "")
                    pageFontsProgress: root.qcfProgress
                    pageFontsOn: Config.options.quran.pageFonts
                    onPageFontsToggled: on => root.setPageFonts(on)
                    onDownloadsRequested: root.downloadsOpen = true
                    downloadsNote: {
                        const t = root.downloads.current;
                        if (t)
                            return t.title + " · " + Math.round(t.progress * 100) + "%";
                        return root.downloads.tasks.some(x => x.state === "error") ? Translation.tr("A download failed") : "";
                    }
                    mushaf: root.reading
                    onMushafToggled: on => root.setMode(on ? "reading" : "translation")
                    onTranslationPicked: id => root.pickTranslation(id)
                    onShowTranslationToggled: on => Config.options.quran.showTranslation = on
                    onArabicSizeChanged2: size => Config.options.quran.arabicSize = size
                    onTransSizeChanged2: size => Config.options.quran.translationSize = size
                }
                
 }
}
            }

            // Index drawer, built the first time it is opened
            Loader {
                anchors.fill: parent
                z: 10
                active: root.contentsOpen || item !== null
                sourceComponent: Component {
 Item {
 anchors.fill: parent

                QuranContents {
                    id: contentsPanel
                    visible: root.contentsOpen
                    anchors.top: parent.top
                    anchors.topMargin: 2
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    width: Math.min(parent.width - 16, 380)
                    height: Math.min(parent.height - 8, 460, contentsPanel.wantedHeight)
                    z: 10
                    ready: root.loaded
                    savedMap: root.savedMap
                    currentPage: root.spreadRight
                    onPageRequested: (page, key) => {
                        if (root.reading) {
                            root.goToPage(page);
                            root.selectedKey = key;
                        } else if (key !== "") {
                            const p = key.split(":");
                            root.showVerse(+p[0], +p[1]);
                        } else {
                            const a = root.firstAyahOnPage(page);
                            root.showVerse(a.surah, a.ayah);
                            root.selectedKey = "";
                        }
                        root.contentsOpen = false;
                        root.forceActiveFocus();
                    }
                    onSurahRequested: s => {
                        root.showSurah(s);
                        root.contentsOpen = false;
                        root.forceActiveFocus();
                    }
                }
                
 }
}
            }

            Loader {
                anchors.fill: parent
                z: 12
                active: root.tafsirOpen || item !== null
                sourceComponent: Component {
 Item {
 anchors.fill: parent

                QuranTafsirPanel {
                    id: tafsirPanel
                    // A sheet that rises from the bottom edge and keeps showing while it slides back out
                    readonly property bool shown: root.tafsirOpen
                    // 0 closed, 1 risen: it is what the slide and the visibility follow, not the geometry,
                    // which is still settling while the reader opens
                    property real rise: shown ? 1 : 0
                    Behavior on rise { NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve } }
                    visible: shown || rise > 0
                    x: Math.round((parent.width - width) / 2)
                    y: parent.height - rise * (height + 4)
                    width: Math.min(parent.width - 16, 1180)
                    height: Math.min(parent.height - 8, Math.max(380, parent.height * 0.72))
                    z: 12
                    surah: root.tafsirSurah
                    ayah: root.tafsirAyah
                    surahName: Core.SURAH_NAMES_AR[root.tafsirSurah] ?? ""
                    tafsirId: Config.options.quran.tafsir
                    tafsirs: root.tafsirList
                    home: root.translationHome
                    fontSize: Config.options.quran.tafsirSize
                    canStepBack: Core.stepAyah(root.tafsirSurah, root.tafsirAyah, -1) !== null
                    canStepForward: Core.stepAyah(root.tafsirSurah, root.tafsirAyah, 1) !== null
                    onTafsirPicked: id => Config.options.quran.tafsir = id
                    onFontSizeRequested: size => Config.options.quran.tafsirSize = size
                    onStepRequested: delta => root.stepTafsir(delta)
                    onCloseRequested: {
                        root.tafsirOpen = false;
                        root.forceActiveFocus();
                    }
                }
                
 }
}
            }

            Loader {
                anchors.fill: parent
                z: 12
                active: root.downloadsOpen || item !== null
                sourceComponent: Component {
                    Item {
                        QuranDownloadsPanel {
                            id: downloadsPanel
                            visible: root.downloadsOpen
                            anchors.top: parent.top
                            anchors.topMargin: 2
                            anchors.right: parent.right
                            anchors.rightMargin: 4
                            width: Math.min(parent.width - 16, 440)
                            height: Math.min(parent.height - 8, downloadsPanel.wantedHeight)
                            downloads: root.downloads
                            surah: root.selectedKey !== "" ? +root.selectedKey.split(":")[0]
                                : root.player.currentKey !== "" ? +root.player.currentKey.split(":")[0]
                                : root.reading && root.loaded ? root.firstAyahOnPage(root.leadPage).surah : root.topSurah
                            translations: root.translationList
                            tafsirs: root.tafsirList
                            reciting: recite.listening
                            onCloseRequested: {
                                root.downloadsOpen = false;
                                root.forceActiveFocus();
                            }
                        }
                    }
                }
            }

            // Every mistake of the session, each spelled out
            Rectangle {
                visible: root.mistakesOpen
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                anchors.margins: 4
                width: Math.min(parent.width - 16, 460)
                height: Math.min(parent.height - 8, 600, 28 + mistakesHeader.implicitHeight + 10 + mistakesColumn.implicitHeight)
                z: 12
                radius: Appearance.rounding.verylarge
                color: Appearance.colors.colLayer1
                MouseArea { anchors.fill: parent; onWheel: wheel => wheel.accepted = true }
                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 14
                    spacing: 10
                    RowLayout {
                        id: mistakesHeader
                        Layout.fillWidth: true
                        StyledText {
                            Layout.fillWidth: true
                            text: Translation.tr("Mistakes · %1").arg(root.mistakeEntries.length)
                            font.pixelSize: Appearance.font.pixelSize.larger
                            font.weight: Font.DemiBold
                            color: Appearance.colors.colOnLayer0
                        }
                        QuranButton { icon: "close"; onClicked: root.mistakesOpen = false }
                    }
                    StyledFlickable {
                        id: mistakesFlick
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        contentHeight: mistakesColumn.implicitHeight
                        boundsBehavior: Flickable.StopAtBounds
                        Column {
                            id: mistakesColumn
                            width: mistakesFlick.width
                            spacing: 8
                            Repeater {
                                model: root.mistakesOpen ? root.mistakeEntries : []
                                delegate: QuranMistakeDetail {
                                    id: listed
                                    required property var modelData
                                    width: mistakesColumn.width
                                    info: modelData
                                    wordFont: hafsFont.name !== "" ? hafsFont.name : "serif"
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.showAyah(listed.modelData.key);
                                            root.mistakesOpen = false;
                                            root.forceActiveFocus();
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Over a marked word: what is wrong with it
            Column {
                id: hoverCard
                visible: root.hoverEntries.length > 0 && !root.anyMenu && root.reading
                z: 13
                spacing: 6
                width: Math.min(420, parent.width - 16)
                readonly property point at: {
                    root.hoverRect;
                    return pageArea.mapFromItem(null, root.hoverRect.x, root.hoverRect.y);
                }
                x: Math.max(8, Math.min(parent.width - width - 8, at.x + root.hoverRect.width / 2 - width / 2))
                // above the word, or below it when there is no room above
                y: at.y - height - 8 >= 0 ? at.y - height - 8 : Math.max(0, Math.min(parent.height - height, at.y + root.hoverRect.height + 8))
                Repeater {
                    model: root.hoverEntries
                    delegate: QuranMistakeDetail {
                        required property var modelData
                        width: hoverCard.width
                        info: modelData
                        wordFont: hafsFont.name !== "" ? hafsFont.name : "serif"
                    }
                }
            }

            QuranAyahMenu {
                visible: root.menuKey !== ""
                z: 14
                readonly property point at: {
                    root.menuAt;
                    return pageArea.mapFromItem(null, root.menuAt.x, root.menuAt.y);
                }
                x: Math.max(4, Math.min(parent.width - width - 4, at.x))
                y: Math.max(4, Math.min(parent.height - height - 4, at.y))
                title: root.menuKey === "" ? "" : root.mistakeRef(root.menuKey)
                actions: root.menuActions
                onPicked: id => root.ayahAction(id)
                onDismissed: {
                    root.menuKey = "";
                    root.forceActiveFocus();
                }
            }

            // Reciter menu, under the player cluster: filter field, then the scrolling list
            Rectangle {
                id: reciterMenu
                visible: root.reciterOpen
                anchors.top: parent.top
                anchors.topMargin: 2
                x: {
                    root.reciterOpen;
                    return Math.max(0, Math.min(parent.width - width, pageArea.mapFromItem(controls, 0, 0).x));
                }
                width: 320
                height: Math.min(parent.height - 8, 520, 62 + Math.max(1, reciterList.count) * 46)
                radius: Appearance.rounding.large
                color: Appearance.colors.colLayer1
                z: 10

                onVisibleChanged: {
                    if (visible) {
                        recFilter.text = "";
                        recFilter.forceActiveFocus();
                    }
                }

                // Swallow clicks and the wheel so they never reach the pages
                MouseArea {
                    anchors.fill: parent
                    onWheel: wheel => wheel.accepted = true
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 8
                    spacing: 6

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 40
                        radius: Appearance.rounding.full
                        color: recFilter.activeFocus ? Appearance.colors.colLayer3 : Appearance.colors.colLayer2
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 14
                            spacing: 8
                            MaterialSymbol { text: "search"; iconSize: 20; color: Appearance.colors.colSubtext }
                            TextInput {
                                id: recFilter
                                horizontalAlignment: Translation.isRtl ? TextInput.AlignRight : TextInput.AlignLeft
                                Layout.fillWidth: true
                                color: Appearance.colors.colOnLayer0
                                selectByMouse: true
                                clip: true
                                font.pixelSize: Appearance.font.pixelSize.normal
                                Keys.onEscapePressed: event => {
                                    if (text !== "") {
                                        text = "";
                                        event.accepted = true;
                                    } else {
                                        event.accepted = false;
                                    }
                                }
                                onTextChanged: reciterList.currentIndex = 0
                                Keys.onDownPressed: reciterList.incrementCurrentIndex()
                                Keys.onUpPressed: reciterList.decrementCurrentIndex()
                                Keys.onReturnPressed: reciterList.currentItem?.choose()
                                StyledText {
                                    width: parent.width
                                    visible: !recFilter.text
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: Translation.tr("Find a reciter")
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }

                    StyledListView {
                        id: reciterList
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 2
                        popin: false
                        animateAppearance: false
                        animatePopulate: false
                        model: {
                            const q = recFilter.text.trim();
                            const favs = root.codeList(Config.options.quran.favoriteReciters);
                            const recents = root.codeList(Config.options.quran.recentReciters);
                            const rows = Core.RECITATIONS.map(r => ({
                                code: r.code, nameAr: r.nameAr,
                                fav: favs.indexOf(r.code) >= 0,
                                recent: recents.indexOf(r.code) >= 0,
                                rank: favs.indexOf(r.code) >= 0 ? 0 : recents.indexOf(r.code) >= 0 ? 1 : 2
                            })).filter(r => q === "" || r.nameAr.indexOf(q) >= 0 || r.code.indexOf(q.toLowerCase()) >= 0);
                            // Starred first, then the last few used, then the rest in book order (stable)
                            return rows.map((r, i) => [r, i]).sort((a, b) => (a[0].rank - b[0].rank) || (a[1] - b[1])).map(x => x[0]);
                        }
                        delegate: Rectangle {
                            id: rec
                            required property var modelData
                            required property int index
                            readonly property bool current: Config.options.quran.recitation === modelData.code
                            function choose(): void {
                                root.noteRecentReciter(rec.modelData.code);
                                Config.options.quran.recitation = rec.modelData.code;
                                root.reciterOpen = false;
                                root.forceActiveFocus();
                            }
                            width: reciterList.width
                            height: 44
                            radius: Appearance.rounding.normal
                            color: rec.current ? Appearance.colors.colSecondaryContainer
                                : recArea.containsMouse || (recFilter.activeFocus && reciterList.currentIndex === rec.index) ? Appearance.colors.colLayer2 : "transparent"
                            RowLayout {
                                z: 2  // above the row's own click area, so the star gets its clicks
                                anchors.fill: parent
                                anchors.leftMargin: 14
                                anchors.rightMargin: 14
                                // Star to keep a reciter at the top; a clock marks the recently used
                                MaterialSymbol {
                                    text: !rec.modelData.fav && rec.modelData.recent ? "history" : "star"
                                    fill: rec.modelData.fav ? 1 : 0
                                    iconSize: 20
                                    opacity: rec.modelData.fav ? 1 : starArea.containsMouse || recArea.containsMouse || rec.modelData.recent ? 0.6 : 0
                                    color: rec.modelData.fav ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                                    MouseArea {
                                        id: starArea
                                        anchors.fill: parent
                                        anchors.margins: -8
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.toggleFavoriteReciter(rec.modelData.code)
                                    }
                                }
                                MaterialSymbol {
                                    text: "check"
                                    iconSize: 20
                                    opacity: rec.current ? 1 : 0
                                    color: Appearance.colors.colOnSecondaryContainer
                                }
                                // On disk, at least in part
                                MaterialSymbol {
                                    visible: root.downloads.inventory.audio[rec.modelData.code] !== undefined
                                    text: "download_done"
                                    iconSize: 18
                                    color: rec.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colSubtext
                                }
                                Item { Layout.fillWidth: true }
                                StyledText {
                                    text: rec.modelData.nameAr
                                    color: rec.current ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                                }
                            }
                            MouseArea {
                                id: recArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rec.choose()
                            }
                        }
                    }
                }
            }
        }

        QuranMistakeBar {
            Layout.fillWidth: true
            Layout.leftMargin: 56
            Layout.rightMargin: 56
            visible: (root.tracking || root.mistakeEntries.length > 0) && !root.memReviewOpen
            entries: root.mistakeEntries
            listening: root.tracking
            listOpen: root.mistakesOpen
            wordFont: hafsFont.name !== "" ? hafsFont.name : "serif"
            onListToggled: root.mistakesOpen = !root.mistakesOpen
            onClearRequested: {
                recite.clearMistakes();
                root.forceActiveFocus();
            }
            onJumpRequested: key => {
                root.showAyah(key);
                root.forceActiveFocus();
            }
        }
    }
}
