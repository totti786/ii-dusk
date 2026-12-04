import QtQuick
import qs.modules.common

/**
 * A popup window built only while wanted, which the shell fades out before destroying.
 * The compositor's own animation is off for these (Appearance, window-animation-overlays).
 */
Loader {
    id: root

    required property bool wanted
    /// Something else took over the popup: drop it without a fade
    property bool replaced: false
    /// For popups whose content has no entrance of its own
    property bool fadeIn: false

    readonly property var surface: root.item?.contentItem ?? null
    readonly property int fadeDuration: Config.options.appearance.overlayAnimation.style === "none"
        ? 0 : Math.round(Config.options.appearance.overlayAnimation.durationMs * 0.7 * Appearance.animMultiplier)
    property bool leaving: false

    active: false
    onWantedChanged: Qt.callLater(root.sync)
    onReplacedChanged: Qt.callLater(root.sync)
    Component.onCompleted: root.sync()

    function sync(): void {
        if (root.wanted) {
            if (!root.active) {
                root.active = true;
                if (root.fadeIn && root.surface) {
                    root.surface.opacity = 0;
                    root.fadeTo(1);
                }
            } else if (root.leaving) {
                root.leaving = false;
                root.fadeTo(1);
            }
        } else if (root.active) {
            if (root.replaced || !root.surface || root.fadeDuration <= 0) {
                root.drop();
            } else if (!root.leaving) {
                root.leaving = true;
                root.fadeTo(0);
            }
        }
    }

    function fadeTo(value: real): void {
        motion.stop();
        motion.target = root.surface;
        motion.to = value;
        motion.duration = root.fadeDuration;
        motion.easing.type = value > 0 ? Easing.OutCubic : Easing.InCubic;
        motion.start();
    }

    function drop(): void {
        motion.stop();
        motion.target = null;
        root.leaving = false;
        root.active = false;
    }

    NumberAnimation {
        id: motion
        property: "opacity"
        onFinished: {
            if (root.leaving)
                root.drop();
        }
    }
}
