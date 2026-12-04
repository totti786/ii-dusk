pragma ComponentBehavior: Bound

import QtQuick
import qs.modules.common

/**
 * The open and close motion of a full-screen overlay (Settings > Windows > Overlay animation).
 * Children are the surface that moves; `backdrop` only ever fades. Setting `open` to false runs
 * the way out and ends in `closed()`; setting it back before then turns round from where it is.
 */
Item {
    id: root

    property bool open: true
    default property alias content: surface.data
    property alias backdrop: back.data
    signal closed()

    readonly property var settings: Config.options.appearance.overlayAnimation
    readonly property string style: root.settings.style
    /// 0 closed, 1 open. The bounce style carries it a little past 1.
    property real progress: 0
    readonly property real fade: Math.max(0, Math.min(1, root.progress))
    readonly property int openDuration: root.style === "none" ? 0
        : Math.round(root.settings.durationMs * Appearance.animMultiplier)
    readonly property int closeDuration: Math.round(root.openDuration * 0.7)

    function run(): void {
        motion.stop();
        const target = root.open ? 1 : 0;
        const full = root.open ? root.openDuration : root.closeDuration;
        const duration = Math.round(full * Math.min(1, Math.abs(target - root.progress)));
        if (duration <= 0) {
            root.progress = target;
            if (!root.open)
                root.closed();
            return;
        }
        motion.from = root.progress;
        motion.to = target;
        motion.duration = duration;
        motion.easing.bezierCurve = !root.open ? Appearance.animationCurves.emphasizedAccel
            : root.style === "bounce" ? Appearance.animationCurves.expressiveFastSpatial
            : Appearance.animationCurves.emphasizedDecel;
        motion.start();
    }

    onOpenChanged: {
        start.stop();
        root.run();
    }
    Component.onCompleted: start.start()

    // The window has to be on screen first, or the way in is half over when it first paints
    Timer {
        id: start
        interval: 30
        onTriggered: root.run()
    }

    NumberAnimation {
        id: motion
        target: root
        property: "progress"
        easing.type: Easing.BezierSpline
        onFinished: if (!root.open)
            root.closed()
    }

    Item {
        id: back
        anchors.fill: parent
        opacity: root.fade
    }

    Item {
        id: surface
        width: root.width
        height: root.height
        opacity: root.style === "slide" ? 1 : root.fade
        scale: root.style === "fadeScale" ? 0.96 + 0.04 * root.progress
            : root.style === "zoomOut" ? 1.06 - 0.06 * root.progress
            : root.style === "bounce" ? 0.9 + 0.1 * root.progress : 1
        transform: Translate {
            y: root.style === "rise" ? (1 - root.progress) * 48
                : root.style === "slide" ? (1 - root.progress) * root.height : 0
        }
        // Fade the surface as one picture, not each child through the next; only while it moves
        layer.enabled: motion.running
        layer.smooth: true
    }
}
