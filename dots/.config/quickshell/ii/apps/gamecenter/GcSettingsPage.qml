pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** Artwork key, where games go, the defaults every game starts from, and library options. */
Item {
    id: root

    property var store

    /// Saves a MangoHud setting and rewrites the overlay's config file right away (Steam games
    /// read the file itself, through their launch options)
    function setMangoHud(key: string, value: var): void {
        root.store.setSetting(key, value);
        const patch = {};
        patch[key] = value;
        root.store.backend.request("mangohud_config", { settings: patch }, {});
    }
    property bool hasKey: false
    property bool keyBusy: false
    property string keyError: ""
    property var runners: ({ protons: [], umu: false, wine: "", gamescope: false })

    Component.onCompleted: {
        root.store.backend.request("art_key", {}, { done: m => root.hasKey = m.hasKey });
        root.store.backend.request("runners", {}, { done: m => root.runners = m });
    }

    function saveKey(key: string): void {
        root.keyBusy = true;
        root.keyError = "";
        root.store.backend.request("art_key", { key: key }, {
            done: m => {
                root.keyBusy = false;
                root.hasKey = m.hasKey;
                keyField.text = "";
                if (m.hasKey) {
                    root.store.toast(Translation.tr("Key saved. Fetching artwork…"), "image", "", null);
                    root.store.fetchMissingArt();
                }
            },
            error: e => {
                root.keyBusy = false;
                root.keyError = e;
            }
        });
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: col.implicitHeight + 60
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        WheelScroll {}

        ColumnLayout {
            id: col
            x: 28
            y: 24
            width: Math.min(flick.width - 56, 860)
            spacing: 20

            StyledText {
                text: Translation.tr("Settings")
                color: Appearance.colors.colOnLayer1
                font.family: Appearance.font.family.title
                font.pixelSize: 30
                font.variableAxes: ({ "wght": 720, "ROND": 100 })
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Artwork from SteamGridDB")
                subtitle: root.hasKey ? Translation.tr("Your key is in the keyring. Covers, backgrounds and logos come in for every game.")
                    : Translation.tr("Covers for games outside Steam come from SteamGridDB. Make a free account, create an API key and paste it here. It's kept in your keyring; only game names are sent.")
                icon: "image"

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    GcField {
                        id: keyField
                        Layout.fillWidth: true
                        secret: true
                        mono: true
                        placeholder: root.hasKey ? Translation.tr("Paste a new key to replace it") : Translation.tr("API key")
                        onAccepted: if (text.length) root.saveKey(text)
                    }
                    GcButton {
                        kind: "filled"
                        iconName: "key"
                        label: Translation.tr("Save")
                        implicitHeight: 46
                        busy: root.keyBusy
                        enabled: keyField.text.length > 0
                        onClicked: root.saveKey(keyField.text)
                    }
                }
                StyledText {
                    visible: root.keyError.length > 0
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: root.keyError
                    color: Appearance.colors.colError
                }
                RowLayout {
                    spacing: 8
                    GcButton {
                        kind: "text"
                        iconName: "open_in_new"
                        label: Translation.tr("Get a key")
                        onClicked: root.store.backend.request("open", { url: "https://www.steamgriddb.com/profile/preferences/api" }, {})
                    }
                    GcButton {
                        visible: root.hasKey
                        kind: "text"
                        iconName: "image_search"
                        label: Translation.tr("Fetch missing artwork now")
                        onClicked: root.store.fetchMissingArt()
                    }
                    GcButton {
                        visible: root.hasKey
                        kind: "text"
                        iconName: "key_off"
                        label: Translation.tr("Forget the key")
                        onClicked: root.saveKey("")
                    }
                }
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Where games go")
                icon: "hard_drive"
                GcField {
                    id: gamesDirField
                    Layout.fillWidth: true
                    label: Translation.tr("Games directory (store downloads)")
                    text: root.store.setting("gamesDir")
                    browseLabel: Translation.tr("Choose")
                    input.onEditingFinished: root.store.setSetting("gamesDir", text)
                    onBrowse: root.store.pickFile(Translation.tr("Choose the games directory"), true, root.store.setting("gamesDir"), p => {
                        if (p) {
                            gamesDirField.text = p;
                            root.store.setSetting("gamesDir", p);
                        }
                    })
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: Translation.tr("Wine prefixes live in ~/.local/share/ii-gamecenter/prefixes, one per game.")
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.small
                }
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Defaults")
                subtitle: Translation.tr("Every game starts from these; a game's own page can change them.")
                icon: "tune"

                StyledText {
                    text: Translation.tr("Run Windows games with")
                    color: Appearance.colors.colOnLayer2
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.variableAxes: ({ "wght": 600 })
                }
                GcChoice {
                    Layout.fillWidth: true
                    small: true
                    value: root.store.setting("defaultRunner")
                    options: [
                        { value: "auto", label: Translation.tr("Automatic"), hint: Translation.tr("umu-launcher if installed, else Steam's Proton, else Wine") },
                        { value: "umu", label: "Proton (umu)", enabled: root.runners.umu },
                        { value: "proton", label: "Proton", enabled: root.runners.protons.length > 0 },
                        { value: "wine", label: "Wine", enabled: root.runners.wine.length > 0 }
                    ]
                    onPicked: v => root.store.setSetting("defaultRunner", v)
                }
                StyledText {
                    visible: root.runners.protons.length > 0
                    text: Translation.tr("Proton build")
                    color: Appearance.colors.colOnLayer2
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.variableAxes: ({ "wght": 600 })
                }
                GcChoice {
                    Layout.fillWidth: true
                    visible: root.runners.protons.length > 0
                    small: true
                    value: root.store.setting("defaultProton")
                    options: [{ value: "", label: Translation.tr("Automatic"), hint: Translation.tr("A build with game fixes, downloaded on first use if there is none") }].concat(root.runners.protons.map(p => ({ value: p.path, label: p.name })))
                    onPicked: v => root.store.setSetting("defaultProton", v)
                }
                GcGpuOptions {
                    Layout.fillWidth: true
                    gpus: root.runners.gpus ?? []
                    value: root.store.setting("gpu")
                    note: Translation.tr("Used for every game that doesn't choose its own.")
                    onPicked: v => root.store.setSetting("gpu", v)
                }
                GcToggleRow {
                    iconName: "speed"
                    label: "GameMode"
                    description: Translation.tr("Full CPU speed while a game runs")
                    isOn: !!root.store.setting("gamemode")
                    onFlipped: v => root.store.setSetting("gamemode", v)
                }
                GcToggleRow {
                    iconName: "monitoring"
                    label: "MangoHud"
                    description: Translation.tr("Performance overlay in every game")
                    isOn: !!root.store.setting("mangohud")
                    onFlipped: v => root.store.setSetting("mangohud", v)
                }
                GcToggleRow {
                    iconName: "aspect_ratio"
                    label: "gamescope"
                    description: root.runners.gamescope ? Translation.tr("Run every game inside gamescope") : Translation.tr("Not installed. Get it on the Tools page.")
                    enabled: root.runners.gamescope
                    isOn: !!root.store.setting("gamescope") && root.runners.gamescope
                    onFlipped: v => root.store.setSetting("gamescope", v)
                }
                GcGamescopeOptions {
                    Layout.fillWidth: true
                    visible: root.runners.gamescope
                    readonly property string custom: root.store.setting("gamescopeArgs")
                    defaultValue: root.runners.gamescopeDefault || "-f"
                    value: custom && custom.trim() !== "-f" ? custom : defaultValue
                    display: root.runners.display ?? ({})
                    // The default stays unsaved, so it follows the display
                    onEdited: args => root.store.setSetting("gamescopeArgs", args.trim() === defaultValue ? "" : args)
                }
            }

            // How the MangoHud overlay looks: written to Games' own MangoHud.conf,
            // which is used only while the user has none of their own
            GcCard {
                Layout.fillWidth: true
                visible: root.runners.mangohud ?? false
                title: "MangoHud"
                subtitle: (root.runners.mangohudOwnConfig ?? false)
                    ? Translation.tr("Your own ~/.config/MangoHud/MangoHud.conf is in use, so these are off. Shift_R+F12 shows or hides the overlay in a game.")
                    : Translation.tr("How the overlay looks in games that use it. Shift_R+F12 shows or hides it while you play.")
                icon: "monitoring"

                ColumnLayout {
                    Layout.fillWidth: true
                    enabled: !(root.runners.mangohudOwnConfig ?? false)
                    opacity: enabled ? 1 : 0.5
                    spacing: 10
                    StyledText {
                        text: Translation.tr("Layout")
                        color: Appearance.colors.colOnLayer2
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.variableAxes: ({ "wght": 600 })
                    }
                    GcChoice {
                        Layout.fillWidth: true
                        small: true
                        value: root.store.setting("mangohudStyle") || "horizontal"
                        options: [
                            { value: "fps", label: Translation.tr("FPS only") },
                            { value: "horizontal", label: Translation.tr("One line") },
                            { value: "full", label: Translation.tr("Detailed") }
                        ]
                        onPicked: v => root.setMangoHud("mangohudStyle", v)
                    }
                    StyledText {
                        text: Translation.tr("Corner")
                        color: Appearance.colors.colOnLayer2
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.variableAxes: ({ "wght": 600 })
                    }
                    GcChoice {
                        Layout.fillWidth: true
                        small: true
                        value: root.store.setting("mangohudPosition") || "top-left"
                        options: [
                            { value: "top-left", label: Translation.tr("Top left") },
                            { value: "top-right", label: Translation.tr("Top right") },
                            { value: "bottom-left", label: Translation.tr("Bottom left") },
                            { value: "bottom-right", label: Translation.tr("Bottom right") }
                        ]
                        onPicked: v => root.setMangoHud("mangohudPosition", v)
                    }
                    GcToggleRow {
                        iconName: "visibility_off"
                        label: Translation.tr("Start hidden")
                        description: Translation.tr("Loaded but out of sight until Shift_R+F12, so it is there when you want it")
                        isOn: !!root.store.setting("mangohudHidden")
                        onFlipped: v => root.setMangoHud("mangohudHidden", v)
                    }
                }
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("Library")
                icon: "apps"
                GcToggleRow {
                    iconName: "cloud"
                    label: Translation.tr("Show Steam games that aren't installed")
                    isOn: !!root.store.setting("showSteamUninstalled")
                    onFlipped: v => {
                        root.store.setSetting("showSteamUninstalled", v);
                        root.store.reloadSoon();
                    }
                }
                GcToggleRow {
                    iconName: "apps"
                    label: Translation.tr("Add installed Linux games automatically")
                    description: Translation.tr("Apps in the Game category of your launcher")
                    isOn: !!root.store.setting("importDesktopGames")
                    onFlipped: v => {
                        root.store.setSetting("importDesktopGames", v);
                        root.store.reloadSoon();
                    }
                }
                GcToggleRow {
                    iconName: "weekend"
                    label: Translation.tr("Start in couch mode")
                    description: Translation.tr("Open fullscreen, ready for a controller")
                    isOn: !!root.store.setting("couchOnStart")
                    onFlipped: v => root.store.setSetting("couchOnStart", v)
                }
                GcToggleRow {
                    iconName: "close_fullscreen"
                    label: Translation.tr("Close Games when a game starts")
                    description: Translation.tr("Once the game is up. Couch mode stays open.")
                    isOn: !!root.store.setting("closeOnLaunch")
                    onFlipped: v => root.store.setSetting("closeOnLaunch", v)
                }
                GcToggleRow {
                    iconName: "timer"
                    label: Translation.tr("Tell me how long I played")
                    description: Translation.tr("A notification when a game started from Games closes after a minute or more")
                    isOn: root.store.setting("playtimeNotify") !== false
                    onFlipped: v => root.store.setSetting("playtimeNotify", v)
                }
                StyledText {
                    text: Translation.tr("Cover size")
                    color: Appearance.colors.colOnLayer2
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.variableAxes: ({ "wght": 600 })
                }
                GcChoice {
                    small: true
                    value: root.store.setting("gridSize")
                    options: [
                        { value: 0, label: Translation.tr("Small") },
                        { value: 1, label: Translation.tr("Medium") },
                        { value: 2, label: Translation.tr("Large") }
                    ]
                    onPicked: v => root.store.setSetting("gridSize", v)
                }
            }

            GcCard {
                Layout.fillWidth: true
                title: Translation.tr("ROM directories")
                subtitle: (root.store.setting("romDirs") ?? []).length ? (root.store.setting("romDirs") ?? []).join("\n") : Translation.tr("None yet")
                icon: "videogame_asset"
                GcButton {
                    kind: "tonal"
                    iconName: "create_new_folder"
                    label: Translation.tr("Add ROM directory")
                    onClicked: root.store.pickFile(Translation.tr("Choose a ROM directory"), true, "", p => {
                        if (!p)
                            return;
                        const dirs = (root.store.setting("romDirs") ?? []).slice();
                        if (dirs.indexOf(p) < 0)
                            dirs.push(p);
                        root.store.setSetting("romDirs", dirs);
                        root.store.reloadSoon();
                    })
                }
            }
        }
    }
}
