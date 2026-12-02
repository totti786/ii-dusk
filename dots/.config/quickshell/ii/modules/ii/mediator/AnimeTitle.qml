pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * An anime's page in the Streaming tab: details from AniList, the provider show it was
 * matched to, and its episodes, with where you stopped marked on each.
 */
ColumnLayout {
    id: root

    property bool showCandidates: false
    property real viewportTop: 0
    property real viewportHeight: 0
    readonly property int episodeRowHeight: 92
    readonly property int episodeStride: episodeRowHeight + 6

    signal localRequested(string id)
    signal episodeRequested(int index)
    signal refocusRequested()

    readonly property var title: AnimeBrowseService.title
    readonly property var watchLaterEntry: MediatorService.watchLaterEntry("anime", root.title)
    readonly property bool savedForLater: MediatorService.isWatchLater(root.watchLaterEntry)
    readonly property var local: MediatorService.ownedFor([root.title?.title, root.title?.search], root.title?.year)
    readonly property var entry: AnimeBrowseService.resumeEntry()
    readonly property bool loadingEpisodes: AnimeBrowseService.matching || AnimeBrowseService.episodesBusy
    readonly property int historyIndex: root.entry
        ? root.episodes.findIndex(episode => String(episode.id) === String(root.entry.episode_id)) : -1
    readonly property bool resuming: root.historyIndex >= 0 && !root.entry.watched && root.entry.position > 0
    readonly property var target: {
        if (root.historyIndex >= 0 && !root.entry.watched)
            return root.episodes[root.historyIndex];
        const unwatched = episode => !AnimeBrowseService.episodeState(String(episode.id))?.watched;
        if (root.historyIndex >= 0) {
            const next = root.episodes.find((episode, index) => index > root.historyIndex && unwatched(episode));
            if (next)
                return next;
        }
        return root.episodes.find(unwatched) ?? root.episodes[0] ?? null;
    }

    readonly property bool anyDownloading: Object.values(AnimeBrowseService.downloads).some(
        d => d.state === "queued" || d.state === "downloading" || d.state === "processing")
    readonly property var episodes: AnimeBrowseService.episodes
    readonly property int watchedCount: root.episodes.filter(
        e => AnimeBrowseService.episodeState(String(e.id))?.watched === true).length
    readonly property string playbackSource: {
        const id = String(AnimeBrowseService.chosen?.id ?? "").split(":")[0];
        return id.charAt(0).toUpperCase() + id.slice(1);
    }

    Connections {
        target: AnimeBrowseService
        function onChosenChanged() {
            root.showCandidates = false;
            root.cursor = -1;
            episodeJump.text = "";
        }
    }

    function dlLabel(d): string {
        if (!d)
            return "";
        if (d.state === "done")
            return Translation.tr("Saved");
        if (d.state === "queued")
            return Translation.tr("Queued");
        if (d.state === "processing")
            return d.phase ? d.phase + " " + Math.round(d.percent) + "%" : Translation.tr("Finishing…");
        if (d.state === "error")
            return Translation.tr("Failed");
        return Math.round(d.percent) + "%";
    }

    function clock(sec): string {
        const t = Math.max(0, Math.floor(Number(sec) || 0));
        const h = Math.floor(t / 3600);
        const m = Math.floor((t % 3600) / 60);
        const s = String(t % 60).padStart(2, "0");
        return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${s}` : `${m}:${s}`;
    }

    spacing: 14

    property int cursor: -1
    function episodeOffset(index): real {
        return episodeList.y + index * root.episodeStride;
    }
    readonly property string nextId: root.target ? String(root.target.id) : ""

    BackdropHero {
        tall: true
        name: root.title?.title ?? ""
        poster: root.title?.poster ?? ""
        background: root.title?.banner ?? ""
        description: root.title?.description ?? ""
        rating: root.title?.rating ?? ""
        facts: [root.title?.format === "MOVIE" ? Translation.tr("Movie") : Translation.tr("Anime"), String(root.title?.year ?? ""),
            root.title?.episodes > 0 ? Translation.tr("%1 episodes").arg(root.title.episodes) : "", root.title?.runtime ?? ""]
            .concat((root.title?.genres ?? []).slice(0, 4))
        onBackRequested: AnimeBrowseService.back()

        ClockButton {
            visible: root.target !== null || root.loadingEpisodes
            enabled: root.target !== null && !AnimeBrowseService.starting
            symbol: "play_arrow"
            label: {
                if (AnimeBrowseService.starting)
                    return Translation.tr("Starting…");
                if (!root.target)
                    return Translation.tr("Loading episodes…");
                if (root.title?.format === "MOVIE")
                    return root.resuming ? Translation.tr("Resume") : Translation.tr("Play");
                const episode = root.target.number;
                if (root.resuming)
                    return Translation.tr("Resume episode %1").arg(episode) + " · " + root.clock(root.entry.position);
                return Translation.tr("Play episode %1").arg(episode);
            }
            variant: "filled"
            onClicked: AnimeBrowseService.play(root.target)
        }
        ClockButton {
            visible: root.watchLaterEntry !== null
            enabled: MediatorService.watchLaterCanEdit
            iconOnly: true
            symbol: root.savedForLater ? "bookmark_added" : "bookmark_add"
            label: root.savedForLater ? Translation.tr("Remove from Watch Later") : Translation.tr("Add to Watch Later")
            variant: "tonal"
            onClicked: MediatorService.toggleWatchLater(root.watchLaterEntry, root.title)
        }
        FollowShowButton {
            visible: root.watchLaterEntry !== null && root.title?.format !== "MOVIE"
            entry: root.watchLaterEntry
        }
        ClockButton {
            visible: root.local !== null
            symbol: "video_library"
            label: Translation.tr("In your library")
            variant: "tonal"
            onClicked: root.localRequested(root.local.id)
        }
        ClockButton {
            visible: AnimeBrowseService.episodes.length > 0
            symbol: "download"
            label: root.watchedCount > 0 && root.watchedCount < AnimeBrowseService.episodes.length
                ? Translation.tr("Download remaining") : Translation.tr("Download season")
            variant: "tonal"
            onClicked: AnimeBrowseService.downloadSeason(root.watchedCount > 0)
        }
        ClockButton {
            visible: root.anyDownloading || AnimeBrowseService.batchActive
            symbol: "close"
            label: Translation.tr("Cancel downloads")
            variant: "text"
            onClicked: AnimeBrowseService.cancelDownloads()
        }
        ClockButton {
            visible: String(root.title?.trailer ?? "") !== ""
            symbol: "smart_display"
            label: Translation.tr("Trailer")
            variant: "tonal"
            onClicked: Qt.openUrlExternally("https://www.youtube.com/watch?v=" + root.title.trailer)
        }
    }

    InfoGrid {
        Layout.fillWidth: true
        Layout.topMargin: 4
        rows: [
            { "k": Translation.tr("Studio"), "v": (root.title?.studios ?? []).join(", ") },
            { "k": Translation.tr("Status"), "v": root.title?.status ?? "" },
            { "k": Translation.tr("Season"), "v": [root.title?.season, root.title?.year].filter(x => x).join(" ") },
            { "k": Translation.tr("Source"), "v": root.title?.source ?? "" },
            { "k": Translation.tr("Episodes"), "v": root.title?.episodes > 0 ? String(root.title.episodes) : "" }
        ]
    }

    StyledText {
        visible: AnimeBrowseService.downloadNotice !== ""
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: AnimeBrowseService.downloadNotice
        color: Appearance.colors.colTertiary
        font.pixelSize: Appearance.font.pixelSize.smaller
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8
        visible: AnimeBrowseService.chosen !== null

        StyledText {
            visible: root.playbackSource !== ""
            elide: Text.ElideRight
            text: Translation.tr("Playback source · %1").arg(root.playbackSource)
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
        ClockButton {
            visible: AnimeBrowseService.candidates.length > 1
            label: root.showCandidates ? Translation.tr("Hide matches") : Translation.tr("Change match")
            variant: "tonal"
            onClicked: root.showCandidates = !root.showCandidates
        }
        Item { Layout.fillWidth: true }
    }

    Flow {
        visible: root.showCandidates
        Layout.fillWidth: true
        spacing: 6
        Repeater {
            model: AnimeBrowseService.candidates.slice(0, 10)
            ClockButton {
                required property var modelData
                label: modelData.title
                variant: AnimeBrowseService.chosen?.id === modelData.id ? "filled" : "tonal"
                onClicked: {
                    AnimeBrowseService.choose(modelData);
                    root.showCandidates = false;
                }
            }
        }
    }

    StyledIndeterminateProgressBar {
        visible: AnimeBrowseService.matching || (AnimeBrowseService.chosen !== null && AnimeBrowseService.episodesBusy)
        Layout.fillWidth: true
    }

    StyledText {
        visible: AnimeBrowseService.matching || (AnimeBrowseService.chosen !== null && AnimeBrowseService.episodesBusy)
        text: AnimeBrowseService.matching ? Translation.tr("Finding this anime on the provider…") : Translation.tr("Loading episodes…")
        color: Appearance.colors.colSubtext
    }

    StyledText {
        visible: !AnimeBrowseService.matching && AnimeBrowseService.chosen === null
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: Translation.tr("Couldn't find this anime on the provider.")
        color: Appearance.colors.colSubtext
    }

    StyledText {
        visible: AnimeBrowseService.episodesError !== ""
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        text: AnimeBrowseService.episodesError
        color: Appearance.colors.colError
    }

    RowLayout {
        visible: root.episodes.length > 0
        Layout.fillWidth: true
        StyledText {
            Layout.fillWidth: true
            text: {
                const count = root.episodes.length;
                const available = count === 1 ? Translation.tr("1 episode available") : Translation.tr("%1 episodes available").arg(count);
                return root.watchedCount > 0 ? available + " · " + Translation.tr("%1 watched").arg(root.watchedCount) : available;
            }
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }
        ToolbarTextField {
            id: episodeJump
            visible: root.episodes.length > 30
            Layout.preferredWidth: 152
            Layout.preferredHeight: 36
            placeholderText: Translation.tr("Jump to episode")
            Accessible.name: placeholderText
            inputMethodHints: Qt.ImhFormattedNumbersOnly
            onAccepted: {
                const number = text.trim();
                const index = number === "" ? -1 : root.episodes.findIndex(episode => Number(episode.number) === Number(number));
                if (index >= 0) {
                    root.episodeRequested(index);
                    text = "";
                    root.refocusRequested();
                } else if (number !== "") {
                    selectAll();
                }
            }
            Keys.onEscapePressed: {
                text = "";
                root.refocusRequested();
            }
        }
    }

    Item {
        id: episodeList
        Layout.fillWidth: true
        Layout.preferredHeight: Math.max(0, root.episodes.length * root.episodeStride - 6)
        // The outer Flickable owns scrolling. Reuse a small window of rows while
        // reserving the full list height for the scroll position and keyboard jumps.
        readonly property int slots: Math.min(root.episodes.length, Math.ceil(root.viewportHeight / root.episodeStride) + 9)
        readonly property int firstIndex: Math.max(0, Math.min(root.episodes.length - slots,
            Math.floor((root.viewportTop - y) / root.episodeStride) - 4))

        Repeater {
            model: episodeList.slots

            EpisodeRow {
                id: ep
                required property int index
                readonly property int episodeIndex: episodeList.firstIndex + index
                readonly property var modelData: root.episodes[episodeIndex] ?? ({})
                readonly property var dl: AnimeBrowseService.downloadState(modelData.id)
                width: episodeList.width
                height: root.episodeRowHeight
                y: episodeIndex * root.episodeStride
                number: String(modelData.number ?? "")
                title: modelData.title || ""
                thumbnail: modelData.thumbnail || ""
                resumeText: Translation.tr("Left at %1").arg(root.clock(watchState?.position ?? 0))
                downloadText: root.dlLabel(dl)
                downloadFailed: dl?.state === "error"
                watchState: AnimeBrowseService.episodeState(String(modelData.id))
                upNext: root.historyIndex >= 0 && String(modelData.id) === root.nextId
                selected: root.cursor === episodeIndex
                busy: AnimeBrowseService.starting
                onPlayRequested: AnimeBrowseService.play(ep.modelData)
                onHovered: root.cursor = ep.episodeIndex

                ClockButton {
                    iconOnly: true
                    variant: "text"
                    symbol: !ep.dl ? "download" : ep.dl.state === "done" ? "download_done"
                        : ep.dl.state === "error" ? "refresh" : "downloading"
                    label: ep.dl?.state === "error" ? Translation.tr("Retry download")
                        : ep.dl ? root.dlLabel(ep.dl) : Translation.tr("Download this episode")
                    enabled: !ep.dl || ep.dl.state === "error"
                    onClicked: AnimeBrowseService.downloadEpisode(ep.modelData)
                }
            }
        }
    }
}
