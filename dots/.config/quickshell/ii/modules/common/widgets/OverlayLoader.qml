import QtQuick

/**
 * Builds a full-screen overlay while it is wanted and keeps it until its way out has run.
 * The overlay declares `property bool presented` and `signal dismissed()`, which it emits
 * once it has animated away.
 */
Loader {
    id: root

    required property bool wanted
    /// Something else is taking the overlay's place (its windowed form): it goes at once.
    property bool replaced: false

    active: false

    function drop(): void {
        giveUp.stop();
        root.active = false;
    }

    function sync(): void {
        if (root.wanted) {
            giveUp.stop();
            if (root.item)
                root.item.presented = true;
            else
                root.active = true;
        } else if (root.replaced || !root.item) {
            root.drop();
        } else {
            root.item.presented = false;
            giveUp.restart();
        }
    }

    // Later in the same frame, once `wanted` and `replaced` have both settled
    onWantedChanged: Qt.callLater(root.sync)
    // Not later: the window taking over must find the overlay already gone
    onReplacedChanged: if (root.replaced)
        root.drop()
    Component.onCompleted: root.sync()

    Connections {
        target: root.item
        ignoreUnknownSignals: true
        // Not from inside the animation that emits this
        function onDismissed(): void {
            Qt.callLater(() => {
                if (!root.wanted)
                    root.drop();
            });
        }
    }

    // An overlay that never reports back must not stay on screen
    Timer {
        id: giveUp
        interval: 2000
        onTriggered: root.drop()
    }
}
