pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

import qs
import qs.services
import qs.modules.common

/**
 * Anime in the Streaming tab, shaped like the movies side: browse or search a catalog
 * (AniList), open a title page, and play an episode. The provider show and its episodes
 * are matched automatically from the catalog title, with the other candidates one click
 * away if the match is wrong.
 */
Singleton {
    id: root


    property string view: "home"          // "home" | "title"
    property string mode: "trending"
    property string query: ""
    property var filters: root._noFilters()
    property int page: 1
    property bool moreAvailable: false
    property bool listBusy: false
    property bool loadingMore: false
    property var items: []
    property string error: ""
    property var title: null
    property string watchLaterKey: ""
    readonly property var watchLaterMetadata: root.watchLaterKey === "" ? null
        : MediatorService.watchLater.find(item => item.key === root.watchLaterKey)?.metadata ?? null
    onWatchLaterMetadataChanged: {
        if (root.watchLaterMetadata && root.view === "title")
            root.title = Object.assign({}, root.watchLaterMetadata, { search: root.title?.search || root.watchLaterMetadata.search });
    }
    property var chosen: null             // the provider show playing this title
    property bool matching: false
    property bool starting: false
    readonly property bool busy: root.listBusy || mediaProc.running
    readonly property var candidates: Array.isArray(MediatorService.providerSearchResults)
        ? MediatorService.providerSearchResults : []
    readonly property var episodes: root.chosen?.id && root.chosen.id === MediatorService.providerEpisodesTitle?.id
        && Array.isArray(MediatorService.providerEpisodes)
        ? MediatorService.providerEpisodes : []
    readonly property bool episodesBusy: MediatorService.providerEpisodesBusy
    readonly property string episodesError: root.chosen?.id === MediatorService.providerEpisodesTitle?.id
        ? String(MediatorService.providerEpisodesError ?? "") : ""

    property string _tried: ""
    property string pendingMatch: ""
    property var pendingEpisodes: null

    onItemsChanged: MediatorService.warmImages(root.items.map(i => i.poster))
    onTitleChanged: MediatorService.warmImages([root.title?.poster, root.title?.banner])

    function _run(proc, args): void {
        proc.running = false;
        proc.command = [MediatorService.binary, "anime-browse"].concat(args);
        proc.running = true;
    }

    // ── Categories and filters ─────────────────────────────────────────────
    readonly property var categories: [
        { mode: "trending", label: Translation.tr("Trending"), heading: Translation.tr("Trending anime") },
        { mode: "season", label: Translation.tr("This season"), heading: Translation.tr("This season") },
        { mode: "next", label: Translation.tr("Next season"), heading: Translation.tr("Next season") },
        { mode: "last", label: Translation.tr("Last season"), heading: Translation.tr("Last season") },
        { mode: "airing", label: Translation.tr("Airing now"), heading: Translation.tr("Airing now") },
        { mode: "popular", label: Translation.tr("Popular"), heading: Translation.tr("Most popular") },
        { mode: "top", label: Translation.tr("Top rated"), heading: Translation.tr("Top rated") },
        { mode: "favourites", label: Translation.tr("Most favourited"), heading: Translation.tr("Most favourited") },
        { mode: "gems", label: Translation.tr("Hidden gems"), heading: Translation.tr("Hidden gems") },
        { mode: "new", label: Translation.tr("New releases"), heading: Translation.tr("New releases") },
        { mode: "upcoming", label: Translation.tr("Upcoming"), heading: Translation.tr("Upcoming") },
        { mode: "movies", label: Translation.tr("Movies"), heading: Translation.tr("Anime movies") },
        { mode: "donghua", label: Translation.tr("Donghua"), heading: Translation.tr("Chinese animation") }
    ]
    // Values are AniList's own names. Picking several narrows: a title must have them all.
    readonly property var genreOptions: ["Action", "Adventure", "Comedy", "Drama", "Fantasy", "Romance",
        "Sci-Fi", "Slice of Life", "Supernatural", "Mystery", "Psychological", "Thriller", "Horror",
        "Sports", "Music", "Mecha", "Mahou Shoujo", "Ecchi"]
    readonly property var tagOptions: ["Isekai", "Shounen", "Seinen", "Shoujo", "Josei", "School",
        "Magic", "Super Power", "Martial Arts", "Dungeon", "Reincarnation", "Revenge", "Survival",
        "Time Manipulation", "Historical", "Samurai", "Military", "Post-Apocalyptic", "Cyberpunk",
        "Space", "Vampire", "Demons", "Mythology", "Detective", "Video Games", "Idol",
        "Coming of Age", "Found Family", "Female Protagonist", "Anti-Hero", "Parody", "Tragedy",
        "Gore", "Work", "Iyashikei", "Cute Girls Doing Cute Things"]

    function _options(first, pairs): var {
        return [{ "v": "", "t": first }].concat(pairs.map(p => ({ "v": p[0], "t": p[1] })));
    }

    function _years(): var {
        const out = [];
        const now = new Date().getFullYear();
        for (let y = now + 1; y >= 2020; y--)
            out.push([String(y), String(y)]);
        return out.concat([["2010s", "2010–2019"], ["2000s", "2000–2009"], ["1990s", "1990–1999"],
            ["1980s", "1980–1989"], ["older", Translation.tr("Before 1980")]]);
    }

    readonly property var filterFields: [
        { key: "sort", label: Translation.tr("Sort by"), options: root._options(Translation.tr("Category order"), [
            ["TRENDING_DESC", Translation.tr("Trending")], ["POPULARITY_DESC", Translation.tr("Popularity")],
            ["SCORE_DESC", Translation.tr("Score")], ["FAVOURITES_DESC", Translation.tr("Favourites")],
            ["START_DATE_DESC", Translation.tr("Newest first")], ["START_DATE", Translation.tr("Oldest first")],
            ["TITLE_ROMAJI", Translation.tr("Title")]]) },
        { key: "format", label: Translation.tr("Format"), options: root._options(Translation.tr("Any format"), [
            ["TV", Translation.tr("TV series")], ["MOVIE", Translation.tr("Movie")], ["TV_SHORT", Translation.tr("TV short")],
            ["ONA", "ONA"], ["OVA", "OVA"], ["SPECIAL", Translation.tr("Special")]]) },
        { key: "status", label: Translation.tr("Status"), options: root._options(Translation.tr("Any status"), [
            ["RELEASING", Translation.tr("Airing")], ["FINISHED", Translation.tr("Finished")],
            ["NOT_YET_RELEASED", Translation.tr("Not yet aired")], ["HIATUS", Translation.tr("On hiatus")],
            ["CANCELLED", Translation.tr("Cancelled")]]) },
        { key: "season", label: Translation.tr("Season"), options: root._options(Translation.tr("Any season"), [
            ["WINTER", Translation.tr("Winter")], ["SPRING", Translation.tr("Spring")],
            ["SUMMER", Translation.tr("Summer")], ["FALL", Translation.tr("Fall")]]) },
        { key: "year", label: Translation.tr("Year"), options: root._options(Translation.tr("Any year"), root._years()) },
        { key: "length", label: Translation.tr("Episodes"), options: root._options(Translation.tr("Any length"), [
            ["short", Translation.tr("Up to 13")], ["cour", "11–26"], ["long", "27–100"], ["epic", Translation.tr("Over 100")]]) },
        { key: "minScore", label: Translation.tr("Score"), options: root._options(Translation.tr("Any score"), [
            ["60", "6.0+"], ["70", "7.0+"], ["75", "7.5+"], ["80", "8.0+"], ["85", "8.5+"]]) },
        { key: "source", label: Translation.tr("Adapted from"), options: root._options(Translation.tr("Any source"), [
            ["MANGA", Translation.tr("Manga")], ["LIGHT_NOVEL", Translation.tr("Light novel")],
            ["ORIGINAL", Translation.tr("Original")], ["VISUAL_NOVEL", Translation.tr("Visual novel")],
            ["VIDEO_GAME", Translation.tr("Video game")], ["WEB_NOVEL", Translation.tr("Web novel")],
            ["NOVEL", Translation.tr("Novel")]]) },
        { key: "country", label: Translation.tr("Made in"), options: root._options(Translation.tr("Any country"), [
            ["JP", Translation.tr("Japan")], ["CN", Translation.tr("China")], ["KR", Translation.tr("South Korea")],
            ["TW", Translation.tr("Taiwan")]]) }
    ]

    function _noFilters(): var {
        return { "genres": [], "tags": [], "sort": "", "format": "", "status": "", "season": "", "year": "",
            "length": "", "minScore": "", "source": "", "country": "" };
    }

    /// How many of the drop-down filters are set (genres and themes show on their own chips)
    readonly property int fieldCount: root.filterFields.filter(f => String(root.filters[f.key] ?? "") !== "").length
    readonly property bool filtered: root.fieldCount > 0 || root.filters.genres.length > 0 || root.filters.tags.length > 0

    readonly property string heading: {
        const base = root.mode === "search" ? Translation.tr("Results for “%1”").arg(root.query)
            : root.categories.find(c => c.mode === root.mode)?.heading ?? "Anime";
        const picked = root.filters.genres.concat(root.filters.tags);
        for (const field of root.filterFields) {
            const value = String(root.filters[field.key] ?? "");
            if (value !== "")
                picked.push(field.options.find(o => o.v === value)?.t ?? value);
        }
        return [base].concat(picked).join(" · ");
    }

    function setFilter(key, value): void {
        if (String(root.filters[key] ?? "") === value)
            return;
        root.filters = Object.assign({}, root.filters, { [key]: value });
        root._reload();
    }

    /// A genre or theme chip: on, or off again
    function toggleFilter(key, value): void {
        const list = root.filters[key];
        root.filters = Object.assign({}, root.filters,
            { [key]: list.includes(value) ? list.filter(v => v !== value) : list.concat([value]) });
        root._reload();
    }

    function clearFilters(): void {
        if (!root.filtered)
            return;
        root.filters = root._noFilters();
        root._reload();
    }

    function load(mode): void {
        root.mode = mode;
        root._reload();
    }

    function _reload(): void {
        root.view = "home";
        root.error = "";
        root.items = [];
        root.page = 1;
        root.moreAvailable = false;
        root.loadingMore = false;
        root._fetch(1);
    }

    function loadMore(): void {
        if (root.listBusy || !root.moreAvailable)
            return;
        root.loadingMore = true;
        root.error = "";
        root._fetch(root.page + 1);
    }

    property var _pending: null

    // One process per request: a slow answer to an earlier choice can never land on a later one
    function _fetch(page): void {
        if (root._pending)
            root._pending.running = false;
        const chosen = Object.assign({}, root.filters, { "minScore": Number(root.filters.minScore || 0) });
        const command = [MediatorService.binary, "anime-browse", "--filters=" + JSON.stringify(chosen),
            "--page=" + page, "--", root.mode].concat(root.mode === "search" ? [root.query] : []);
        root.listBusy = true;
        root._pending = listRequest.createObject(root, { "command": command, "page": page });
        root._pending.running = true;
    }

    function _received(page, text): void {
        root.listBusy = false;
        root.loadingMore = false;
        let r = null;
        try {
            r = JSON.parse(String(text ?? "").trim());
        } catch (e) {}
        if (!Array.isArray(r)) {
            root.error = String(r?.error ?? Translation.tr("Could not load anime."));
            return;
        }
        const have = new Set(page > 1 ? root.items.map(i => i.id) : []);
        root.items = (page > 1 ? root.items : []).concat(r.filter(i => !have.has(i.id)));
        root.page = page;
        root.moreAvailable = r.length >= 30;
        root.error = root.items.length > 0 ? ""
            : root.filtered ? Translation.tr("Nothing matches these filters.") : Translation.tr("Nothing found.");
    }

    function search(query): void {
        const text = String(query ?? "").trim();
        if (text === "")
            return;
        root.query = text;
        root.load("search");
    }

    function openTitle(card, saved = null): void {
        root.watchLaterKey = saved?.key ?? "";
        root.title = saved?.metadata ? Object.assign({}, saved.metadata, { search: card.search || saved.metadata.search }) : card;
        root.view = "title";
        root.chosen = null;
        root.error = "";
        root._tried = "";
        root.pendingMatch = "";
        root.pendingEpisodes = null;
        MediatorService.clearProviderSearch();
        if (saved)
            MediatorService.cacheWatchLaterMetadata(saved);
        else if (!card.description && Number(card.id) > 0)
            root._run(mediaProc, ["media", String(card.id)]);
        root._match(String(card.search || card.title));
    }

    // From the AniList queue: only a title and ids are known, so fetch the rest
    function openQueued(query, anilistId, season, total): void {
        root.openTitle({ "id": anilistId, "title": query, "search": query, "poster": "",
            "format": season === 0 ? "MOVIE" : "TV", "season": season, "episodes": total, "year": "", "rating": "" });
    }

    function back(): void {
        root.view = "home";
        root.error = "";
        root.pendingMatch = "";
        root.pendingEpisodes = null;
        root.matching = false;
    }

    function _norm(s): string {
        return String(s ?? "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
    }

    function _best(results, card): var {
        const wanted = [root._norm(card.search), root._norm(card.title)].filter(x => x);
        let best = null;
        let bestScore = -1;
        for (const r of results) {
            const t = root._norm(r.title);
            let score = 0;
            for (const w of wanted) {
                if (t === w)
                    score = Math.max(score, 100);
                else if (t.startsWith(w) || w.startsWith(t))
                    score = Math.max(score, 60 - Math.abs(t.length - w.length));
                else if (t.includes(w) || w.includes(t))
                    score = Math.max(score, 30 - Math.abs(t.length - w.length));
            }
            if (score > bestScore) {
                bestScore = score;
                best = r;
            }
        }
        return best ?? (results.length > 0 ? results[0] : null);
    }

    function _match(query): void {
        root.matching = true;
        root._tried = query;
        if (MediatorService.providerSearchBusy)
            root.pendingMatch = query;
        else
            MediatorService.searchProvider(query);
    }

    function _settle(): void {
        if (MediatorService.providerSearchBusy || !root.matching || root.view !== "title")
            return;
        if (root.pendingMatch !== "") {
            const query = root.pendingMatch;
            root.pendingMatch = "";
            root._match(query);
            return;
        }
        const results = MediatorService.providerSearchResults ?? [];
        if (results.length === 0) {
            // The catalog's other name sometimes matches where the first does not
            const alt = String(root.title?.title ?? "");
            if (alt !== "" && alt !== root._tried) {
                root._match(alt);
                return;
            }
            root.matching = false;
            return;
        }
        root.matching = false;
        root.choose(root._best(results, root.title));
    }

    function choose(show): void {
        root.chosen = show;
        if (MediatorService.providerEpisodesBusy)
            root.pendingEpisodes = show;
        else
            MediatorService.loadProviderEpisodes(show);
    }

    readonly property var episodeHistory: {
        const show = String(root.chosen?.id ?? "");
        const byId = new Map();
        const history = MediatorService.streamHistory;
        for (const state of Array.isArray(history) ? history : []) {
            if (state?.show_id === show && !byId.has(state.episode_id))
                byId.set(state.episode_id, state);
        }
        return byId;
    }

    function episodeState(episodeId): var {
        return root.episodeHistory.get(episodeId) ?? null;
    }

    function resumeEntry(): var {
        const show = String(root.chosen?.id ?? "");
        const list = MediatorService.streamShows(MediatorService.streamHistory, h => h.show_id === show);
        return list.length > 0 ? list[0] : null;
    }

    function play(episode): void {
        if (root.starting || !root.chosen || !episode?.id)
            return;
        root.starting = true;
        startGuard.restart();
        const card = root.title;
        MediatorService.playProviderEpisode(String(root.chosen.id), String(episode.id),
            String(root.chosen.title ?? card.title), false, "best",
            String(root.chosen.poster ?? card.poster ?? ""), true, Number(card.id ?? 0),
            card.format === "MOVIE" ? 0 : Math.max(1, Number(card.season ?? 1)), Number(card.episodes ?? 0));
    }

    // ── Downloads (through the Downloads app) ──────────────────────────────
    property var downloads: ({})          // episode id → { state, percent, error }
    property bool batchActive: false
    property string downloadNotice: ""
    readonly property int pad: root.episodes.length > 99 ? 3 : 2
    readonly property string fileTitle: String(root.title?.title ?? root.chosen?.title ?? "")

    function downloadState(episodeId): var {
        return root.downloads[String(episodeId)] ?? null;
    }

    function _episodeList(list): var {
        return list.map(e => ({ "id": String(e.id), "number": String(e.number) }));
    }

    function _request(list): string {
        return JSON.stringify({ "show": String(root.chosen?.id ?? ""), "title": root.fileTitle, "pad": root.pad,
            "dub": false, "quality": "best",
            "height": Number(Config.options.mediator.animeDownloadQuality ?? 1080), "episodes": root._episodeList(list) });
    }

    function refreshDownloads(): void {
        if (!root.chosen || statusProc.running || root.episodes.length === 0)
            return;
        statusProc.command = [MediatorService.binary, "download", "anime-status", root._request(root.episodes)];
        statusProc.running = true;
    }

    function downloadEpisode(episode): void {
        if (!root.chosen || downloadProc.running)
            return;
        root.downloadNotice = Translation.tr("Downloading episode %1 — follow it in Downloads.").arg(episode.number);
        downloadProc.command = [MediatorService.binary, "download", "anime-episode", root._request([episode])];
        downloadProc.running = true;
    }

    // Everything not yet watched or on disk (the helper skips what is already saved)
    function downloadSeason(remainingOnly): void {
        if (!root.chosen || downloadProc.running)
            return;
        const list = root.episodes.filter(e => !remainingOnly || !(root.episodeState(String(e.id))?.watched));
        if (list.length === 0)
            return;
        root.downloadNotice = Translation.tr("Queued %1 episodes — two download at a time, follow them in Downloads.").arg(list.length);
        downloadProc.command = [MediatorService.binary, "download", "anime-season", root._request(list)];
        downloadProc.running = true;
    }

    // Exactly these episodes (the library's missing ones), whatever is watched
    function downloadEpisodes(list): void {
        if (!root.chosen || downloadProc.running || list.length === 0)
            return;
        root.downloadNotice = Translation.tr("Queued %1 episodes — two download at a time, follow them in Downloads.").arg(list.length);
        downloadProc.command = [MediatorService.binary, "download", "anime-season", root._request(list)];
        downloadProc.running = true;
    }

    function cancelDownloads(): void {
        if (!root.chosen)
            return;
        cancelProc.command = [MediatorService.binary, "download", "anime-cancel", String(root.chosen.id)];
        cancelProc.running = true;
    }

    Timer {
        interval: 4000
        repeat: true
        running: root.view === "title" && root.chosen !== null
        onTriggered: root.refreshDownloads()
    }

    onEpisodesChanged: if (root.view === "title") root.refreshDownloads()
    onChosenChanged: {
        root.downloads = ({});
        root.batchActive = false;
    }

    Process {
        id: statusProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                try {
                    const r = JSON.parse(String(text ?? "").trim());
                    if (r?.ok) {
                        root.downloads = r.episodes;
                        root.batchActive = r.batch === true;
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: downloadProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.refreshDownloads()
        }
    }

    Process {
        id: cancelProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                root.downloadNotice = Translation.tr("Cancelled the queued downloads.");
                root.refreshDownloads();
            }
        }
    }

    Timer {
        id: startGuard
        interval: 6000
        onTriggered: root.starting = false
    }

    Connections {
        target: MediatorService
        function onProviderSearchBusyChanged() {
            // The reply handler clears busy before it stores the results, so settle afterwards
            if (!MediatorService.providerSearchBusy)
                Qt.callLater(root._settle);
        }
        function onProviderEpisodesBusyChanged() {
            if (!MediatorService.providerEpisodesBusy && root.pendingEpisodes)
                Qt.callLater(() => {
                    if (!MediatorService.providerEpisodesBusy && root.pendingEpisodes && root.view === "title") {
                        const show = root.pendingEpisodes;
                        root.pendingEpisodes = null;
                        root.choose(show);
                    }
                });
        }
        function onProviderStreamStarted() {
            root.starting = false;
        }
        function onStreamErrorChanged() {
            if (MediatorService.streamError !== "")
                root.starting = false;
        }
    }

    Component {
        id: listRequest

        Process {
            id: request
            property int page: 1
            stdout: StdioCollector {
                id: output
                waitForEnd: true
                onStreamFinished: {
                    if (root._pending !== request)
                        return;
                    root._pending = null;
                    root._received(request.page, output.text);
                    request.destroy(1000);
                }
            }
            onRunningChanged: if (!running && root._pending !== request) request.destroy(1000)
        }
    }

    Process {
        id: mediaProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                try {
                    const r = JSON.parse(String(text ?? "").trim());
                    if (root.watchLaterKey === "" && Array.isArray(r) && r.length > 0 && root.title
                            && Number(r[0].id) === Number(root.title.id))
                        root.title = Object.assign({}, root.title, r[0], { "search": root.title.search || r[0].search });
                } catch (e) {}
            }
        }
    }
}
