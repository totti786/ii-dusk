pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

import qs.services
import qs.modules.common

/**
 * What the mixer needs beyond the node volumes, all through pactl (PipeWire's Pulse layer):
 * listening to a microphone through the speakers (a loopback module per source), the ports
 * of each device, and which device each app is playing to.
 */
Singleton {
    id: root

    /// source name -> loopback module id, for every microphone being listened to
    property var monitors: ({})
    /// device name -> { ports: [{ name, description, available }], active }
    property var ports: ({})
    /// sink-input / source-output object.serial -> device name
    property var routes: ({})

    property string lastError: ""

    function isMonitoring(sourceName: string): bool {
        return root.monitors[sourceName] !== undefined;
    }

    function refresh(): void {
        if (!modulesProc.running)
            modulesProc.running = true;
        if (!sinksProc.running)
            sinksProc.running = true;
        if (!sourcesProc.running)
            sourcesProc.running = true;
        if (!sinkInputsProc.running)
            sinkInputsProc.running = true;
        if (!sourceOutputsProc.running)
            sourceOutputsProc.running = true;
    }

    // ── Listening to a microphone ────────────────────────────────────────────
    function setMonitoring(sourceName: string, on: bool): void {
        if (on && !root.isMonitoring(sourceName)) {
            loadProc.sourceName = sourceName;
            loadProc.command = ["pactl", "load-module", "module-loopback", `source=${sourceName}`,
                "latency_msec=30", "source_dont_move=true", "sink_input_properties=media.name=Monitor\\ of\\ " + sourceName.replace(/[^A-Za-z0-9_.-]/g, "_")];
            loadProc.running = true;
        } else if (!on && root.isMonitoring(sourceName)) {
            unloadProc.command = ["pactl", "unload-module", String(root.monitors[sourceName])];
            unloadProc.running = true;
        }
    }

    Process {
        id: loadProc
        property string sourceName: ""
        stdout: StdioCollector { id: loadOut }
        stderr: StdioCollector { id: loadErr }
        onExited: code => {
            if (code === 0) {
                const next = Object.assign({}, root.monitors);
                next[loadProc.sourceName] = parseInt(loadOut.text.trim());
                root.monitors = next;
                root.lastError = "";
            } else {
                root.lastError = loadErr.text.trim() || Translation.tr("Could not start listening");
            }
            root.refresh();
        }
    }

    Process {
        id: unloadProc
        onExited: root.refresh()
    }

    Process {
        id: modulesProc
        command: ["pactl", "list", "short", "modules"]
        stdout: StdioCollector {
            onStreamFinished: {
                const found = {};
                for (const line of this.text.split("\n")) {
                    const cols = line.split("\t");
                    if (cols[1] !== "module-loopback")
                        continue;
                    const match = (cols[2] ?? "").match(/(?:^|\s)source=(\S+)/);
                    if (match)
                        found[match[1]] = parseInt(cols[0]);
                }
                if (JSON.stringify(found) !== JSON.stringify(root.monitors))
                    root.monitors = found;
            }
        }
    }

    // ── Ports ────────────────────────────────────────────────────────────────
    function setPort(isSink: bool, deviceName: string, portName: string): void {
        setPortProc.command = ["pactl", isSink ? "set-sink-port" : "set-source-port", deviceName, portName];
        setPortProc.running = true;
    }

    Process {
        id: setPortProc
        onExited: root.refresh()
    }

    function readPorts(text: string): void {
        let list;
        try {
            list = JSON.parse(text || "[]");
        } catch (e) {
            return;
        }
        const next = Object.assign({}, root.ports);
        for (const device of list) {
            const ports = (device.ports ?? []).map(port => ({
                name: port.name,
                description: port.description,
                available: port.availability !== "not available"
            }));
            next[device.name] = { ports: ports, active: device.active_port ?? "" };
        }
        root.ports = next;
    }

    Process {
        id: sinksProc
        command: ["pactl", "-f", "json", "list", "sinks"]
        stdout: StdioCollector { onStreamFinished: root.readPorts(this.text) }
    }
    Process {
        id: sourcesProc
        command: ["pactl", "-f", "json", "list", "sources"]
        stdout: StdioCollector { onStreamFinished: root.readPorts(this.text) }
    }

    // ── Which device an app uses ─────────────────────────────────────────────
    function routeOf(stream): string {
        const serial = stream?.properties["object.serial"];
        return serial === undefined ? "" : (root.routes[String(serial)] ?? "");
    }

    function moveStream(stream, isSink: bool, device): void {
        const serial = stream?.properties["object.serial"];
        if (serial === undefined || !device)
            return;
        moveProc.command = ["pactl", isSink ? "move-sink-input" : "move-source-output", String(serial), device.name];
        moveProc.running = true;
    }

    Process {
        id: moveProc
        onExited: root.refresh()
    }

    // The stream lists name devices by index, so the device lists are read first
    // and the streams are resolved against them.
    property var sinkNames: ({})
    property var sourceNames: ({})
    property var sinkInputs: []
    property var sourceOutputs: []

    function resolveRoutes(): void {
        const next = {};
        for (const input of root.sinkInputs) {
            const serial = input.properties?.["object.serial"];
            if (serial !== undefined)
                next[String(serial)] = root.sinkNames[input.sink] ?? "";
        }
        for (const output of root.sourceOutputs) {
            const serial = output.properties?.["object.serial"];
            if (serial !== undefined)
                next[String(serial)] = root.sourceNames[output.source] ?? "";
        }
        root.routes = next;
    }

    Process {
        id: sinkInputsProc
        command: ["pactl", "-f", "json", "list", "sink-inputs"]
        stdout: StdioCollector {
            onStreamFinished: {
                try { root.sinkInputs = JSON.parse(this.text || "[]"); } catch (e) { root.sinkInputs = []; }
                root.resolveRoutes();
            }
        }
    }
    Process {
        id: sourceOutputsProc
        command: ["pactl", "-f", "json", "list", "source-outputs"]
        stdout: StdioCollector {
            onStreamFinished: {
                try { root.sourceOutputs = JSON.parse(this.text || "[]"); } catch (e) { root.sourceOutputs = []; }
                root.resolveRoutes();
            }
        }
    }
    Process {
        id: indexProc
        command: ["sh", "-c", "pactl list short sinks; echo ---; pactl list short sources"]
        stdout: StdioCollector {
            onStreamFinished: {
                const sinks = {};
                const sources = {};
                let into = sinks;
                for (const line of this.text.split("\n")) {
                    if (line === "---") {
                        into = sources;
                        continue;
                    }
                    const cols = line.split("\t");
                    if (cols.length > 1)
                        into[cols[0]] = cols[1];
                }
                root.sinkNames = sinks;
                root.sourceNames = sources;
                root.resolveRoutes();
            }
        }
    }

    Timer {
        interval: 100
        running: true
        repeat: false
        onTriggered: root.refresh()
    }

    // Names by index change only when devices come and go.
    Connections {
        target: Audio
        function onOutputDevicesChanged() { indexProc.running = true; }
        function onInputDevicesChanged() { indexProc.running = true; }
    }
    Component.onCompleted: indexProc.running = true
}
