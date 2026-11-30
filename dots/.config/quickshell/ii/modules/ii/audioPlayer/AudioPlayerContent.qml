pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

import qs
import qs.services
import qs.modules.common
import qs.modules.ii.audioPlayer.components

/**
 * A local music player. Playback, the queue and MPRIS all belong to LocalMediaService (the same
 * engine Media Mode uses), so music keeps playing when this window closes. This view adds the
 * library: ~/Music is indexed once with the shell's scanner, cached, and browsed by song,
 * album and artist, with the current track's artwork and (synced) lyrics on the Now Playing page.
 * It is laid out like the File Manager; the pieces are in components/.
 */
FocusScope {
    id: root

    signal closeRequested()

    readonly property string home: String(Quickshell.env("HOME") || "")
    readonly property string musicDir: String(Quickshell.env("XDG_MUSIC_DIR") || (root.home + "/Music"))
    readonly property string cachePath: Directories.cache + "/media/audio-player-library.json"
    readonly property var player: LocalMediaService.player
    /// False while the window is kept warm but closed
    readonly property bool shownOnScreen: GlobalStates.audioPlayerOpen
    readonly property int savedDirCount: (Persistent.states.background.mediaMode.audioLibraryDirs ?? []).length

    // ── library ──
    readonly property var libraryDirs: {
        const saved = Array.from(Persistent.states.background.mediaMode.audioLibraryDirs ?? []);
        return saved.length > 0 ? saved : [root.musicDir];
    }
    property var scanQueue: []
    property var tracks: []
    property bool scanning: false
    property int scanCount: 0
    property string query: ""
    /// Songs page scope: "" (all), "album", "artist" or "dir"
    property string scopeKind: ""
    property string scopeName: ""
    property string page: "songs"

    readonly property var albums: {
        const map = new Map();
        for (const t of root.tracks) {
            const name = t.album || "";
            if (!name)
                continue;
            const key = name + "\u0000" + (t.artist || "");
            let a = map.get(key);
            if (!a) {
                a = { name: name, artist: t.artist || "", artUrl: "", count: 0 };
                map.set(key, a);
            }
            a.count++;
            if (!a.artUrl && t.artUrl)
                a.artUrl = t.artUrl;
        }
        return Array.from(map.values()).sort((x, y) => x.name.localeCompare(y.name));
    }
    readonly property var artists: {
        const map = new Map();
        for (const t of root.tracks) {
            const name = t.artist || "";
            if (!name)
                continue;
            let a = map.get(name);
            if (!a) {
                a = { name: name, artUrl: "", count: 0 };
                map.set(name, a);
            }
            a.count++;
            if (!a.artUrl && t.artUrl)
                a.artUrl = t.artUrl;
        }
        return Array.from(map.values()).sort((x, y) => x.name.localeCompare(y.name));
    }
    readonly property var shown: {
        const q = root.query.trim().toLowerCase();
        return root.tracks.filter(t => {
            if (root.scopeKind === "album" && (t.album || "") !== root.scopeName)
                return false;
            if (root.scopeKind === "artist" && (t.artist || "") !== root.scopeName)
                return false;
            if (root.scopeKind === "dir" && !t.path.startsWith(root.scopeName + "/"))
                return false;
            if (q.length === 0)
                return true;
            return (t.title || "").toLowerCase().includes(q)
                || (t.artist || "").toLowerCase().includes(q)
                || (t.album || "").toLowerCase().includes(q);
        });
    }

    // ── playback ──
    readonly property bool hasTrack: LocalMediaService.hasSession && root.player.trackTitle.length > 0
    readonly property var queueEntries: LocalMediaService.queueSnapshot?.entries ?? []
    readonly property string currentEntryId: String(LocalMediaService.queueSnapshot?.currentEntryId ?? "")
    readonly property string currentPath: {
        for (const e of root.queueEntries)
            if (String(e.entryId ?? "") === root.currentEntryId)
                return String(e.path ?? "");
        return "";
    }
    property real basePos: 0
    property real baseTime: Date.now()
    property real pos: 0
    property bool seeking: false
    property real seekValue: 0
    readonly property real duration: Math.max(0, root.player.length)
    readonly property real shownPos: root.seeking ? root.seekValue : Math.min(root.pos, root.duration > 0 ? root.duration : root.pos)

    // Lyrics come from LyricsService, the same providers Media Mode uses (the song's own
    // .lrc or tags first, then LRCLIB, Better Lyrics, Genius, YouTube Music, ...)
    readonly property bool lyricsSynced: LyricsService.hasSyncedLines
    readonly property var lyricLines: {
        if (LyricsService.hasSyncedLines)
            return LyricsService.syncedLines;
        return String(LyricsService.plainLyrics ?? "").split("\n")
            .map(l => l.trim()).filter(l => l.length > 0).map(l => ({ time: -1, text: l }));
    }
    readonly property int lyricIndex: root.lyricsSynced ? LyricsService.currentIndex : -1

    focus: true

    /// Takes the keyboard back from a text field. Focusing the FocusScope would not: it
    /// hands focus straight back to the field that had it.
    function releaseKeys(): void {
        keySink.forceActiveFocus();
    }

    function songCount(n: int): string {
        return n === 1 ? Translation.tr("1 song") : Translation.tr("%1 songs").arg(n);
    }

    function albumCount(n: int): string {
        return n === 1 ? Translation.tr("1 album") : Translation.tr("%1 albums").arg(n);
    }

    function artistCount(n: int): string {
        return n === 1 ? Translation.tr("1 artist") : Translation.tr("%1 artists").arg(n);
    }

    function totalTime(list: var): string {
        let seconds = 0;
        for (const t of list)
            seconds += Number(t.durationSec) || 0;
        const minutes = Math.round(seconds / 60);
        return minutes >= 60
            ? Translation.tr("%1 h %2 min").arg(Math.floor(minutes / 60)).arg(minutes % 60)
            : Translation.tr("%1 min").arg(minutes);
    }

    function entryFor(t: var): var {
        return {
            path: t.path, trackId: t.trackId, title: t.title, artist: t.artist, album: t.album,
            durationSec: t.durationSec, artUrl: t.artUrl, lyricsPath: t.lyricsPath,
            mtime: t.mtime, ctime: t.ctime
        };
    }

    /// Plays `list` starting at `index`: the list is rotated so the chosen song is first and
    /// the rest follow in order
    function playList(list: var, index: int): void {
        if (!list || list.length === 0)
            return;
        root.releaseKeys();
        const start = Math.max(0, Math.min(list.length - 1, index));
        const ordered = list.slice(start).concat(list.slice(0, start));
        LocalMediaService.openEntries(ordered.map(t => root.entryFor(t)), ordered.length === 1 ? "single" : "playlist");
    }

    function shuffleList(list: var): void {
        if (!list || list.length === 0)
            return;
        const pick = Math.floor(Math.random() * list.length);
        root.playList(list, pick);
        shuffleOnOpen.restart();
    }

    function go(page: string): void {
        // A hidden field must not keep the keyboard
        root.releaseKeys();
        root.scopeKind = "";
        root.scopeName = "";
        root.page = page;
    }

    /// Back from one album or artist to the grid it was picked from
    function leaveScope(): void {
        const kind = root.scopeKind;
        root.go(kind === "album" ? "albums" : (kind === "artist" ? "artists" : "songs"));
    }

    function scope(kind: string, name: string): void {
        root.scopeKind = kind;
        root.scopeName = name;
        root.query = "";
        root.page = "songs";
    }

    function rescan(): void {
        if (libScan.running || root.scanning)
            return;
        libScan.found = [];
        root.scanCount = 0;
        root.scanning = true;
        root.scanQueue = root.libraryDirs.slice();
        root.scanNext();
    }

    function scanNext(): void {
        if (root.scanQueue.length === 0) {
            root.finishScan();
            return;
        }
        const dir = root.scanQueue[0];
        root.scanQueue = root.scanQueue.slice(1);
        libScan.command = [Directories.scriptPath + "/media/library-index-venv.sh", "--folder", dir, "--request-id", "audio-player-library"];
        libScan.running = true;
    }

    function finishScan(): void {
        const seen = new Set();
        const unique = libScan.found.filter(t => !seen.has(t.path) && seen.add(t.path));
        const sorted = unique.sort((a, b) =>
            (a.artist || "").localeCompare(b.artist || "")
            || (a.album || "").localeCompare(b.album || "")
            || (a.title || "").localeCompare(b.title || ""));
        root.tracks = sorted;
        root.scanning = false;
        cacheFile.setText(JSON.stringify(sorted));
    }

    function setDirs(dirs: var): void {
        const clean = Array.from(new Set(dirs.map(d => String(d).trim().replace(/\/+$/, "")).filter(d => d.length > 0)));
        Persistent.states.background.mediaMode.audioLibraryDirs = clean;
        root.rescan();
    }

    function addDir(dir: string): void {
        const d = String(dir).trim().replace(/^~(?=\/|$)/, root.home);
        if (d.length === 0)
            return;
        const saved = Array.from(Persistent.states.background.mediaMode.audioLibraryDirs ?? []);
        root.setDirs((saved.length > 0 ? saved : root.libraryDirs).concat([d]));
    }

    function removeDir(dir: string): void {
        root.setDirs(root.libraryDirs.filter(d => d !== dir));
    }

    function pickDir(): void {
        dirPicker.running = true;
    }

    function songsIn(dir: string): int {
        let n = 0;
        for (const t of root.tracks)
            if (t.path.startsWith(dir + "/"))
                n++;
        return n;
    }

    function openRequested(): void {
        const path = GlobalStates.audioPlayerPath;
        if (path.length === 0)
            return;
        root.go("now");
        if (path.endsWith("/") || !/\.[A-Za-z0-9]{2,5}$/.test(path)) {
            openScan.found = [];
            openScan.command = [Directories.scriptPath + "/media/library-index-venv.sh", "--folder", path, "--request-id", "audio-player-open"];
            openScan.running = true;
        } else {
            // Scanned here so the artwork and tags come from the same index as the library
            openScan.found = [];
            openScan.command = [Directories.scriptPath + "/media/library-index-venv.sh", "--path", path, "--request-id", "audio-player-open"];
            openScan.running = true;
        }
    }

    // Keep the position moving between the helper's updates
    function syncPosition(): void {
        root.basePos = root.player.position;
        root.baseTime = Date.now();
        root.pos = root.basePos;
    }

    Connections {
        target: LocalMediaService
        function onStateChanged(): void {
            root.syncPosition();
        }
    }

    Connections {
        target: GlobalStates
        function onAudioPlayerRequestChanged(): void {
            root.openRequested();
        }
        function onAudioPlayerRescanChanged(): void {
            root.rescan();
        }
    }

    Timer {
        interval: 250
        repeat: true
        running: root.player.isPlaying && !root.seeking
        onTriggered: root.pos = root.basePos + (Date.now() - root.baseTime) / 1000 * (root.player.rate || 1)
    }

    Timer {
        id: shuffleOnOpen
        interval: 400
        onTriggered: LocalMediaService.setShuffle(true)
    }

    Component.onCompleted: {
        root.syncPosition();
        cacheFile.reload();
        LyricsService.initiliazeLyrics();
        root.openRequested();
        root.releaseKeys();
    }

    // ── scanning and cache ──
    component ScanJob: Process {
        id: job
        property var found: []
        property int counted: 0
        stdout: SplitParser {
            onRead: line => {
                if (line.indexOf('"event":"track"') < 0)
                    return;
                try {
                    const msg = JSON.parse(line);
                    job.found.push(msg.payload.track);
                    job.counted = job.found.length;
                } catch (e) {}
            }
        }
    }

    ScanJob {
        id: libScan
        onCountedChanged: root.scanCount = libScan.counted
        onExited: root.scanNext()
    }

    Process {
        id: dirPicker
        command: ["bash", "-c", "if command -v kdialog >/dev/null 2>&1; then kdialog --getexistingdirectory \"$HOME/Music\" 2>/dev/null; "
            + "elif command -v zenity >/dev/null 2>&1; then zenity --file-selection --directory --filename=\"$HOME/Music/\" 2>/dev/null; fi"]
        stdout: SplitParser {
            onRead: line => root.addDir(line)
        }
    }

    ScanJob {
        id: openScan
        onExited: {
            if (openScan.found.length > 0)
                root.playList(openScan.found, 0);
        }
    }

    FileView {
        id: cacheFile
        path: root.cachePath
        onLoaded: {
            try {
                const data = JSON.parse(cacheFile.text());
                if (Array.isArray(data) && data.length > 0) {
                    root.tracks = data;
                    return;
                }
            } catch (e) {}
            root.rescan();
        }
        onLoadFailed: root.rescan()
    }

    // ── keys ──
    readonly property bool typing: toolbar.searchFocused || directoriesPage.fieldFocused

    Item {
        id: keySink
        focus: true
    }

    Shortcut { sequence: "Space"; enabled: !root.typing; onActivated: LocalMediaService.playPause() }
    Shortcut { sequence: "Left"; enabled: !root.typing; onActivated: root.seekBy(-5) }
    Shortcut { sequence: "Right"; enabled: !root.typing; onActivated: root.seekBy(5) }
    Shortcut { sequence: "Ctrl+Left"; onActivated: LocalMediaService.previous() }
    Shortcut { sequence: "Ctrl+Right"; onActivated: LocalMediaService.next() }
    Shortcut { sequence: "Up"; enabled: !root.typing; onActivated: root.player.volume = Math.min(1, root.player.volume + 0.05) }
    Shortcut { sequence: "Down"; enabled: !root.typing; onActivated: root.player.volume = Math.max(0, root.player.volume - 0.05) }
    Shortcut {
        sequence: "Ctrl+F"
        onActivated: {
            if (root.page !== "songs")
                root.go("songs");
            toolbar.focusSearch();
        }
    }
    Shortcut { sequence: "Ctrl+R"; onActivated: root.rescan() }
    Shortcut {
        sequence: "Escape"
        onActivated: {
            if (root.typing) {
                if (toolbar.searchFocused)
                    root.query = "";
                root.releaseKeys();
            } else if (root.scopeKind !== "") {
                root.scopeKind = "";
                root.scopeName = "";
            } else {
                root.closeRequested();
            }
        }
    }

    function seekBy(delta: real): void {
        if (!root.hasTrack || !root.player.canSeek)
            return;
        root.seekTo(Math.max(0, Math.min(root.duration, root.pos + delta)));
    }

    function seekTo(target: real): void {
        root.pos = target;
        root.basePos = target;
        root.baseTime = Date.now();
        root.player.seek(target);
    }

    // ── layout ──
    RowLayout {
        anchors.fill: parent
        anchors.margins: AudioPlayerStyle.gap
        spacing: AudioPlayerStyle.gap

        AudioSidebar {
            controller: root
            Layout.fillHeight: true
            forceCollapsed: root.width < AudioPlayerStyle.railExpandMin
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: AudioPlayerStyle.gap

            // The Now Playing banner names the page itself
            AudioToolbar {
                id: toolbar
                controller: root
                Layout.fillWidth: true
                visible: root.page !== "now"
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: AudioPlayerStyle.radiusPane
                color: AudioPlayerStyle.colPane

                AudioNowPlaying {
                    controller: root
                    anchors.fill: parent
                    visible: root.page === "now"
                }
                AudioSongsPage {
                    controller: root
                    anchors.fill: parent
                    visible: root.page === "songs"
                }
                AudioLibraryGrid {
                    anchors.fill: parent
                    visible: root.page === "albums"
                    entries: root.albums
                    emptyTitle: Translation.tr("No albums yet")
                    detailFor: album => album.artist || Translation.tr("Unknown artist")
                    onPicked: name => root.scope("album", name)
                }
                AudioLibraryGrid {
                    anchors.fill: parent
                    visible: root.page === "artists"
                    round: true
                    entries: root.artists
                    emptyTitle: Translation.tr("No artists yet")
                    detailFor: artist => root.songCount(artist.count)
                    onPicked: name => root.scope("artist", name)
                }
                AudioQueuePage {
                    controller: root
                    anchors.fill: parent
                    visible: root.page === "queue"
                }
                AudioDirectoriesPage {
                    id: directoriesPage
                    controller: root
                    anchors.fill: parent
                    visible: root.page === "folders"
                }
            }

            AudioTransport {
                controller: root
                Layout.fillWidth: true
            }
        }
    }
}
