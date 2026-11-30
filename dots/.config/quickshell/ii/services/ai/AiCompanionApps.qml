pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import qs.services
import qs.modules.common

/**
 * The shell's own apps, reachable from the voice orb and from the assistant.
 *
 * The apps are not desktop entries: Music, Books, Mediator and the rest are QML
 * windows this shell owns, opened over its own IPC. `open()` is one table of them, so
 * "open my books", "show the calendar" and a model choosing `app_open` all take the
 * same route, and adding an app is one row rather than a new branch in three files.
 *
 * Nothing here takes a free-form IPC name: `open()` resolves a name against this
 * table first, so a window title the model read cannot become an IPC call. The few
 * commands with a range of their own (`music`, `phone`, `browser`) are the only ways
 * past the table, and each validates its arguments.
 */
Singleton {
    id: root

    // ── What can be opened ────────────────────────────────────────────────
    /**
     * `names` are what a person says; `target`/`openFn` are the IPC call.
     * `argFn` is the call that takes an argument instead (a tab, a path, a page);
     * `argKind` says how to read one:
     *   "tab"    the app's own tab id ("search", "library", ...)
     *   "path"   a file or folder, expanded against $HOME
     *   "query"  free text the app searches for
     *   "page"   a Settings page id
     *   "ref"    an app-specific reference (a surah, a poem slug)
     *   "none"   the app takes no argument
     */
    readonly property var catalogue: [
        { id: "music", names: ["music", "songs", "player", "tunes"], target: "music", openFn: "open",
          argFn: "open", argKind: "tab", note: "Music" },
        { id: "files", names: ["files", "file manager", "explorer", "folders"], target: "fileManager", openFn: "open",
          argFn: "open", argKind: "path", note: "File manager" },
        { id: "camera", names: ["camera", "webcam"], target: "camera", openFn: "open",
          argKind: "none", note: "Camera" },
        { id: "calendar", names: ["calendar", "agenda", "schedule"], special: "calendar",
          argKind: "none", note: "Calendar" },
        { id: "mediator", names: ["mediator", "movies", "shows", "series", "watch"], target: "mediator", openFn: "open",
          argFn: "open", argKind: "tab", note: "Mediator" },
        { id: "books", names: ["books", "library", "reading", "reader"], target: "books", openFn: "open",
          special: "books", argKind: "query", note: "Books" },
        { id: "notes", names: ["notes", "notebook", "journal"], target: "notes", openFn: "open",
          argKind: "none", note: "Notes" },
        { id: "anki", names: ["anki", "flashcards", "cards"], target: "anki", openFn: "open",
          argFn: "open", argKind: "ref", note: "Anki" },
        { id: "youtube", names: ["youtube", "videos"], target: "youtube", openFn: "open",
          argFn: "search", urlFn: "play", argKind: "query", note: "YouTube" },
        { id: "wikipedia", names: ["wikipedia", "wiki"], target: "wikipedia", openFn: "open",
          argFn: "search", argKind: "query", note: "Wikipedia" },
        { id: "settings", names: ["settings", "preferences"], target: "settings", openFn: "open",
          argFn: "openPage", argKind: "page", note: "Settings" },
        { id: "torrents", names: ["torrents", "bittorrent"], target: "torrents", openFn: "open",
          argFn: "open", argKind: "tab", note: "Torrents" },
        { id: "downloads", names: ["downloads", "downloader"], target: "downloads", openFn: "open",
          argFn: "open", argKind: "tab", note: "Downloads" },
        { id: "health", names: ["health", "wellness"], target: "health", openFn: "open",
          argFn: "openTab", argKind: "tab", note: "Health" },
        { id: "usage", names: ["usage", "screen time", "stats"], target: "usage", openFn: "open",
          argFn: "openTab", argKind: "tab", note: "Usage" },
        { id: "clock", names: ["clock", "alarms", "world clock"], target: "clock", openFn: "open",
          argFn: "openTab", argKind: "tab", note: "Clock" },
        { id: "weather", names: ["weather", "forecast"], target: "weather", openFn: "open",
          argFn: "openTab", argKind: "tab", note: "Weather" },
        { id: "audioPlayer", names: ["audio player", "local music"], target: "audioPlayer", openFn: "open",
          argFn: "open", argKind: "path", note: "Audio player" },
        { id: "gallery", names: ["gallery", "images", "photos", "image viewer"], target: "gallery", openFn: "open",
          argFn: "openPath", argKind: "path", note: "Gallery" },
        { id: "packages", names: ["packages", "software"], target: "packages", openFn: "open",
          argFn: "open", argKind: "tab", note: "Packages" },
        { id: "monitor", names: ["monitor", "system monitor", "resources"], target: "monitor", openFn: "open",
          argFn: "open", argKind: "tab", note: "System monitor" },
        { id: "mixer", names: ["mixer", "volume mixer"], target: "mixer", openFn: "open",
          argFn: "open", argKind: "tab", note: "Volume mixer" },
        { id: "soundscapes", names: ["soundscapes", "ambient", "noise"], target: "soundscapes", openFn: "open",
          argFn: "open", argKind: "tab", note: "Soundscapes" },
        { id: "modes", names: ["modes", "routines"], target: "modes", openFn: "open",
          argKind: "none", note: "Modes" },
        { id: "panadoro", names: ["panadoro", "habits", "pomodoro"], target: "panadoro", openFn: "open",
          argFn: "open", argKind: "tab", note: "Panadoro" },
        { id: "quran", names: ["quran", "mushaf"], target: "quran", openFn: "open",
          argFn: "goto", argKind: "ref", note: "Quran" },
        { id: "diwan", names: ["diwan", "poetry"], target: "diwan", openFn: "open",
          argFn: "search", argKind: "query", note: "Diwan" },
        { id: "syncplay", names: ["syncplay", "watch together"], target: "syncplay", openFn: "open",
          argKind: "none", note: "Syncplay" },
        { id: "quickshare", names: ["quickshare", "share files"], target: "quickshare", openFn: "open",
          argKind: "none", note: "QuickShare" },
        { id: "easyeffects", names: ["easyeffects", "audio effects"], target: "easyeffects", openFn: "open",
          argFn: "openTab", argKind: "tab", note: "EasyEffects" },
        { id: "games", names: ["games", "game center"], target: "gamecenter", openFn: "open",
          argKind: "none", note: "Games" }
    ]

    readonly property var ids: root.catalogue.map(item => item.id)

    /** The catalogue row a name refers to, or null. */
    function resolve(name): var {
        const want = String(name ?? "").toLowerCase().replace(/^the\s+/, "").trim();
        if (want.length === 0)
            return null;
        for (const item of root.catalogue) {
            if (item.id === want || item.names.indexOf(want) >= 0)
                return item;
        }
        // "the music app", "my books": a contained whole word is enough.
        for (const item of root.catalogue) {
            if (item.names.some(name => name.length > 2 && (want === name || want.startsWith(name + " ")
                    || want.endsWith(" " + name) || want.indexOf(" " + name + " ") >= 0)))
                return item;
        }
        return null;
    }

    function expandPath(path: string): string {
        const text = String(path ?? "").trim();
        if (text === "~")
            return FileUtils.trimFileProtocol(Directories.home);
        if (text.startsWith("~/"))
            return FileUtils.trimFileProtocol(Directories.home) + text.slice(1);
        return text;
    }

    /** One IPC call into the shell's own app. Arguments are passed as one argv item, never a shell. */
    function call(target: string, fn: string, arg = ""): void {
        const argv = ["qs", "-p", Quickshell.shellPath(""), "ipc", "call", String(target), String(fn)];
        if (String(arg ?? "").length > 0)
            argv.push(String(arg));
        Quickshell.execDetached(argv);
    }

    // ── Desktop applications ─────────────────────────────────────────────────
    /** The installed application whose name or desktop id best matches, or null. */
    function desktopApp(query): var {
        const wanted = String(query ?? "").toLowerCase().trim();
        if (wanted.length < 2)
            return null;
        const apps = Array.from(DesktopEntries.applications.values).filter(entry => entry && !entry.noDisplay);
        const rank = entry => {
            const name = String(entry.name ?? "").toLowerCase();
            const id = String(entry.id ?? "").toLowerCase().replace(/\.desktop$/, "");
            if (name === wanted || id === wanted) return 0;
            if (name.startsWith(wanted) || id.startsWith(wanted)) return 1;
            if (name.includes(wanted)) return 2;
            return 9;
        };
        const hit = apps.map(entry => ({entry: entry, rank: rank(entry)})).filter(item => item.rank < 9)
            .sort((a, b) => a.rank - b.rank || String(a.entry.name).length - String(b.entry.name).length)[0];
        return hit ? hit.entry : null;
    }

    /** Launches an installed desktop application. Not one of the shell's own apps. */
    function launch(query): var {
        const entry = root.desktopApp(query);
        if (!entry)
            return { ok: false, note: "no app called " + root.short(query, 30) };
        entry.execute();
        return { ok: true, note: "Opened " + String(entry.name ?? query) };
    }

    // ── Opening ─────────────────────────────────────────────────────────────
    /**
     * Opens one of the shell's apps. `arg` is read by `argKind`: a tab, a path, a
     * search query, a Settings page, or an app-specific reference. With no argument
     * the app opens where it was. Returns { ok, note }.
     */
    function open(name, arg = ""): var {
        const entry = root.resolve(name);
        if (entry === null)
            return { ok: false, note: "no app called " + root.short(name) };
        const value = String(arg ?? "").trim();
        switch (entry.special) {
        case "calendar":
            return root.calendar(value);
        case "books":
            return root.books(value);
        }
        if (value.length > 0) {
            if (entry.urlFn && root.looksLikeUrl(value))
                root.call(entry.target, entry.urlFn, value);
            else if (entry.argFn)
                root.call(entry.target, entry.argFn, entry.argKind === "path" ? root.expandPath(value) : value);
            else
                root.call(entry.target, entry.openFn);
        } else {
            root.call(entry.target, entry.openFn);
        }
        return { ok: true, note: root.openedNote(entry, value) };
    }

    function openedNote(entry, value): string {
        const where = String(value ?? "").length > 0 ? " on " + root.short(value, 40) : "";
        return "Opened " + entry.note + where;
    }

    /** "open the calendar" shows the calendar panel; "calendar next" answers without opening it. */
    function calendar(mode = ""): var {
        const what = String(mode).toLowerCase();
        if (what === "next" || what === "what's next" || what === "whats next")
            return { ok: true, note: root.nextEventLine() || "Nothing on the calendar." };
        GlobalStates.openSearchPanel("calendar");
        return { ok: true, note: "Opened the calendar" };
    }

    /** The library, continued where it was left, or opened on a title. */
    function books(query = ""): var {
        const wanted = String(query ?? "").toLowerCase().replace(/^the\s+/, "").trim();
        // Books scans on open, so a spoken title usually arrives before the list exists.
        // Ask for a scan and finish the request when it lands, instead of searching [].
        if (BooksService.loading || (BooksService.books ?? []).length === 0) {
            root.pendingBook = { query: wanted, until: Date.now() + 12000 };
            if (!BooksService.loading)
                BooksService.refresh();
            bookWait.restart();
            return { ok: true, note: wanted.length === 0 ? "Opening Books" : "Looking through your library" };
        }
        return root.openBook(wanted);
    }

    /** Picks a book from the scan that is already in memory. */
    function openBook(wanted): var {
        const all = Array.from(BooksService.books ?? []);
        const started = all.filter(book => book.page !== null && book.page !== undefined)
            .sort((a, b) => Number(b.lastRead ?? 0) - Number(a.lastRead ?? 0));
        const pick = wanted.length === 0
            ? started[0] ?? null
            : all.find(book => `${book.title ?? ""} ${book.author ?? ""}`.toLowerCase().includes(wanted)) ?? null;
        if (pick !== null) {
            BooksService.open(pick);
            return { ok: true, note: "Opened " + root.short(pick.title, 60) + (wanted.length === 0 ? " where you left it" : "") };
        }
        root.call("books", "open");
        return { ok: true, note: wanted.length === 0 ? "Opened Books" : "Opened Books; no title matched " + root.short(wanted, 40) };
    }

    property var pendingBook: null
    property Connections booksWatch: Connections {
        target: BooksService
        function onBooksChanged() { root.drainPendingBook() }
    }
    Timer {
        id: bookWait
        interval: 12000
        onTriggered: root.drainPendingBook()
    }
    function drainPendingBook(): void {
        const pending = root.pendingBook;
        if (pending === null)
            return;
        root.pendingBook = null;
        bookWait.stop();
        root.setNote(root.openBook(pending.query).note);
    }

    // ── Music ────────────────────────────────────────────────────────────────
    property var pendingPlay: null

    /**
     * `play <query>` opens Music, searches, and plays the first song when the results
     * land. `search` only shows them. `next`/`previous`/`toggle` go straight to the
     * player, whether or not the window is open.
     */
    function music(mode, query = ""): var {
        const what = String(mode ?? "").toLowerCase();
        if (what === "next") { MusicService.next(); return { ok: true, note: "Next track" }; }
        if (what === "previous" || what === "prev") { MusicService.prev(); return { ok: true, note: "Previous track" }; }
        if (what === "toggle" || what === "pause" || what === "play_pause")
            { MusicService.toggle(); return { ok: true, note: "Toggled playback" }; }
        if (what === "open")
            return root.open("music", String(query ?? "").trim());
        const text = String(query ?? "").trim();
        if (what === "play" || what === "search") {
            if (text.length === 0)
                return { ok: false, note: "Which song?" };
            root.call("music", "open", "search");
            MusicService.search(text, "songs");
            root.pendingPlay = what === "play" ? { query: text, until: Date.now() + 15000 } : null;
            return { ok: true, note: (what === "play" ? "Playing " : "Searching music for ") + root.short(text, 50) };
        }
        return root.open("music", what);
    }

    // The search results are a separate process from the player, so the play waits for them.
    property Connections musicWatch: Connections {
        target: MusicService
        function onSearchItemsChanged() {
            const pending = root.pendingPlay;
            if (pending === null || Date.now() > pending.until)
                return;
            if (String(MusicService.searchQuery ?? "").toLowerCase() !== String(pending.query).toLowerCase())
                return;
            const song = Array.from(MusicService.searchItems ?? []).find(item => item && item.kind === "song");
            root.pendingPlay = null;
            if (!song) {
                root.setNote("No song matched " + root.short(pending.query, 40));
                return;
            }
            MusicService.playOne(song);
            root.setNote("Playing " + root.short(song.title ?? pending.query, 60));
        }
    }
    property string lastNote: ""
    property double lastNoteAt: 0

    function setNote(text): void {
        root.lastNote = String(text ?? "");
        root.lastNoteAt = Date.now();
    }

    /** Something an action finished after its turn answered, so the next turn can say it happened. */
    function recentNote(): string {
        return root.lastNote.length > 0 && Date.now() - root.lastNoteAt < 120000 ? root.lastNote : "";
    }

    // ── What the player did after the handoff ────────────────────────────────
    // "Streaming X" only means Mediator was asked. Whether it opened is known seconds later.
    signal playbackSettled(bool ok, string note)
    property string watchedPlayback: ""
    function watchPlayback(label): void {
        root.watchedPlayback = String(label);
        root.playbackWait.restart();
    }
    function settlePlayback(ok, problem): void {
        const label = root.watchedPlayback;
        if (label.length === 0)
            return;
        root.watchedPlayback = "";
        root.playbackWait.stop();
        const note = ok ? label + " started playing"
            : "Mediator could not play " + label + ": " + root.short(problem, 160);
        root.setNote(note);
        root.playbackSettled(ok, note);
    }
    // A local file reports nothing until the player closes, so silence just ends the watch.
    property Timer playbackWait: Timer {
        interval: 120000
        onTriggered: root.watchedPlayback = ""
    }
    property Connections playbackWatch: Connections {
        target: MediatorService
        function onProviderStreamStarted() { root.settlePlayback(true, "") }
        function onStreamErrorChanged() {
            if (MediatorService.streamError !== "")
                root.settlePlayback(false, MediatorService.streamError);
        }
        function onPlaybackErrorChanged() {
            if (MediatorService.playbackError !== "")
                root.settlePlayback(false, MediatorService.playbackError);
        }
        function onDirectFailedChanged() {
            if (MediatorService.directFailed)
                root.settlePlayback(false, "the direct stream failed, and Mediator is asking on screen whether to try a torrent");
        }
    }

    // ── Mediator ─────────────────────────────────────────────────────────────
    readonly property var mediatorTabs: ["all", "anime", "shows", "movies", "streaming"]

    /** The library Mediator has already listed (local files and Jellyfin). */
    function mediatorTitles(): var {
        return Array.from(MediatorService.titles ?? []);
    }

    /** The title a spoken name means: exact id/name, then a prefix, then a contained word. */
    function findMediatorTitle(query): var {
        const want = MediatorService.normTitle(query);
        if (want.length < 2)
            return null;
        const rank = title => {
            const id = String(title.id ?? "").toLowerCase();
            const slug = id.split("/").pop();
            const names = [title.name, title.display, slug].map(name => MediatorService.normTitle(name)).filter(name => name.length > 0);
            if (id === String(query).toLowerCase() || names.indexOf(want) >= 0) return 0;
            if (names.some(name => name.startsWith(want))) return 1;
            if (names.some(name => name.includes(want) || want.includes(name))) return 2;
            return 9;
        };
        const hits = root.mediatorTitles().map(title => ({title: title, rank: rank(title)}))
            .filter(item => item.rank < 9)
            .sort((a, b) => a.rank - b.rank
                || Number(b.title.episodes ?? 0) - Number(a.title.episodes ?? 0)
                || String(a.title.name).length - String(b.title.name).length);
        return hits.length > 0 ? hits[0].title : null;
    }

    /**
     * "pachinko episode 3" -> { title: "pachinko", season: 0, episode: 3 }. Also reads
     * "s02e03", "season 2 episode 3" and "ep 3". The words are removed from the title, so
     * a show whose name holds "e" or a number is still matched by its remaining name.
     */
    function parseTitleRequest(text): var {
        let rest = String(text ?? "").trim();
        let season = 0, episode = 0, match = null;
        match = rest.match(/\bs\s*(\d{1,2})\s*e\s*(\d{1,3})\b/i)
            || rest.match(/\bseason\s*(\d{1,2})\s*(?:,|\s)\s*(?:episode|ep|e)\s*(\d{1,3})\b/i);
        if (match) {
            season = Number(match[1]);
            episode = Number(match[2]);
        } else if ((match = rest.match(/\b(?:episode|ep)\.?\s*(\d{1,3})\b/i))) {
            episode = Number(match[1]);
        } else if ((match = rest.match(/\be\s*(\d{1,3})\b/i))) {
            episode = Number(match[1]);
        }
        if (match)
            rest = (rest.slice(0, match.index) + " " + rest.slice(match.index + match[0].length)).replace(/\s+/g, " ").trim();
        rest = rest.replace(/\b(?:of|from)\s*$/i, "").replace(/\s+/g, " ").trim();
        return { title: rest, season: season, episode: episode };
    }

    function episodeText(title, season, episode): string {
        if (episode <= 0)
            return String(title ?? "");
        return String(title ?? "") + (season > 0 ? " season " + season : "") + " episode " + episode;
    }

    /** Calls a completion once the caller has had a chance to return "pending" first. */
    function callDone(done, result): void {
        if (typeof done === "function")
            Qt.callLater(() => done(result));
    }

    /**
     * "watch the wire" opens Mediator on that title's page. A tab name still opens the
     * tab. With an episode ("watch the wire episode 9") it plays that episode instead,
     * because watching an episode is the request.
     */
    function mediatorWatch(query, done = null): var {
        const request = root.parseTitleRequest(query);
        if (request.episode > 0)
            return root.mediatorPlay(request.title, request.season, request.episode, done);
        const value = request.title;
        if (value.length === 0 || root.mediatorTabs.indexOf(value.toLowerCase()) >= 0)
            return root.open("mediator", value);
        if (!MediatorService.loaded) {
            root.pendingMediator = { action: "watch", text: value };
            if (!MediatorService.loading)
                MediatorService.refresh();
            mediatorWait.restart();
            return { ok: true, note: "Looking for " + root.short(value, 40) };
        }
        const title = root.findMediatorTitle(value);
        if (title === null)
            return root.stremioOpen(value, done);
        GlobalStates.openMediatorApp("", null, String(title.id ?? ""));
        return { ok: true, note: "Opened " + root.short(title.name, 60) };
    }

    /** "stream pachinko episode 3": a local title, or an online provider when it is not owned. */
    function mediatorStream(query, done = null, provider = "auto"): var {
        const request = root.parseTitleRequest(query);
        return root.mediatorPlay(request.title, request.season, request.episode, done, provider);
    }

    /**
     * Resumes a local/Jellyfin title, plays one exact episode of it, or — when the library
     * does not have it — asks the general streaming provider (Stremio) for it. `provider`
     * is "auto" (Stremio), "stremio", or "anime" for Mediator's anime provider. Every path
     * reports back through `done`, synchronously or later.
     */
    function mediatorPlay(query, season = 0, episode = 0, done = null, provider = "auto"): var {
        const value = String(query ?? "").trim();
        if (value.length === 0) {
            const result = { ok: false, note: "Which show?" };
            root.callDone(done, result);
            return result;
        }
        if (!MediatorService.loaded) {
            root.pendingMediator = { action: "stream", text: root.episodeText(value, season, episode),
                done: done, provider: provider };
            if (!MediatorService.loading)
                MediatorService.refresh();
            mediatorWait.restart();
            return { ok: true, note: "Looking for " + root.short(value, 40) };
        }
        const title = root.findMediatorTitle(value);
        if (title === null)
            return provider === "anime"
                ? root.streamOnline(value, season, episode, done)
                : root.stremioPlay(value, season, episode, done);
        if (episode > 0)
            return root.playLocalEpisode(title, season, episode, done);
        if (MediatorService.playbackBusy) {
            const result = { ok: false, note: "Mediator is already starting playback" };
            root.callDone(done, result);
            return result;
        }
        MediatorService.continueTitle(String(title.id ?? ""));
        root.watchPlayback(root.short(title.name, 60));
        const next = title.next ?? {};
        const code = String(next.code ?? "");
        const result = { ok: true, note: "Playing " + root.short(title.name, 60) + (code.length > 0 ? " " + code : ""),
            data: { id: title.id, name: title.name, next: next } };
        root.setNote(result.note);
        root.callDone(done, result);
        return result;
    }

    /**
     * Downloads instead of playing: the whole title for a movie, one episode when an
     * episode is named, or a season with "season 2". A local title is already on disk.
     * Stremio's queue resolves the stream itself, so the URL never has to leave it.
     */
    function mediatorDownloadText(text, done = null, provider = "auto"): var {
        const request = root.parseTitleRequest(text);
        return root.mediatorDownload(request.title, request.season, request.episode, done, provider);
    }

    function mediatorDownload(query, season = 0, episode = 0, done = null, provider = "auto"): var {
        const value = String(query ?? "").trim();
        if (value.length === 0) {
            const result = { ok: false, note: "Which title?" };
            root.callDone(done, result);
            return result;
        }
        if (!MediatorService.loaded) {
            root.pendingMediator = { action: "download", text: root.episodeText(value, season, episode),
                done: done, provider: provider };
            if (!MediatorService.loading)
                MediatorService.refresh();
            mediatorWait.restart();
            return { ok: true, note: "Looking for " + root.short(value, 40) };
        }
        const title = root.findMediatorTitle(value);
        if (title !== null) {
            const result = { ok: false, note: root.short(title.name, 50) + " is already in your library" };
            root.setNote(result.note);
            root.callDone(done, result);
            return result;
        }
        return provider === "anime"
            ? root.streamOnline(value, season, episode, done, "download")
            : root.stremioDownload(value, season, episode, done);
    }

    // One exact episode of a title already listed: the path comes from the same `show`
    // data the detail page uses, so Jellyfin URLs and local files both work.
    property var episodeJob: null
    function playLocalEpisode(title, season, episode, done): var {
        if (episodeProc.running) {
            const busy = { ok: false, note: "Mediator is already reading an episode list" };
            root.callDone(done, busy);
            return busy;
        }
        root.episodeJob = { id: String(title.id ?? ""), name: String(title.name ?? ""), season: season, episode: episode, done: done };
        console.log("[voice] episode lookup", title.id, "S" + season + "E" + episode);
        episodeProc.replyText = "";
        episodeProc.errorText = "";
        episodeProc.command = [MediatorService.binary, "show", String(title.id ?? ""), "--all", "--json"];
        episodeProc.running = true;
        return { ok: true, note: "Finding episode " + episode + " of " + root.short(title.name ?? "", 50) };
    }

    function finishPlay(result, done): void {
        console.log("[voice] play", result.ok ? "started" : "refused", result.note);
        root.setNote(result.note);
        root.callDone(done, result);
    }

    Process {
        id: episodeProc
        property string replyText: ""
        property string errorText: ""
        stdout: StdioCollector {
            onStreamFinished: episodeProc.replyText = String(text)
        }
        stderr: StdioCollector {
            onStreamFinished: episodeProc.errorText = String(text).trim()
        }
        onExited: (code, status) => {
            const job = root.episodeJob;
            console.log("[voice] episode proc exit", code, "bytes", episodeProc.replyText.length, "job", job ? job.name : "none");
            if (!job)
                return;
            root.episodeJob = null;
            let found = null;
            try {
                found = JSON.parse(episodeProc.replyText);
            } catch (error) {}
            if (code !== 0 || !found) {
                root.finishPlay({ ok: false, note: episodeProc.errorText || "Could not read " + job.name }, job.done);
                return;
            }
            const entries = Array.from(found.entries ?? []);
            let pick = entries.find(entry => Number(entry.episode ?? 0) === job.episode
                && (job.season <= 0 || Number(entry.season ?? 0) === job.season));
            if (!pick)
                pick = entries.find(entry => Number(entry.episode ?? 0) === job.episode);
            if (!pick) {
                root.finishPlay({ ok: false, note: "No episode " + job.episode + " in " + job.name }, job.done);
                return;
            }
            if (MediatorService.playbackBusy) {
                root.finishPlay({ ok: false, note: "Mediator is already starting playback" }, job.done);
                return;
            }
            MediatorService.playPath(job.id, String(pick.path ?? ""));
            root.watchPlayback(root.short(job.name, 60));
            const episodeCode = String(pick.code ?? "");
            root.finishPlay({
                ok: true,
                note: "Playing " + root.short(job.name, 50) + (episodeCode.length > 0 ? " " + episodeCode : ""),
                data: { id: job.id, name: job.name, code: episodeCode, path: pick.path }
            }, job.done);
        }
    }

    // ── Online anime, through Mediator's provider ───────────────────────────
    // A local miss is not a refusal: Mediator can search its anime provider, list the
    // provider's episodes and play an exact one. The service owns the three processes and
    // their JSON, so this only waits for the transitions and picks the result.
    property var onlineJob: null
    property var onlineShow: null

    function pickProviderShow(results, query): var {
        const want = MediatorService.normTitle(query);
        const rank = show => {
            const name = MediatorService.normTitle(show.title ?? show.name ?? "");
            if (name === want) return 0;
            if (name.startsWith(want)) return 1;
            if (name.includes(want)) return 2;
            return 9;
        };
        const hits = results.map(show => ({show: show, rank: rank(show)}))
            .filter(item => item.rank < 9)
            .sort((a, b) => a.rank - b.rank || String(a.show.title ?? "").length - String(b.show.title ?? "").length);
        return hits.length > 0 ? hits[0].show : (results[0] ?? null);
    }

    function streamOnline(query, season, episode, done, mode = "play"): var {
        const value = String(query ?? "").trim();
        if (root.onlineJob !== null || MediatorService.providerSearchBusy || MediatorService.providerEpisodesBusy) {
            const busy = { ok: false, note: "An anime search is already running" };
            root.callDone(done, busy);
            return busy;
        }
        root.onlineJob = { query: value, season: season, episode: episode, done: done, stage: "search", mode: mode };
        root.onlineShow = null;
        onlineWait.restart();
        MediatorService.searchProvider(value);
        return { ok: true, note: "Searching for " + root.short(value, 50) };
    }

    /** Episodes of a title the library does not hold, without playing anything. */
    function streamInfo(query, season, done): var {
        return root.streamOnline(query, season, 0, done, "info");
    }

    function finishOnline(ok, note, data): void {
        const job = root.onlineJob;
        root.onlineJob = null;
        root.onlineShow = null;
        onlineWait.stop();
        console.log("[voice] online", ok ? "playing" : "refused", note);
        root.setNote(note);
        root.callDone(job?.done, { ok: ok, note: note, data: data ?? null });
    }

    property Connections onlineWatch: Connections {
        target: MediatorService
        // The service clears `busy` before it records the error, so read the outcome one
        // turn later: the error text and the cleared result list are both in place then.
        function onProviderSearchBusyChanged() {
            if (!MediatorService.providerSearchBusy)
                Qt.callLater(root.handleProviderSearchDone);
        }
        function onProviderEpisodesBusyChanged() {
            if (!MediatorService.providerEpisodesBusy)
                Qt.callLater(root.handleProviderEpisodesDone);
        }
    }

    function handleProviderSearchDone(): void {
        const job = root.onlineJob;
        if (!job || job.stage !== "search")
            return;
        if (String(MediatorService.providerSearchQuery ?? "").trim().toLowerCase() !== job.query.toLowerCase()) {
            root.finishOnline(false, "The anime search was replaced by another request", null);
            return;
        }
        const results = Array.from(MediatorService.providerSearchResults ?? []);
        if (results.length === 0) {
            const reason = String(MediatorService.providerSearchError ?? "").trim();
            root.finishOnline(false, reason.length > 0 ? reason : "No anime matched " + job.query, null);
            return;
        }
        job.stage = "episodes";
        root.onlineShow = root.pickProviderShow(results, job.query);
        MediatorService.loadProviderEpisodes(root.onlineShow);
    }

    function handleProviderEpisodesDone(): void {
        const job = root.onlineJob;
        if (!job || job.stage !== "episodes")
            return;
        if (String(MediatorService.providerEpisodesTitle?.id ?? "") !== String(root.onlineShow?.id ?? "")) {
            root.finishOnline(false, "The episode list was replaced by another request", null);
            return;
        }
        const episodes = Array.from(MediatorService.providerEpisodes ?? []);
        if (episodes.length === 0) {
            const reason = String(MediatorService.providerEpisodesError ?? "").trim();
            root.finishOnline(false, reason.length > 0 ? reason : "No episodes are available", null);
            return;
        }
        const show = root.onlineShow ?? ({});
        if (job.mode === "info") {
            const list = episodes.slice(0, 60).map(item => ({
                number: Number(item.number ?? 0),
                title: String(item.title ?? ""),
                id: String(item.id ?? "")
            }));
            root.finishOnline(true, root.short(show.title ?? job.query, 50) + ": " + list.length + " episodes",
                { show: show, episodes: list, online: true });
            return;
        }
        if (job.mode === "download") {
            const showId = String(show.id ?? "");
            const showTitle = String(show.title ?? job.query);
            let list = episodes;
            if (job.episode > 0)
                list = episodes.filter(item => Number(item.number ?? 0) === job.episode);
            else if (job.season > 0) {
                const inSeason = episodes.filter(item => Number(item.season ?? 0) === job.season);
                if (inSeason.length > 0)
                    list = inSeason;
            }
            if (showId.length === 0 || list.length === 0) {
                root.finishOnline(false, "The provider has no such episode of " + root.short(showTitle, 40), null);
                return;
            }
            const payload = {
                show: showId,
                title: showTitle,
                pad: episodes.length > 99 ? 3 : 2,
                dub: false,
                quality: "best",
                height: Number(Config.options.mediator.animeDownloadQuality ?? 1080),
                episodes: list.map(item => ({ id: String(item.id ?? ""), number: String(item.number ?? "") }))
            };
            Quickshell.execDetached([MediatorService.binary, "download",
                list.length > 1 ? "anime-season" : "anime-episode", JSON.stringify(payload)]);
            const label = list.length > 1
                ? list.length + " episodes of "
                : "episode " + String(list[0].number ?? "") + " of ";
            root.finishOnline(true, "Downloading " + label + root.short(showTitle, 50),
                { show: show, episodes: list, online: true, provider: "anime", download: true });
            return;
        }
        let pick = job.episode > 0 ? episodes.find(item => Number(item.number ?? 0) === job.episode) : null;
        if (!pick)
            pick = episodes[0];
        if (!pick || String(show.id ?? "").length === 0 || String(pick.id ?? "").length === 0) {
            root.finishOnline(false, "The provider did not return a playable episode", null);
            return;
        }
        MediatorService.playProviderEpisode(String(show.id), String(pick.id), String(show.title ?? job.query),
            false, "best", String(show.poster ?? ""), true, 0, 0, 0);
        const refusal = String(MediatorService.streamError ?? "");
        if (refusal.length > 0) {
            root.finishOnline(false, "Mediator could not start " + root.short(show.title ?? job.query, 60) + ": " + root.short(refusal, 160), null);
            return;
        }
        root.watchPlayback(root.short(show.title ?? job.query, 60));
        const number = Number(pick.number ?? 0);
        root.finishOnline(true, "Streaming " + root.short(show.title ?? job.query, 50) + (number > 0 ? " episode " + number : ""),
            { show: show, episode: pick });
    }

    Timer {
        id: onlineWait
        interval: 90000
        onTriggered: {
            if (root.onlineJob !== null)
                root.finishOnline(false, "The anime search timed out", null);
        }
    }

    // ── General streaming: Stremio addons, through Mediator ────────────────
    // Movies and series the library does not hold come from Mediator's Stremio addons:
    // search → one title's metadata (with its episodes) → the normal play path. This is
    // also the default online provider; the anime provider is an explicit alternative.
    property var stremioJob: null

    function stremioPlay(query, season, episode, done): var {
        return root.beginStremio(query, season, episode, done, "play");
    }
    function stremioDownload(query, season, episode, done): var {
        return root.beginStremio(query, season, episode, done, "download");
    }
    function stremioInfo(query, season, done): var {
        return root.beginStremio(query, season, 0, done, "info");
    }
    function stremioOpen(query, done): var {
        return root.beginStremio(query, 0, 0, done, "open");
    }

    function beginStremio(query, season, episode, done, mode): var {
        const value = String(query ?? "").trim();
        if (value.length === 0) {
            const result = { ok: false, note: "Which title?" };
            root.callDone(done, result);
            return result;
        }
        if (root.stremioJob !== null) {
            const busy = { ok: false, note: "A streaming search is already running" };
            root.callDone(done, busy);
            return busy;
        }
        root.stremioJob = { query: value, season: season, episode: episode, done: done, mode: mode,
            stage: "search", card: null, startedAt: Date.now(), attempts: 1 };
        stremioWait.restart();
        stremioPoll.restart();
        console.log("[voice] stremio search via", MediatorService.binary, JSON.stringify(value));
        StremioService.search(value);
        return { ok: true, note: (mode === "info" ? "Looking for " : "Searching for ") + root.short(value, 50) };
    }

    function pickStremioCard(results, query): var {        const want = MediatorService.normTitle(query);
        const rank = card => {
            const name = MediatorService.normTitle(card.name ?? "");
            if (name === want) return 0;
            if (name.startsWith(want)) return 1;
            if (name.includes(want)) return 2;
            return 9;
        };
        const hits = results.map(card => ({ card: card, rank: rank(card) }))
            .filter(item => item.rank < 9)
            .sort((a, b) => a.rank - b.rank
                || Number(String(b.card.year ?? "").slice(0, 4)) - Number(String(a.card.year ?? "").slice(0, 4))
                || (a.card.type === "series" ? -1 : 1));
        return hits.length > 0 ? hits[0].card : null;
    }

    function handleStremioResults(): void {
        const job = root.stremioJob;
        if (!job || job.stage !== "search" || StremioService.busy)
            return;
        const results = Array.from(StremioService.results ?? []);
        if (results.length === 0) {
            const notice = String(StremioService.notice ?? "").trim();
            // Empty while the search is still starting is not "nothing found": the clear
            // signal and the process start are not ordered. Poll, and re-issue once if the
            // service was busy enough that the new command was dropped.
            if (notice === "") {
                if (Date.now() - job.startedAt > 3000 && job.attempts < 2) {
                    job.attempts += 1;
                    job.startedAt = Date.now();
                    StremioService.search(job.query);
                }
                return;
            }
            root.finishStremio(false, notice !== "Nothing found." ? notice : "Nothing on Stremio matched " + job.query, null);
            return;
        }
        const card = root.pickStremioCard(results, job.query);
        if (card === null) {
            root.finishStremio(false, "Nothing on Stremio matched " + job.query, null);
            return;
        }
        job.stage = "meta";
        job.card = card;
        StremioService.openTitle(card);
    }

    function handleStremioTitle(): void {
        const job = root.stremioJob;
        if (!job || job.stage !== "meta")
            return;
        const title = StremioService.title;
        if (!title || String(title.id ?? "") !== String(job.card?.id ?? ""))
            return;
        const isSeries = String(title.type ?? "") === "series";
        const videos = Array.from(title.videos ?? []);
        if (isSeries && videos.length === 0)
            return; // metadata still arriving
        const name = String(title.name ?? job.query);

        if (job.mode === "open") {
            job.stage = "done";
            GlobalStates.openMediatorApp("streaming", null);
            root.finishStremio(true, "Opened " + root.short(name, 60), { title: title, online: true, provider: "stremio" });
            return;
        }

        if (job.mode === "info") {
            const seasons = Array.from(new Set(videos.map(v => Number(v.season ?? 0)).filter(n => n > 0))).sort((a, b) => a - b);
            // One short line each: the model is given a capped result, and a whole series
            // with ids and artwork was cut off before the first episode name.
            const list = videos.filter(v => job.season <= 0 || Number(v.season ?? 0) === job.season)
                .map(v => "S" + Number(v.season ?? 0) + "E" + Number(v.episode ?? 0) + " " + String(v.title ?? "")
                    + (job.season > 0 && v.released ? " (" + String(v.released).slice(0, 10) + ")" : ""));
            const count = isSeries ? list.length : 1;
            const summary = name + ": " + (isSeries
                ? count + " episodes" + (seasons.length > 0 ? " in " + seasons.length + (seasons.length === 1 ? " season" : " seasons") : "")
                : "movie");
            job.stage = "done";
            root.finishStremio(true, summary, { name: name, provider: "stremio", seasons: seasons, episodes: isSeries ? list : [] });
            return;
        }

        if (job.mode === "download") {
            job.stage = "done";
            if (!isSeries) {
                StremioService.downloadBest(String(title.id ?? ""));
                root.finishStremio(true, "Downloading " + root.short(name, 50),
                    { title: title, online: true, provider: "stremio", download: true });
                return;
            }
            if (job.episode > 0) {
                const pick = videos.find(v => Number(v.episode ?? 0) === job.episode
                    && (job.season <= 0 || Number(v.season ?? 0) === job.season));
                if (!pick) {
                    root.finishStremio(false, "Stremio has no episode " + job.episode
                        + (job.season > 0 ? " in season " + job.season : "") + " of " + name, null);
                    return;
                }
                StremioService.downloadBest(String(pick.id ?? ""));
                root.finishStremio(true, "Downloading " + root.short(name, 40)
                    + " S" + root.two(Number(pick.season ?? 0)) + "E" + root.two(Number(pick.episode ?? 0)),
                    { title: title, videoId: pick.id, online: true, provider: "stremio", download: true });
                return;
            }
            if (job.season > 0) {
                if (!videos.some(v => Number(v.season ?? 0) === job.season)) {
                    root.finishStremio(false, "Stremio has no season " + job.season + " of " + name, null);
                    return;
                }
                StremioService.downloadSeason(job.season);
                root.finishStremio(true, "Downloading season " + job.season + " of " + root.short(name, 40),
                    { title: title, season: job.season, online: true, provider: "stremio", download: true });
                return;
            }
            root.finishStremio(false, "Which episode or season of " + root.short(name, 40) + "?", null);
            return;
        }

        job.stage = "done";
        let videoId = String(title.id ?? "");
        let label = name;
        if (isSeries) {
            let pick = null;
            if (job.episode > 0)
                pick = videos.find(v => Number(v.episode ?? 0) === job.episode
                    && (job.season <= 0 || Number(v.season ?? 0) === job.season));
            else if (job.season > 0)
                pick = videos.find(v => Number(v.season ?? 0) === job.season);
            else
                pick = videos[0];
            if (!pick) {
                root.finishStremio(false, "Stremio has no "
                    + (job.episode > 0 ? "episode " + job.episode : "episodes")
                    + (job.season > 0 ? " in season " + job.season : "") + " of " + name, null);
                return;
            }
            videoId = String(pick.id ?? "");
            label += " S" + root.two(Number(pick.season ?? 0)) + "E" + root.two(Number(pick.episode ?? 0));
        }
        if (StremioService.starting) {
            root.finishStremio(false, "Mediator is already starting something", null);
            return;
        }
        StremioService.playEpisode(videoId);
        if (!StremioService.starting && !StremioService.busy) {
            root.finishStremio(false, "Mediator could not start " + root.short(label, 60), null);
            return;
        }
        // A switch the player refuses is reported at once, before there is anything to watch.
        const refusal = String(MediatorService.streamError ?? "");
        if (refusal.length > 0) {
            root.finishStremio(false, "Mediator could not start " + root.short(label, 60) + ": " + root.short(refusal, 160), null);
            return;
        }
        root.watchPlayback(root.short(label, 60));
        root.finishStremio(true, "Streaming " + root.short(label, 60), { title: title, videoId: videoId, online: true, provider: "stremio" });
    }

    function finishStremio(ok, note, data): void {
        const job = root.stremioJob;
        root.stremioJob = null;
        stremioWait.stop();
        stremioPoll.stop();
        root.setNote(note);
        console.log("[voice] stremio", ok ? "ok" : "refused", note);
        root.callDone(job?.done, { ok: ok, note: note, data: data ?? null });
    }

    property Connections stremioWatch: Connections {
        target: StremioService
        function onResultsChanged() { Qt.callLater(root.handleStremioResults) }
        function onNoticeChanged() { Qt.callLater(root.handleStremioResults) }
        function onTitleChanged() { Qt.callLater(root.handleStremioTitle) }
    }

    Timer {
        id: stremioWait
        interval: 60000
        onTriggered: {
            if (root.stremioJob !== null)
                root.finishStremio(false, "The streaming search timed out", null);
        }
    }
    Timer {
        id: stremioPoll
        interval: 800
        repeat: true
        onTriggered: {
            root.handleStremioResults();
            root.handleStremioTitle();
        }
    }

    property var pendingMediator: null
    property Connections mediatorWatchConn: Connections {
        target: MediatorService
        function onTitlesChanged() { root.drainPendingMediator() }
        function onLoadedChanged() { root.drainPendingMediator() }
    }
    Timer {
        id: mediatorWait
        interval: 12000
        onTriggered: root.failPendingMediator()
    }
    function failPendingMediator(): void {
        const pending = root.pendingMediator;
        if (pending === null)
            return;
        root.pendingMediator = null;
        const result = { ok: false, note: "Could not read the Mediator library" };
        root.setNote(result.note);
        root.callDone(pending.done ?? null, result);
    }
    function drainPendingMediator(): void {
        const pending = root.pendingMediator;
        if (pending === null)
            return;
        root.pendingMediator = null;
        mediatorWait.stop();
        const result = pending.action === "stream"
            ? root.mediatorStream(String(pending.text ?? ""), pending.done ?? null, String(pending.provider ?? "auto"))
            : pending.action === "download"
            ? root.mediatorDownloadText(String(pending.text ?? ""), pending.done ?? null, String(pending.provider ?? "auto"))
            : root.mediatorWatch(String(pending.text ?? ""));
        root.setNote(result.note);
    }

    /** What was watched last and what comes next, for the orb's context. */
    function mediatorLine(): string {
        const recent = Array.from(MediatorService.recent ?? []).filter(item => item && String(item.name ?? "").length > 0);
        const title = recent[0] ?? null;
        if (title === null)
            return "";
        const next = title.next ?? {};
        const code = String(next.code ?? "");
        const where = Number(next.position ?? 0) > 0 ? ", resume" : "";
        return "watching: " + root.short(title.name, 50) + (code.length > 0 ? " " + code : "") + where;
    }

    // ── Phone ────────────────────────────────────────────────────────────────
    readonly property bool phoneLive: IiLinkService.phoneConnected

    function phone(action, arg = ""): var {
        const what = String(action ?? "").toLowerCase();
        if (what === "status" || what === "battery" || what === "")
            return { ok: root.phoneLive, note: root.phoneLine() || "No phone is connected." };
        if (!root.phoneLive)
            return { ok: false, note: "No phone is connected" };
        if (what === "mirror" || what === "screen") {
            GlobalStates.openPhoneMirror();
            return { ok: true, note: "Showing the phone screen" };
        }
        if (what === "camera") {
            root.call("phoneCamera", "toggle");
            return { ok: true, note: "Toggled the phone camera" };
        }
        if (what === "ring" || what === "find" || what === "ping") {
            root.call("iiLink", "ping", String(arg ?? "").trim() || "Your PC is looking for you.");
            return { ok: true, note: "Sent a ping to the phone" };
        }
        if (what === "contacts") {
            GlobalStates.policiesRequestTabIcon = "smartphone";
            GlobalStates.openLeftSidebar();
            PhoneContactsService.setSearchQuery(String(arg ?? "").trim());
            return { ok: true, note: "Opened contacts" + (String(arg ?? "").length > 0 ? " for " + root.short(arg, 40) : "") };
        }
        if (what === "answer" || what === "pickup") {
            if (!PhoneCallService.active)
                return { ok: false, note: "No call is ringing" };
            PhoneCallService.answer();
            return { ok: true, note: "Answering" };
        }
        if (what === "decline" || what === "hangup" || what === "hang up") {
            if (!PhoneCallService.active)
                return { ok: false, note: "No call is active" };
            PhoneCallService.decline();
            return { ok: true, note: "Ended the call" };
        }
        return { ok: false, note: "unknown phone action " + root.short(what, 20) };
    }

    function phoneLine(): string {
        if (!root.phoneLive)
            return "";
        const peer = IiLinkService.primaryPeer;
        const status = IiLinkService.phoneStatus;
        const bits = [];
        bits.push(String(peer?.name ?? "phone"));
        if (status?.battery) {
            bits.push(Number(status.battery.level ?? -1) + "%");
            if (status.battery.charging === true)
                bits.push("charging");
        }
        const net = String(status?.net?.type ?? "");
        if (net.length > 0)
            bits.push(net);
        if (PhoneCallService.active)
            bits.push("call " + String(PhoneCallService.callState ?? "active"));
        return "phone: " + bits.join(", ");
    }

    // ── Browser ──────────────────────────────────────────────────────────────
    function looksLikeUrl(text): bool {
        const value = String(text ?? "").trim();
        if (/^https?:\/\//i.test(value))
            return true;
        return /^[\w-]+(\.[\w-]+)+(\/\S*)?$/.test(value) && value.indexOf(" ") < 0;
    }

    function urlFor(text): string {
        const value = String(text ?? "").trim();
        if (/^https?:\/\//i.test(value))
            return value;
        if (/^[\w-]+(\.[\w-]+)+(\/\S*)?$/.test(value) && value.indexOf(" ") < 0)
            return "https://" + value;
        return "";
    }

    function searchUrl(query): string {
        const base = String(Config.options?.search?.engineBaseUrl ?? "https://www.google.com/search?q=");
        return base + encodeURIComponent(String(query ?? "").trim());
    }

    /**
     * `open <url|query>`: a URL (or a bare domain) opens as it is, anything else is a
     * web search. `search <query>` always searches. No argument opens the browser on
     * the search engine's home.
     */
    function browser(mode, target = ""): var {
        const what = String(mode ?? "").toLowerCase();
        const text = String(target ?? "").trim();
        if (what === "search") {
            if (text.length === 0)
                return { ok: false, note: "Search the web for what?" };
            Qt.openUrlExternally(root.searchUrl(text));
            return { ok: true, note: "Searching the web for " + root.short(text, 50) };
        }
        const url = root.urlFor(text);
        if (url.length > 0) {
            Qt.openUrlExternally(url);
            return { ok: true, note: "Opened " + root.short(url, 60) };
        }
        if (text.length > 0) {
            Qt.openUrlExternally(root.searchUrl(text));
            return { ok: true, note: "Searching the web for " + root.short(text, 50) };
        }
        Qt.openUrlExternally("https://www.google.com");
        return { ok: true, note: "Opened the browser" };
    }

    // ── Modes ────────────────────────────────────────────────────────────────
    /** Start a mode by name, or stop the active one with "off". */
    function mode(name): var {
        const want = String(name ?? "").toLowerCase().replace(/\s+mode$/, "").trim();
        if (want === "off" || want === "stop" || want === "none") {
            if (!Modes.active)
                return { ok: false, note: "No mode is running" };
            Modes.deactivate();
            return { ok: true, note: "Stopped the mode" };
        }
        const list = Array.from(Modes.modes ?? []);
        const hit = list.find(m => String(m.id ?? "").toLowerCase() === want)
            ?? list.find(m => String(m.name ?? m.label ?? "").toLowerCase() === want)
            ?? list.find(m => String(m.name ?? m.label ?? "").toLowerCase().includes(want));
        if (!hit || want.length === 0)
            return { ok: false, note: "No mode called " + root.short(want, 30) };
        Modes.activate(String(hit.id ?? ""));
        return { ok: true, note: "Started " + String(hit.name ?? hit.label ?? hit.id) };
    }

    // ── Notes ────────────────────────────────────────────────────────────────
    function note(text): var {
        const value = String(text ?? "").trim();
        if (value.length === 0)
            return { ok: false, note: "Nothing to write down" };
        root.call("notes", "capture", value);
        return { ok: true, note: "Saved a note" };
    }

    // ── Context ──────────────────────────────────────────────────────────────
    function nextEventLine(): string {
        const result = Ai.timeIntegration.nextCalendarEvent();
        if (!result?.available || !result.event)
            return "";
        const start = new Date(String(result.event.start).replace(" ", "T"));
        const when = isNaN(start.getTime()) ? String(result.event.start ?? "")
            : Qt.formatDateTime(start, "ddd HH:mm");
        const minutes = isNaN(start.getTime()) ? -1 : Math.round((start.getTime() - Date.now()) / 60000);
        const soon = minutes >= 0 && minutes <= 90 ? " (in " + minutes + " min)" : "";
        return "next event: " + (result.event.state === "inProgress" ? "now: " : "") + (result.event.title || "untitled")
            + " " + when + soon;
    }

    function booksLine(): string {
        const started = Array.from(BooksService.books ?? [])
            .filter(book => book.page !== null && book.page !== undefined && BooksService.pagesFor(book) > 0)
            .sort((a, b) => Number(b.lastRead ?? 0) - Number(a.lastRead ?? 0));
        const book = started[0];
        if (!book)
            return "";
        const percent = Math.round(BooksService.progressFor(book) * 100);
        return "reading: " + root.short(book.title, 50) + ", " + percent + "%";
    }

    function openAppsLine(): string {
        const open = [];
        if (GlobalStates.musicOpen) open.push("music");
        if (GlobalStates.fileManagerOpen) open.push("files");
        if (GlobalStates.cameraOpen) open.push("camera");
        if (GlobalStates.booksOpen) open.push("books");
        if (GlobalStates.mediatorAppOpen) open.push("mediator");
        if (GlobalStates.notesOpen) open.push("notes");
        return open.length > 0 ? "shell apps open: " + open.join(", ") : "";
    }

    /** Short lines about the apps and devices, for the orb's per-turn context. */
    function context(): string {
        return [root.openAppsLine(), root.booksLine(), root.mediatorLine(), root.phoneLine(), root.nextEventLine()]
            .filter(line => String(line ?? "").length > 0).join("\n");
    }

    // ── Small helpers ────────────────────────────────────────────────────────
    function two(n): string {
        return (Number(n) < 10 ? "0" : "") + String(Number(n));
    }
    function short(text, limit = 30): string {
        const value = String(text ?? "").replace(/\s+/g, " ").trim();
        return value.length > limit ? value.slice(0, limit - 1) + "…" : value;
    }
}
