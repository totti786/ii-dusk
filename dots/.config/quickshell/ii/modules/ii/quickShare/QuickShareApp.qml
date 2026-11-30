pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

import qs
import qs.services
import qs.modules.common

/**
 * The Quick Share app: its lifecycle and its ways in. The open state is
 * GlobalStates.quickShareAppOpen, so Search's shell-app list and the IPC target end in the
 * same flag. The window is built only while open; the daemon keeps running without it.
 */
Scope {
    id: root

    function requestOpen(): void { GlobalStates.openQuickShareApp(); }
    function requestClose(): void { GlobalStates.quickShareAppOpen = false; }
    function requestToggle(): void {
        if (GlobalStates.quickShareAppOpen)
            root.requestClose();
        else
            root.requestOpen();
    }

    Loader {
        id: deferredWindowLoader
        active: GlobalStates.quickShareAppOpen
        source: "QuickShareWindow.qml"

        Connections {
            target: deferredWindowLoader.item
            function onCloseRequested() { root.requestClose() }
        }
    }

    GlobalShortcut {
        name: "quickShareToggle"
        description: "Toggles Quick Share"
        onPressed: root.requestToggle()
    }

    IpcHandler {
        target: "quickshare"
        function open(): void { root.requestOpen(); }
        function close(): void { root.requestClose(); }
        function toggle(): void { root.requestToggle(); }
        // Share files from anywhere (file manager, scripts): the island's bubble, or this
        // window without it, takes them and lists the nearby phones to pick from.
        function share(path: string): void {
            QuickShareService.stage([path]);
        }
        // Several files at once (the standalone File Manager app), as {"paths": [...]}.
        // Not a bare array: `qs ipc call` takes the brackets off an argument that starts with
        // one and splits it at the commas, so one file arrives as a string and more are refused.
        function shareList(paths: string): void {
            let value = null;
            try {
                value = JSON.parse(paths);
            } catch (e) {}
            const list = Array.isArray(value) ? value : typeof value === "string" ? [value] : value?.paths;
            if (Array.isArray(list) && list.length > 0 && list.every(p => typeof p === "string" && p !== ""))
                QuickShareService.stage(list);
            else
                console.warn("[quickshare] shareList needs {\"paths\": [...]}, got:", paths);
        }
        function clear(): void { QuickShareService.pending = []; }
        function clipboard(): void { QuickShareService.shareClipboard(); }
        function screenshot(): void { QuickShareService.shareLastScreenshot(); }
    }
}
