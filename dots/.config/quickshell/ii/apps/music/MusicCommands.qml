pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.services

/**
 * What the shell asks of the app: play an opened file, play or show a search.
 */
Singleton {
    id: root

    property string _nextPath: ""

    /** A file, directory or playlist from anywhere; it plays without joining the library. */
    function openPath(path: string): void {
        if (!path)
            return;
        if (opener.running) {
            root._nextPath = path; // the last one asked for wins
            return;
        }
        opener.command = [`${Directories.scriptPath}/ytmusic/open-files.sh`, path];
        opener.running = true;
    }

    /** Plays the first song found for `query`. */
    function play(query: string): void {
        if (!query)
            return;
        MusicStore.backend.call({ op: "search", query: query, filter: "songs" }, res => {
            const d = res?.data;
            const items = Array.isArray(d) ? d : d?.items || d?.results || [];
            const song = items.find(t => t?.videoId);
            if (res?.ok && song)
                MusicPlayer.playCollection([song], 0, Translation.tr("Search"));
            else
                MusicStore.toast(Translation.tr("No song matched “%1”").arg(query), "search_off", "error", "", null);
        });
    }

    function search(query: string): void {
        MusicStore.nowPlayingOpen = false;
        MusicNav.go("search", query ? { q: query } : {});
    }

    /** Once: the directories the old Audio Player showed become local sources. */
    function seedLibrary(): void {
        seeder.running = true;
    }

    Process {
        id: opener
        stdout: StdioCollector {
            onStreamFinished: {
                let reply = null;
                try {
                    reply = JSON.parse(text);
                } catch (e) {}
                if (reply?.ok) {
                    MusicPlayer.playCollection(reply.tracks, 0, Translation.tr("Opened files"));
                    MusicStore.nowPlayingOpen = true;
                } else {
                    MusicStore.toast(Translation.tr("Could not open that file"), "error", "error", "", null);
                }
            }
        }
        onExited: Qt.callLater(() => {
            const next = root._nextPath;
            root._nextPath = "";
            root.openPath(next);
        })
    }

    Process {
        id: seeder
        command: [`${Directories.scriptPath}/ytmusic/open-files.sh`, "--library"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    for (const dir of JSON.parse(text).dirs ?? [])
                        MusicSources.mutate({ op: "sourceAddFolder", path: dir });
                } catch (e) {
                    console.warn("[Music] could not read the old library directories");
                }
            }
        }
    }
}
