import QtQuick
import Quickshell
import qs.services
import "../../gamecenter"

Item {
    id: root

    required property var store
    property bool loading: false
    property string steamUser: ""

    GcBackend { id: backend }

    function refresh(): void {
        if (root.loading)
            return;
        root.loading = true;
        backend.request("library", {}, {
            done: reply => {
                root.loading = false;
                root.steamUser = String(reply.steam?.user || "");
                root.store.sharedGames = (reply.games ?? []).map(game => {
                    const file = String(game.exe || game.rom || "");
                    const slash = file.lastIndexOf("/");
                    const source = game.source === "emulator" ? "emu"
                        : game.source === "windows" || game.source === "native" ? "exe" : game.source;
                    const platform = game.system || ({
                        linux: "Linux", windows: "Windows", steam: "PC", emulator: "Emulator"
                    }[game.platform] ?? "PC");
                    return {
                        id: game.id,
                        title: game.title,
                        source: source,
                        platform: platform,
                        runner: game.coreName || "",
                        folder: game.installDir || (file.startsWith("/") ? file.slice(0, Math.max(1, slash)) : ""),
                        file: file,
                        cover: game.art?.cover || game.remoteArt?.cover || "",
                        size: game.size ?? 0,
                        playtime: game.playtime ?? 0,
                        last: (game.lastPlayed ?? 0) * 1000,
                        fav: game.favourite === true,
                        installed: game.installed === true,
                        hidden: game.hidden === true,
                        shared: true
                    };
                });
            },
            error: message => {
                root.loading = false;
                root.reportError(message);
            }
        });
    }

    function reportError(message: string): void {
        root.store.showToast(message, "error", "", null);
    }

    function play(game): void {
        backend.request("launch", { gameId: game.id }, {
            done: () => root.store.showToast(Translation.tr("Starting %1").arg(game.title), "sports_esports", "", null),
            error: message => root.reportError(message)
        });
    }

    function setFavourite(game): void {
        const favourite = !game.fav;
        backend.request("set_meta", { gameId: game.id, patch: { favourite: favourite } }, {
            done: () => {
                root.store.sharedGames = root.store.sharedGames.map(entry => entry.id === game.id
                    ? Object.assign({}, entry, { fav: favourite }) : entry);
                Quickshell.execDetached(["qs", "-p", Quickshell.shellPath("gamecenter.qml"),
                    "ipc", "call", "gamecenter", "reload"]);
            },
            error: message => root.reportError(message)
        });
    }

    Component.onCompleted: root.refresh()
}
