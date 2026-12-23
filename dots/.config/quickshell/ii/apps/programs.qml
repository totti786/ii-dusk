//@ pragma UseQApplication
//@ pragma Env QS_NO_RELOAD_POPUP=1
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000

// ii Programs: the installed programs and a clean way to uninstall them, with the Packages
// pages (search, install, update, clean up) beside them on a pacman system. Runs in its own
// qs -p process so closing it returns 100% of its RAM to the OS.
//   qs -p ~/.config/quickshell/ii/apps/programs.qml [ipc call programs open|page <name>|uninstall <desktop id>]

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io

import qs.services
import qs.clock.components
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.packages
import qs.programs

ApplicationWindow {
    id: root

    readonly property real screenWidth: Screen.width || 1920
    readonly property real screenHeight: Screen.height || 1080

    visible: true
    title: "ii Programs"
    width: Math.round(Math.min(1240, root.screenWidth * 0.95))
    height: Math.round(Math.min(780, root.screenHeight * 0.85))
    minimumWidth: ClockStyle.windowMinWidth
    minimumHeight: ClockStyle.windowMinHeight
    color: Appearance.windowColor(ClockStyle.colBackground)

    // A removal survives the window, but nobody would see how it ended.
    onClosing: close => {
        if (ProgramsService.busy) {
            close.accepted = false;
            content.selectTab("programs");
            content.programs.notify("hourglass_top", Translation.tr("Wait for the uninstall to finish"));
            return;
        }
        // Closing would take pacman's output with it, mid-change; the task panel says it is working.
        if (PackagesService.taskRunning) {
            close.accepted = false;
            return;
        }
        Qt.quit();
    }

    Component.onCompleted: {
        content.selectTab(String(Quickshell.env("II_PROGRAMS_PAGE") ?? ""));
        const encoded = String(Quickshell.env("II_PROGRAMS_UNINSTALL") ?? "");
        try {
            content.openProgram(decodeURIComponent(encoded));
        } catch (e) {
            console.warn("[Programs] unreadable program id:", encoded);
        }
    }

    // One side changed what is installed: the other side's list is out of date.
    Connections {
        target: PackagesService
        function onTaskExitChanged(): void {
            if (PackagesService.taskExit === 0)
                ProgramsService.refresh();
        }
    }
    Connections {
        target: ProgramsService
        function onFinished(program: var, result: var): void {
            if (result.ok && PackagesService.installed.length > 0)
                PackagesService.loadInstalled();
        }
    }

    IpcHandler {
        target: "programs"

        function open(): void {
            root.show();
            root.raise();
            root.requestActivate();
        }

        /// programs, installed, browse, updates or maintenance.
        function page(name: string): void {
            open();
            content.selectTab(name);
        }

        /// Opens the program's uninstall sheet; it still has to be confirmed there.
        function uninstall(desktopId: string): void {
            open();
            content.openProgram(desktopId);
        }

        function quit(): void {
            root.close();
        }
    }

    ScreenFitScale {
        anchors.fill: parent
        focus: true
        screen: root.screen

        PackagesContent {
            id: content
            anchors.fill: parent
            focus: true
            pacman: ProgramsService.manager === "" || ProgramsService.manager === "pacman"
            programsPage: Component {
                ProgramsAppContent {
                    focus: true
                    onCloseRequested: root.close()
                }
            }
            onCloseRequested: root.close()
        }
    }
}
