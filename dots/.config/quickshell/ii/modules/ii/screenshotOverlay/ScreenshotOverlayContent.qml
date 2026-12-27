pragma ComponentBehavior: Bound

import qs
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.utils
import qs.modules.common.widgets
import qs.services
import QtQuick
import Quickshell
import Quickshell.Widgets
import Quickshell.Io

Item {
    id: root

    signal dismissed

    // How long the preview stays when left alone.
    readonly property int dismissDelay: 4000
    // The two shapes on their own: beside the preview, above the toolbar, the window is empty.
    readonly property bool isHovered: previewHover.hovered || toolbarHover.hovered || swipe.active || resultDrag.active || saveResultProc.running || phoneSend.running

    property bool _closing: false
    property string savedPath: ""
    property string preparedPath: ""
    property bool draggedResult: false

    function prepareResult() {
        const source = GlobalStates.screenshotOverlayImagePath;
        if (!source)
            return;
        const serial = ++resultPrep.revision;
        const previous = root.preparedPath;
        if (previous)
            root.releasePreview(previous, root.draggedResult);
        root.preparedPath = "";
        root.savedPath = GlobalStates.screenshotOverlaySavedPath || "";
        root.draggedResult = false;
        resultPrep.pending = {
            serial: serial,
            path: ScreenshotAction.tempPng("result"),
            source: source,
            x: GlobalStates.screenshotOverlayRegionX, y: GlobalStates.screenshotOverlayRegionY,
            w: GlobalStates.screenshotOverlayRegionW, h: GlobalStates.screenshotOverlayRegionH
        };
        resultPrep.startNext();
    }

    Process {
        id: resultPrep
        property int revision: 0
        property var pending: null
        property var job: null

        function startNext() {
            if (running || job || !pending)
                return;
            job = pending;
            pending = null;
            command = ScreenshotAction.pngCommand(job.source, job.path, job.x, job.y, job.w, job.h);
            running = true;
        }

        onExited: code => {
            if (code === 0 && job.serial === revision)
                root.preparedPath = job.path;
            else
                Quickshell.execDetached(["rm", "-f", "--", job.path]);
            job = null;
            startNext();
        }
    }

    Component.onDestruction: {
        if (root.preparedPath)
            root.releasePreview(root.preparedPath, root.draggedResult);
        if (resultPrep.job?.path)
            Quickshell.execDetached(["rm", "-f", "--", resultPrep.job.path]);
    }

    function releasePreview(path: string, dragged: bool) {
        if (dragged) {
            Quickshell.execDetached(["bash", "-c", 'sleep 60; rm -f -- "$1"', "screenshot-drag", path]);
        } else {
            Quickshell.execDetached(["rm", "--", path]);
        }
    }

    function saveResult() {
        if (!root.preparedPath || saveResultProc.running)
            return;
        const dir = String(Config.options.screenSnip.savePath || Directories.home + "/Pictures/Screenshots").replace(/^file:\/\//, "");
        saveResultProc.revision = resultPrep.revision;
        saveResultProc.target = dir + "/Screenshot_" + Qt.formatDateTime(new Date(), "yyyy-MM-dd_hh.mm.ss.zzz") + ".png";
        saveResultProc.command = ["bash", "-c", 'mkdir -p -- "$(dirname -- "$2")" && cp -- "$1" "$2"', "screenshot-save",
            root.preparedPath, saveResultProc.target];
        saveResultProc.running = true;
    }

    Process {
        id: saveResultProc
        property string target: ""
        property int revision: 0
        onExited: code => {
            if (code === 0) {
                if (revision === resultPrep.revision)
                    root.savedPath = target;
            } else
                Quickshell.execDetached(["notify-send", Translation.tr("Could not save screenshot")]);
        }
    }

    function copyResult() {
        if (root.preparedPath)
            Quickshell.execDetached(["bash", "-c", 'wl-copy --type image/png < "$1"', "screenshot-copy", root.preparedPath]);
    }

    function openEditor() {
        if (!root.preparedPath)
            return;
        const path = root.preparedPath;
        root.preparedPath = "";
        GlobalStates.editScreenshotRequested(path, true);
        root._startClose();
    }

    function pinResult() {
        if (!root.preparedPath)
            return;
        const path = root.preparedPath;
        root.preparedPath = "";
        GlobalStates.pinScreenshotRequested(path);
        root._startClose();
    }

    // Horizontal slide. 0 = in place; the hidden position clears the window's
    // left edge, so the card arrives from the screen edge (or the vertical bar).
    readonly property real hiddenOffset: -(root.implicitWidth + 32)
    property real cardOffset: hiddenOffset
    property real toolbarOffset: hiddenOffset
    // Live finger/pointer drag of a swipe-to-dismiss, added on top.
    property real swipeOffset: 0
    // Auto-dismiss clock, 1 → 0. Drawn as the bar along the preview's foot.
    property real remaining: 1

    // Outer layout dimensions
    property real maxPreviewWidth: 320
    property real maxPreviewHeight: 220

    property real regionAspect: {
        var rw = GlobalStates.screenshotOverlayRegionW;
        var rh = GlobalStates.screenshotOverlayRegionH;
        if (rw > 0 && rh > 0)
            return rw / rh;
        var iw = previewImage.implicitWidth;
        var ih = previewImage.implicitHeight;
        if (iw > 0 && ih > 0)
            return iw / ih;
        return 16 / 9;
    }

    property real previewW: Math.min(maxPreviewWidth, maxPreviewHeight * regionAspect)
    property real previewH: previewW / regionAspect

    property real toolbarBtnHeight: 42
    property real toolbarSpacing: 4
    property real toolbarPadding: 6
    property real toolbarH: toolbarBtnHeight + toolbarPadding * 2
    readonly property real columnSpacing: 8

    // KDE Connect takes the capture only while its service is on, the phone is
    // paired and reachable, and that phone can receive shared files.
    readonly property bool phoneShareAvailable: KdeConnectService.serviceEnabled
        && KdeConnectService.activeReachable
        && (KdeConnectService.activeDevice?.paired ?? false)
        && (KdeConnectService.activeDevice?.supportedPlugins ?? []).indexOf("kdeconnect_share") >= 0

    implicitWidth: Math.max(previewW, toolbar.implicitWidth)
    implicitHeight: previewH + columnSpacing + toolbarH

    // Where the window takes the pointer; clicks anywhere else reach what is behind it.
    readonly property Region inputRegion: Region {
        width: root.previewW
        height: root.previewH

        Region {
            y: root.previewH + root.columnSpacing
            width: toolbar.width
            height: root.toolbarH
        }
    }

    onIsHoveredChanged: {
        if (root._closing)
            return;
        if (root.isHovered)
            countdown.stop();
        else
            countdown.restart();
    }

    NumberAnimation {
        id: countdown
        target: root
        property: "remaining"
        from: 1
        to: 0
        duration: root.dismissDelay
        onFinished: root._startClose()
    }

    Connections {
        target: GlobalStates
        function onScreenshotOverlayImagePathChanged() {
            if (GlobalStates.screenshotOverlayImagePath !== "")
                Qt.callLater(root.resetResult);
        }
    }

    Component.onCompleted: Qt.callLater(root.resetResult)

    function resetResult() {
        root.prepareResult();
        root._enter();
    }

    // ── Entrance: card slides in, toolbar follows a beat later, the photo
    // settles from a slight zoom under a fading flash. Also replayed when a new
    // screenshot lands while the preview is still up.
    function _enter() {
        closeAnim.stop();
        root._closing = false;
        root.swipeOffset = 0;
        enterAnim.restart();
        if (!root.isHovered)
            countdown.restart();
    }

    ParallelAnimation {
        id: enterAnim

        NumberAnimation {
            target: root
            property: "cardOffset"
            to: 0
            duration: Appearance.animation.elementMoveEnter.duration
            easing.type: Appearance.animation.elementMoveEnter.type
            easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve
        }
        SequentialAnimation {
            PauseAnimation {
                duration: Math.round(70 * Appearance.animMultiplier)
            }
            NumberAnimation {
                target: root
                property: "toolbarOffset"
                to: 0
                duration: Appearance.animation.elementMoveEnter.duration
                easing.type: Appearance.animation.elementMoveEnter.type
                easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve
            }
        }
        NumberAnimation {
            target: previewImage
            property: "settle"
            from: 1.12
            to: 1
            duration: Math.round(Appearance.animation.elementMoveEnter.duration * 1.5)
            easing.type: Appearance.animation.elementMoveEnter.type
            easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve
        }
        NumberAnimation {
            target: flash
            property: "opacity"
            from: 0.55
            to: 0
            duration: Math.round(Appearance.animation.elementMoveEnter.duration * 1.2)
            easing.type: Easing.OutCubic
        }
    }

    // ── Exit: the reverse, from wherever a swipe left it; toolbar leaves first.
    SequentialAnimation {
        id: closeAnim

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "toolbarOffset"
                to: root.hiddenOffset
                duration: Appearance.animation.elementMoveExit.duration
                easing.type: Appearance.animation.elementMoveExit.type
                easing.bezierCurve: Appearance.animation.elementMoveExit.bezierCurve
            }
            SequentialAnimation {
                PauseAnimation {
                    duration: Math.round(40 * Appearance.animMultiplier)
                }
                NumberAnimation {
                    target: root
                    property: "cardOffset"
                    to: root.hiddenOffset
                    duration: Appearance.animation.elementMoveExit.duration
                    easing.type: Appearance.animation.elementMoveExit.type
                    easing.bezierCurve: Appearance.animation.elementMoveExit.bezierCurve
                }
            }
        }
        ScriptAction {
            script: root.dismissed()
        }
    }

    function _startClose() {
        if (root._closing)
            return;
        root._closing = true;
        countdown.stop();
        enterAnim.stop();
        // Fold an in-progress swipe into the offsets so the exit continues it.
        root.cardOffset += root.swipeOffset;
        root.toolbarOffset += root.swipeOffset;
        root.swipeOffset = 0;
        closeAnim.start();
    }

    // Copies what the preview shows, under a name the phone can display, and
    // shares that copy. The copy comes first: dismissing the overlay deletes the
    // snip temp file.
    function sendToPhone() {
        if (phoneSend.running || !root.phoneShareAvailable)
            return;
        var esc = function (s) {
            return String(s).replace(/'/g, "'\\''");
        };
        var dir = Directories.phoneShare;
        var dst = dir + "/Screenshot_" + Qt.formatDateTime(new Date(), "yyyy-MM-dd-hh-mm-ss") + ".png";
        var srcPath = GlobalStates.screenshotOverlayImagePath;
        var hasCrop = GlobalStates.screenshotOverlayRegionW > 0 && GlobalStates.screenshotOverlayRegionH > 0;

        var cmd = "mkdir -p '" + esc(dir) + "' && find '" + esc(dir) + "' -maxdepth 1 -name 'screenshot-*.png' -mtime +1 -delete";
        if (hasCrop) {
            cmd += " && magick '" + esc(srcPath) + "' -crop " + Math.round(GlobalStates.screenshotOverlayRegionW) + "x" + Math.round(GlobalStates.screenshotOverlayRegionH) + "+" + Math.round(GlobalStates.screenshotOverlayRegionX) + "+" + Math.round(GlobalStates.screenshotOverlayRegionY) + " +repage '" + esc(dst) + "'";
        } else {
            cmd += " && cp '" + esc(srcPath) + "' '" + esc(dst) + "'";
        }

        phoneSend.deviceId = KdeConnectService.activeDeviceId;
        phoneSend.deviceName = KdeConnectService.activeDeviceDisplayName;
        phoneSend.target = dst;
        phoneSend.command = ["bash", "-c", cmd];
        phoneSend.running = true;
    }

    // Runs the copy and then the share. The overlay closes only once this ends:
    // closing destroys the Process, so an exit after that is never delivered.
    Process {
        id: phoneSend

        property string deviceId: ""
        property string deviceName: ""
        property string target: ""

        onExited: (exitCode, exitStatus) => {
            if (exitCode === 0) {
                KdeConnectService.shareUrl(phoneSend.deviceId, "file://" + phoneSend.target);
                Quickshell.execDetached(["notify-send", "-a", "Shell", "-i", "camera-photo", "-t", "4000", "KDE Connect", Translation.tr("Sending screenshot to %1").arg(String(phoneSend.deviceName))]);
            } else {
                Quickshell.execDetached(["notify-send", "-a", "Shell", "-i", "dialog-error", "KDE Connect", Translation.tr("Could not prepare the screenshot")]);
            }
            root._startClose();
        }
    }


    NumberAnimation {
        id: swipeBack
        target: root
        property: "swipeOffset"
        to: 0
        duration: Appearance.animation.elementMove.duration
        easing.type: Appearance.animation.elementMove.type
        easing.bezierCurve: Appearance.animation.elementMove.bezierCurve
    }

    // Screenshot preview
    Item {
        id: previewWrap
        width: root.previewW
        height: root.previewH
        opacity: Math.max(0, Math.min(1, 1 + (root.cardOffset + root.swipeOffset) / (root.implicitWidth * 0.8)))
        transform: Translate {
            x: root.cardOffset + root.swipeOffset
        }

        Drag.dragType: Drag.Automatic
        Drag.supportedActions: Qt.CopyAction
        Drag.mimeData: root.preparedPath ? {
            "text/uri-list": "file://" + root.preparedPath.split("/").map(encodeURIComponent).join("/") + "\r\n"
        } : ({})
        DragHandler {
            id: resultDrag
            enabled: !!root.preparedPath
            target: null
            onActiveChanged: {
                if (active) {
                    root.draggedResult = true;
                    previewWrap.Drag.active = true;
                } else {
                    previewWrap.Drag.active = false;
                }
            }
        }

        HoverHandler {
            id: previewHover
        }

        ClippingRectangle {
            id: imageCard
            anchors.fill: parent
            radius: Appearance.rounding.large
            color: Appearance.colors.colLayer0

            Image {
                id: previewImage
                // Entrance zoom, around the preview's centre.
                property real settle: 1
                source: GlobalStates.screenshotOverlayImagePath !== "" ? "file://" + GlobalStates.screenshotOverlayImagePath : ""
                asynchronous: true
                smooth: true
                visible: status === Image.Ready
                transform: Scale {
                    origin.x: imageCard.width / 2 - previewImage.x
                    origin.y: imageCard.height / 2 - previewImage.y
                    xScale: previewImage.settle
                    yScale: previewImage.settle
                }

                property real rW: GlobalStates.screenshotOverlayRegionW
                property real rH: GlobalStates.screenshotOverlayRegionH
                property real rX: GlobalStates.screenshotOverlayRegionX
                property real rY: GlobalStates.screenshotOverlayRegionY

                property bool hasCrop: rW > 0 && rH > 0

                property real imgW: sourceSize.width > 0 ? sourceSize.width : implicitWidth
                property real imgH: sourceSize.height > 0 ? sourceSize.height : implicitHeight

                property real activeW: hasCrop ? rW : imgW
                property real activeH: hasCrop ? rH : imgH

                property real scaleFactor: {
                    if (activeW <= 0 || activeH <= 0)
                        return 1;
                    return Math.max(parent.width / activeW, parent.height / activeH);
                }

                width: hasCrop ? (imgW * scaleFactor) : parent.width
                height: hasCrop ? (imgH * scaleFactor) : parent.height
                fillMode: hasCrop ? Image.Stretch : Image.PreserveAspectCrop

                x: hasCrop ? (-(rX * scaleFactor) + (parent.width - rW * scaleFactor) / 2) : 0
                y: hasCrop ? (-(rY * scaleFactor) + (parent.height - rH * scaleFactor) / 2) : 0
            }

            // Shutter flash, fades as the photo settles.
            Rectangle {
                id: flash
                anchors.fill: parent
                color: "white"
                opacity: 0
            }

            // Time left before the preview goes away; freezes while hovered.
            Rectangle {
                id: countdownTrack
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: 14
                }
                height: 4
                radius: height / 2
                color: ColorUtils.transparentize(Appearance.colors.colLayer0, 0.35)
                opacity: root.isHovered || root._closing ? 0 : 1

                Behavior on opacity {
                    animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                }

                Rectangle {
                    anchors {
                        left: parent.left
                        top: parent.top
                        bottom: parent.bottom
                    }
                    width: parent.width * root.remaining
                    radius: parent.radius
                    color: Appearance.colors.colPrimary
                }
            }
        }
    }

    // Toolbar — pill without border, buttons in the primary-container voice.
    Rectangle {
        id: toolbar
        y: root.previewH + root.columnSpacing
        height: root.toolbarH
        width: implicitWidth
        implicitWidth: buttonRow.implicitWidth + root.toolbarPadding * 2
        radius: Appearance.rounding.full
        color: Appearance.colors.colSurfaceContainerHigh
        opacity: Math.max(0, Math.min(1, 1 + (root.toolbarOffset + root.swipeOffset) / (root.implicitWidth * 0.8)))
        transform: Translate {
            x: root.toolbarOffset + root.swipeOffset
        }

        // Swipe left to dismiss; a short swipe springs back.
        DragHandler {
            id: swipe
            target: null
            xAxis.enabled: true
            yAxis.enabled: false
            onTranslationChanged: {
                if (!root._closing)
                    root.swipeOffset = Math.min(0, translation.x) + Math.max(0, translation.x) * 0.15;
            }
            onActiveChanged: {
                if (active || root._closing)
                    return;
                if (root.swipeOffset < -Math.min(120, root.implicitWidth * 0.3))
                    root._startClose();
                else
                    swipeBack.restart();
            }
        }

        HoverHandler {
            id: toolbarHover
        }

        Row {
            id: buttonRow
            anchors.centerIn: parent
            spacing: root.toolbarSpacing

            OverlayButton {
                size: root.toolbarBtnHeight
                symbol: "close"
                tip: Translation.tr("Close preview")
                onClicked: root._startClose()
            }

            OverlayButton {
                size: root.toolbarBtnHeight
                symbol: root.savedPath ? "folder_open" : "save"
                emphasized: true
                label: root.savedPath ? Translation.tr("Show in Files") : Translation.tr("Save")
                enabled: !!root.savedPath || !!root.preparedPath
                onClicked: {
                    if (!root.savedPath) {
                        root.saveResult();
                        return;
                    }
                    Quickshell.execDetached(["bash", "-c",
                        'qs -c ii ipc call filemanager openPath "$(dirname -- "$1")" >/dev/null 2>&1 || xdg-open "$(dirname -- "$1")"',
                        "screenshot-files", root.savedPath]);
                }
            }

            OverlayButton {
                size: root.toolbarBtnHeight
                symbol: "content_copy"
                tip: Translation.tr("Copy image")
                enabled: !!root.preparedPath
                onClicked: root.copyResult()
            }

            OverlayButton {
                size: root.toolbarBtnHeight
                symbol: "edit"
                tip: Translation.tr("Edit screenshot")
                enabled: !!root.preparedPath
                onClicked: root.openEditor()
            }

            OverlayButton {
                size: root.toolbarBtnHeight
                symbol: "push_pin"
                tip: Translation.tr("Pin to desktop")
                enabled: !!root.preparedPath
                onClicked: root.pinResult()
            }

            OverlayButton {
                size: root.toolbarBtnHeight
                objectName: "discardPreviewButton"
                symbol: "delete"
                tip: Translation.tr("Discard preview")
                danger: true
                onClicked: root._startClose()
            }

            // ii tools: straight into the phone's gallery (instead of KDE Connect's copy
            // to Downloads), when PC screenshots are not already sent automatically.
            OverlayButton {
                objectName: "phoneGalleryButton"
                visible: IiLinkService.canSaveShotToPhone
                size: root.toolbarBtnHeight
                symbol: "add_photo_alternate"
                label: Translation.tr("Save to %1").arg(String(IiLinkService.shotPhoneName || Translation.tr("phone")))
                onClicked: {
                    IiLinkService.saveShotToPhone(GlobalStates.screenshotOverlayImagePath, {
                        x: GlobalStates.screenshotOverlayRegionX, y: GlobalStates.screenshotOverlayRegionY,
                        w: GlobalStates.screenshotOverlayRegionW, h: GlobalStates.screenshotOverlayRegionH
                    });
                    root._startClose();
                }
            }

            OverlayButton {
                objectName: "phoneShareButton"
                visible: root.phoneShareAvailable && !IiLinkService.canSaveShotToPhone
                size: root.toolbarBtnHeight
                symbol: "smartphone"
                label: Translation.tr("Send to %1").arg(String(KdeConnectService.activeDeviceDisplayName || Translation.tr("phone")))
                onClicked: root.sendToPhone()
            }
        }
    }

    // Pill button: circle (or pill with a label) at rest, squares off under the
    // pointer, dips on press. Destructive buttons turn error on hover.
    component OverlayButton: Rectangle {
        id: btn

        signal clicked

        property real size: 48
        property string symbol: ""
        property string label: ""
        property string tip: ""
        Accessible.name: label || tip
        opacity: enabled ? 1 : 0.45
        property bool danger: false
        property bool emphasized: false
        readonly property bool hot: btnHover.hovered
        readonly property bool sharp: Appearance.rounding.scale === 0
        readonly property color colContent: danger && hot ? Appearance.colors.colOnErrorContainer
            : emphasized ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurfaceVariant

        height: size
        width: label.length > 0 ? btnRow.implicitWidth + 32 : size
        radius: sharp ? 0 : (hot ? Math.min(size * 0.3, Appearance.rounding.normal) : size / 2)
        color: {
            if (danger && hot)
                return btnTap.pressed ? Appearance.colors.colErrorContainerActive : Appearance.colors.colErrorContainerHover;
            if (emphasized)
                return btnTap.pressed ? Appearance.colors.colPrimaryActive : hot ? Appearance.colors.colPrimaryHover : Appearance.colors.colPrimary;
            if (btnTap.pressed)
                return Appearance.colors.colSurfaceContainerHighestActive;
            return hot ? Appearance.colors.colSurfaceContainerHighest : "transparent";
        }
        scale: btnTap.pressed ? 0.95 : 1

        Behavior on radius {
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }
        Behavior on color {
            animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
        }
        Behavior on scale {
            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
        }

        Row {
            id: btnRow
            anchors.centerIn: parent
            spacing: 8

            MaterialSymbol {
                anchors.verticalCenter: parent.verticalCenter
                text: btn.symbol
                iconSize: 20
                fill: btn.hot ? 1 : 0
                color: btn.colContent
            }

            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                visible: btn.label.length > 0
                text: btn.label
                font.pixelSize: Appearance.font.pixelSize.normal
                font.weight: Font.Medium
                color: btn.colContent
            }
        }

        StyledToolTip {
            text: btn.tip
            requireOverlay: false
            extraVisibleCondition: btn.tip.length > 0 && btn.hot
        }

        HoverHandler {
            id: btnHover
            cursorShape: Qt.PointingHandCursor
        }

        TapHandler {
            id: btnTap
            onTapped: btn.clicked()
        }
    }
}
