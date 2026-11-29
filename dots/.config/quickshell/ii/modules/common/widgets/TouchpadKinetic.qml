import QtQuick
import qs.modules.common

/**
 * Touchpad scrolling for a Flickable. The content follows the fingers through a
 * short ease, and once they lift it carries on for a moment at the speed they had,
 * slowing as it goes. Fingers that stop but stay on the pad hold the content still.
 * The owner feeds it each touchpad event (ScrollWheel.touchpadStep, with the event's
 * phase) and calls stop() when a mouse wheel or a drag takes over. It follows the
 * vertical axis by default; set horizontal for a horizontal Flickable/ListView.
 */
QtObject {
    id: root

    required property Flickable flickable

    // Keep the existing vertical behaviour as the default. Horizontal owners use
    // the same finger sampling and lift physics against contentX instead.
    property bool horizontal: false

    readonly property real position: horizontal ? flickable.contentX : flickable.contentY
    readonly property real minPosition: horizontal
        ? flickable.originX - flickable.leftMargin
        : flickable.originY - flickable.topMargin
    readonly property real maxPosition: horizontal
        ? Math.max(minPosition, flickable.originX + flickable.contentWidth - flickable.width + flickable.rightMargin)
        : Math.max(minPosition, flickable.originY + flickable.contentHeight - flickable.height + flickable.bottomMargin)
    readonly property bool active: frame.running || _glideSpeed !== 0 || _samples.length > 0

    // The content closes most of the gap to its destination in about this long
    readonly property real followTau: 0.02
    // The glide keeps (1 - friction) of its speed per ms: it fades over glideTau
    // (about half a second) and runs speed × glideTau in all
    readonly property real friction: 0.002
    readonly property real glideTau: -0.001 / Math.log(1 - friction)
    // The lift speed is the mean of the last few per-event speeds that are no older
    // than relevanceMs; an event closer than minSampleMs to the last sample is
    // folded into the next, so a burst of near-simultaneous events can't spike it
    readonly property int relevanceMs: 100
    readonly property int maxSamples: 5
    readonly property int minSampleMs: 5
    // Speeds in device px per ms, as the finger sees the screen; px/s on the content
    // is that × 1000 / devicePixelRatio. Below glideStartSpeed a lift is a tap or a
    // slow placement, not a fling: no glide. Below stopSpeed the glide is over.
    readonly property real devicePixelRatio: Math.max(1, Screen.devicePixelRatio || 1)
    readonly property real glideStartSpeed: 0.5 * 1000 / devicePixelRatio
    readonly property real stopSpeed: 0.01 * 1000 / devicePixelRatio
    // A touch after this much silence lands on the content as it is: a glide stops dead
    readonly property int resumeMs: 60
    // Off: the content follows the fingers and stops where they stop
    readonly property bool glide: Config.options?.interactions?.scrolling?.touchpadKinetic ?? true

    // Where the content is heading; the owner reports it as the scroll destination
    readonly property real target: _target

    readonly property real minY: flickable.originY - flickable.topMargin
    readonly property real maxY: Math.max(minY, flickable.originY + flickable.contentHeight - flickable.height + flickable.bottomMargin)

    property real _target: 0
    // Where the events alone put the content; the glide is added on top of it
    property real _eventTarget: 0
    // Content speed at the lift (px/s, positive = down), 0 while the fingers are down;
    // _lastEventMs is the last event, or the lift once gliding
    property real _glideSpeed: 0
    property double _lastEventMs: 0
    property double _lastTickMs: 0
    // Where the fingers alone have moved the content this touch (unclamped), and the
    // position and time of the last speed sample
    property real _fingerY: 0
    property real _sampleY: 0
    property double _sampleMs: 0
    // { t, v } for the last maxSamples per-event speeds, v in px/s (positive = down)
    property var _samples: []
    property bool _writingPosition: false
    // The position as this glide last saw it
    property real _seenPosition: 0

    /**
     * One touchpad event. `step` is ScrollWheel's: positive scrolls toward the top.
     * `phase` is the WheelEvent's: the glide starts at Qt.ScrollEnd, which Qt sends
     * (with no delta) when the fingers lift. Resting fingers send nothing, so they
     * hold the content; a lift after a rest finds no recent speed and doesn't glide.
     */
    function feed(step, phase) {
        const now = Date.now();
        if (step !== 0) {
            if (!frame.running || _glideSpeed !== 0 || now - _lastEventMs > resumeMs) {
                // A new touch starts from wherever the content is now, a glide included
                _eventTarget = root.position;
                _seenPosition = root.position;
                _samples = [];
                _fingerY = 0;
                _sampleY = 0;
                _sampleMs = now;
                _glideSpeed = 0;
                _lastTickMs = now;
                frame.running = true;
            }
            _eventTarget = clamp(_eventTarget - step);
            // The content moves against the step
            _fingerY -= step;
            if (now - _sampleMs > minSampleMs) {
                const v = (_fingerY - _sampleY) / (now - _sampleMs) * 1000;
                _samples = _samples.concat([{ t: now, v: v }]).slice(-maxSamples);
                _sampleY = _fingerY;
                _sampleMs = now;
            }
            _lastEventMs = now;
            _target = _eventTarget;
        }
        if (phase === Qt.ScrollEnd)
            lift(now);
    }

    // The fingers left the pad: glide on at the speed they had just before
    function lift(now) {
        const speed = liftSpeed(now);
        _samples = [];
        if (speed === 0)
            return;
        if (!frame.running) {
            _eventTarget = root.position;
            _seenPosition = root.position;
            _lastTickMs = now;
            frame.running = true;
        }
        _glideSpeed = speed;
        _lastEventMs = now;
    }

    /** A drag or a mouse wheel took over: the content stays where it is. */
    function stop() {
        frame.running = false;
        _glideSpeed = 0;
        _samples = [];
    }

    function clamp(value) {
        return Math.max(minPosition, Math.min(maxPosition, value));
    }

    function writePosition(value) {
        _writingPosition = true;
        if (horizontal)
            flickable.contentX = value;
        else
            flickable.contentY = value;
        _seenPosition = root.position;
        _writingPosition = false;
    }

    // Someone else moved the content, so the glide gives way. A view re-estimating its size
    // mid-scroll only rounds the position to a whole pixel: that is no takeover.
    function positionMoved() {
        if (_writingPosition)
            return;
        const moved = Math.abs(root.position - _seenPosition);
        _seenPosition = root.position;
        if (moved >= 1)
            root.stop();
    }

    // The mean of the per-event speeds no older than relevanceMs at nowMs, zero when
    // too slow to glide. Resting fingers age every sample out: no speed.
    function liftSpeed(nowMs) {
        if (!glide)
            return 0;
        const recent = _samples.filter(s => nowMs - s.t < relevanceMs);
        if (recent.length === 0)
            return 0;
        let sum = 0;
        for (const s of recent)
            sum += s.v;
        const speed = sum / recent.length;
        return Math.abs(speed) <= glideStartSpeed ? 0 : speed;
    }

    // How far the glide has carried the content past the lift, at nowMs
    function glideAt(nowMs) {
        const t = Math.max(0, (nowMs - _lastEventMs) / 1000);
        return _glideSpeed * glideTau * (1 - Math.exp(-t / glideTau));
    }

    function tick() {
        const now = Date.now();
        const dt = Math.min(0.05, Math.max(0.001, (now - _lastTickMs) / 1000));
        _lastTickMs = now;
        const destination = clamp(_eventTarget + glideAt(now));
        _target = destination;
        const gap = destination - root.position;
        const speedNow = Math.abs(_glideSpeed) * Math.exp(-Math.max(0, now - _lastEventMs) / 1000 / glideTau);
        if (speedNow < stopSpeed && Math.abs(gap) < 0.5) {
            root.writePosition(destination);
            frame.running = false;
            return;
        }
        root.writePosition(root.position + gap * (1 - Math.exp(-dt / followTau)));
    }

    // A QtObject has no default property, so its children are declared as typed
    // properties (as TouchpadScrollHandler does). The frame loop runs from a touch
    // until the glide settles, never per event.
    property FrameAnimation _frame: FrameAnimation {
        id: frame
        onTriggered: root.tick()
    }

    property Connections _flickable: Connections {
        target: root.flickable
        function onMovementStarted() {
            root.stop();
        }
        function onContentXChanged() {
            if (root.horizontal)
                root.positionMoved();
        }
        function onContentYChanged() {
            if (!root.horizontal)
                root.positionMoved();
        }
        function onInteractiveChanged() {
            if (!root.flickable.interactive)
                root.stop();
        }
        function onVisibleChanged() {
            if (!root.flickable.visible)
                root.stop();
        }
        function onEnabledChanged() {
            if (!root.flickable.enabled)
                root.stop();
        }
    }

    Component.onDestruction: root.stop()
}
