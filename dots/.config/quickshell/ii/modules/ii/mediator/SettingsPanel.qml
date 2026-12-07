pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import Quickshell.Io

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Mediator preferences, backed by `mediator config`. Changes stay in the form until Save.
 * The backend reports whether credentials are present without reading them into the form.
 */
FocusScope {
    id: root

    signal closeRequested()

    property string section: "library"
    readonly property real formWidth: Math.max(0, Math.min(width - 32, 760))
    readonly property var s: MediatorService.settings
    property var disabledAddons: []
    property var sources: []
    property bool sourceError: false
    readonly property var addonRows: sources.filter(source => source.from === "bundled" || source.from === "yours")
    readonly property var torrentSource: sources.find(source => source.name === "torrents" && !source.from)
    readonly property var savedDisabledAddons: s.addons?.disabled ?? []
    readonly property var changedAddons: Array.from(new Set(savedDisabledAddons.concat(disabledAddons)))
        .filter(name => savedDisabledAddons.includes(name) !== disabledAddons.includes(name))
    readonly property bool jellyfinChanged: [jfUrl, jfUser, jfKey, jfInclude].some(field => field.changed)
    readonly property bool hasChanges: jellyfinChanged || changedAddons.length > 0
        || [pathAnime, pathShows, pathMovies, speed, autoFetch, alClientId, alAuto, alAddMissing,
            alRewatch, alComplete, alDates, streamHls, streamStremio, streamPrefer, streamAsk,
            streamKorean, streamArabic, streamQuality, animeDownloadQuality, loadAhead,
            syncplayDownloads, keepStreams, streamCacheLimit].some(field => field.changed)
    readonly property string sourceMessage: sourceError ? Translation.tr("Could not read the add-ons.")
        : addonRows.length > 0 && s.addons === undefined ? Translation.tr("This Mediator backend does not support add-on switches.")
        : addonRows.length > 0 ? ""
        : sourcesProc.running ? Translation.tr("Checking add-ons…")
        : Translation.tr("No streaming add-ons found.")

    function setAddonEnabled(name: string, enabled: bool): void {
        const next = root.disabledAddons.filter(addon => addon !== name);
        if (!enabled)
            next.push(name);
        root.disabledAddons = next;
    }

    function addonHint(source: var): string {
        const origin = source.from === "yours" ? Translation.tr("Custom add-on") : Translation.tr("Bundled add-on");
        const labels = {
            anime: Translation.tr("Anime"),
            movie: Translation.tr("Movies"),
            series: Translation.tr("Series")
        };
        const kinds = (source.provides ?? []).map(kind => labels[kind] ?? kind);
        const parts = [origin].concat(kinds);
        if (!root.disabledAddons.includes(source.name)) {
            if (source.state === "missing" || source.state === "broken")
                parts.push(source.detail);
            else if (kinds.length > 0 && !source.provides.includes("anime") && !streamHls.checked)
                parts.push(Translation.tr("Direct streams are off"));
        }
        return parts.filter(Boolean).join(" · ");
    }

    // A Jellyfin status line that reports something wrong, shown in the error colour.
    function jellyfinProblem(line: string): bool {
        return line === Translation.tr("Turned on, but the server URL or API key is missing, so nothing is listed.")
            || line === Translation.tr("Nothing came back from the server. Test the connection, and check the library names there are Anime, Shows and Movies.");
    }

    // Fill the fields from what the CLI reports
    function load(): void {
        const jf = root.s.jellyfin ?? {};
        jfUrl.original = jfUrl.text = jf.url ?? "";
        jfUser.original = jfUser.text = jf.username ?? "";
        jfKey.original = jfKey.text = "";
        jfKey.placeholder = jf.token_set ? Translation.tr("Saved. Type to replace it") : Translation.tr("Paste an API key from the Jellyfin dashboard");
        jfInclude.original = jfInclude.checked = jf.include ?? false;
        const lib = root.s.libraries ?? {};
        pathAnime.original = pathAnime.text = lib.anime ?? "";
        pathShows.original = pathShows.text = lib.shows ?? "";
        pathMovies.original = pathMovies.text = lib.movies ?? "";
        speed.original = speed.text = String(root.s.playback?.speed ?? 1);
        const po = root.s.posters ?? {};
        autoFetch.original = autoFetch.checked = po.auto_fetch ?? true;

        const st = root.s.streaming ?? {};
        streamHls.original = streamHls.checked = st.hls ?? false;
        streamStremio.original = streamStremio.checked = st.stremio ?? true;
        streamPrefer.original = streamPrefer.checked = st.prefer_stremio ?? false;
        streamAsk.original = streamAsk.checked = st.ask_before_torrent ?? true;
        streamKorean.original = streamKorean.checked = st.korean ?? false;
        streamArabic.original = streamArabic.checked = st.arabic ?? false;
        streamQuality.original = streamQuality.value = st.quality ?? "best";
        animeDownloadQuality.original = animeDownloadQuality.value = Config.options.mediator.animeDownloadQuality ?? "1080";
        loadAhead.original = loadAhead.value = root.s.playback?.load_ahead ?? "everything";
        syncplayDownloads.original = syncplayDownloads.checked = root.s.playback?.syncplay_downloads ?? true;
        keepStreams.original = keepStreams.checked = root.s.playback?.keep_streams ?? false;
        streamCacheLimit.original = streamCacheLimit.text = String(root.s.playback?.stream_cache_gib ?? 2);
        root.disabledAddons = root.savedDisabledAddons.slice();

        const al = root.s.anilist ?? {};
        alClientId.original = alClientId.text = al.client_id ?? "";
        alToken.original = alToken.text = "";
        alToken.placeholder = al.token_set ? Translation.tr("Saved. Paste a new token or redirected URL to replace it")
            : Translation.tr("Paste token or the full redirected URL");
        alAuto.original = alAuto.checked = al.auto ?? true;
        alAddMissing.original = alAddMissing.checked = al.add_missing ?? false;
        alRewatch.original = alRewatch.checked = al.rewatch ?? false;
        alComplete.original = alComplete.checked = al.complete ?? true;
        alDates.original = alDates.checked = al.dates ?? true;
    }

    function save(): void {
        const p = {};
        if (jfUrl.changed) p["jellyfin.url"] = jfUrl.text;
        if (jfUser.changed) p["jellyfin.username"] = jfUser.text;
        if (jfKey.text !== "") p["jellyfin.token"] = jfKey.text;
        // A new server or user means the saved user id is stale; mediator finds it again
        if (jfUrl.changed || jfUser.changed) p["jellyfin.user_id"] = "";
        if (jfInclude.changed) p["jellyfin.include"] = jfInclude.checked;
        if (pathAnime.changed) p["libraries.anime"] = pathAnime.text;
        if (pathShows.changed) p["libraries.shows"] = pathShows.text;
        if (pathMovies.changed) p["libraries.movies"] = pathMovies.text;
        if (speed.changed) p["playback.speed"] = speed.text;
        if (autoFetch.changed) p["posters.auto_fetch"] = autoFetch.checked;
        if (streamHls.changed) p["streaming.hls"] = streamHls.checked;
        if (streamStremio.changed) p["streaming.stremio"] = streamStremio.checked;
        if (streamPrefer.changed) p["streaming.prefer_stremio"] = streamPrefer.checked;
        if (streamAsk.changed) p["streaming.ask_before_torrent"] = streamAsk.checked;
        if (streamKorean.changed) p["streaming.korean"] = streamKorean.checked;
        if (streamArabic.changed) p["streaming.arabic"] = streamArabic.checked;
        if (streamQuality.changed) p["streaming.quality"] = streamQuality.value;
        if (loadAhead.changed) p["playback.load_ahead"] = loadAhead.value;
        if (syncplayDownloads.changed) p["playback.syncplay_downloads"] = syncplayDownloads.checked;
        if (keepStreams.changed) p["playback.keep_streams"] = keepStreams.checked;
        if (streamCacheLimit.changed) p["playback.stream_cache_gib"] = streamCacheLimit.text;
        for (const name of root.changedAddons)
            p["addons." + name] = !root.disabledAddons.includes(name);
        if (alClientId.changed) p["anilist.client_id"] = alClientId.text;
        if (alAuto.changed) p["anilist.auto"] = alAuto.checked;
        if (alAddMissing.changed) p["anilist.add_missing"] = alAddMissing.checked;
        if (alRewatch.changed) p["anilist.rewatch"] = alRewatch.checked;
        if (alComplete.changed) p["anilist.complete"] = alComplete.checked;
        if (alDates.changed) p["anilist.dates"] = alDates.checked;
        const savedQuality = animeDownloadQuality.changed ? animeDownloadQuality.value : null;
        if (Object.keys(p).length > 0) {
            const preferences = Config.options.mediator;
            MediatorService.saveSettings(p, ok => {
                if (ok && savedQuality !== null)
                    preferences.animeDownloadQuality = savedQuality;
            });
        } else if (savedQuality !== null) {
            Config.options.mediator.animeDownloadQuality = savedQuality;
            animeDownloadQuality.original = savedQuality;
        }
    }

    // Deferred: filling the fields while bindings that read `s` re-evaluate loops them
    onSChanged: Qt.callLater(() => {
        root.load();
        if (root.section === "streaming")
            sourcesProc.running = true;
    })
    Component.onCompleted: {
        MediatorService.jellyfinState = "";
        MediatorService.saveError = "";
        MediatorService.loadSettings();
        MediatorService.loadAniListStatus();
        root.load();
        root.forceActiveFocus();
    }

    Keys.onEscapePressed: root.closeRequested()

    Process {
        id: sourcesProc
        command: [MediatorService.binary, "sources", "--no-test", "--json"]
        stdout: StdioCollector { id: sourcesOutput }
        onExited: {
            // Missing dependencies return a nonzero exit code with a valid report.
            try {
                const report = JSON.parse(sourcesOutput.text);
                root.sources = report.sources ?? [];
                root.sourceError = false;
            } catch (error) {
                root.sourceError = true;
            }
        }
    }

    component SectionHeading: StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Appearance.colors.colOnLayer0
        font.pixelSize: Appearance.font.pixelSize.large
        font.weight: Font.DemiBold
    }

    component SettingsButton: Controls.Button {
        id: button
        property bool selected: false
        property bool primary: false

        implicitWidth: label.implicitWidth + 28
        implicitHeight: 36
        hoverEnabled: true
        opacity: enabled ? 1 : 0.55

        contentItem: StyledText {
            id: label
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: button.text
            font.weight: button.selected || button.primary ? Font.Medium : Font.Normal
            color: button.primary ? Appearance.colors.colOnPrimary
                : button.selected ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer0
        }
        background: Rectangle {
            radius: Appearance.rounding.full
            color: button.primary ? (button.hovered ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimary)
                : button.selected ? Appearance.colors.colSecondaryContainer
                : button.hovered ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
            border.width: button.visualFocus ? 2 : 0
            border.color: button.selected || button.primary ? label.color : Appearance.colors.colPrimary
        }
    }

    ColumnLayout {
        id: header
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
        width: root.formWidth
        spacing: 16

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            SettingsButton {
                text: Translation.tr("Back")
                onClicked: root.closeRequested()
            }
            StyledText {
                text: Translation.tr("Settings")
                color: Appearance.colors.colOnLayer0
                font.pixelSize: 30
                font.weight: Font.DemiBold
            }
            StyledText {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
                text: root.hasChanges && !MediatorService.saving ? Translation.tr("Unsaved changes") : ""
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.small
            }
            SettingsButton {
                implicitHeight: 40
                text: MediatorService.saving ? Translation.tr("Saving…") : Translation.tr("Save")
                primary: root.hasChanges
                enabled: root.hasChanges && !MediatorService.saving
                onClicked: root.save()
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: text !== ""
            text: MediatorService.saveError
            wrapMode: Text.Wrap
            color: Appearance.m3colors.m3error
        }

        Flow {
            Layout.fillWidth: true
            spacing: 8

            Repeater {
                model: [
                    { id: "library", label: Translation.tr("Library") },
                    { id: "streaming", label: Translation.tr("Streaming") },
                    { id: "playback", label: Translation.tr("Playback") },
                    { id: "jellyfin", label: "Jellyfin" },
                    { id: "anilist", label: "AniList" }
                ]

                SettingsButton {
                    id: sectionButton
                    required property var modelData
                    text: modelData.label
                    selected: root.section === modelData.id
                    Accessible.role: Accessible.PageTab
                    Accessible.checked: selected
                    onClicked: {
                        if (root.section === modelData.id)
                            return;
                        root.section = modelData.id;
                        scroller.contentY = 0;
                        if (root.section === "streaming")
                            sourcesProc.running = true;
                    }
                }
            }
        }
    }

    Flickable {
        id: scroller
        anchors { left: parent.left; right: parent.right; top: header.bottom; bottom: parent.bottom }
        contentWidth: width
        contentHeight: column.implicitHeight + 32
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}

        ColumnLayout {
            id: column
            width: root.formWidth
            x: (scroller.width - width) / 2
            y: 16

            ColumnLayout {
                visible: root.section === "library"
                Layout.fillWidth: true
                spacing: 16

                SectionHeading { text: Translation.tr("Folders") }

                SettingsField { id: pathAnime; label: Translation.tr("Anime folder"); placeholder: "~/Videos/Anime" }
                SettingsField { id: pathShows; label: Translation.tr("Shows folder"); placeholder: "~/Videos/Shows" }
                SettingsField { id: pathMovies; label: Translation.tr("Movies folder"); placeholder: "~/Videos/Movies" }

                SettingsToggle {
                    id: autoFetch
                    label: Translation.tr("Fetch missing posters automatically")
                    hint: Translation.tr("Looks them up online while the browser is open.")
                }
            }

            ColumnLayout {
                visible: root.section === "streaming"
                Layout.fillWidth: true
                spacing: 16

                SectionHeading { text: Translation.tr("Movies and series") }

                SettingsToggle {
                    id: streamHls
                    label: Translation.tr("Direct streams")
                    hint: Translation.tr("Use enabled direct-stream add-ons for movies and series.")
                }
                SettingsToggle {
                    id: streamStremio
                    label: Translation.tr("Stremio torrents")
                    hint: root.torrentSource?.state === "missing"
                        ? Translation.tr("The Stremio streaming server is missing.")
                        : Translation.tr("Allow Stremio torrent sources for movies and series.")
                }
                SettingsToggle {
                    id: streamPrefer
                    enabled: streamStremio.checked
                    opacity: streamStremio.checked ? 1 : 0.45
                    label: Translation.tr("Prefer Stremio for higher quality")
                    hint: Translation.tr("Tries torrents first and picks the highest resolution with healthy seeders. Slower to start; direct streams become the fallback. Applies to playing and downloading.")
                }
                SettingsToggle {
                    id: streamAsk
                    enabled: streamHls.checked && streamStremio.checked
                    opacity: streamHls.checked && streamStremio.checked ? 1 : 0.45
                    label: Translation.tr("Ask before switching to a torrent")
                    hint: Translation.tr("When a direct stream fails, say so and let you choose a torrent instead of switching on its own.")
                }

                SectionHeading { text: Translation.tr("Sections") }

                SettingsToggle {
                    id: streamKorean
                    label: Translation.tr("Korean section")
                    hint: Translation.tr("Show a Korean tab in Streaming, with dramas and films from the KissKH add-on.")
                }
                SettingsToggle {
                    id: streamArabic
                    label: Translation.tr("Arabic section")
                    hint: Translation.tr("Show an Arabic tab in Streaming. It needs an Arabic add-on address in the Stremio settings.")
                }

                SettingsChoice {
                    id: streamQuality
                    label: Translation.tr("Default direct stream quality")
                    options: [
                        { value: "best", label: Translation.tr("Best available") },
                        { value: "1080", label: "1080p" },
                        { value: "720", label: "720p" },
                        { value: "480", label: "480p" },
                        { value: "lowest", label: Translation.tr("Lowest available") }
                    ]
                }

                SectionHeading { text: Translation.tr("Anime downloads"); Layout.topMargin: 8 }

                SettingsChoice {
                    id: animeDownloadQuality
                    label: Translation.tr("Saved video quality")
                    options: [
                        { value: "1080", label: Translation.tr("Original"),
                            hint: Translation.tr("Keeps the best available stream at its original resolution.") },
                        { value: "720", label: "720p",
                            hint: Translation.tr("Downscales after download to save disk space.") },
                        { value: "480", label: "480p",
                            hint: Translation.tr("Downscales after download to save disk space.") }
                    ]
                }

                SectionHeading { text: Translation.tr("Add-ons"); Layout.topMargin: 8 }

                StyledText {
                    Layout.fillWidth: true
                    visible: root.sourceMessage !== ""
                    text: root.sourceMessage
                    color: Appearance.colors.colSubtext
                    wrapMode: Text.Wrap
                }

                SettingsButton {
                    visible: root.sourceError
                    enabled: !sourcesProc.running
                    text: Translation.tr("Retry")
                    onClicked: sourcesProc.running = true
                }

                Repeater {
                    model: root.addonRows

                    SettingsToggle {
                        id: addonToggle
                        required property var modelData
                        label: modelData.label || modelData.name
                        hint: root.addonHint(modelData)
                        checked: !root.disabledAddons.includes(modelData.name)
                        enabled: root.s.addons !== undefined
                        onToggled: value => {
                            root.setAddonEnabled(modelData.name, value);
                            checked = Qt.binding(() => !root.disabledAddons.includes(modelData.name));
                        }
                    }
                }
            }

            ColumnLayout {
                visible: root.section === "playback"
                Layout.fillWidth: true
                spacing: 16

                SectionHeading { text: Translation.tr("Playback preferences") }

                SettingsField {
                    id: speed
                    label: Translation.tr("Default speed")
                    placeholder: "1.0"
                    hint: Translation.tr("Per-library speeds in the config file still win.")
                }
                SettingsChoice {
                    id: loadAhead
                    label: Translation.tr("Load ahead while streaming")
                    options: [
                        { value: "everything", label: Translation.tr("Everything"),
                            hint: Translation.tr("Loads far ahead and starts on the next episode early. Smoothest. Applies the next time you press play.") },
                        { value: "episode", label: Translation.tr("This episode only"),
                            hint: Translation.tr("The next episode waits until you reach it, so expect a short pause between episodes. Applies the next time you press play.") },
                        { value: "saver", label: Translation.tr("Data saver"),
                            hint: Translation.tr("Loads about a minute ahead and no next episode. May buffer more on a weak connection. Applies the next time you press play.") }
                    ]
                }
                SettingsToggle {
                    id: keepStreams
                    label: Translation.tr("Keep streamed episodes")
                    hint: Translation.tr("Reuse direct-stream data already loaded for the previous, current, and next episodes.")
                }
                SettingsField {
                    id: streamCacheLimit
                    label: Translation.tr("Stream cache limit (GiB)")
                    placeholder: "2"
                    hint: Translation.tr("Total across all shows. Lowering the limit removes the oldest cached data first.")
                }

                SettingsToggle {
                    id: together
                    label: Translation.tr("Watch Together (Syncplay)")
                    hint: Translation.tr("Plays through Syncplay for this shell session: local files, and streamed movies, shows and anime (at normal speed). A friend needs the same stream to join: local files by name, streams by link.")
                    checked: MediatorService.watchTogether
                    original: MediatorService.watchTogether
                    onCheckedChanged: {
                        if (MediatorService.watchTogether !== checked)
                            MediatorService.watchTogether = checked;
                    }
                }
                SettingsToggle {
                    id: syncplayDownloads
                    label: Translation.tr("Play downloads in Watch Together")
                    hint: Translation.tr("Plays a downloaded episode from disk instead of streaming it. A friend needs the same file name to join; turn this off when they only have the stream.")
                }
            }

            ColumnLayout {
                visible: root.section === "jellyfin"
                Layout.fillWidth: true
                spacing: 16

                SectionHeading { text: Translation.tr("Server connection") }

                SettingsField {
                    id: jfUrl
                    label: Translation.tr("Server URL")
                    placeholder: "https://jellyfin.example.com"
                    hint: Translation.tr("Include the port if it is not 80 or 443.")
                }
                SettingsField {
                    id: jfUser
                    label: Translation.tr("Username")
                    placeholder: Translation.tr("Your Jellyfin user")
                    hint: Translation.tr("Used to find your account when you paste an API key.")
                }
                SettingsField {
                    id: jfKey
                    label: Translation.tr("API key")
                    secret: true
                    hint: Translation.tr("Dashboard → API Keys → +. It is stored in mediator's config, readable only by you.")
                }
                SettingsToggle {
                    id: jfInclude
                    label: Translation.tr("Show Jellyfin in the library")
                    hint: Translation.tr("Adds the server's Anime, Shows and Movies next to your local files, tagged Jellyfin.")
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    visible: text !== ""
                    readonly property int loaded: MediatorService.titles.filter(t => t.source === "jellyfin").length
                    text: {
                        if (root.jellyfinChanged)
                            return "";
                        if (jfInclude.original && !(root.s.jellyfin?.configured ?? false))
                            return Translation.tr("Turned on, but the server URL or API key is missing, so nothing is listed.");
                        if (jfInclude.original)
                            return loaded > 0 ? Translation.tr("%1 titles from Jellyfin are in your library.").arg(loaded)
                                : MediatorService.loading ? Translation.tr("Loading the server's titles…")
                                : Translation.tr("Nothing came back from the server. Test the connection, and check the library names there are Anime, Shows and Movies.");
                        if (MediatorService.jellyfinState === "ok")
                            return Translation.tr("Connected. Turn this on to list the server's titles.");
                        return "";
                    }
                    color: root.jellyfinProblem(text) ? Appearance.m3colors.m3error : Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 14
                    Rectangle {
                        implicitWidth: testText.implicitWidth + 36
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        opacity: root.jellyfinChanged ? 0.5 : 1
                        color: testArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                        StyledText {
                            id: testText
                            anchors.centerIn: parent
                            text: Translation.tr("Test connection")
                            color: Appearance.colors.colOnLayer0
                        }
                        MouseArea {
                            id: testArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !root.jellyfinChanged
                            cursorShape: Qt.PointingHandCursor
                            onClicked: MediatorService.testJellyfin()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: root.jellyfinChanged && MediatorService.jellyfinState === "" ? Translation.tr("Save first, then test.")
                            : MediatorService.jellyfinMessage
                        color: MediatorService.jellyfinState === "ok" ? Appearance.colors.colPrimary
                             : MediatorService.jellyfinState === "failed" ? Appearance.m3colors.m3error
                             : Appearance.colors.colSubtext
                    }
                }
            }

            ColumnLayout {
                visible: root.section === "anilist"
                Layout.fillWidth: true
                spacing: 16

                SectionHeading { text: Translation.tr("Account and sync") }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    Rectangle {
                        implicitWidth: consentText.implicitWidth + 34
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        color: consentArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                        StyledText {
                            id: consentText
                            anchors.centerIn: parent
                            text: Translation.tr("Open AniList consent")
                            color: Appearance.colors.colOnLayer0
                        }
                        MouseArea {
                            id: consentArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            enabled: !MediatorService.anilistBusy
                            onClicked: MediatorService.openAniListConsent()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: MediatorService.anilistBusy && MediatorService.anilistAction === "status"
                            ? Translation.tr("Checking…") : Translation.tr("The browser opens AniList's official authorization page.")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        wrapMode: Text.Wrap
                    }
                }
                SettingsField {
                    id: alClientId
                    label: Translation.tr("Public client ID (optional)")
                    placeholder: Translation.tr("Leave empty to use Mediator's built-in app")
                    hint: Translation.tr("Only the public numeric id is needed; the app secret is not used.")
                }
                SettingsField {
                    id: alToken
                    label: Translation.tr("Token or redirected URL")
                    secret: true
                    hint: Translation.tr("Paste the token or the full URL after consent. It is sent to mediator through stdin and never appears in arguments.")
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    Rectangle {
                        implicitWidth: connectText.implicitWidth + 34
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        opacity: MediatorService.anilistBusy ? 0.45 : 1
                        color: connectArea.containsMouse ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimary
                        StyledText {
                            id: connectText
                            anchors.centerIn: parent
                            text: MediatorService.anilistBusy && MediatorService.anilistAction === "login" ? Translation.tr("Connecting…") : Translation.tr("Connect")
                            color: Appearance.colors.colOnPrimary
                            font.weight: Font.Medium
                        }
                        MouseArea {
                            id: connectArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !MediatorService.anilistBusy
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                MediatorService.connectAniList(alToken.text);
                                alToken.text = "";
                            }
                        }
                    }
                    Rectangle {
                        implicitWidth: logoutText.implicitWidth + 34
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        visible: Boolean(MediatorService.anilistStatus.token_set || MediatorService.anilistStatus.configured)
                        color: logoutArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                        StyledText { id: logoutText; anchors.centerIn: parent; text: Translation.tr("Disconnect"); color: Appearance.colors.colOnLayer0 }
                        MouseArea {
                            id: logoutArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !MediatorService.anilistBusy
                            cursorShape: Qt.PointingHandCursor
                            onClicked: MediatorService.logoutAniList()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: MediatorService.anilistError !== "" ? MediatorService.anilistError
                            : MediatorService.anilistMessage
                        color: MediatorService.anilistError !== "" ? Appearance.m3colors.m3error : Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        wrapMode: Text.Wrap
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    Rectangle {
                        implicitWidth: syncText.implicitWidth + 34
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        opacity: MediatorService.anilistBusy ? 0.45 : 1
                        color: syncArea.containsMouse ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimary
                        StyledText {
                            id: syncText
                            anchors.centerIn: parent
                            text: MediatorService.anilistBusy && MediatorService.anilistAction === "sync-all" ? Translation.tr("Syncing…") : Translation.tr("Sync library")
                            color: Appearance.colors.colOnPrimary
                            font.weight: Font.Medium
                        }
                        MouseArea {
                            id: syncArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !MediatorService.anilistBusy && Boolean(MediatorService.anilistStatus.ok)
                            cursorShape: Qt.PointingHandCursor
                            onClicked: MediatorService.syncAniListAll()
                        }
                    }
                    Rectangle {
                        implicitWidth: retryText.implicitWidth + 34
                        implicitHeight: 38
                        radius: Appearance.rounding.full
                        opacity: MediatorService.anilistBusy ? 0.45 : 1
                        color: retryArea.containsMouse ? Appearance.colors.colLayer2 : Appearance.colors.colLayer1
                        StyledText {
                            id: retryText
                            anchors.centerIn: parent
                            text: MediatorService.anilistBusy && MediatorService.anilistAction === "sync-pending" ? Translation.tr("Retrying…") : Translation.tr("Retry pending")
                            color: Appearance.colors.colOnLayer0
                        }
                        MouseArea {
                            id: retryArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !MediatorService.anilistBusy && MediatorService.anilistStatus.pending > 0
                            cursorShape: Qt.PointingHandCursor
                            onClicked: MediatorService.retryAniList()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: MediatorService.anilistStatus.pending > 0
                            ? (MediatorService.anilistStatus.pending === 1 ? Translation.tr("%1 pending update") : Translation.tr("%1 pending updates")).arg(MediatorService.anilistStatus.pending)
                            : ""
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                }
                SettingsToggle {
                    id: alAuto
                    label: Translation.tr("Sync automatically when anime is marked watched")
                    hint: Translation.tr("Failed pushes remain pending so Retry pending can send them later.")
                }
                SettingsToggle {
                    id: alAddMissing
                    label: Translation.tr("Add anime missing from my AniList")
                    hint: Translation.tr("When off, only entries already on your list are updated.")
                }
                SettingsToggle {
                    id: alRewatch
                    label: Translation.tr("Track rewatches")
                    hint: Translation.tr("Allow a completed entry to start again from episode one.")
                }
                SettingsToggle {
                    id: alComplete
                    label: Translation.tr("Mark entries completed at the final episode")
                }
                SettingsToggle {
                    id: alDates
                    label: Translation.tr("Set started and completed dates")
                }
            }
        }
    }

}
