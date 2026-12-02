pragma ComponentBehavior: Bound
import qs
import qs.modules.common
import qs.modules.common.utils
import qs.modules.common.functions
import qs.services
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

Scope {
    id: root

    function dismiss() {
        GlobalStates.regionSelectorOpen = false
    }

    property var action: RegionSelection.SnipAction.Copy
    property var selectionMode: RegionSelection.SelectionMode.RectCorners
    // Bumped on every open so grim starts before (or while) the overlay tree
    // is created, instead of waiting for RegionSelection to finish loading.
    property int captureToken: 0
    property string importedPath: ""
    property bool importedTemporary: false
    property string importedMonitor: ""
    property var pins: []

    function openImage(path: string, temporary: bool): void {
        if (!path.startsWith("/"))
            return;
        root.dismiss();
        root.action = RegionSelection.SnipAction.Edit;
        root.selectionMode = RegionSelection.SelectionMode.RectCorners;
        root.importedPath = path;
        root.importedTemporary = temporary && path.startsWith(Directories.screenshotTemp + "/snip-");
        root.importedMonitor = Hyprland.focusedMonitor?.name || Quickshell.screens[0]?.name || "";
        root.captureToken += 1;
        GlobalStates.regionSelectorOpen = true;
    }

    Instantiator {
        model: ScriptModel { values: root.pins; objectProp: "path" }
        delegate: ScreenshotPin {
            required property var modelData
            screen: Quickshell.screens.find(screen => screen.name === modelData.monitor) ?? Quickshell.screens[0]
            imagePath: modelData.path
            onPinClosed: {
                const path = modelData.path;
                root.pins = root.pins.filter(pin => pin.path !== path);
                Quickshell.execDetached(["rm", "--", path]);
            }
        }
    }

    property var scrollingSession: null

    Loader {
        active: root.scrollingSession !== null
        sourceComponent: ScrollingScreenshot {
            screen: root.scrollingSession?.screen ?? null
            geometry: root.scrollingSession?.geometry ?? ""
            onCancelled: root.scrollingSession = null
            onFinished: path => {
                root.scrollingSession = null;
                root.openImage(path, true);
            }
        }
    }

    function beginCapture() {
        root.importedPath = "";
        // Before the selector takes focus: focus-grabbed overlays (cheatsheet,
        // popups) close right after, but they are still in the screenshot.
        ShellRegions.freeze()
        root.captureToken += 1
    }

    function openSelector() {
        root.beginCapture()
        GlobalStates.regionSelectorOpen = true
    }

    Variants {
        model: Quickshell.screens

        delegate: Scope {
            id: monitorScope
            required property var modelData

            readonly property HyprlandMonitor monitor: Hyprland.monitorFor(monitorScope.modelData)
            property bool monitorIsFocused: (Hyprland.focusedMonitor?.id == monitor?.id)
            readonly property bool monitorWantsSelector: root.importedPath
                ? monitorScope.modelData.name === root.importedMonitor
                : !Config.options.regionSelector.showOnlyOnFocusedMonitor || monitorIsFocused
            // Keep the overlay tree after the first open so later screenshots
            // only wait on grim, not on rebuilding ~2k lines of QML.
            property bool stickyLoaded: false

            // Build the selector in the background a few seconds after the shell starts
            // (and after every reload), so the first screenshot does not pay for creating
            // ~2k lines of QML on the GUI thread while the screen is already frozen.
            Timer {
                interval: 5000
                running: true
                onTriggered: monitorScope.stickyLoaded = true
            }

            Process {
                id: captureProc
                property int pendingToken: 0
                property int activeToken: 0
                property int completedToken: 0
                property string screenshotPath: ""

                function startNext() {
                    if (running || !pendingToken)
                        return;
                    const previous = screenshotPath;
                    activeToken = pendingToken;
                    pendingToken = 0;
                    completedToken = 0;
                    screenshotPath = Directories.screenshotTemp + "/image-" + monitorScope.modelData.name + "-" + Date.now() + "-" + activeToken + ".ppm";
                    command = ["bash", "-c", 'umask 077; mkdir -p -- "$1" && exec grim -t ppm -o "$2" "$3"',
                        "screenshot", Directories.screenshotTemp, monitorScope.modelData.name, screenshotPath];
                    running = true;
                    if (previous)
                        Quickshell.execDetached(["bash", "-c", 'sleep 2; rm -f -- "$1"', "screenshot", previous]);
                }

                onExited: code => {
                    if (pendingToken) {
                        Qt.callLater(startNext);
                    } else if (code === 0) {
                        completedToken = activeToken;
                    } else if (activeToken === root.captureToken && !root.importedPath && monitorScope.monitorIsFocused) {
                        root.dismiss();
                        Quickshell.execDetached(["notify-send", Translation.tr("Could not capture this display")]);
                    }
                }
            }

            Connections {
                target: root
                function onCaptureTokenChanged() {
                    if (!monitorScope.monitorWantsSelector || root.importedPath)
                        return;
                    captureProc.pendingToken = root.captureToken;
                    captureProc.startNext();
                }
            }

            Loader {
                id: regionSelectorLoader
                active: (GlobalStates.regionSelectorOpen && monitorScope.monitorWantsSelector) || monitorScope.stickyLoaded
                asynchronous: !GlobalStates.regionSelectorOpen
                onLoaded: monitorScope.stickyLoaded = true

                sourceComponent: RegionSelection {
                    screen: monitorScope.modelData
                    importedImage: root.importedPath.length > 0 && monitorScope.monitorWantsSelector
                    screenshotPath: importedImage ? root.importedPath : captureProc.screenshotPath
                    captureReady: importedImage || (root.captureToken > 0 && captureProc.completedToken === root.captureToken)
                    captureToken: root.captureToken
                    onDismiss: root.dismiss()
                    onScrollRequested: geometry => {
                        root.dismiss();
                        root.scrollingSession = { screen: monitorScope.modelData, geometry: geometry };
                    }
                    action: root.action
                    selectionMode: root.selectionMode
                }
            }
        }
    }

    function screenshot() {
        root.action = RegionSelection.SnipAction.Copy
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    // Whole focused monitor, no selector: grim -> save + clipboard, then the
    // same preview overlay the region path raises.
    property string fullShotPath: ""
    property string fullShotMonitor: ""

    function fullscreen() {
        if (fullShotProc.running)
            return
        const name = Hyprland.focusedMonitor?.name ?? Quickshell.screens[0]?.name ?? ""
        if (name === "")
            return
        const saveDir = (Config.options.screenSnip.savePath !== "" ? Config.options.screenSnip.savePath : (Directories.home + "/Pictures/Screenshots")).toString().replace(/^file:\/\//, "")
        root.fullShotMonitor = name;
        root.fullShotPath = saveDir + "/Screenshot_" + Qt.formatDateTime(new Date(), "yyyy-MM-dd_hh.mm.ss.zzz") + ".png";
        ShellRegions.freeze();
        fullShotProc.command = ["bash", "-c", 'mkdir -p -- "$1" && grim -t png -o "$2" "$3" && wl-copy --type image/png < "$3"',
            "screenshot", saveDir, name, root.fullShotPath];
        fullShotProc.running = true
    }

    Process {
        id: fullShotProc
        onExited: exitCode => {
            if (exitCode !== 0)
                return
            ScreenshotAction.playShutterSound(ScreenshotAction.Action.Copy)
            if (Config.options.regionSelector.enableOverlay ?? true) {
                GlobalStates.screenshotOverlayMonitor = root.fullShotMonitor
                GlobalStates.screenshotOverlaySavedPath = root.fullShotPath
                GlobalStates.screenshotOverlayImagePath = root.fullShotPath
                GlobalStates.screenshotOverlayRegionX = 0
                GlobalStates.screenshotOverlayRegionY = 0
                GlobalStates.screenshotOverlayRegionW = 0
                GlobalStates.screenshotOverlayRegionH = 0
                GlobalStates.screenshotOverlayOpen = true
            } else {
                Quickshell.execDetached(["notify-send", Translation.tr("Screenshot saved"), root.fullShotPath]);
            }
        }
    }

    function search() {
        root.action = RegionSelection.SnipAction.Search
        if (Config.options.search.imageSearch.useCircleSelection) {
            root.selectionMode = RegionSelection.SelectionMode.Circle
        } else {
            root.selectionMode = RegionSelection.SelectionMode.RectCorners
        }
        root.openSelector()
    }

    function ocr() {
        root.action = RegionSelection.SnipAction.CharRecognition
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    function record() {
        if (Config.options.screenRecord.useToolbar ?? false) {
            GlobalStates.openRecordingToolbar();
            return;
        }
        root.recordDirect();
    }

    function recordWithSound() {
        if (Config.options.screenRecord.useToolbar ?? false) {
            GlobalStates.openRecordingToolbar();
            return;
        }
        root.recordWithSoundDirect();
    }

    function recordDirect() {
        root.action = RegionSelection.SnipAction.Record
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    function recordWithSoundDirect() {
        root.action = RegionSelection.SnipAction.RecordWithSound
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    function edit() {
        root.action = RegionSelection.SnipAction.Edit
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    /** Grabs a region and attaches it to the chat. */
    function askAi() {
        root.action = RegionSelection.SnipAction.AskAI
        root.selectionMode = RegionSelection.SelectionMode.RectCorners
        root.openSelector()
    }

    Connections {
        target: GlobalStates
        function onEditScreenshotRequested(path, temporary) {
            root.openImage(path, temporary);
        }
        function onPinScreenshotRequested(path) {
            if (path.startsWith(Directories.screenshotTemp + "/") || path.startsWith("/tmp/quickshell-snip-"))
                root.pins = root.pins.concat([{ path: path, monitor: Hyprland.focusedMonitor?.name || "" }]);
        }
        function onSnipForAiRequested() {
            root.askAi();
        }
        // Cancelling the selection drops a pending toolbar recording.
        function onRegionSelectorOpenChanged() {
            if (GlobalStates.regionSelectorOpen)
                return;
            GlobalStates.recordFromToolbar = false;
            const path = root.importedPath;
            const remove = root.importedTemporary;
            Qt.callLater(() => {
                if (remove && path !== root.importedPath)
                    Quickshell.execDetached(["rm", "--", path]);
                if (GlobalStates.regionSelectorOpen || root.importedPath !== path)
                    return;
                root.importedPath = "";
                root.importedTemporary = false;
                if (remove)
                    Quickshell.execDetached(["rm", "--", path]);
            });
        }
        function onRecordRegionRequested(sound) {
            if (sound) {
                root.recordWithSoundDirect();
            } else {
                root.recordDirect();
            }
        }
    }

    IpcHandler {
        target: "region"

        function close() {
            root.dismiss()
        }

        function screenshot() {
            root.screenshot()
        }
        function fullscreen() {
            root.fullscreen()
        }
        function window(): void {
            root.action = RegionSelection.SnipAction.Edit;
            root.selectionMode = RegionSelection.SelectionMode.Window;
            root.openSelector();
        }
        function editImage(path: string, temporary: bool): void {
            root.openImage(path, temporary);
        }
        function edit() {
            root.edit()
        }
        function search() {
            root.search()
        }
        function ocr() {
            root.ocr()
        }
        function askAi() {
            root.askAi()
        }
        function record() {
            root.record()
        }
        function recordWithSound() {
            root.recordWithSound()
        }
        function recordDirect() {
            root.recordDirect()
        }
        function recordWithSoundDirect() {
            root.recordWithSoundDirect()
        }
    }

    GlobalShortcut {
        name: "regionScreenshot"
        description: "Takes a screenshot of the selected region"
        onPressed: root.screenshot()
    }
    GlobalShortcut {
        name: "fullScreenshot"
        description: "Takes a screenshot of the focused monitor"
        onPressed: root.fullscreen()
    }
    GlobalShortcut {
        name: "regionSearch"
        description: "Searches the selected region"
        onPressed: root.search()
    }
    GlobalShortcut {
        name: "regionOcr"
        description: "Recognizes text in the selected region"
        onPressed: root.ocr()
    }
    GlobalShortcut {
        name: "regionRecord"
        description: "Records the selected region"
        onPressed: root.record()
    }
    GlobalShortcut {
        name: "regionRecordWithSound"
        description: "Records the selected region with sound"
        onPressed: root.recordWithSound()
    }
}
