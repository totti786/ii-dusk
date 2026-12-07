import QtQuick
import Quickshell
import Quickshell.Io

import qs.services
import qs.modules.common
import qs.modules.ii.clock.components

/**
 * A live loudness bar for one device: a microphone's input, or what a speaker is playing
 * (read from its monitor). Reads only while it is shown, since listening wakes a sleeping
 * sound card.
 */
Item {
    id: root

    /// The PipeWire source to read, e.g. a microphone or "<sink>.monitor"
    property string source: ""
    property bool running: root.visible && root.source.length > 0 && (Window.window?.visible ?? false)
    property color color: ClockStyle.colPrimary
    property color track: ClockStyle.colOutline

    property real level: 0
    property real shown: 0

    implicitHeight: 4

    Process {
        id: reader
        running: root.running
        command: ["python3", `${Directories.scriptPath}/audio/level.py`, root.source]
        stdout: SplitParser {
            onRead: data => root.level = parseFloat(data) || 0
        }
        onRunningChanged: if (!running) root.level = 0
    }

    // Rises at once, falls slowly, so a peak can be seen.
    Timer {
        interval: 40
        running: root.running
        repeat: true
        onTriggered: root.shown = root.level > root.shown ? root.level : Math.max(0, root.shown - 0.06)
    }

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: root.track
        opacity: 0.5
    }
    Rectangle {
        width: parent.width * Math.min(1, root.shown)
        height: parent.height
        radius: height / 2
        color: root.shown > 0.92 ? ClockStyle.colError : root.color
    }
}
