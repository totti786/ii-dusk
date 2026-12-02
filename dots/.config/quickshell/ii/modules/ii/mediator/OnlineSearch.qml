pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

import qs.services

/**
 * What the online sources have for the words typed on the All tab: movies and series from
 * Cinemeta and anime from AniList, shaped like library rows so the grid can show them beside
 * the local titles. It asks only after a short pause in typing, and never touches the Streaming
 * tab's own state.
 */
Item {
    id: root
    visible: false

    property string query: ""
    property bool active: false

    readonly property string needle: root.query.trim()
    readonly property bool wanted: root.active && root.needle.length >= 2
    readonly property bool busy: root.wanted && (debounce.running || (requestLoader.item?.busy ?? false))
    readonly property var results: root.wanted ? root.published : []
    property var published: []

    onNeedleChanged: root._restart()
    onWantedChanged: root._restart()

    function _restart(): void {
        debounce.stop();
        requestLoader.active = false;
        root.published = [];
        if (root.wanted)
            debounce.restart();
    }

    function _moviesAndShows(cards): var {
        const movies = cards.filter(c => c.type === "movie").slice(0, 8);
        const series = cards.filter(c => c.type !== "movie").slice(0, 8);
        return movies.concat(series).map(c => ({
            "id": `online:stremio:${c.type}:${c.id}`,
            "name": String(c.name ?? ""),
            "display": String(c.name ?? ""),
            "poster": String(c.poster ?? ""),
            "rating": Number(c.rating) || 0,
            "lib": c.type === "movie" ? "movies" : "shows",
            "online": true,
            "statusText": [c.type === "movie" ? Translation.tr("Movie") : Translation.tr("Series"), c.year].filter(x => x).join(" · "),
            "stremio": c
        }));
    }

    function _animeRows(cards): var {
        return cards.slice(0, 6).map(a => ({
            "id": `online:anime:${a.id}`,
            "name": String(a.title ?? ""),
            "display": String(a.title ?? ""),
            "poster": String(a.poster ?? ""),
            "rating": Number(a.rating) || 0,
            "lib": "anime",
            "online": true,
            "statusText": [Translation.tr("Anime"), a.year].filter(x => x).join(" · "),
            "anime": a
        }));
    }

    function _parse(text): var {
        try {
            const r = JSON.parse(text);
            return Array.isArray(r) ? r : [];
        } catch (e) {
            return [];
        }
    }

    function _publish(request, rows): void {
        if (requestLoader.item === request && root.wanted && rows.length > 0) {
            // Leave already visible results in place when the other source answers.
            root.published = root.published.concat(rows);
            MediatorService.warmImages(rows.map(row => row.poster));
        }
    }

    Timer {
        id: debounce
        interval: 500
        onTriggered: if (root.wanted) requestLoader.active = true
    }

    // Discard the whole request, including both children, when the query changes.
    Loader {
        id: requestLoader
        active: false
        sourceComponent: Item {
            id: request
            readonly property bool busy: stremioProc.running || animeProc.running

            Process {
                id: stremioProc
                command: [MediatorService.binary, "stremio", "search", root.needle]
                running: true
                stdout: StdioCollector {
                    waitForEnd: true
                    onStreamFinished: root._publish(request, root._moviesAndShows(root._parse(text)))
                }
            }

            Process {
                id: animeProc
                command: [MediatorService.binary, "anime-browse", "search", root.needle]
                running: true
                stdout: StdioCollector {
                    waitForEnd: true
                    onStreamFinished: root._publish(request, root._animeRows(root._parse(text)))
                }
            }
        }
    }
}
