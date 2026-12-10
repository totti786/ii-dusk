pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.modules.ii.easyEffects.components
import "../../../../services/easyEffects/EasyEffectsLogic.js" as Logic
import "../../../../services/easyEffects/EasyEffectsPlugins.js" as Plugins

/**
 * The loaded preset's equalizer as a graph: drag a point for frequency and gain, scroll
 * over it for width, double-click the graph to add a band, right-click a point to remove
 * it. Edits are heard at once when live apply is on and kept with Save.
 */
Item {
    id: root

    required property var editor
    required property var panels
    property bool compact: false

    readonly property var spec: Plugins.plugins.equalizer
    readonly property string instance: root.editor.chain.find(id => Logic.instanceParts(id).plugin === "equalizer") ?? ""
    readonly property var block: root.instance.length > 0 ? root.editor.blockOf(root.instance) : null
    readonly property int count: Number(root.block?.["num-bands"] ?? 0)
    readonly property bool split: root.block?.["split-channels"] === true
    property string channel: "left"
    readonly property var bands: {
        const source = root.block?.[root.split ? root.channel : "left"] ?? {};
        const list = [];
        for (let n = 0; n < root.count; n++) {
            const band = source[`band${n}`];
            if (band && band.type !== "Off")
                list.push({ index: n, type: band.type, frequency: Number(band.frequency), gain: Number(band.gain), q: Number(band.q) });
        }
        return list;
    }
    property int selected: -1
    readonly property var current: root.bands.find(band => band.index === root.selected) ?? null
    readonly property real preamp: Number(root.block?.["input-gain"] ?? 0)
    /// Grows to fit the preset, never while a point is held.
    property real range: 12
    readonly property var frequencies: Logic.logFrequencies(220, 20, 20000)
    readonly property var types: [
        { id: "Bell", label: Translation.tr("Bell"), help: Translation.tr("Boost or cut around one frequency") },
        { id: "Lo-shelf", label: Translation.tr("Low shelf"), help: Translation.tr("Boost or cut everything below the frequency") },
        { id: "Hi-shelf", label: Translation.tr("High shelf"), help: Translation.tr("Boost or cut everything above the frequency") },
        { id: "Hi-pass", label: Translation.tr("High pass"), help: Translation.tr("Remove what is below the frequency") },
        { id: "Lo-pass", label: Translation.tr("Low pass"), help: Translation.tr("Remove what is above the frequency") },
        { id: "Notch", label: Translation.tr("Notch"), help: Translation.tr("Cut out one narrow frequency") }
    ]

    function fitRange(): void {
        const peak = root.bands.reduce((most, band) => Math.max(most, Math.abs(band.gain)), 0);
        root.range = Math.min(36, Math.max(12, Math.ceil(peak / 6) * 6));
    }
    onInstanceChanged: { root.selected = -1; Qt.callLater(root.fitRange); }
    Component.onCompleted: root.fitRange()
    Connections {
        target: root.editor
        function onSavedTextChanged() { Qt.callLater(root.fitRange); }
    }

    function hasGain(type: string): bool {
        return type === "Bell" || type.endsWith("shelf");
    }

    function edit(change: var): void {
        const data = JSON.parse(JSON.stringify(root.editor.data));
        const block = data[root.editor.pipeline][root.instance];
        change(block, root.split ? [root.channel] : root.spec.channels);
        root.editor.replace(data);
    }

    function setBand(index: int, values: var): void {
        root.edit((block, channels) => channels.forEach(channel => Object.assign(block[channel][`band${index}`], values)));
    }

    function addBand(hz: real, db: real): void {
        let index = 0;
        const source = root.block?.[root.split ? root.channel : "left"] ?? {};
        while (index < root.count && source[`band${index}`] && source[`band${index}`].type !== "Off")
            index++;
        if (index >= root.spec.bands.count)
            return;
        root.edit((block, channels) => {
            root.spec.channels.forEach(channel => {
                block[channel] = block[channel] ?? {};
                // every band below the count has to exist
                for (let n = 0; n <= index; n++)
                    block[channel][`band${n}`] = block[channel][`band${n}`]
                        ?? Object.assign(Logic.bandBlock(root.spec.bands, n), { type: "Off" });
            });
            block["num-bands"] = Math.max(Number(block["num-bands"] ?? 0), index + 1);
            channels.forEach(channel => Object.assign(block[channel][`band${index}`],
                { type: "Bell", mode: "APO (DR)", frequency: Math.round(hz), gain: db, q: 1.2, mute: false }));
        });
        root.selected = index;
    }

    function removeBand(index: int): void {
        root.setBand(index, { type: "Off", gain: 0 });
        if (root.selected === index)
            root.selected = -1;
    }

    function addEqualizer(): void {
        // a new equalizer comes with 32 flat bands; start with ten at the usual octaves
        const data = Logic.addEffect(root.editor.data, root.editor.pipeline, Plugins.plugins, "equalizer",
            // ahead of a limiter, so a boost can't clip past it
            root.editor.chain.findIndex(item => Logic.instanceParts(item).plugin === "limiter"));
        const id = Logic.chainOf(data, root.editor.pipeline).find(item => Logic.instanceParts(item).plugin === "equalizer");
        const block = data[root.editor.pipeline][id];
        const octaves = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
        block["num-bands"] = octaves.length;
        root.spec.channels.forEach(channel => {
            block[channel] = {};
            octaves.forEach((hz, n) => block[channel][`band${n}`] = Object.assign(Logic.bandBlock(root.spec.bands, n),
                { type: "Bell", mode: "APO (DR)", frequency: hz, gain: 0, q: 1.41 }));
        });
        root.editor.data = data;
        root.editor.save();
    }

    function openAutoEq(): void {
        const sheet = root.panels.show(autoEqSheet, {});
        sheet?.added.connect(name => EasyEffects.loadPreset(name, "output", false));
    }

    Component {
        id: autoEqSheet
        AutoEqSheet {}
    }

    function hzText(hz: real): string {
        return hz >= 1000 ? `${(hz / 1000).toFixed(hz >= 10000 ? 1 : 2)} kHz` : `${Math.round(hz)} Hz`;
    }

    /// One value with a step down and up; scrolling over it steps too.
    component Stepper: Rectangle {
        id: stepper
        property string caption: ""
        property string value: ""
        property string help: ""
        signal stepped(int direction)

        Layout.fillWidth: true
        implicitHeight: stepperRow.implicitHeight + EasyEffectsStyle.gap
        radius: EasyEffectsStyle.radiusRow
        color: EasyEffectsStyle.colRow

        RowLayout {
            id: stepperRow
            anchors {
                left: parent.left
                right: parent.right
                verticalCenter: parent.verticalCenter
                leftMargin: EasyEffectsStyle.gap
                rightMargin: EasyEffectsStyle.gapSmall
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 0
                StyledText {
                    text: stepper.caption
                    font.pixelSize: EasyEffectsStyle.textSmall
                    color: EasyEffectsStyle.colSubtext
                }
                StyledText {
                    Layout.fillWidth: true
                    text: stepper.value
                    elide: Text.ElideRight
                    font.pixelSize: EasyEffectsStyle.textNormal
                    font.weight: Font.DemiBold
                    color: EasyEffectsStyle.colOnSurface
                }
            }

            EasyEffectsButton {
                iconOnly: true
                tooltip: stepper.help
                symbol: "remove"
                onClicked: stepper.stepped(-1)
            }
            EasyEffectsButton {
                iconOnly: true
                tooltip: stepper.help
                symbol: "add"
                onClicked: stepper.stepped(1)
            }
        }

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => stepper.stepped(event.angleDelta.y > 0 ? 1 : -1)
        }
    }

    // ── Nothing to edit ─────────────────────────────────────────────────
    ColumnLayout {
        anchors.centerIn: parent
        visible: root.instance.length === 0 && !root.editor.loading
        spacing: EasyEffectsStyle.gap

        ClockEmptyState {
            Layout.alignment: Qt.AlignHCenter
            symbol: "equalizer"
            title: root.editor.presetName.length === 0 ? Translation.tr("No preset loaded")
                : Translation.tr("This preset has no equalizer")
            subtitle: root.editor.presetName.length === 0 ? Translation.tr("Pick one on the Presets page.") : ""
        }

        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            spacing: EasyEffectsStyle.gapSmall

            EasyEffectsButton {
                visible: root.editor.ready
                variant: "filled"
                symbol: "add"
                label: Translation.tr("Add equalizer")
                tooltip: Translation.tr("Add a ten band equalizer to this preset")
                onClicked: root.addEqualizer()
            }
            EasyEffectsButton {
                visible: root.editor.pipeline === "output"
                symbol: "headphones"
                label: Translation.tr("Headphone correction")
                tooltip: Translation.tr("Add the AutoEq correction for your headphones")
                onClicked: root.openAutoEq()
            }
        }
    }

    // ── The equalizer ───────────────────────────────────────────────────
    ColumnLayout {
        anchors.fill: parent
        visible: root.instance.length > 0
        spacing: EasyEffectsStyle.gap

        Flow {
            Layout.fillWidth: true
            spacing: EasyEffectsStyle.gapSmall

            EasyEffectsButton {
                visible: root.editor.pipeline === "output"
                symbol: "headphones"
                label: Translation.tr("Headphone correction")
                tooltip: Translation.tr("Add the AutoEq correction for your headphones")
                onClicked: root.openAutoEq()
            }
            EasyEffectsButton {
                symbol: "add"
                label: Translation.tr("Add band")
                tooltip: Translation.tr("Add a band at 1 kHz")
                onClicked: root.addBand(1000, 0)
            }
            EasyEffectsButton {
                symbol: "horizontal_rule"
                label: Translation.tr("Flatten")
                tooltip: Translation.tr("Set every gain and the preamp to 0 dB")
                onClicked: root.edit((block, channels) => {
                    block["input-gain"] = 0;
                    channels.forEach(channel => root.bands.forEach(band => block[channel][`band${band.index}`].gain = 0));
                })
            }
            EasyEffectsSegmented {
                visible: root.split
                current: root.channel
                options: [
                    { id: "left", icon: "", label: Translation.tr("Left") },
                    { id: "right", icon: "", label: Translation.tr("Right") }
                ]
                onChosen: id => root.channel = id
            }
            EasyEffectsButton {
                visible: root.editor.dirty
                symbol: "undo"
                label: Translation.tr("Revert")
                tooltip: Translation.tr("Drop the unsaved changes")
                onClicked: root.editor.revert()
            }
            EasyEffectsButton {
                visible: root.editor.dirty
                variant: "filled"
                symbol: "save"
                label: Translation.tr("Save")
                tooltip: Translation.tr("Save to the preset (Ctrl+S)")
                onClicked: root.editor.save()
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 200
            radius: EasyEffectsStyle.radiusPane
            color: EasyEffectsStyle.colPane

            Item {
                id: plot
                anchors.fill: parent
                anchors.margins: EasyEffectsStyle.gapHuge
                anchors.leftMargin: EasyEffectsStyle.gapHuge * 2
                // A frequency axis reads left to right in every language.
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true

                function xOf(hz: real): real {
                    return plot.width * Math.log10(Math.max(20, Math.min(20000, hz)) / 20) / 3;
                }
                function hzAt(x: real): real {
                    return 20 * Math.pow(1000, Math.max(0, Math.min(1, x / Math.max(1, plot.width))));
                }
                function yOf(db: real): real {
                    return plot.height * (0.5 - Math.max(-root.range, Math.min(root.range, db)) / (2 * root.range));
                }
                function dbAt(y: real): real {
                    const db = (0.5 - y / Math.max(1, plot.height)) * 2 * root.range;
                    return Math.round(Math.max(-root.range, Math.min(root.range, db)) * 10) / 10;
                }

                Repeater {
                    model: [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]
                    Item {
                        id: tick
                        required property int modelData
                        x: plot.xOf(tick.modelData)
                        height: plot.height
                        Rectangle {
                            width: 1
                            height: parent.height
                            color: EasyEffectsStyle.colOutline
                            opacity: 0.5
                        }
                        StyledText {
                            anchors.horizontalCenter: parent.left
                            anchors.top: parent.bottom
                            anchors.topMargin: 2
                            text: tick.modelData >= 1000 ? `${tick.modelData / 1000}k` : tick.modelData
                            font.pixelSize: EasyEffectsStyle.textSmall
                            color: EasyEffectsStyle.colSubtext
                        }
                    }
                }

                Repeater {
                    model: [1, 0.5, 0, -0.5, -1]
                    Item {
                        id: level
                        required property real modelData
                        y: plot.yOf(level.modelData * root.range)
                        width: plot.width
                        Rectangle {
                            width: parent.width
                            height: 1
                            color: EasyEffectsStyle.colOutline
                            opacity: level.modelData === 0 ? 1 : 0.5
                        }
                        StyledText {
                            anchors.right: parent.left
                            anchors.rightMargin: EasyEffectsStyle.gapSmall
                            anchors.verticalCenter: parent.top
                            text: (level.modelData > 0 ? "+" : "") + Math.round(level.modelData * root.range)
                            font.pixelSize: EasyEffectsStyle.textSmall
                            color: EasyEffectsStyle.colSubtext
                        }
                    }
                }

                // The selected band on its own, under the total.
                ResponseCurve {
                    anchors.fill: parent
                    visible: root.current !== null
                    range: root.range
                    lineWidth: 2
                    colLine: EasyEffectsStyle.colTertiary
                    fill: false
                    values: root.current ? Logic.equalizerResponse({ band0: root.current }, 1, root.frequencies) : []
                }

                ResponseCurve {
                    anchors.fill: parent
                    range: root.range
                    lineWidth: 3
                    fill: false
                    values: Logic.equalizerResponse(root.block?.[root.split ? root.channel : "left"], root.count, root.frequencies)
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: root.selected = -1
                    onDoubleClicked: mouse => root.addBand(plot.hzAt(mouse.x), plot.dbAt(mouse.y))
                }

                Repeater {
                    // by index, so a point keeps its grab while its values change
                    model: root.bands.length

                    Rectangle {
                        id: point
                        required property int index
                        readonly property var band: root.bands[point.index] ?? null
                        readonly property bool chosen: point.band !== null && point.band.index === root.selected
                        width: point.chosen ? 22 : 16
                        height: width
                        radius: width / 2
                        x: point.band ? plot.xOf(point.band.frequency) - width / 2 : 0
                        y: point.band ? plot.yOf(root.hasGain(point.band.type) ? point.band.gain : 0) - height / 2 : 0
                        z: point.chosen ? 2 : 1
                        color: point.chosen ? EasyEffectsStyle.colTertiary : EasyEffectsStyle.colPrimary
                        border.width: 2
                        border.color: EasyEffectsStyle.colPane

                        MouseArea {
                            id: grip
                            anchors.fill: parent
                            anchors.margins: -6
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            preventStealing: true
                            cursorShape: Qt.PointingHandCursor
                            onPressed: mouse => {
                                if (mouse.button === Qt.RightButton)
                                    root.removeBand(point.band.index);
                                else
                                    root.selected = point.band.index;
                            }
                            onPositionChanged: mouse => {
                                if (!(mouse.buttons & Qt.LeftButton) || !point.band)
                                    return;
                                const at = mapToItem(plot, mouse.x, mouse.y);
                                const values = { frequency: Math.round(plot.hzAt(at.x)) };
                                if (root.hasGain(point.band.type))
                                    values.gain = plot.dbAt(at.y);
                                root.setBand(point.band.index, values);
                            }
                            onWheel: wheel => {
                                root.selected = point.band.index;
                                const q = point.band.q * (wheel.angleDelta.y > 0 ? 1.15 : 1 / 1.15);
                                root.setBand(point.band.index, { q: Math.round(Math.max(0.1, Math.min(20, q)) * 100) / 100 });
                            }

                            StyledToolTip {
                                text: point.band ? [root.hzText(point.band.frequency)]
                                    .concat(root.hasGain(point.band.type) ? [`${point.band.gain.toFixed(1)} dB`] : [])
                                    .concat([`Q ${point.band.q.toFixed(2)}`]).join(" · ") : ""
                            }
                        }
                    }
                }
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: EasyEffects.liveError.length > 0 && root.editor.dirty
            text: EasyEffects.liveError
            wrapMode: Text.Wrap
            font.pixelSize: EasyEffectsStyle.textSmall
            color: EasyEffectsStyle.colError
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.current === null
            text: Translation.tr("Drag a point to shape the sound, scroll on it for width, double-click to add one, right-click to remove it.")
            wrapMode: Text.Wrap
            font.pixelSize: EasyEffectsStyle.textSmall
            color: EasyEffectsStyle.colSubtext
        }

        Flow {
            Layout.fillWidth: true
            visible: root.current !== null
            spacing: EasyEffectsStyle.gapTiny

            Repeater {
                model: root.types
                EasyEffectsButton {
                    required property var modelData
                    variant: root.current?.type === modelData.id ? "filled" : "tonal"
                    label: modelData.label
                    tooltip: modelData.help
                    onClicked: root.setBand(root.selected, { type: modelData.id })
                }
            }
            EasyEffectsButton {
                variant: "danger"
                symbol: "delete"
                label: Translation.tr("Remove band")
                tooltip: Translation.tr("Remove the selected band (or right-click its point)")
                onClicked: root.removeBand(root.selected)
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: root.compact ? 2 : 4
            uniformCellWidths: true
            columnSpacing: EasyEffectsStyle.gapSmall
            rowSpacing: EasyEffectsStyle.gapSmall

            Stepper {
                caption: Translation.tr("Preamp")
                help: Translation.tr("Level before the equalizer. Lower it if boosts distort")
                value: `${root.preamp.toFixed(1)} dB`
                onStepped: direction => root.edit(block => block["input-gain"] = Math.round(Math.max(-36, Math.min(36, root.preamp + direction * 0.5)) * 10) / 10)
            }
            Stepper {
                visible: root.current !== null
                caption: Translation.tr("Frequency")
                help: Translation.tr("Where the band works, in semitone steps")
                value: root.current ? root.hzText(root.current.frequency) : ""
                onStepped: direction => root.setBand(root.selected, { frequency: Math.round(Math.max(20, Math.min(20000, root.current.frequency * Math.pow(2, direction / 12)))) })
            }
            Stepper {
                visible: root.current !== null && root.hasGain(root.current.type)
                caption: Translation.tr("Gain")
                help: Translation.tr("How much the band boosts or cuts")
                value: root.current ? `${root.current.gain.toFixed(1)} dB` : ""
                onStepped: direction => root.setBand(root.selected, { gain: Math.round(Math.max(-36, Math.min(36, root.current.gain + direction * 0.5)) * 10) / 10 })
            }
            Stepper {
                visible: root.current !== null
                caption: Translation.tr("Q")
                help: Translation.tr("Width of the band: higher is narrower")
                value: root.current ? root.current.q.toFixed(2) : ""
                onStepped: direction => root.setBand(root.selected, { q: Math.round(Math.max(0.1, Math.min(20, root.current.q + direction * 0.1)) * 100) / 100 })
            }
        }
    }
}
