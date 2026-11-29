pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * One game: the banner with Play, then how it launches (runner, Proton build, GameMode,
 * MangoHud, gamescope, arguments, environment), its Wine prefix tools, artwork, the last
 * run's log, and the info and actions column.
 */
Item {
    id: root

    property var store
    readonly property var game: { const _ = root.store?.artRev; return root.store?.selected ?? null; }
    readonly property string src: root.game?.source ?? ""
    readonly property bool isWindows: ["windows", "epic", "gog", "amazon"].indexOf(root.src) >= 0 && root.game?.platform !== "linux"
    readonly property bool isOwn: (root.game?.id ?? "").startsWith("local:")
    readonly property var opts: { const _ = root.store?.artRev; return root.game?.options ?? {}; }

    property var runners: ({ protons: [], wines: [], dxvk: [], vkd3d: [], nvapi: [], umu: false, wine: "", gamescope: false, mangohud: false, gamemode: false, winetricks: false, protontricks: false })
    /// The runner this game resolves to right now (from the helper): umu | proton | wine
    readonly property string effectiveRunner: root.preview?.runner ?? ""
    readonly property bool usesProton: root.effectiveRunner === "umu" || root.effectiveRunner === "proton"
    readonly property bool usesWine: root.effectiveRunner === "wine"
    /// umu runs the winetricks inside its Proton build; the other runners need the system one
    readonly property bool hasWinetricks: root.effectiveRunner === "umu" || !!root.runners.winetricks
    /// The game's entry in the umu fix database: {id, title}, or null
    property var fix: null

    component Label: StyledText {
        Layout.topMargin: 6
        color: Appearance.colors.colOnLayer2
        font.pixelSize: Appearance.font.pixelSize.small
        font.variableAxes: ({ "wght": 600 })
    }

    /// An on/off chip for one launch flag
    component FlagChip: RippleButton {
        id: flag
        required property var modelData
        readonly property bool on: !!root.opt(flag.modelData.key)
        implicitHeight: 34
        implicitWidth: flagRow.implicitWidth + 26
        buttonRadius: Appearance.rounding.full
        colBackground: flag.on ? Appearance.colors.colSecondaryContainer : Appearance.colors.colLayer3
        colBackgroundHover: flag.on ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer3Hover
        colRipple: flag.on ? Appearance.colors.colSecondaryContainerActive : Appearance.colors.colLayer3Active
        onClicked: root.setOpt(flag.modelData.key, !flag.on)
        StyledToolTip {
            text: flag.modelData.hint ?? ""
            extraVisibleCondition: (flag.modelData.hint ?? "").length > 0
        }
        contentItem: Item {
            RowLayout {
                id: flagRow
                anchors.centerIn: parent
                spacing: 6
                MaterialSymbol {
                    text: flag.on ? "check" : "add"
                    iconSize: 17
                    color: flag.on ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3
                }
                StyledText {
                    text: flag.modelData.label
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: flag.on ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3
                }
            }
        }
    }
    /// This game's gamescope options, while it runs inside gamescope
    component GamescopeOptions: GcGamescopeOptions {
        Layout.fillWidth: true
        visible: !!root.opt("gamescope") && root.runners.gamescope
        value: root.shownGamescopeArgs
        defaultValue: root.inheritedGamescopeArgs
        display: root.runners.display ?? ({})
        // The inherited value is never pinned to the game
        onEdited: args => root.setOpt("gamescopeArgs",
            ["", root.inheritedGamescopeArgs].includes(args.trim()) ? "default" : args)
    }
    component GpuOptions: GcGpuOptions {
        Layout.fillWidth: true
        perGame: true
        gpus: root.runners.gpus ?? []
        value: root.opts.gpu ?? "default"
        onPicked: v => root.setOpt("gpu", v)
    }
    property var preview: null
    property string logText: ""
    property string logPath: ""
    property var verbJob: null

    function opt(key: string): var {
        const v = root.opts[key];
        return v === undefined ? root.store.setting(key) : v;
    }
    function setOpt(key: string, value: var): void {
        root.store.setOption(root.game.id, key, value);
        previewTimer.restart();
    }
    /// The first of these gamescope options that was really chosen, else the display's default
    /// ("-f" was the old default, saved by the field on its own); as in gc_launch.gamescope_args.
    function gamescopeArgs(candidates: var): string {
        const chosen = candidates.find(v => v && !["", "default", "-f"].includes(v.trim()));
        return chosen ?? (root.runners.gamescopeDefault || "-f");
    }
    readonly property string inheritedGamescopeArgs: root.gamescopeArgs([root.store.setting("gamescopeArgs")])
    readonly property string shownGamescopeArgs: root.gamescopeArgs([root.opts.gamescopeArgs, root.store.setting("gamescopeArgs")])

    function refreshPreview(): void {
        if (!root.game)
            return;
        root.store.backend.request("command_preview", { gameId: root.game.id }, {
            done: m => root.preview = m,
            error: e => root.preview = { error: e }
        });
        root.refreshFix();
    }
    function refreshFix(): void {
        const gid = root.game?.id ?? "";
        if (!root.isWindows) {
            root.fix = null;
            return;
        }
        root.store.backend.request("game_fix", { gameId: gid }, {
            done: m => {
                if (root.game?.id === gid)
                    root.fix = m.fix ?? null;
            }
        });
    }
    function loadLog(): void {
        if (!root.game)
            return;
        root.store.backend.request("log", { gameId: root.game.id }, {
            done: m => {
                root.logText = m.text ?? "";
                root.logPath = m.path ?? "";
            }
        });
    }
    function tool(name: string, verbs: var): void {
        const busyKey = verbs && verbs.length ? verbs.join(" ") : "";
        if (busyKey)
            root.verbJob = busyKey;
        let told = false;
        root.store.backend.request("prefix_tool", { gameId: root.game.id, tool: name, verbs: verbs ?? [] }, {
            progress: m => {
                // The first run may have to fetch Proton before the tool can open
                if (m.download && !told)
                    root.store.toast(Translation.tr("Getting Proton first. The tool opens when it is ready."), "download", "", null);
                told = told || !!m.download;
            },
            done: () => {
                if (busyKey) {
                    root.verbJob = null;
                    root.store.toast(Translation.tr("winetricks finished: %1").arg(busyKey), "check_circle", "", null);
                }
            },
            error: e => {
                root.verbJob = null;
                root.store.toast(e, "error", "", null);
            }
        });
    }
    function steam(action: string): void {
        root.store.backend.request("steam", { appid: root.game.appid, action: action }, {});
    }

    readonly property bool steamNative: root.game ? (root.store.compat[root.game.id]?.native ?? false) : false
    /// The launch options line for Steam: Proton switches and this game's variables, the
    /// wrappers, %command%, then the game's arguments
    readonly property string steamLaunchOptions: {
        const gpuEnv = root.runners.gpuEnv ?? {};
        // First, so the game's own variables win; a card that is gone counts as "auto"
        const env = Object.entries(gpuEnv[root.opt("gpu") || "auto"] ?? gpuEnv.auto ?? {}).map(e => e[0] + "=" + e[1]);
        if (!root.steamNative) {
            if (root.opt("wined3d"))
                env.push("PROTON_USE_WINED3D=1");
            if (root.opt("nvapi"))
                env.push("PROTON_ENABLE_NVAPI=1");
            if (root.opt("esync") === false)
                env.push("PROTON_NO_ESYNC=1", "PROTON_NO_FSYNC=1");
            if (root.opt("protonWayland"))
                env.push("PROTON_ENABLE_WAYLAND=1");
            if (root.opt("protonLog"))
                env.push("PROTON_LOG=1");
        }
        const userEnv = typeof root.opts.env === "string" ? root.opts.env.trim() : "";
        if (userEnv)
            env.push(userEnv);
        if (root.opt("mangohud") && (root.runners.mangohudConfig ?? "") !== "")
            env.push("MANGOHUD_CONFIGFILE=" + root.runners.mangohudConfig);
        const parts = env.slice();
        if (root.opt("gamescope") && root.runners.gamescope)
            parts.push("gamescope " + root.shownGamescopeArgs + (root.opt("mangohud") ? " --mangoapp" : "") + " --");
        if (root.opt("gamemode"))
            parts.push("gamemoderun");
        if (root.opt("mangohud") && !(root.opt("gamescope") && root.runners.gamescope))
            parts.push("mangohud");
        parts.push("%command%");
        const args = typeof root.opts.args === "string" ? root.opts.args.trim() : "";
        if (args)
            parts.push(args);
        return parts.join(" ");
    }
    /// What Steam has now, and whether it is running (then the file can't be written)
    property var steamCurrent: ({ value: "", running: false, loaded: false })
    function loadSteamOptions(): void {
        if (root.src !== "steam")
            return;
        root.store.backend.request("steam_launch_options", { appid: root.game.appid }, {
            done: m => root.steamCurrent = { value: m.value ?? "", running: !!m.running, loaded: true },
            error: () => root.steamCurrent = { value: "", running: false, loaded: false }
        });
    }
    function applySteamOptions(closeSteam: bool): void {
        root.store.backend.request("steam_set_launch_options", { appid: root.game.appid, value: root.steamLaunchOptions, closeSteam: closeSteam }, {
            done: () => {
                root.store.toast(Translation.tr("Launch options saved in Steam"), "check_circle", "", null);
                root.loadSteamOptions();
            },
            error: e => {
                if (String(e).indexOf("Steam is running") === 0)
                    root.store.toast(Translation.tr("Steam is running and would undo the change when it quits."), "info",
                        Translation.tr("Close Steam and save"), () => root.applySteamOptions(true));
                else
                    root.store.toast(e, "error", "", null);
                root.loadSteamOptions();
            }
        });
    }

    Component.onCompleted: {
        root.store.backend.request("runners", {}, { done: m => root.runners = m });
        root.loadSteamOptions();
        root.refreshPreview();
        root.loadLog();
    }
    // Only a different game reloads the preview and log (artRev ticks re-evaluate `game`)
    property string _shownId: ""
    onGameChanged: {
        const gid = root.game?.id ?? "";
        if (gid === root._shownId)
            return;
        root._shownId = gid;
        root.loadSteamOptions();
        root.refreshPreview();
        root.loadLog();
    }

    Timer {
        id: previewTimer
        interval: 400
        onTriggered: root.refreshPreview()
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: page.implicitHeight + 40
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}

        ColumnLayout {
            id: page
            width: flick.width
            spacing: 22

            // Banner
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: hero.implicitHeight + 20

                GcHero {
                    id: hero
                    x: 18
                    y: 18
                    width: parent.width - 36
                    store: root.store
                    game: root.game
                    caption: root.game ? (root.src === "emulator" ? (root.game.system || "") : root.store.sourceLabel(root.src)) : ""
                    showDetailsButton: false
                }

                GcButton {
                    x: 34
                    y: 34
                    kind: "surface"
                    iconName: "arrow_back"
                    colBackground: ColorUtils.transparentize("#0b0b0d", 0.55)
                    colBackgroundHover: ColorUtils.transparentize("#0b0b0d", 0.35)
                    onClicked: root.store.page = "library"
                    contentItem: MaterialSymbol {
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        text: "arrow_back"
                        iconSize: 22
                        color: "#ffffff"
                    }
                }
            }

            // Install progress
            GcCard {
                id: installCard
                Layout.fillWidth: true
                Layout.leftMargin: 18
                Layout.rightMargin: 18
                readonly property var job: root.game ? (root.store.jobs[root.game.id] ?? null) : null
                visible: job !== null
                title: Translation.tr("Installing")
                subtitle: job?.text ?? ""
                icon: "download"
                headerExtra: GcButton {
                    kind: "text"
                    label: Translation.tr("Cancel")
                    onClicked: root.store.cancelJob(root.game.id)
                }
                StyledProgressBar {
                    Layout.fillWidth: true
                    value: (installCard.job?.percent ?? 0) / 100
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 18
                Layout.rightMargin: 18
                spacing: 18

                // ───────── main column ─────────
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: 18

                    // Steam: launch options are Steam's, so offer the string to paste
                    GcCard {
                        Layout.fillWidth: true
                        visible: root.src === "steam"
                        title: Translation.tr("Launch")
                        subtitle: Translation.tr("Steam starts this game. Choose what it runs with, then save the line in Steam (Steam has to be closed for that).")
                        icon: "rocket_launch"

                        GpuOptions {
                            note: Translation.tr("Steam uses this once you save the launch line below.")
                        }
                        GcToggleRow {
                            iconName: "speed"
                            label: "GameMode"
                            description: Translation.tr("Full CPU speed while the game runs")
                            isOn: !!root.opt("gamemode")
                            enabled: root.runners.gamemode
                            onFlipped: v => root.setOpt("gamemode", v)
                        }
                        GcToggleRow {
                            iconName: "monitoring"
                            label: "MangoHud"
                            description: Translation.tr("FPS, frame time and temperatures over the game")
                            isOn: !!root.opt("mangohud")
                            enabled: root.runners.mangohud
                            onFlipped: v => root.setOpt("mangohud", v)
                        }
                        GcToggleRow {
                            iconName: "aspect_ratio"
                            label: "gamescope"
                            description: root.runners.gamescope ? Translation.tr("Run inside gamescope (fixed resolution, FSR, frame limit)") : Translation.tr("Not installed. Get it on the Tools page.")
                            isOn: !!root.opt("gamescope") && root.runners.gamescope
                            enabled: root.runners.gamescope
                            onFlipped: v => root.setOpt("gamescope", v)
                        }
                        GamescopeOptions {}
                        Flow {
                            Layout.fillWidth: true
                            visible: !root.steamNative
                            spacing: 8
                            Repeater {
                                model: [
                                    { key: "esync", label: "esync / fsync", hint: Translation.tr("Faster Wine synchronisation. Turn off if the game hangs.") },
                                    { key: "wined3d", label: "WineD3D", hint: Translation.tr("OpenGL instead of DXVK, for games DXVK breaks") },
                                    { key: "nvapi", label: "NVAPI", hint: Translation.tr("DLSS and Reflex on NVIDIA GPUs") },
                                    { key: "protonWayland", label: Translation.tr("Native Wayland"), hint: Translation.tr("Wine's Wayland driver instead of XWayland (newer Proton builds)") },
                                    { key: "protonLog", label: Translation.tr("Debug log"), hint: Translation.tr("Proton writes steam-<appid>.log to your home directory") }
                                ]
                                delegate: FlagChip {}
                            }
                        }
                        GcField {
                            Layout.fillWidth: true
                            label: Translation.tr("Environment variables")
                            mono: true
                            text: typeof root.opts.env === "string" ? root.opts.env : ""
                            placeholder: "DXVK_ASYNC=1 PROTON_ENABLE_NVAPI=1"
                            input.onEditingFinished: root.setOpt("env", text.length ? text : "default")
                        }
                        GcField {
                            Layout.fillWidth: true
                            label: Translation.tr("Game arguments")
                            mono: true
                            text: root.opts.args ?? ""
                            placeholder: "-dx11 -skipintro"
                            input.onEditingFinished: root.setOpt("args", text.length ? text : "default")
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 46
                                radius: Appearance.rounding.normal
                                color: Appearance.colors.colLayer3
                                StyledText {
                                    anchors.fill: parent
                                    anchors.leftMargin: 16
                                    anchors.rightMargin: 16
                                    verticalAlignment: Text.AlignVCenter
                                    text: root.steamLaunchOptions
                                    elide: Text.ElideRight
                                    font.family: Appearance.font.family.monospace
                                    color: Appearance.colors.colOnLayer3
                                }
                            }
                            GcButton {
                                kind: "filled"
                                iconName: "save"
                                label: Translation.tr("Save in Steam")
                                implicitHeight: 46
                                enabled: root.steamCurrent.loaded && root.steamCurrent.value !== root.steamLaunchOptions
                                onClicked: root.applySteamOptions(false)
                            }
                            GcButton {
                                kind: "tonal"
                                iconName: "content_copy"
                                label: ""
                                implicitHeight: 46
                                onClicked: {
                                    Quickshell.clipboardText = root.steamLaunchOptions;
                                    root.store.toast(Translation.tr("Copied. Paste it in Steam → Properties → Launch options"), "content_copy", Translation.tr("Open properties"), () => root.steam("properties"));
                                }
                            }
                        }
                        StyledText {
                            visible: root.steamCurrent.loaded
                            Layout.fillWidth: true
                            wrapMode: Text.WrapAnywhere
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.small
                            text: root.steamCurrent.value === root.steamLaunchOptions ? Translation.tr("Steam has these launch options.")
                                : root.steamCurrent.value.length ? Translation.tr("In Steam now: %1").arg(root.steamCurrent.value)
                                : Translation.tr("Steam has no launch options for this game yet.")
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: 8
                            GcButton { kind: "surface"; iconName: "settings"; label: Translation.tr("Properties"); onClicked: root.steam("properties") }
                            GcButton { kind: "surface"; iconName: "verified"; label: Translation.tr("Verify files"); enabled: root.game?.installed ?? false; onClicked: root.steam("validate") }
                            GcButton { kind: "surface"; iconName: "photo_library"; label: Translation.tr("Screenshots"); onClicked: root.steam("screenshots") }
                            GcButton { kind: "surface"; iconName: "storefront"; label: Translation.tr("Store page"); onClicked: root.steam("store") }
                            GcButton { kind: "surface"; iconName: "wine_bar"; label: "Protontricks"; enabled: (root.game?.installed ?? false) && !!root.runners.protontricks; onClicked: root.tool("protontricks", []) }
                        }
                        StyledText {
                            visible: !root.runners.protontricks
                            Layout.fillWidth: true
                            wrapMode: Text.Wrap
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.small
                            text: Translation.tr("Protontricks isn't installed. Get it on the Tools page.")
                        }
                    }

                    GcProtonDbCard {
                        Layout.fillWidth: true
                        visible: root.src === "steam" && !root.steamNative
                        store: root.store
                        game: root.game
                    }

                    // Everything Games launches itself
                    GcCard {
                        Layout.fillWidth: true
                        visible: root.src !== "steam"
                        title: Translation.tr("Launch")
                        subtitle: root.isWindows ? Translation.tr("How this Windows game runs. Settings left on Default follow Settings → Defaults.") : ""
                        icon: "rocket_launch"
                        headerExtra: GcButton {
                            visible: Object.keys(root.opts).length > 0
                            kind: "text"
                            iconName: "restart_alt"
                            label: Translation.tr("Reset")
                            onClicked: {
                                for (const k of ["runner", "proton", "wine", "dxvk", "vkd3d", "nvapiDll", "esync", "wined3d", "nvapi", "protonWayland", "protonLog", "gamemode", "mangohud", "gamescope", "gamescopeArgs", "gpu", "umuFixes", "args", "env"])
                                    root.store.setOption(root.game.id, k, "default");
                                previewTimer.restart();
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: root.isWindows
                            spacing: 8
                            StyledText {
                                text: Translation.tr("Runner")
                                color: Appearance.colors.colOnLayer2
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.variableAxes: ({ "wght": 600 })
                            }
                            GcChoice {
                                Layout.fillWidth: true
                                small: true
                                value: root.opts.runner ?? "default"
                                options: [
                                    { value: "default", label: Translation.tr("Default") },
                                    { value: "auto", label: Translation.tr("Automatic") },
                                    { value: "umu", label: "Proton (umu)", enabled: root.runners.umu, hint: root.runners.umu ? "" : Translation.tr("umu-launcher is not installed") },
                                    { value: "proton", label: "Proton", enabled: root.runners.protons.length > 0 },
                                    { value: "wine", label: root.runners.wine ? root.runners.wine : "Wine", enabled: root.runners.wine.length > 0 }
                                ]
                                onPicked: v => root.setOpt("runner", v)
                            }
                            GcToggleRow {
                                visible: root.effectiveRunner === "umu" && root.fix !== null
                                iconName: "healing"
                                label: Translation.tr("Fixes for this game")
                                description: Translation.tr("Found in the umu database as %1 (%2). GE-Proton and UMU-Proton apply them.").arg(root.fix?.title ?? "").arg(root.fix?.id ?? "")
                                isOn: root.opts.umuFixes !== "off"
                                onFlipped: v => root.setOpt("umuFixes", v ? "default" : "off")
                            }
                            // Proton (umu or direct)
                            Label { text: Translation.tr("Proton build"); visible: root.usesProton && root.runners.protons.length > 0 }
                            GcChoice {
                                Layout.fillWidth: true
                                visible: root.usesProton && root.runners.protons.length > 0
                                small: true
                                value: root.opts.proton ?? "default"
                                options: [{ value: "default", label: Translation.tr("Default") }].concat(root.runners.protons.map(p => ({ value: p.path, label: p.name })))
                                onPicked: v => root.setOpt("proton", v)
                            }
                            Flow {
                                Layout.fillWidth: true
                                visible: root.usesProton
                                spacing: 8
                                Repeater {
                                    model: [
                                        { key: "esync", label: "esync / fsync", hint: Translation.tr("Faster Wine synchronisation. Turn off if the game hangs.") },
                                        { key: "wined3d", label: "WineD3D", hint: Translation.tr("OpenGL instead of DXVK, for games DXVK breaks") },
                                        { key: "nvapi", label: "NVAPI", hint: Translation.tr("DLSS and Reflex on NVIDIA GPUs") },
                                        { key: "protonWayland", label: Translation.tr("Native Wayland"), hint: Translation.tr("Wine's Wayland driver instead of XWayland (newer Proton builds)") },
                                        { key: "protonLog", label: Translation.tr("Debug log"), hint: Translation.tr("Proton writes steam-0.log to the logs directory") }
                                    ]
                                    delegate: FlagChip {}
                                }
                            }

                            // Plain Wine: build and graphics layers
                            Label { text: Translation.tr("Wine build"); visible: root.usesWine }
                            GcChoice {
                                Layout.fillWidth: true
                                visible: root.usesWine
                                small: true
                                value: root.opts.wine ?? "default"
                                options: [{ value: "default", label: Translation.tr("Default") }].concat((root.runners.wines ?? []).map(w => ({ value: w.path || "system", label: w.name })))
                                onPicked: v => root.setOpt("wine", v)
                            }
                            Repeater {
                                model: [
                                    { key: "dxvk", kind: "dxvk", label: Translation.tr("DXVK (Direct3D 8–11)") },
                                    { key: "vkd3d", kind: "vkd3d", label: Translation.tr("VKD3D-Proton (Direct3D 12)") },
                                    { key: "nvapiDll", kind: "nvapi", label: "DXVK-NVAPI" }
                                ]
                                delegate: ColumnLayout {
                                    id: layerCol
                                    required property var modelData
                                    Layout.fillWidth: true
                                    visible: root.usesWine
                                    spacing: 8
                                    Label { text: layerCol.modelData.label }
                                    GcChoice {
                                        Layout.fillWidth: true
                                        small: true
                                        value: root.opts[layerCol.modelData.key] ?? "default"
                                        options: [{ value: "default", label: Translation.tr("Default") }, { value: "none", label: Translation.tr("Off") }]
                                            .concat((root.runners[layerCol.modelData.kind] ?? []).map(c => ({ value: c.path, label: c.name })))
                                        onPicked: v => root.setOpt(layerCol.modelData.key, v)
                                    }
                                }
                            }
                            Flow {
                                Layout.fillWidth: true
                                visible: root.usesWine
                                spacing: 8
                                Repeater {
                                    model: [{ key: "esync", label: "esync / fsync", hint: Translation.tr("Needs a Staging or TkG build") }]
                                    delegate: FlagChip {}
                                }
                                GcButton {
                                    kind: "text"
                                    iconName: "layers"
                                    label: Translation.tr("Get more versions")
                                    onClicked: root.store.page = "runners"
                                }
                            }
                        }

                        GpuOptions {}
                        GcToggleRow {
                            iconName: "speed"
                            label: "GameMode"
                            description: Translation.tr("Full CPU speed while the game runs")
                            isOn: !!root.opt("gamemode")
                            enabled: root.runners.gamemode
                            onFlipped: v => root.setOpt("gamemode", v)
                        }
                        GcToggleRow {
                            iconName: "monitoring"
                            label: "MangoHud"
                            description: Translation.tr("FPS, frame time and temperatures over the game")
                            isOn: !!root.opt("mangohud")
                            enabled: root.runners.mangohud
                            onFlipped: v => root.setOpt("mangohud", v)
                        }
                        GcToggleRow {
                            iconName: "aspect_ratio"
                            label: "gamescope"
                            description: root.runners.gamescope ? Translation.tr("Run inside gamescope (fixed resolution, FSR, frame limit)") : Translation.tr("Not installed. Get it on the Tools page.")
                            isOn: !!root.opt("gamescope") && root.runners.gamescope
                            enabled: root.runners.gamescope
                            onFlipped: v => root.setOpt("gamescope", v)
                        }
                        GamescopeOptions {}
                        GcField {
                            Layout.fillWidth: true
                            visible: root.src === "emulator"
                            label: Translation.tr("Emulator command (instead of RetroArch)")
                            mono: true
                            text: root.opts.command ?? ""
                            placeholder: "retroarch -f -L " + (root.game?.core ?? "") + " {rom}"
                            input.onEditingFinished: root.setOpt("command", text.length ? text : "default")
                        }
                        GcField {
                            Layout.fillWidth: true
                            label: Translation.tr("Arguments")
                            mono: true
                            text: root.opts.args ?? ""
                            placeholder: "-dx11 -skipintro"
                            input.onEditingFinished: root.setOpt("args", text.length ? text : "default")
                        }
                        GcField {
                            Layout.fillWidth: true
                            label: Translation.tr("Environment variables")
                            mono: true
                            text: typeof root.opts.env === "string" ? root.opts.env : ""
                            placeholder: "DXVK_HUD=fps PROTON_ENABLE_NVAPI=1"
                            input.onEditingFinished: root.setOpt("env", text.length ? text : "default")
                        }

                        // What will actually run
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: cmdText.implicitHeight + 26
                            radius: Appearance.rounding.normal
                            color: Appearance.colors.colLayer3
                            StyledText {
                                id: cmdText
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.margins: 16
                                wrapMode: Text.WrapAnywhere
                                font.family: Appearance.font.family.monospace
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: root.preview?.error ? Appearance.colors.colError : Appearance.colors.colOnLayer3
                                text: {
                                    const p = root.preview;
                                    if (!p)
                                        return "…";
                                    if (p.error)
                                        return p.error;
                                    const env = Object.keys(p.env ?? {}).filter(k => k !== "STEAM_COMPAT_CLIENT_INSTALL_PATH").map(k => k + "=" + p.env[k]);
                                    return env.concat(p.argv.map(a => /\s/.test(a) ? "\"" + a + "\"" : a)).join(" ");
                                }
                            }
                        }
                    }

                    // Own games: what to run
                    GcCard {
                        id: detailsCard
                        Layout.fillWidth: true
                        visible: root.isOwn
                        title: Translation.tr("Game files")
                        icon: "description"

                        GcField {
                            id: titleEdit
                            Layout.fillWidth: true
                            label: Translation.tr("Title")
                            text: root.game?.title ?? ""
                            input.onEditingFinished: if (text.length && text !== root.game.title) root.store.backend.request("update_game", { gameId: root.game.id, patch: { title: text } }, { done: () => root.store.reload() })
                        }
                        GcField {
                            id: exeEdit
                            Layout.fillWidth: true
                            visible: root.src === "windows" || (root.src === "native" && !root.game?.command)
                            label: root.src === "windows" ? Translation.tr("Game .exe") : Translation.tr("Program")
                            text: root.game?.exe ?? ""
                            browseLabel: Translation.tr("Browse")
                            input.onEditingFinished: root.saveExe(text)
                            onBrowse: root.store.pickFile(Translation.tr("Choose the game"), false, root.game?.prefix ? root.game.prefix + "/drive_c" : "", p => {
                                if (p) {
                                    exeEdit.text = p;
                                    root.saveExe(p);
                                }
                            })
                        }
                        GcField {
                            Layout.fillWidth: true
                            visible: root.src === "native" && !!root.game?.command
                            label: Translation.tr("Command")
                            mono: true
                            text: root.game?.command ?? ""
                            input.onEditingFinished: root.store.backend.request("update_game", { gameId: root.game.id, patch: { command: text } }, { done: () => root.store.reload() })
                        }
                    }

                    // Wine prefix
                    GcCard {
                        Layout.fillWidth: true
                        visible: root.isWindows && (root.game?.installed || root.isOwn)
                        title: Translation.tr("Wine prefix")
                        subtitle: root.game?.prefix ?? Translation.tr("Made on first launch")
                        icon: "wine_bar"

                        Flow {
                            Layout.fillWidth: true
                            spacing: 8
                            GcButton { kind: "surface"; iconName: "settings"; label: Translation.tr("Wine settings"); onClicked: root.tool("winecfg", []) }
                            GcButton { kind: "surface"; iconName: "extension"; label: "Winetricks"; enabled: root.hasWinetricks; onClicked: root.tool("winetricks", []) }
                            GcButton { kind: "surface"; iconName: "folder_open"; label: Translation.tr("Open directory"); onClicked: root.tool("folder", []) }
                            GcButton { kind: "surface"; iconName: "explore"; label: Translation.tr("File explorer"); onClicked: root.tool("explorer", []) }
                            GcButton { kind: "surface"; iconName: "list_alt"; label: Translation.tr("Registry"); onClicked: root.tool("regedit", []) }
                            GcButton { kind: "surface"; iconName: "terminal"; label: Translation.tr("Command prompt"); onClicked: root.tool("cmd", []) }
                            GcButton { kind: "danger"; iconName: "power_settings_new"; label: Translation.tr("Stop Wine"); onClicked: root.tool("kill", []) }
                        }

                        StyledText {
                            Layout.topMargin: 4
                            text: root.hasWinetricks ? Translation.tr("Install into the prefix") : Translation.tr("Install into the prefix (needs Winetricks, on the Tools page)")
                            color: Appearance.colors.colOnLayer2
                            font.pixelSize: Appearance.font.pixelSize.small
                            font.variableAxes: ({ "wght": 600 })
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: 8
                            Repeater {
                                model: [
                                    { verbs: ["vcrun2022"], label: "Visual C++ 2015–2022" },
                                    { verbs: ["d3dx9"], label: "DirectX 9 extras" },
                                    { verbs: ["dotnet48"], label: ".NET 4.8" },
                                    { verbs: ["xact"], label: "XAudio (xact)" },
                                    { verbs: ["corefonts"], label: Translation.tr("Windows fonts") },
                                    { verbs: ["dxvk"], label: "DXVK" }
                                ]
                                delegate: GcButton {
                                    required property var modelData
                                    kind: "tonal"
                                    label: modelData.label
                                    busy: root.verbJob === modelData.verbs.join(" ")
                                    enabled: root.verbJob === null && root.hasWinetricks
                                    onClicked: root.tool("winetricks", modelData.verbs)
                                }
                            }
                        }
                    }

                    // Artwork
                    GcCard {
                        Layout.fillWidth: true
                        title: Translation.tr("Artwork")
                        subtitle: Translation.tr("Click one to change it")
                        icon: "image"

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 14
                            Repeater {
                                model: [
                                    { kind: "cover", label: Translation.tr("Cover"), w: 1, h: 1.5 },
                                    { kind: "hero", label: Translation.tr("Background"), w: 3.2, h: 1.5 },
                                    { kind: "logo", label: Translation.tr("Logo"), w: 2.2, h: 1.5 }
                                ]
                                delegate: ColumnLayout {
                                    id: artCol
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: modelData.w
                                    spacing: 8
                                    RippleButton {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 150
                                        buttonRadius: Appearance.rounding.normal
                                        colBackground: Appearance.colors.colLayer3
                                        colBackgroundHover: Appearance.colors.colLayer3Hover
                                        onClicked: artPicker.openFor(root.game.id, artCol.modelData.kind)
                                        contentItem: GcArt {
                                            anchors.fill: parent
                                            anchors.margins: artCol.modelData.kind === "logo" ? 16 : 0
                                            game: root.game
                                            rev: root.store.artRev
                                            kind: artCol.modelData.kind
                                            radius: Appearance.rounding.normal
                                        }
                                    }
                                    StyledText {
                                        text: artCol.modelData.label
                                        color: Appearance.colors.colSubtext
                                        font.pixelSize: Appearance.font.pixelSize.small
                                    }
                                }
                            }
                        }
                    }

                    // Last run
                    GcCard {
                        Layout.fillWidth: true
                        visible: root.src !== "steam" && root.logText.length > 0
                        title: Translation.tr("Last run")
                        subtitle: root.logPath
                        icon: "receipt_long"
                        headerExtra: [
                            GcButton {
                                kind: "text"
                                iconName: "refresh"
                                onClicked: root.loadLog()
                            },
                            GcButton {
                                kind: "text"
                                iconName: "open_in_new"
                                onClicked: root.store.backend.request("open", { path: root.logPath }, {})
                            }
                        ]
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.min(320, logEdit.implicitHeight + 24)
                            radius: Appearance.rounding.normal
                            color: Appearance.colors.colLayer3
                            clip: true
                            Flickable {
                                id: logFlick
                                anchors.fill: parent
                                anchors.margins: 12
                                contentHeight: logEdit.implicitHeight
                                contentY: Math.max(0, contentHeight - height)
                                clip: true
                                WheelScroll {}
                                TextEdit {
                                    id: logEdit
                                    width: logFlick.width
                                    readOnly: true
                                    selectByMouse: true
                                    wrapMode: Text.WrapAnywhere
                                    text: root.logText.split("\n").slice(-200).join("\n")
                                    font.family: Appearance.font.family.monospace
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnLayer3
                                    selectionColor: Appearance.colors.colPrimaryContainer
                                }
                            }
                        }
                    }
                }

                // ───────── side column ─────────
                ColumnLayout {
                    Layout.preferredWidth: 320
                    Layout.maximumWidth: 320
                    Layout.alignment: Qt.AlignTop
                    spacing: 18

                    // How well it runs on Linux: ProtonDB, Steam's own data, AreWeAntiCheatYet
                    GcCard {
                        id: compatCard
                        readonly property var c: root.game ? (root.store.compat[root.game.id] ?? null) : null
                        readonly property var pdb: compatCard.c?.protondb ?? null
                        Layout.fillWidth: true
                        visible: compatCard.c !== null
                        title: Translation.tr("Runs on Linux")
                        icon: "verified"

                        RowLayout {
                            visible: compatCard.c?.native ?? false
                            spacing: 10
                            Rectangle { width: 10; height: 10; radius: 5; color: root.store.tierColor("native") }
                            StyledText {
                                text: Translation.tr("Native Linux version")
                                color: Appearance.colors.colOnLayer2
                                font.variableAxes: ({ "wght": 650 })
                            }
                        }

                        ColumnLayout {
                            visible: compatCard.pdb !== null
                            Layout.fillWidth: true
                            spacing: 2
                            RowLayout {
                                spacing: 10
                                Rectangle { width: 10; height: 10; radius: 5; color: root.store.tierColor(compatCard.pdb?.tier ?? "") }
                                StyledText {
                                    text: "ProtonDB " + root.store.tierName(compatCard.pdb?.tier ?? "")
                                    color: Appearance.colors.colOnLayer2
                                    font.variableAxes: ({ "wght": 650 })
                                }
                            }
                            StyledText {
                                Layout.fillWidth: true
                                wrapMode: Text.Wrap
                                color: Appearance.colors.colSubtext
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                text: {
                                    const p = compatCard.pdb;
                                    if (!p)
                                        return "";
                                    const parts = [Translation.tr("%1 reports").arg(Number(p.total || 0).toLocaleString(Qt.locale(), "f", 0))];
                                    if (p.confidence)
                                        parts.push(Translation.tr("%1 confidence").arg(p.confidence));
                                    if (p.trending && p.trending !== p.tier)
                                        parts.push(Translation.tr("lately %1").arg(root.store.tierName(p.trending)));
                                    return parts.join(" · ");
                                }
                            }
                        }

                        StyledText {
                            visible: (compatCard.c?.deck ?? "").length > 0
                            Layout.fillWidth: true
                            text: Translation.tr("Steam Deck: %1").arg(({ verified: Translation.tr("Verified"), playable: Translation.tr("Playable"), unsupported: Translation.tr("Unsupported") })[compatCard.c?.deck ?? ""] ?? "")
                            color: Appearance.colors.colOnLayer2
                            font.pixelSize: Appearance.font.pixelSize.small
                        }

                        ColumnLayout {
                            visible: compatCard.c?.anticheat !== undefined
                            Layout.fillWidth: true
                            Layout.topMargin: 4
                            spacing: 2
                            RowLayout {
                                spacing: 8
                                MaterialSymbol {
                                    text: "shield"
                                    iconSize: 18
                                    color: root.store.antiCheatBlocks(compatCard.c) ? Appearance.colors.colError : Appearance.colors.colPrimary
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.Wrap
                                    color: root.store.antiCheatBlocks(compatCard.c) ? Appearance.colors.colError : Appearance.colors.colOnLayer2
                                    font.variableAxes: ({ "wght": 620 })
                                    text: {
                                        const s = compatCard.c?.anticheat?.status ?? "";
                                        return ({ Supported: Translation.tr("Anti-cheat supports Linux"), Running: Translation.tr("Anti-cheat runs, not officially"),
                                            Broken: Translation.tr("Anti-cheat blocks online play"), Denied: Translation.tr("Linux blocked by the developer"),
                                            Planned: Translation.tr("Linux anti-cheat support planned") })[s] ?? s;
                                    }
                                }
                            }
                            StyledText {
                                Layout.fillWidth: true
                                wrapMode: Text.Wrap
                                color: Appearance.colors.colSubtext
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                text: [(compatCard.c?.anticheat?.anticheats ?? []).join(", ")].concat(compatCard.c?.anticheat?.notes ?? []).filter(x => x).join(" · ")
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 4
                            GcButton {
                                visible: root.game?.source === "steam"
                                kind: "text"
                                iconName: "open_in_new"
                                label: "ProtonDB"
                                onClicked: Qt.openUrlExternally("https://www.protondb.com/app/" + root.game.appid)
                            }
                            GcButton {
                                visible: (compatCard.c?.anticheat?.url ?? "").length > 0
                                kind: "text"
                                iconName: "open_in_new"
                                label: "AreWeAntiCheatYet"
                                onClicked: Qt.openUrlExternally(compatCard.c.anticheat.url)
                            }
                        }
                    }

                    GcCard {
                        Layout.fillWidth: true
                        title: Translation.tr("About")
                        icon: "info"

                        Repeater {
                            model: {
                                const g = root.game;
                                if (!g)
                                    return [];
                                const rows = [
                                    { k: Translation.tr("Played"), v: root.store.playtimeText(g.playtime) },
                                    { k: Translation.tr("Last played"), v: root.store.lastPlayedText(g.lastPlayed) || Translation.tr("Never") }
                                ];
                                if (g.sessions)
                                    rows.push({ k: Translation.tr("Sessions"), v: String(g.sessions) });
                                rows.push({ k: Translation.tr("Source"), v: root.store.sourceLabel(g.source) });
                                if (g.source === "emulator")
                                    rows.push({ k: Translation.tr("Core"), v: g.coreName || "" });
                                if (g.size)
                                    rows.push({ k: Translation.tr("Size"), v: root.store.sizeText(g.size) });
                                rows.push({ k: Translation.tr("Status"), v: g.installed ? Translation.tr("Installed") : Translation.tr("Not installed") });
                                const where = g.installDir || g.rom || g.exe || g.command || "";
                                if (where)
                                    rows.push({ k: Translation.tr("Location"), v: where });
                                return rows;
                            }
                            delegate: ColumnLayout {
                                id: infoRow
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 1
                                StyledText {
                                    text: infoRow.modelData.k
                                    color: Appearance.colors.colSubtext
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    text: infoRow.modelData.v
                                    wrapMode: Text.WrapAnywhere
                                    maximumLineCount: 3
                                    elide: Text.ElideMiddle
                                    color: Appearance.colors.colOnLayer2
                                    font.variableAxes: ({ "wght": 560 })
                                }
                            }
                        }
                    }

                    GcCard {
                        Layout.fillWidth: true
                        title: Translation.tr("Manage")
                        icon: "build"

                        GcButton {
                            Layout.fillWidth: true
                            kind: "surface"
                            iconName: "folder_open"
                            label: Translation.tr("Open game directory")
                            visible: !!(root.game?.installDir || root.game?.exe || root.game?.rom)
                            onClicked: {
                                const g = root.game;
                                const p = g.installDir || (g.exe || g.rom || "").replace(/\/[^/]*$/, "");
                                root.store.backend.request("open", { path: p }, {});
                            }
                        }
                        GcButton {
                            Layout.fillWidth: true
                            kind: "surface"
                            iconName: root.game?.hidden ? "visibility" : "visibility_off"
                            label: root.game?.hidden ? Translation.tr("Show in library") : Translation.tr("Hide from library")
                            onClicked: root.store.setHidden(root.game.id, !root.game.hidden)
                        }
                        GcButton {
                            Layout.fillWidth: true
                            kind: "danger"
                            iconName: "delete"
                            visible: (root.src === "steam" || ["epic", "gog", "amazon"].indexOf(root.src) >= 0) && (root.game?.installed ?? false)
                            label: Translation.tr("Uninstall")
                            onClicked: confirmUninstall.open()
                        }
                        GcButton {
                            Layout.fillWidth: true
                            kind: "danger"
                            iconName: "delete"
                            visible: root.isOwn
                            label: Translation.tr("Remove from library")
                            onClicked: confirmRemove.open()
                        }
                    }
                }
            }
        }
    }

    function saveExe(path: string): void {
        if (!path || path === root.game.exe)
            return;
        root.store.backend.request("update_game", { gameId: root.game.id, patch: { exe: path, cwd: path.substring(0, path.lastIndexOf("/")) } }, {
            done: () => {
                root.store.reload();
                previewTimer.restart();
            },
            error: e => root.store.toast(e, "error", "", null)
        });
    }

    Connections {
        target: root.store
        function onArtPickRequested(gameId: string, kind: string): void {
            Qt.callLater(() => artPicker.openFor(gameId, kind));
        }
    }

    GcArtPicker {
        id: artPicker
        store: root.store
    }

    GcSheet {
        id: confirmUninstall
        title: Translation.tr("Uninstall %1?").arg(root.game?.title ?? "")
        subtitle: root.src === "steam" ? Translation.tr("Steam will ask you to confirm.") : Translation.tr("The game files are deleted. Saves in the cloud stay.")
        sheetWidth: 480
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            GcButton { kind: "text"; label: Translation.tr("Keep"); onClicked: confirmUninstall.close() }
            GcButton {
                kind: "danger"
                iconName: "delete"
                label: Translation.tr("Uninstall")
                onClicked: {
                    confirmUninstall.close();
                    root.store.uninstall(root.game.id);
                }
            }
        }
    }

    GcSheet {
        id: confirmRemove
        property bool deletePrefix: false
        title: Translation.tr("Remove %1?").arg(root.game?.title ?? "")
        subtitle: Translation.tr("It leaves the library. The game's own files stay where they are.")
        sheetWidth: 520
        onOpened: deletePrefix = false
        GcToggleRow {
            visible: root.src === "windows"
            iconName: "wine_bar"
            label: Translation.tr("Also delete its Wine prefix")
            description: Translation.tr("Saves and settings kept in the prefix are lost")
            isOn: confirmRemove.deletePrefix
            onFlipped: v => confirmRemove.deletePrefix = v
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            GcButton { kind: "text"; label: Translation.tr("Keep"); onClicked: confirmRemove.close() }
            GcButton {
                kind: "danger"
                iconName: "delete"
                label: Translation.tr("Remove")
                onClicked: {
                    const gid = root.game.id;
                    confirmRemove.close();
                    root.store.backend.request("remove_game", { gameId: gid, deletePrefix: confirmRemove.deletePrefix }, {
                        done: () => {
                            root.store.page = "library";
                            root.store.reload();
                        }
                    });
                }
            }
        }
    }
}
