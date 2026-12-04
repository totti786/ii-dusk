import QtQuick
import qs.modules.common

/**
 * Fades a window that stays built. Bind the window's `visible` to `mapped` and what used
 * to be its `visible` to `wanted`.
 */
Item {
    id: root

    required property bool wanted
    required property var window
    /// Something else took over: unmap without a fade
    property bool replaced: false

    property bool mapped: false
    readonly property int fadeDuration: Config.options.appearance.overlayAnimation.style === "none"
        ? 0 : Math.round(Config.options.appearance.overlayAnimation.durationMs * 0.7 * Appearance.animMultiplier)

    visible: false
    onWantedChanged: Qt.callLater(root.sync)
    onReplacedChanged: Qt.callLater(root.sync)
    Component.onCompleted: root.sync()

    function sync(): void {
        const surface = root.window.contentItem;
        motion.stop();
        if (root.wanted) {
            if (!root.mapped) {
                surface.opacity = 0;
                root.mapped = true;
            }
        } else if (!root.mapped || root.replaced || root.fadeDuration <= 0) {
            root.mapped = false;
            return;
        }
        motion.target = surface;
        motion.to = root.wanted ? 1 : 0;
        motion.duration = root.fadeDuration;
        motion.easing.type = root.wanted ? Easing.OutCubic : Easing.InCubic;
        motion.start();
    }

    NumberAnimation {
        id: motion
        property: "opacity"
        onFinished: {
            if (!root.wanted)
                root.mapped = false;
        }
    }
}
