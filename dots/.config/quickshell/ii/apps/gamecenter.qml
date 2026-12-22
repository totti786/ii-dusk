//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000
//@ pragma Env QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1

// Games: Steam, Windows (.exe through umu/Proton/Wine), Epic/GOG/Amazon, emulators and
// native games in one library, plus the tools to run them. Its own qs -p process, so closing it
// returns all of its memory; games keep running (they are started detached).
//   qs -p ~/.config/quickshell/ii/apps/gamecenter.qml [ipc call gamecenter open|couch|quit]
// Imports resolve against apps/ (slim Appearance/Config/GlobalStates; see apps/README.md).
// The backend is scripts/gamecenter/gc_helper.py.

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import "./gamecenter"

ApplicationWindow {
    id: root

    visible: true
    width: Math.min(1480, Math.round((Screen.width || 1920) * 0.84))
    height: Math.min(900, Math.round((Screen.height || 1080) * 0.84))
    minimumWidth: 900
    minimumHeight: 600
    title: "Games"
    contentItem.LayoutMirroring.enabled: Translation.isRtl
    contentItem.LayoutMirroring.childrenInherit: true
    color: Config.options?.appearance?.transparency?.enable ? Appearance.colors.colLayer0 : Appearance.m3colors.m3background

    onClosing: Qt.quit()

    GcStore {
        id: store
        onToast: (text, icon, actionText, action) => toast.show(text, icon, actionText, action)
        onPageChanged: gcTimer.restart()
        onAddFileRequested: path => addSheet.openFile(path)
        onCloseRequested: Qt.quit()
        onCouchChanged: {
            if (store.couch) {
                root.showFullScreen();
                store.setPadWatch(true);
            } else {
                root.showNormal();
                store.setPadWatch(false);
                unmaximize.restart();
            }
        }
    }

    // Leaving fullscreen, Hyprland gives the window back maximized every other time (Qt
    // reports it maximized either way, so the window can't tell). Ask Hyprland directly and
    // un-maximize it when that happened, so couch mode always returns to the window view.
    Timer {
        id: unmaximize
        interval: 400
        onTriggered: Quickshell.execDetached(["python3", "-I", "-c", `
import json, subprocess
try:
    wins = json.loads(subprocess.run(["hyprctl", "clients", "-j"], capture_output=True, text=True, timeout=3).stdout or "[]")
except (OSError, ValueError, subprocess.TimeoutExpired):
    wins = []
for w in wins:
    if w.get("title") == "Games" and w.get("fullscreen") == 1:
        subprocess.run(["hyprctl", "dispatch", 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle", window = "address:%s" })' % w["address"]],
                       capture_output=True, timeout=3)
`])
    }

    Connections {
        target: store
        function onSettingsLoadedChanged(): void {
            if (store.settingsLoaded && store.setting("couchOnStart") && String(Quickshell.env("II_GAMECENTER_INITIAL") ?? "") === ""
                    && root.initialFile === "")
                store.couch = true;
        }
    }

    // The .exe or .msi the app was started for: percent-encoded from the shell, as it is
    // from ii-games
    readonly property string initialFile: {
        const encoded = String(Quickshell.env("II_GAMECENTER_FILE_URI") ?? "");
        return encoded ? decodeURIComponent(encoded) : String(Quickshell.env("II_GAMECENTER_FILE") ?? "");
    }

    Component.onCompleted: {
        const init = String(Quickshell.env("II_GAMECENTER_INITIAL") ?? "").trim();
        if (root.initialFile)
            store.openFile(root.initialFile);
        else if (init === "couch" || (init === "" && store.settingsLoaded && store.setting("couchOnStart")))
            store.couch = true;
        else if (["stores", "tools", "runners", "settings"].indexOf(init) >= 0)
            store.page = init;
    }

    Timer {
        id: gcTimer
        interval: 300
        onTriggered: gc()
    }

    Shortcut {
        sequence: "F11"
        onActivated: store.couch = !store.couch
    }
    Shortcut {
        sequence: "Ctrl+F"
        enabled: !store.couch
        onActivated: {
            store.page = "library";
            libraryPage.focusSearch();
        }
    }
    Shortcut {
        sequence: "Ctrl+N"
        enabled: !store.couch
        onActivated: addSheet.open()
    }
    Shortcut {
        sequence: "F5"
        onActivated: store.reload()
    }
    Shortcut {
        sequences: ["Ctrl+W", "Ctrl+Q"]
        onActivated: Qt.quit()
    }
    Shortcut {
        sequence: "Escape"
        enabled: !store.couch && store.page === "game" && !addSheet.visible
        onActivated: store.page = "library"
    }

    Item {
        id: windowSurface
        anchors.fill: parent
        visible: !store.couch

        RowLayout {
            anchors.fill: parent
            spacing: 0

            GcSidebar {
                Layout.fillHeight: true
                store: store
            }

            // Floating content card
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.topMargin: 10
                Layout.bottomMargin: 10
                Layout.rightMargin: 10
                radius: Appearance.rounding.verylarge
                color: Appearance.colors.colLayer1
                clip: true

                GcLibraryPage {
                    id: libraryPage
                    anchors.fill: parent
                    store: store
                    visible: store.page === "library"
                    onAddRequested: addSheet.open()
                    onCouchRequested: store.couch = true
                }

                Loader {
                    id: subPage
                    anchors.fill: parent
                    visible: store.page !== "library"
                    // Pages talk to the backend as soon as they are built, so the store goes in as an initial property
                    readonly property string pageFile: ({ game: "gamecenter/GcGamePage.qml", stores: "gamecenter/GcStoresPage.qml",
                               tools: "gamecenter/GcToolsPage.qml", runners: "gamecenter/GcRunnersPage.qml", settings: "gamecenter/GcSettingsPage.qml" })[store.page] ?? ""
                    onPageFileChanged: subPage.pageFile ? subPage.setSource(subPage.pageFile, { store: store }) : subPage.setSource("")
                    Component.onCompleted: if (subPage.pageFile) subPage.setSource(subPage.pageFile, { store: store })
                    opacity: status === Loader.Ready ? 1 : 0
                    Behavior on opacity {
                        NumberAnimation {
                            duration: 160
                        }
                    }
                }
            }
        }
    }

    Loader {
        id: couchLoader
        anchors.fill: parent
        active: store.couch
        Component.onCompleted: couchLoader.setSource("gamecenter/GcCouchMode.qml", { store: store })
        onLoaded: item.forceActiveFocus()
    }

    GcAddSheet {
        id: addSheet
        store: store
    }

    GcToast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 28
        z: 100
    }

    IpcHandler {
        target: "gamecenter"

        function open(): void {
            store.couch = false;
            root.raise();
            root.requestActivate();
        }

        function openPage(page: string): void {
            if (["library", "stores", "tools", "runners", "settings"].indexOf(page) >= 0)
                store.page = page;
            root.raise();
            root.requestActivate();
        }

        function couch(): void {
            store.couch = true;
            root.raise();
            root.requestActivate();
        }

        /// Couch mode on, or back to the window view when it already is (Ctrl+Super+G)
        function toggleCouch(): void {
            store.couch = !store.couch;
            root.raise();
            root.requestActivate();
        }

        function openFile(path: string): void {
            store.couch = false;
            store.openFile(path);
            root.raise();
            root.requestActivate();
        }

        function openGame(gameId: string): void {
            store.couch = false;
            store.openGame(gameId, "");
            root.raise();
            root.requestActivate();
        }

        function play(gameId: string): void {
            store.play(gameId);
        }

        /// The library was changed from outside (`ii-games profile`)
        function reload(): void {
            store.reload();
        }

        function addGame(): void {
            store.couch = false;
            addSheet.open();
            root.raise();
            root.requestActivate();
        }

        /// kind: cover | hero | logo | icon
        function pickArt(gameId: string, kind: string): void {
            store.couch = false;
            store.openGame(gameId, "");
            store.artPickRequested(gameId, kind || "cover");
            root.raise();
            root.requestActivate();
        }

        function quit(): void {
            Qt.quit();
        }
    }
}
