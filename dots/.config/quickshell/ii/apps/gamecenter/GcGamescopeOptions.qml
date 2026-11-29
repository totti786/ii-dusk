pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import "GcGamescope.js" as Gs

/**
 * gamescope options as choices, with the argument line itself underneath for anything else.
 * The line is the only state: the choices read it and `edited` carries the new one ("" asks
 * for the default again).
 */
ColumnLayout {
    id: root

    /// The arguments in effect
    property string value: ""
    /// What `value` is when nothing was chosen
    property string defaultValue: ""
    /// The focused display: {width, height, refresh}; empty until the helper answers
    property var display: ({})
    signal edited(string args)

    readonly property int displayWidth: root.display?.width || 1920
    readonly property int displayHeight: root.display?.height || 1080
    readonly property int displayRefresh: Math.round(root.display?.refresh || 60)
    /// Common heights below the display's, in the display's shape
    readonly property var lowerSizes: [1440, 1080, 900, 720, 540].filter(h => h < root.displayHeight).map(h => {
        const w = Math.round(h * root.displayWidth / root.displayHeight / 2) * 2;
        return { value: w + "x" + h, label: w + " × " + h };
    })
    readonly property string upscaler: {
        const f = Gs.get(root.value, "filter") ?? "";
        return f === "linear" ? "" : f;
    }

    function read(key: string): string {
        return String(Gs.get(root.value, key) ?? "");
    }
    function size(widthKey: string, heightKey: string): string {
        const w = root.read(widthKey), h = root.read(heightKey);
        return w || h ? w + "x" + h : "";
    }
    function change(changes: var): void {
        root.edited(Gs.set(root.value, changes));
    }
    function changeSize(widthKey: string, heightKey: string, value: string): void {
        const parts = value.split("x");
        const changes = {};
        changes[widthKey] = parts[0] ?? "";
        changes[heightKey] = parts[1] ?? "";
        root.change(changes);
    }

    spacing: 8

    component Heading: StyledText {
        Layout.topMargin: 6
        color: Appearance.colors.colOnLayer2
        font.pixelSize: Appearance.font.pixelSize.small
        font.variableAxes: ({ "wght": 600 })
    }
    component Note: StyledText {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Appearance.colors.colSubtext
        font.pixelSize: Appearance.font.pixelSize.smaller
    }

    Heading { text: Translation.tr("Window") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: Gs.get(root.value, "fullscreen") ? "fullscreen" : Gs.get(root.value, "borderless") ? "borderless" : "windowed"
        options: [
            { value: "fullscreen", label: Translation.tr("Fullscreen") },
            { value: "borderless", label: Translation.tr("Borderless") },
            { value: "windowed", label: Translation.tr("Windowed") }
        ]
        onPicked: v => root.change({ fullscreen: v === "fullscreen", borderless: v === "borderless" })
    }

    Heading { text: Translation.tr("Screen resolution") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: root.size("outputWidth", "outputHeight")
        options: [{
                value: root.displayWidth + "x" + root.displayHeight,
                label: Translation.tr("Display (%1)").arg(root.displayWidth + " × " + root.displayHeight)
            }].concat(root.lowerSizes)
        onPicked: v => root.changeSize("outputWidth", "outputHeight", v)
    }

    Heading { text: Translation.tr("Game resolution") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: root.size("gameWidth", "gameHeight")
        options: [{ value: "", label: Translation.tr("Same as screen") }].concat(root.lowerSizes)
        onPicked: v => root.changeSize("gameWidth", "gameHeight", v)
    }
    Note { text: Translation.tr("A lower game resolution runs faster; gamescope scales it up to the screen.") }

    Heading { text: Translation.tr("Upscaling filter") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: root.upscaler
        options: [
            { value: "", label: Translation.tr("Linear"), hint: Translation.tr("The default: smooth and soft") },
            { value: "fsr", label: "FSR", hint: Translation.tr("AMD FidelityFX Super Resolution 1.0, works on any GPU") },
            { value: "nis", label: "NIS", hint: Translation.tr("NVIDIA Image Scaling") },
            { value: "sgsr", label: "SGSR", hint: Translation.tr("Snapdragon Game Super Resolution") },
            { value: "nearest", label: Translation.tr("Nearest"), hint: Translation.tr("Hard edges, no smoothing") },
            { value: "pixel", label: Translation.tr("Pixel"), hint: Translation.tr("For pixel art") }
        ]
        onPicked: v => root.change({ filter: v })
    }

    Heading {
        visible: sharpness.visible
        text: Translation.tr("Sharpness")
    }
    GcChoice {
        id: sharpness
        Layout.fillWidth: true
        visible: ["fsr", "nis", "sgsr"].includes(root.upscaler)
        small: true
        value: root.read("sharpness")
        // gamescope counts down: 0 is the sharpest, 20 the softest
        options: [
            { value: "10", label: Translation.tr("Soft") },
            { value: "5", label: Translation.tr("Medium") },
            { value: "", label: Translation.tr("Default") },
            { value: "0", label: Translation.tr("Maximum") }
        ]
        onPicked: v => root.change({ sharpness: v })
    }

    Heading { text: Translation.tr("Scaling") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: root.read("scaler")
        options: [
            { value: "", label: Translation.tr("Automatic") },
            { value: "fit", label: Translation.tr("Fit"), hint: Translation.tr("Keeps the shape, with bars if needed") },
            { value: "fill", label: Translation.tr("Fill"), hint: Translation.tr("Keeps the shape and crops the edges") },
            { value: "stretch", label: Translation.tr("Stretch"), hint: Translation.tr("Fills the screen, changing the shape") },
            { value: "integer", label: Translation.tr("Whole steps"), hint: Translation.tr("Scales by 2×, 3× and so on only") }
        ]
        onPicked: v => root.change({ scaler: v })
    }

    Heading { text: Translation.tr("Frame limit") }
    GcChoice {
        Layout.fillWidth: true
        small: true
        value: root.read("refresh")
        options: [{ value: "", label: Translation.tr("Off") }].concat(
            Array.from(new Set([30, 40, 48, 60, 90, 120, 144, 165, 240].filter(f => f < root.displayRefresh).concat([root.displayRefresh])))
                .map(f => ({ value: String(f), label: Translation.tr("%1 FPS").arg(f) })))
        onPicked: v => root.change({ refresh: v })
    }

    Heading { text: Translation.tr("Extras") }
    Flow {
        Layout.fillWidth: true
        spacing: 8
        Repeater {
            model: [
                { key: "grabCursor", label: Translation.tr("Lock mouse"), hint: Translation.tr("For a camera that stops turning at the screen edge") },
                { key: "grabKeyboard", label: Translation.tr("Grab keyboard"), hint: Translation.tr("Keyboard shortcuts go to the game") },
                { key: "forceFullscreen", label: Translation.tr("Stretch game windows"), hint: Translation.tr("For a game that opens in a small window inside gamescope") },
                { key: "adaptiveSync", label: Translation.tr("Adaptive sync"), hint: Translation.tr("VRR, on displays that have it") },
                { key: "hdr", label: "HDR", hint: Translation.tr("Needs an HDR display") }
            ]
            delegate: RippleButton {
                id: extra
                required property var modelData
                readonly property bool on: !!Gs.get(root.value, extra.modelData.key)
                implicitHeight: 34
                implicitWidth: extraRow.implicitWidth + 26
                buttonRadius: Appearance.rounding.full
                colBackground: extra.on ? Appearance.colors.colSecondaryContainer : Appearance.colors.colLayer3
                colBackgroundHover: extra.on ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer3Hover
                colRipple: extra.on ? Appearance.colors.colSecondaryContainerActive : Appearance.colors.colLayer3Active
                onClicked: {
                    const changes = {};
                    changes[extra.modelData.key] = !extra.on;
                    root.change(changes);
                }
                StyledToolTip {
                    text: extra.modelData.hint
                }
                contentItem: Item {
                    RowLayout {
                        id: extraRow
                        anchors.centerIn: parent
                        spacing: 6
                        MaterialSymbol {
                            text: extra.on ? "check" : "add"
                            iconSize: 17
                            color: extra.on ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3
                        }
                        StyledText {
                            text: extra.modelData.label
                            font.pixelSize: Appearance.font.pixelSize.small
                            color: extra.on ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer3
                        }
                    }
                }
            }
        }
    }

    GcField {
        Layout.fillWidth: true
        Layout.topMargin: 6
        label: Translation.tr("gamescope arguments (edit for anything else)")
        mono: true
        text: root.value
        placeholder: root.defaultValue
        input.onEditingFinished: if (text !== root.value) root.edited(text)
    }
    GcButton {
        visible: root.value !== root.defaultValue
        kind: "text"
        iconName: "restart_alt"
        label: Translation.tr("Use the default")
        onClicked: root.edited("")
    }
}
