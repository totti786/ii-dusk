import QtQuick

MouseArea { // Right side | scroll to change volume
    id: root

    signal scrollUp(delta: int)
    signal scrollDown(delta: int)
    signal movedAway()

    property bool hovered: false
    property real lastScrollX: 0
    property real lastScrollY: 0
    property bool trackingScroll: false
    property real moveThreshold: 20

    acceptedButtons: Qt.LeftButton
    hoverEnabled: true

    onEntered: {
        root.hovered = true;
    }

    onExited: {
        root.hovered = false;
        root.trackingScroll = false;
    }

    // Touchpads send many small deltas; mouse wheels send 120 per notch.
    // Fire one step per 120 accumulated units so both feel the same.
    property real wheelAccum: 0
    readonly property real wheelStep: 120

    onWheel: event => {
        const dy = event.angleDelta.y;
        if (dy !== 0) {
            // Direction change resets the accumulator
            if (root.wheelAccum * dy < 0)
                root.wheelAccum = 0;
            root.wheelAccum += dy;
            while (root.wheelAccum <= -root.wheelStep) {
                root.wheelAccum += root.wheelStep;
                root.scrollDown(-root.wheelStep);
            }
            while (root.wheelAccum >= root.wheelStep) {
                root.wheelAccum -= root.wheelStep;
                root.scrollUp(root.wheelStep);
            }
        }
        // Store the mouse position and start tracking
        root.lastScrollX = event.x;
        root.lastScrollY = event.y;
        root.trackingScroll = true;
    }

    onPositionChanged: mouse => {
        if (root.trackingScroll) {
            const dx = mouse.x - root.lastScrollX;
            const dy = mouse.y - root.lastScrollY;
            if (Math.sqrt(dx * dx + dy * dy) > root.moveThreshold) {
                root.movedAway();
                root.trackingScroll = false;
            }
        }
    }

    onContainsMouseChanged: {
        if (!root.containsMouse && root.trackingScroll) {
            root.movedAway();
            root.trackingScroll = false;
        }
    }
}
