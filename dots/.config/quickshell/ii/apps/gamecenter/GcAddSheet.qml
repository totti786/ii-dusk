pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Add a game: a Windows .exe, a Windows installer (run in a fresh prefix, then pick the
 * game's .exe from what it installed), a Linux program, or a folder of ROMs.
 */
GcSheet {
    id: root

    required property var store
    property string kind: "exe"
    property string runner: "auto"
    // Installer flow
    property bool installing: false
    property string installText: ""
    property string installedGameId: ""
    property var candidates: []
    property string installPrefix: ""
    /// A file handed to Games, filled in once the sheet is open
    property string pendingFile: ""
    /// From the helper: what this computer still needs for Windows games
    property var setup: ({ missing: [], multilib: true })
    property bool settingUp: false
    readonly property var missingPackages: (root.setup.missing ?? []).map(m => m.package)

    title: Translation.tr("Add a game")
    subtitle: Translation.tr("Windows games get their own Wine prefix and run with Proton.")
    sheetWidth: 700

    onOpened: {
        exePath.text = "";
        titleField.text = "";
        installPath.text = "";
        linuxPath.text = "";
        root.installing = false;
        root.installedGameId = "";
        root.candidates = [];
        root.checkSetup();
        if (root.pendingFile) {
            root.fill(root.pendingFile);
            root.pendingFile = "";
        }
    }

    /// Opens the sheet for an .exe or .msi
    function openFile(path: string): void {
        if (root.installing) {
            root.store.toast(Translation.tr("An installer is still running. Open this file when it has finished."), "info", "", null);
            return;
        }
        if (root.opened) {
            root.installedGameId = "";
            root.candidates = [];
            root.fill(path);
        } else {
            root.pendingFile = path;
            root.open();
        }
    }

    /// An installer by its name (.msi, setup.exe, Game_Setup_x64.exe), else the game itself
    function fill(path: string): void {
        const name = path.substring(path.lastIndexOf("/") + 1);
        const installer = /\.msi$/i.test(name)
            || /((setup|installer)([ ._-]?(x86|x64|win32|win64|\d+))?|^(setup|install)([ ._-].*)?)\.exe$/i.test(name);
        root.kind = installer ? "installer" : "exe";
        (installer ? installPath : exePath).text = path;
        titleField.text = root.guessTitle(path);
    }

    function checkSetup(): void {
        root.store.backend.request("setup", {}, { done: m => root.setup = m });
    }

    function installMissing(): void {
        root.settingUp = true;
        root.store.backend.request("install_tools", { packages: root.missingPackages }, {
            done: () => {
                root.settingUp = false;
                root.checkSetup();
            },
            error: e => {
                root.settingUp = false;
                root.store.toast(e, "error", "", null);
                root.checkSetup();
            }
        });
    }

    function guessTitle(path: string): string {
        const parts = String(path).split("/").filter(p => p.length > 0);
        if (parts.length === 0)
            return "";
        const file = parts[parts.length - 1].replace(/\.(exe|msi|sh|appimage|x86_64|bin)$/i, "");
        const parent = parts.length > 1 ? parts[parts.length - 2] : "";
        const generic = /^(game|launcher|start|play|bin|win64|win32|x64|binaries|shipping)$/i;
        let t = generic.test(file) || /-Win64-Shipping$/i.test(file) ? parent : file;
        if (generic.test(t) && parts.length > 2)
            t = parts[parts.length - 3];
        return t.replace(/[_.]+/g, " ").replace(/\s+/g, " ").replace(/^setup[ -]*/i, "").trim();
    }

    function add(): void {
        let game;
        if (root.kind === "exe") {
            if (!exePath.text)
                return;
            game = { source: "windows", exe: exePath.text, title: titleField.text || root.guessTitle(exePath.text),
                     options: root.runner === "auto" ? {} : { runner: root.runner } };
        } else if (root.kind === "linux") {
            if (!linuxPath.text)
                return;
            const isCmd = linuxPath.text.indexOf(" ") > 0 && !linuxPath.text.startsWith("/");
            game = { source: "native", title: titleField.text || root.guessTitle(linuxPath.text) };
            if (isCmd)
                game.command = linuxPath.text;
            else
                game.exe = linuxPath.text;
        } else {
            return;
        }
        root.store.backend.request("add_game", { game: game }, {
            done: m => {
                root.store.toast(Translation.tr("%1 added").arg(game.title), "check_circle", Translation.tr("Play"), () => root.store.play(m.gameId));
                root.store.reload();
                root.close();
            },
            error: e => root.store.toast(e, "error", "", null)
        });
    }

    function runInstaller(): void {
        if (!installPath.text)
            return;
        root.installing = true;
        root.installText = Translation.tr("Starting the installer…");
        root.store.backend.request("run_installer", {
            installer: installPath.text,
            title: titleField.text || root.guessTitle(installPath.text),
            options: root.runner === "auto" ? {} : { runner: root.runner }
        }, {
            progress: m => root.installText = m.text ?? "",
            done: m => {
                root.installing = false;
                root.installedGameId = m.gameId;
                root.installPrefix = m.prefix ?? "";
                root.candidates = m.exes ?? [];
                root.store.reload();
            },
            error: e => {
                root.installing = false;
                root.store.toast(e, "error", "", null);
            }
        });
    }

    function chooseExe(path: string): void {
        root.store.backend.request("update_game", { gameId: root.installedGameId, patch: { exe: path, cwd: path.substring(0, path.lastIndexOf("/")) } }, {
            done: () => {
                root.store.toast(Translation.tr("Ready to play"), "check_circle", Translation.tr("Play"), () => root.store.play(root.installedGameId));
                root.store.reload();
                root.close();
            },
            error: e => root.store.toast(e, "error", "", null)
        });
    }

    GcChoice {
        Layout.fillWidth: true
        value: root.kind
        visible: !root.installing && root.installedGameId.length === 0
        options: [
            { value: "exe", icon: "window", label: Translation.tr("Windows game") },
            { value: "installer", icon: "install_desktop", label: Translation.tr("Windows installer") },
            { value: "linux", icon: "terminal", label: Translation.tr("Linux game") },
            { value: "roms", icon: "videogame_asset", label: Translation.tr("ROM directory") }
        ]
        onPicked: v => root.kind = v
    }

    // ── One-time setup ──
    Rectangle {
        Layout.fillWidth: true
        visible: (root.kind === "exe" || root.kind === "installer") && root.missingPackages.length > 0
            && !root.installing && root.installedGameId.length === 0
        implicitHeight: setupColumn.implicitHeight + 28
        radius: Appearance.rounding.normal
        color: Appearance.colors.colTertiaryContainer
        ColumnLayout {
            id: setupColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 16
            spacing: 10
            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Appearance.colors.colOnTertiaryContainer
                text: Translation.tr("Windows games need these packages first: %1").arg(root.missingPackages.join(", "))
                    + (root.setup.multilib ? "" : "\n" + Translation.tr("Turn on the multilib repository in /etc/pacman.conf, then open this again."))
            }
            GcButton {
                visible: root.setup.multilib
                kind: "filled"
                iconName: "download"
                label: Translation.tr("Install them")
                busy: root.settingUp
                enabled: !root.settingUp
                onClicked: root.installMissing()
            }
        }
    }

    // ── Windows .exe ──
    GcField {
        id: exePath
        Layout.fillWidth: true
        visible: root.kind === "exe"
        label: Translation.tr("Game executable")
        placeholder: "/path/to/Game.exe"
        browseLabel: Translation.tr("Browse")
        onBrowse: root.store.pickFile(Translation.tr("Choose the game's .exe"), false, "", p => {
            if (p) {
                exePath.text = p;
                if (!titleField.text)
                    titleField.text = root.guessTitle(p);
            }
        })
        onTextChanged: if (!titleField.input.activeFocus && text) titleField.text = root.guessTitle(text)
    }

    // ── Installer ──
    GcField {
        id: installPath
        Layout.fillWidth: true
        visible: root.kind === "installer" && !root.installing && root.installedGameId.length === 0
        label: Translation.tr("Installer (setup.exe or .msi)")
        placeholder: "/path/to/setup.exe"
        browseLabel: Translation.tr("Browse")
        onBrowse: root.store.pickFile(Translation.tr("Choose the installer"), false, Directories.downloads, p => {
            if (p) {
                installPath.text = p;
                if (!titleField.text)
                    titleField.text = root.guessTitle(p);
            }
        })
    }

    // ── Linux ──
    GcField {
        id: linuxPath
        Layout.fillWidth: true
        visible: root.kind === "linux"
        label: Translation.tr("Program, AppImage, script or command")
        placeholder: "~/Games/Celeste/Celeste  ·  flatpak run com.example.Game"
        browseLabel: Translation.tr("Browse")
        onBrowse: root.store.pickFile(Translation.tr("Choose the game"), false, "", p => {
            if (p) {
                linuxPath.text = p;
                if (!titleField.text)
                    titleField.text = root.guessTitle(p);
            }
        })
    }

    GcField {
        id: titleField
        Layout.fillWidth: true
        visible: root.kind !== "roms" && !root.installing && root.installedGameId.length === 0
        label: Translation.tr("Title")
        placeholder: Translation.tr("Taken from the file name")
    }

    ColumnLayout {
        Layout.fillWidth: true
        visible: (root.kind === "exe" || root.kind === "installer") && !root.installing && root.installedGameId.length === 0
        spacing: 8
        StyledText {
            text: Translation.tr("Run with")
            color: Appearance.colors.colOnLayer2
            font.pixelSize: Appearance.font.pixelSize.small
            font.variableAxes: ({ "wght": 600 })
        }
        GcChoice {
            Layout.fillWidth: true
            small: true
            value: root.runner
            options: [
                { value: "auto", label: Translation.tr("Automatic"), hint: Translation.tr("umu-launcher if installed, else Steam's Proton, else Wine") },
                { value: "umu", label: "Proton (umu)" },
                { value: "proton", label: "Proton" },
                { value: "wine", label: "Wine" }
            ]
            onPicked: v => root.runner = v
        }
    }

    // Installer running / finished
    RowLayout {
        Layout.fillWidth: true
        visible: root.installing
        spacing: 16
        MaterialLoadingIndicator {
            implicitSize: 44
        }
        ColumnLayout {
            Layout.fillWidth: true
            StyledText {
                text: Translation.tr("The installer is running")
                color: Appearance.colors.colOnSurface
                font.pixelSize: Appearance.font.pixelSize.larger
                font.variableAxes: ({ "wght": 620 })
            }
            StyledText {
                Layout.fillWidth: true
                text: root.installText + "\n" + Translation.tr("Finish it in its own window; the first run of a new prefix takes a minute.")
                wrapMode: Text.Wrap
                color: Appearance.colors.colOnSurfaceVariant
            }
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        visible: root.installedGameId.length > 0
        spacing: 10
        StyledText {
            Layout.fillWidth: true
            text: root.candidates.length > 0 ? Translation.tr("Which one starts the game?") : Translation.tr("No new .exe was found. Choose it yourself.")
            wrapMode: Text.Wrap
            color: Appearance.colors.colOnSurface
            font.pixelSize: Appearance.font.pixelSize.larger
            font.variableAxes: ({ "wght": 620 })
        }
        Repeater {
            model: root.candidates.slice(0, 8)
            delegate: RippleButton {
                id: cand
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 58
                buttonRadius: Appearance.rounding.normal
                colBackground: Appearance.colors.colLayer3
                colBackgroundHover: Appearance.colors.colLayer3Hover
                colRipple: Appearance.colors.colLayer3Active
                onClicked: root.chooseExe(cand.modelData.path)
                contentItem: RowLayout {
                    spacing: 12
                    MaterialSymbol {
                        Layout.leftMargin: 14
                        text: "window"
                        iconSize: 22
                        color: Appearance.colors.colOnLayer3
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        StyledText {
                            text: cand.modelData.name
                            color: Appearance.colors.colOnLayer3
                            font.variableAxes: ({ "wght": 600 })
                        }
                        StyledText {
                            Layout.fillWidth: true
                            text: cand.modelData.dir.replace(root.installPrefix + "/drive_c", "C:")
                            elide: Text.ElideMiddle
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.smaller
                        }
                    }
                    StyledText {
                        Layout.rightMargin: 14
                        text: root.store.sizeText(cand.modelData.size)
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                }
            }
        }
        GcButton {
            kind: "tonal"
            iconName: "folder_open"
            label: Translation.tr("Choose another .exe")
            onClicked: root.store.pickFile(Translation.tr("Choose the game's .exe"), false, root.installPrefix + "/drive_c", p => {
                if (p)
                    root.chooseExe(p);
            })
        }
    }

    // ── ROM folders ──
    ColumnLayout {
        Layout.fillWidth: true
        visible: root.kind === "roms"
        spacing: 12

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: Appearance.colors.colOnSurfaceVariant
            text: Translation.tr("ROMs are matched to the RetroArch cores you have installed by file type. Get more cores on the Tools page.")
        }
        Repeater {
            model: root.store.setting("romDirs") ?? []
            delegate: RowLayout {
                id: dirRow
                required property var modelData
                Layout.fillWidth: true
                spacing: 10
                MaterialSymbol {
                    text: "folder"
                    iconSize: 22
                    color: Appearance.colors.colOnSurfaceVariant
                }
                StyledText {
                    Layout.fillWidth: true
                    text: dirRow.modelData
                    elide: Text.ElideMiddle
                    color: Appearance.colors.colOnSurface
                }
                GcButton {
                    kind: "text"
                    iconName: "delete"
                    onClicked: {
                        root.store.setSetting("romDirs", (root.store.setting("romDirs") ?? []).filter(d => d !== dirRow.modelData));
                        root.store.reloadSoon();
                    }
                }
            }
        }
        RowLayout {
            spacing: 10
            GcButton {
                kind: "filled"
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
            GcButton {
                kind: "tonal"
                iconName: "build"
                label: Translation.tr("Get cores")
                onClicked: {
                    root.close();
                    root.store.page = "tools";
                }
            }
        }
    }

    // Actions
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 6
        visible: root.kind !== "roms" && !root.installing && root.installedGameId.length === 0
        Item { Layout.fillWidth: true }
        GcButton {
            kind: "text"
            label: Translation.tr("Cancel")
            onClicked: root.close()
        }
        GcButton {
            kind: "filled"
            iconName: root.kind === "installer" ? "install_desktop" : "add"
            label: root.kind === "installer" ? Translation.tr("Run installer") : Translation.tr("Add to library")
            enabled: root.kind === "installer" ? installPath.text.length > 0 : root.kind === "exe" ? exePath.text.length > 0 : linuxPath.text.length > 0
            onClicked: root.kind === "installer" ? root.runInstaller() : root.add()
        }
    }
}
