pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common

/**
 * Games state: the library from the helper, filters, the page on screen, running games,
 * install jobs and the app's settings (`${Directories.appsState}/gamecenter.json`, also read by
 * the helper and the launcher, so keys match gc_common.DEFAULT_SETTINGS).
 */
Item {
    id: store

    readonly property alias backend: backend
    GcBackend {
        id: backend
        onReadyChanged: if (backend.ready) store.reload()
        onUnsolicited: msg => {
            if (msg.event === "pad")
                store.padEvent(msg);
            else if (msg.event === "compat")
                store.compat = Object.assign({}, store.compat, msg.games ?? {});
        }
    }

    // ───────────────────────── library ─────────────────────────
    property var games: []
    property var byId: ({})
    /// gameId -> {protondb: {tier, score, total, confidence, trending}, native, deck, anticheat}.
    /// Kept apart from `games` so a rating arriving does not rebuild the grid.
    property var compat: ({})
    property int artRev: 0
    property bool loading: false
    property bool loadedOnce: false
    property var steamInfo: ({})
    property var stores: ({})

    // ───────────────────────── view state ─────────────────────────
    /// library | game | stores | tools | settings
    property string page: "library"
    /// all | favourites | recent | installed | steam | windows | epic | gog | amazon | emulator | native
    property string filter: "all"
    property string search: ""
    /// recent | az | playtime | added
    property string sort: "recent"
    property bool installedOnly: false
    property string selectedId: ""
    readonly property var selected: store.byId[store.selectedId] ?? null
    property bool couch: false

    // ───────────────────────── live state ─────────────────────────
    /// gameId -> start time (s)
    property var running: ({})
    /// gameId -> {stage, percent}: what a launched game is still waiting for
    property var stages: ({})
    /// gameId -> {rid, percent, text, kind}
    property var jobs: ({})
    property var pads: []

    signal toast(string text, string icon, string actionText, var action)
    signal padButton(string button)
    signal artPickRequested(string gameId, string kind)
    /// A Windows program that is not in the library was opened with Games
    signal addFileRequested(string path)
    /// A game started from here is up: the window is no longer wanted
    signal closeRequested

    /// The game this window started and closes for, and whether its run has been seen
    property string _closeFor: ""
    property bool _closeSeen: false
    readonly property int _closeGrace: 3 // seconds it has to stay up, so an instant crash is shown here

    function _closeCheck(games: var, errors: var): void {
        const gid = store._closeFor;
        if (!gid)
            return;
        const run = games.find(x => x.id === gid);
        if (errors.some(e => e.id === gid) || (!run && store._closeSeen)) {
            store._closeFor = "";
            return;
        }
        if (!run)
            return;
        store._closeSeen = true;
        if (!run.ready || Date.now() / 1000 - run.ready < store._closeGrace)
            return;
        store._closeFor = "";
        // Couch mode is where a controller comes back to
        if (store.couch || !store.setting("closeOnLaunch"))
            return;
        // Closing ends the helper, and with it whatever it is downloading or installing
        if (backend.busy())
            store.toast(Translation.tr("Games stays open until its downloads and installs finish"), "download", "", null);
        else
            store.closeRequested();
    }

    // ───────────────────────── settings ─────────────────────────
    readonly property var defaultSettings: ({
        gamesDir: String(Directories.home).replace(/^file:\/\//, "") + "/Games",
        romDirs: [],
        defaultRunner: "auto",
        defaultProton: "",
        defaultWine: "",
        dxvk: "",
        vkd3d: "",
        nvapiDll: "none",
        esync: true,
        wined3d: false,
        nvapi: false,
        protonWayland: false,
        protonLog: false,
        playtimeNotify: true,
        closeOnLaunch: true,
        mangohudStyle: "horizontal",
        mangohudPosition: "top-left",
        mangohudHidden: false,
        mangohud: false,
        gamemode: true,
        gpu: "auto",
        gamescope: false,
        gamescopeArgs: "",
        importDesktopGames: true,
        showSteamUninstalled: true,
        couchOnStart: false,
        gridSize: 1
    })
    property var settings: store.defaultSettings
    property bool settingsLoaded: false

    function setting(key: string): var {
        const v = store.settings[key];
        return v === undefined ? store.defaultSettings[key] : v;
    }

    function setSetting(key: string, value: var): void {
        const next = Object.assign({}, store.settings);
        next[key] = value;
        store.settings = next;
        settingsFile.setText(JSON.stringify(next, null, 1));
    }

    FileView {
        id: settingsFile
        path: `${Directories.appsState}/gamecenter.json`
        blockLoading: true
        printErrors: false
        onLoaded: {
            try {
                store.settings = Object.assign({}, store.defaultSettings, JSON.parse(settingsFile.text() || "{}"));
            } catch (e) {
                store.settings = store.defaultSettings;
            }
            store.settingsLoaded = true;
        }
        onLoadFailed: store.settingsLoaded = true
    }

    // ───────────────────────── loading ─────────────────────────

    function reload(): void {
        store.loading = true;
        backend.request("library", {}, {
            done: m => {
                store.loading = false;
                store.loadedOnce = true;
                store.steamInfo = m.steam ?? {};
                store.stores = m.stores ?? {};
                store._setGames(m.games ?? []);
                if (store._pendingOpen && store.byId[store._pendingOpen]) {
                    const gid = store._pendingOpen;
                    store._pendingOpen = "";
                    store.openGame(gid, "");
                }
                if (store._pendingFile) {
                    const path = store._pendingFile;
                    store._pendingFile = "";
                    store.openFile(path);
                }
                store.pollRunning();
                store.fetchMissingArt();
                backend.request("compat", {}, { done: c => store.compat = Object.assign({}, store.compat, c.compat ?? {}) });
            },
            error: e => {
                store.loading = false;
                store.loadedOnce = true;
                store.toast(Translation.tr("Couldn't read the library: %1").arg(e), "error", "", null);
            }
        });
    }

    function _setGames(list: var): void {
        const map = {};
        for (const g of list)
            map[g.id] = g;
        store.byId = map;
        store.games = list;
        if (store.selectedId && !map[store.selectedId] && store.page === "game")
            store.page = "library";
    }

    function patchGame(gid: string, patch: var): void {
        const g = store.byId[gid];
        if (!g)
            return;
        Object.assign(g, patch);
        store.artRev++;
    }

    /// Art for missing covers: Steam's CDN, store images, then SteamGridDB when a key is set
    function fetchMissingArt(): void {
        const ids = [];
        for (const g of store.games)
            if (!g.hidden && (!g.art?.cover || !g.art?.hero))
                ids.push(g.id);
        if (ids.length === 0)
            return;
        // Installed and recent games first
        ids.sort((a, b) => (store.byId[b].installed - store.byId[a].installed) || (store.byId[b].lastPlayed - store.byId[a].lastPlayed));
        backend.request("art_fetch", { gameIds: ids, kinds: ["cover", "hero", "logo"] }, {
            progress: m => {
                if (m.gameId && m.art)
                    store.patchGame(m.gameId, { art: m.art });
            }
        });
    }

    function pollRunning(): void {
        backend.request("running", {}, {
            done: m => {
                const r = {}, stages = {};
                for (const x of m.games ?? []) {
                    r[x.id] = x.start || Math.floor(Date.now() / 1000);
                    if (x.stage)
                        stages[x.id] = { stage: x.stage, percent: x.percent ?? null };
                }
                const was = store.running;
                store.stages = stages;
                store.running = r;
                store._closeCheck(m.games ?? [], m.errors ?? []);
                // A game that stopped: refresh its playtime
                for (const k in was)
                    if (!r[k] && !k.startsWith("steam:"))
                        store.reloadSoon();
                for (const e of m.errors ?? []) {
                    const title = store.byId[e.id]?.title ?? "";
                    const text = e.quick !== undefined ? Translation.tr("%1 closed after %2 s").arg(title).arg(e.quick)
                        : Translation.tr("%1 didn't start: %2").arg(title).arg(e.error);
                    store.toast(text, "error",
                        Translation.tr("View log"), () => store.openGame(e.id, "log"));
                }
            }
        });
    }

    property Timer _reloadSoon: Timer {
        interval: 1200
        onTriggered: store.reload()
    }
    function reloadSoon(): void {
        store._reloadSoon.restart();
    }

    // ───────────────────────── filtering ─────────────────────────

    readonly property var counts: {
        const c = { all: 0, favourites: 0, recent: 0, installed: 0, steam: 0, windows: 0, epic: 0, gog: 0, amazon: 0, emulator: 0, native: 0, hidden: 0 };
        const weekAgo = Date.now() / 1000 - 14 * 86400;
        for (const g of store.games) {
            if (g.hidden) {
                c.hidden++;
                continue;
            }
            c.all++;
            if (g.favourite) c.favourites++;
            if (g.installed) c.installed++;
            if (g.lastPlayed > weekAgo) c.recent++;
            if (c[g.source] !== undefined) c[g.source]++;
        }
        return c;
    }

    // Art arrives one game at a time (artRev); tiles follow it on their own, so the list does not
    readonly property var visibleGames: {
        const q = store.search.trim().toLowerCase();
        const f = store.filter;
        const weekAgo = Date.now() / 1000 - 14 * 86400;
        let list = store.games.filter(g => {
            if (f === "hidden")
                return g.hidden;
            if (g.hidden)
                return false;
            if (store.installedOnly && !g.installed)
                return false;
            if (q && String(g.title).toLowerCase().indexOf(q) < 0)
                return false;
            switch (f) {
            case "all": return true;
            case "favourites": return g.favourite;
            case "recent": return g.lastPlayed > weekAgo;
            case "installed": return g.installed;
            default: return g.source === f;
            }
        });
        const byTitle = (a, b) => String(a.title).localeCompare(String(b.title));
        if (store.sort === "az")
            list.sort(byTitle);
        else if (store.sort === "playtime")
            list.sort((a, b) => (b.playtime - a.playtime) || byTitle(a, b));
        else if (store.sort === "rating") {
            const c = store.compat;
            list.sort((a, b) => (store.compatRank(c[b.id]) - store.compatRank(c[a.id])) || byTitle(a, b));
        } else if (store.sort === "added")
            list.sort((a, b) => ((b.addedAt || 0) - (a.addedAt || 0)) || byTitle(a, b));
        else
            list.sort((a, b) => (b.installed - a.installed) || (b.lastPlayed - a.lastPlayed) || byTitle(a, b));
        return list;
    }

    /// The game the library hero shows: the last one played that is installed
    readonly property var spotlight: {
        let best = null;
        for (const g of store.games) {
            if (g.hidden || !g.installed)
                continue;
            if (!best || g.lastPlayed > best.lastPlayed)
                best = g;
        }
        return best;
    }

    // ───────────────────────── actions ─────────────────────────

    function openGame(gid: string, section: string): void {
        if (!store.byId[gid] && store.loadedOnce) {
            // Added outside this window (IPC, another tool): read the library first
            store._pendingOpen = gid;
            store.reload();
            return;
        }
        store.selectedId = gid;
        store.gameSection = section || "";
        store.page = "game";
    }
    property string gameSection: ""
    property string _pendingOpen: ""
    property string _pendingFile: ""

    /// A .exe or .msi opened from outside: plays it if it is in the library, else offers to add it
    function openFile(path: string): void {
        if (!store.loadedOnce) {
            store._pendingFile = path;
            return;
        }
        const known = store.games.find(g => g.exe === path);
        if (known) {
            store.openGame(known.id, "");
            if (!store.isRunning(known.id))
                store.play(known.id);
        } else {
            store.addFileRequested(path);
        }
    }

    function isRunning(gid: string): bool {
        return store.running[gid] !== undefined;
    }

    /// What to say about a running game: what it is still waiting for, else `playing`
    function runningText(gid: string, playing: string): string {
        const s = store.stages[gid];
        if (!s)
            return playing;
        const text = ({
                proton: Translation.tr("Downloading Proton"),
                unpack: Translation.tr("Unpacking Proton"),
                runtime: Translation.tr("Downloading the Linux runtime"),
                setup: Translation.tr("Setting up the game")
            })[s.stage] ?? Translation.tr("Getting ready");
        return s.percent === null ? text : Translation.tr("%1 (%2%)").arg(text).arg(s.percent);
    }

    function play(gid: string): void {
        const g = store.byId[gid];
        if (!g)
            return;
        if (!g.installed) {
            store.install(gid);
            return;
        }
        if (g.source === "windows" && !g.exe) {
            store.openGame(gid, "details");
            store.toast(Translation.tr("Choose the game's .exe first"), "info", "", null);
            return;
        }
        backend.request("launch", { gameId: gid }, {
            done: () => {
                const r = Object.assign({}, store.running);
                r[gid] = Math.floor(Date.now() / 1000);
                store.running = r;
                store.toast(Translation.tr("Starting %1").arg(g.title), "sports_esports", "", null);
                store._closeFor = gid;
                store._closeSeen = false;
                runningPoll.restart();
            },
            error: e => store.toast(e, "error", "", null)
        });
    }

    function stop(gid: string): void {
        backend.request("stop", { gameId: gid }, {
            done: () => runningPoll.restart(),
            error: e => store.toast(e, "error", "", null)
        });
    }

    function install(gid: string): void {
        const g = store.byId[gid];
        if (!g)
            return;
        if (g.source === "steam") {
            backend.request("steam", { appid: g.appid, action: "install" }, {
                done: () => store.toast(Translation.tr("Steam is installing %1").arg(g.title), "download", "", null)
            });
            return;
        }
        if (["epic", "gog", "amazon"].indexOf(g.source) >= 0) {
            store.setJob(gid, { percent: 0, text: Translation.tr("Starting…"), kind: "install" });
            const rid = backend.request("store_install", { gameId: gid }, {
                progress: m => store.setJob(gid, { percent: m.percent, text: m.text, kind: "install" }),
                done: () => {
                    store.clearJob(gid);
                    store.toast(Translation.tr("%1 is installed").arg(g.title), "check_circle", Translation.tr("Play"), () => store.play(gid));
                    store.reload();
                },
                error: e => {
                    store.clearJob(gid);
                    store.toast(e, "error", "", null);
                }
            });
            store.setJob(gid, { rid: rid });
            return;
        }
        store.openGame(gid, "details");
    }

    function uninstall(gid: string): void {
        const g = store.byId[gid];
        if (!g)
            return;
        if (g.source === "steam") {
            backend.request("steam", { appid: g.appid, action: "uninstall" }, {});
            return;
        }
        backend.request("store_uninstall", { gameId: gid }, {
            done: () => {
                store.toast(Translation.tr("%1 was uninstalled").arg(g.title), "delete", "", null);
                store.reload();
            },
            error: e => store.toast(e, "error", "", null)
        });
    }

    function setJob(gid: string, patch: var): void {
        const j = Object.assign({}, store.jobs);
        j[gid] = Object.assign({}, j[gid] ?? {}, patch);
        store.jobs = j;
    }
    function clearJob(gid: string): void {
        const j = Object.assign({}, store.jobs);
        delete j[gid];
        store.jobs = j;
    }
    function cancelJob(gid: string): void {
        const j = store.jobs[gid];
        if (j && j.rid)
            backend.cancel(j.rid);
    }

    function setMeta(gid: string, patch: var, after: var): void {
        backend.request("set_meta", { gameId: gid, patch: patch }, {
            done: () => {
                if (after)
                    after();
                else
                    store.reload();
            },
            error: e => store.toast(e, "error", "", null)
        });
    }

    function toggleFavourite(gid: string): void {
        const g = store.byId[gid];
        if (!g)
            return;
        const fav = !g.favourite;
        store.patchGame(gid, { favourite: fav });
        store.games = store.games.slice();
        store.setMeta(gid, { favourite: fav }, () => {});
    }

    function setHidden(gid: string, hidden: bool): void {
        const g = store.byId[gid];
        if (!g)
            return;
        store.patchGame(gid, { hidden: hidden });
        store.games = store.games.slice();
        store.setMeta(gid, { hidden: hidden ? true : null }, () => {});
        store.toast(hidden ? Translation.tr("%1 is hidden").arg(g.title) : Translation.tr("%1 is back in the library").arg(g.title),
            hidden ? "visibility_off" : "visibility", hidden ? Translation.tr("Undo") : "", hidden ? () => store.setHidden(gid, false) : null);
    }

    /// Per-game option (runner, proton, mangohud…); "default" removes the override
    function setOption(gid: string, key: string, value: var): void {
        const g = store.byId[gid];
        if (!g)
            return;
        const opts = Object.assign({}, g.options ?? {});
        if (value === "default")
            delete opts[key];
        else
            opts[key] = value;
        store.patchGame(gid, { options: opts });
        const patch = {};
        patch[key] = value;
        if (g.id.startsWith("local:"))
            backend.request("update_game", { gameId: gid, patch: { options: patch } }, {});
        else
            store.setMeta(gid, { options: patch }, () => {});
    }

    /// Opens the XDG file chooser; `cb(path)` gets "" when cancelled
    function pickFile(title: string, directory: bool, folder: string, cb: var): void {
        const p = pickerComponent.createObject(store, { cb: cb });
        p.command = ["python3", Directories.scriptPath + "/file_picker.py", "--title", title, "--folder", folder || Directories.home]
            .concat(directory ? ["--directory"] : []);
        p.running = true;
    }

    Component {
        id: pickerComponent
        Process {
            id: picker
            property var cb
            property string out: ""
            stdout: SplitParser {
                onRead: line => picker.out += line
            }
            onExited: {
                let path = "";
                try {
                    path = JSON.parse(picker.out || "\"\"") || "";
                } catch (e) {
                    path = "";
                }
                if (picker.cb)
                    picker.cb(String(path));
                picker.destroy();
            }
        }
    }

    function padEvent(m: var): void {
        if (m.kind === "button")
            store.padButton(m.button);
        else if (m.kind === "connected") {
            store.pads = store.pads.concat([m.name]);
            store.toast(Translation.tr("%1 connected").arg(m.name), "sports_esports", "", null);
        } else if (m.kind === "disconnected")
            store.pads = store.pads.filter(n => n !== m.name);
    }

    function setPadWatch(on: bool): void {
        backend.request("pad", { on: on }, { done: m => store.pads = m.pads ?? [] });
    }

    Timer {
        id: runningPoll
        interval: 3000
        repeat: true
        running: backend.ready
        onTriggered: store.pollRunning()
    }

    // ───────────────────────── formatting ─────────────────────────

    function playtimeText(minutes: int): string {
        if (!minutes)
            return Translation.tr("Never played");
        if (minutes < 60)
            return Translation.tr("%1 min").arg(minutes);
        const h = minutes / 60;
        return Translation.tr("%1 h").arg(h >= 100 ? Math.round(h) : h.toFixed(1));
    }

    function lastPlayedText(ts: int): string {
        if (!ts)
            return "";
        const d = new Date(ts * 1000);
        const now = new Date();
        const days = Math.floor((new Date(now.getFullYear(), now.getMonth(), now.getDate()) - new Date(d.getFullYear(), d.getMonth(), d.getDate())) / 86400000);
        if (days <= 0)
            return Translation.tr("Today");
        if (days === 1)
            return Translation.tr("Yesterday");
        if (days < 7)
            return Translation.tr("%1 days ago").arg(days);
        return d.toLocaleDateString(Qt.locale(), d.getFullYear() === now.getFullYear() ? "d MMM" : "d MMM yyyy");
    }

    function sizeText(bytes: real): string {
        if (!bytes || bytes <= 0)
            return "";
        const u = ["B", "KB", "MB", "GB", "TB"];
        let i = 0;
        let v = bytes;
        while (v >= 1024 && i < u.length - 1) {
            v /= 1024;
            i++;
        }
        return (v >= 10 || i === 0 ? Math.round(v) : v.toFixed(1)) + " " + u[i];
    }

    /// A game's own option, or the default from Settings
    function gameOpt(gid: string, key: string): var {
        const v = (store.byId[gid]?.options ?? {})[key];
        return v === undefined || v === "default" ? store.setting(key) : v;
    }

    // ───────────────────────── Linux compatibility ─────────────────────────
    readonly property var tierOrder: ["borked", "bronze", "silver", "gold", "platinum"]

    function compatRank(c: var): int {
        if (!c)
            return -1;
        if (c.native)
            return 10;
        return store.tierOrder.indexOf(c.protondb?.tier ?? "");
    }
    /// What a tile or the hero says in a word: "Native", "Platinum"…, or "" when nothing is known
    function compatLabel(c: var): string {
        if (!c)
            return "";
        if (c.native)
            return Translation.tr("Native");
        const t = c.protondb?.tier ?? "";
        return store.tierOrder.indexOf(t) >= 0 ? store.tierName(t) : "";
    }
    function tierName(t: string): string {
        return ({ borked: Translation.tr("Borked"), bronze: Translation.tr("Bronze"), silver: Translation.tr("Silver"),
            gold: Translation.tr("Gold"), platinum: Translation.tr("Platinum"), pending: Translation.tr("Pending") })[t] ?? t;
    }
    /// ProtonDB's own tier colours, so a rating reads the same as on protondb.com
    function tierColor(t: string): color {
        return ({ native: "#7bc96f", platinum: "#b4c7dc", gold: "#cfb53b", silver: "#a6a6a6", bronze: "#cd7f32", borked: "#ff5a4f" })[t] ?? Appearance.colors.colSubtext;
    }
    /// Anti-cheat that keeps online play from working on Linux
    function antiCheatBlocks(c: var): bool {
        const s = c?.anticheat?.status ?? "";
        return s === "Broken" || s === "Denied";
    }

    function sourceLabel(src: string): string {
        return ({
            steam: "Steam", windows: Translation.tr("Windows"), epic: "Epic Games", gog: "GOG", amazon: "Amazon Games",
            emulator: Translation.tr("Emulator"), native: Translation.tr("Linux")
        })[src] ?? src;
    }

    function sourceIcon(src: string): string {
        return ({
            steam: "cloud", windows: "window", epic: "storefront", gog: "storefront", amazon: "storefront",
            emulator: "videogame_asset", native: "terminal"
        })[src] ?? "sports_esports";
    }

    function fileUrl(path: string): string {
        if (!path)
            return "";
        return path.startsWith("/") ? "file://" + path.split("/").map(encodeURIComponent).join("/") : path;
    }
}
