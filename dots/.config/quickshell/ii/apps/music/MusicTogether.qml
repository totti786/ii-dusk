pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common
import qs.services

/**
 * Listen Together in shared rooms compatible with Metrolist's.
 *
 * scripts/music/together_bridge.py holds the room. This tells it what the player is doing and
 * carries out what the room wants, through MusicPlayer so the queue on screen stays true.
 */
Singleton {
    id: root

    property var room: ({ status: "off" })
    readonly property bool active: (root.room.status ?? "off") !== "off"
    property string failure: ""

    property int _ack: 0
    property bool _pauseOnLoad: false
    property int _rid: 0
    property var _waiting: []

    /** Starts the bridge; harmless when it is already running. */
    function start(): void {
        if (!bridge.running)
            bridge.running = true;
    }

    /** op and arguments as together.py takes them: create, join, leave, approve, reject, set ... */
    function command(op: string, args): void {
        root.failure = "";
        root._write(Object.assign({ cmd: "together", op: op, rid: ++root._rid }, args ?? {}));
    }

    function _write(message): void {
        const line = JSON.stringify(message) + "\n";
        if (bridge.running && bridge.ready)
            bridge.write(line);
        else {
            root._waiting = root._waiting.concat([line]);
            root.start();
        }
    }

    function _track(t): var {
        // Only songs from the service mean anything to the others; a file here does not.
        if (!t || !/^[A-Za-z0-9_-]{11}$/.test(t.videoId ?? ""))
            return null;
        return {
            id: t.videoId, title: t.title ?? "",
            artist: t.artistsText ?? (t.artists ?? []).join(", "),
            album: t.albumName ?? t.album ?? "",
            duration: Math.round((t.durationMs ?? 0) / 1000), art: t.coverUrl ?? ""
        };
    }

    function _item(t): var {
        return { videoId: t.id, title: t.title, artist: t.artist, album: t.album,
            durationSeconds: t.duration, thumbnail: t.art };
    }

    function _report(): void {
        if (!bridge.running || !bridge.ready)
            return;
        const upcoming = [];
        for (let i = MusicPlayer.currentIndex + 1; i < MusicPlayer.queue.count && upcoming.length < 100; i++) {
            const t = root._track(MusicPlayer.queue.get(i));
            if (t)
                upcoming.push(t);
        }
        bridge.write(JSON.stringify({
            cmd: "state", ack: root._ack,
            current: MusicPlayer.currentIndex >= 0 ? root._track(MusicPlayer.current) : null,
            upcoming: upcoming,
            loading: MusicPlayer.state === "loading",
            paused: MusicPlayer.state !== "playing" && MusicPlayer.state !== "loading",
            idle: MusicPlayer.state === "idle" || MusicPlayer.state === "error",
            position: MusicPlayer.positionMs / 1000,
            volume: Math.round(MusicStore.volume * 100),
            error: MusicPlayer.state === "error" ? (MusicPlayer.error?.kind ?? "error") : ""
        }) + "\n");
    }

    function _obey(msg): void {
        switch (msg.do) {
        case "load":
            MusicPlayer.playCollection(msg.tracks.map(root._item), 0, Translation.tr("Listen Together"));
            root._ack = msg.seq;
            break;
        case "pause":
            // A song still loading would start playing over an earlier pause.
            if (MusicPlayer.state === "loading")
                root._pauseOnLoad = true;
            else
                MusicPlayer.pause();
            break;
        case "resume":
            root._pauseOnLoad = false;
            MusicPlayer.resume();
            break;
        case "seek":
            MusicPlayer.seek(msg.seconds * 1000);
            break;
        case "speed":
            MusicStore.backend.call({ op: "speed", value: msg.value }, null);
            break;
        case "volume":
            MusicPlayer.setVolume(msg.value / 100);
            break;
        case "queue":
            MusicPlayer.replaceUpcoming(msg.tracks.map(root._item));
            break;
        }
        Qt.callLater(root._report);
    }

    Connections {
        target: MusicPlayer
        enabled: bridge.running
        function onStateChanged(): void {
            if (root._pauseOnLoad && MusicPlayer.state === "playing") {
                root._pauseOnLoad = false;
                MusicPlayer.pause();
            }
            Qt.callLater(root._report);
        }
        function onPositionMsChanged(): void { Qt.callLater(root._report); }
        function onCurrentChanged(): void { Qt.callLater(root._report); }
        function onQueueVersionChanged(): void { Qt.callLater(root._report); }
    }

    Process {
        id: bridge
        property bool ready: false
        command: ["python3", "-I", `${Directories.scriptPath}/music/together_bridge.py`]
        stdinEnabled: true
        onStarted: {
            bridge.ready = true;
            root._report();
            for (const line of root._waiting)
                bridge.write(line);
            root._waiting = [];
        }
        onExited: code => {
            bridge.ready = false;
            root._pauseOnLoad = false;
            if (root.active)
                root.failure = Translation.tr("Listening together stopped unexpectedly");
            root.room = ({ status: "off" });
        }
        stdout: SplitParser {
            onRead: data => {
                let msg;
                try {
                    msg = JSON.parse(data);
                } catch (e) {
                    return;
                }
                if (msg.do)
                    root._obey(msg);
                else if (msg.event === "room")
                    root.room = msg.room;
                else if (msg.event === "reply" && msg.reply?.ok === false)
                    root.failure = msg.reply.error ?? "";
            }
        }
    }
}
