pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Services.Pipewire

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * One PipeWire node as a card: what it is, a volume slider that may go past 100 %, a mute
 * button and, for a device, the button that makes it the default.
 */
Rectangle {
    id: root

    required property PwNode node
    /// A sound card's speakers or microphone rather than an app's stream.
    property bool device: false
    property bool isDefault: false
    /// The loudest the slider goes, as a fraction of full volume.
    property real maxVolume: 1.5

    signal makeDefault()

    /// What the level bar reads: a microphone itself, or what a speaker is playing.
    /// Metering records the device, and recording a Bluetooth mic drops the headphones into
    /// the low-quality headset mode: only the one chosen as default is worth that.
    readonly property bool leftAlone: !root.isSink && !root.isDefault && (root.node?.name ?? "").startsWith("bluez_")
    readonly property string levelSource: root.device && root.node && !root.leftAlone ? (root.isSink ? root.node.name + ".monitor" : root.node.name) : ""
    readonly property bool listening: root.device && !root.isSink && MixerTools.monitors[root.node?.name ?? ""] !== undefined
    readonly property var portInfo: root.device ? (MixerTools.ports[root.node?.name ?? ""] ?? null) : null
    readonly property var visiblePorts: (root.portInfo?.ports ?? []).filter(port => port.available || port.name === root.portInfo.active)
    /// A jack with nothing in it: WirePlumber won't make it the default.
    readonly property bool unplugged: (root.portInfo?.ports?.length ?? 0) > 0 && root.portInfo.ports.every(port => !port.available)
    property bool routeOpen: false
    readonly property var routeTargets: root.isSink ? Audio.selectableOutputDevices : Audio.inputDevices
    readonly property string currentRoute: root.device ? "" : MixerTools.routeOf(root.node)

    readonly property var audio: root.node?.audio ?? null
    readonly property bool muted: root.audio?.muted ?? false
    readonly property real volume: root.audio?.volume ?? 0
    readonly property bool isSink: root.node?.isSink ?? true
    readonly property string title: root.device ? Audio.friendlyDeviceName(root.node) : Audio.appNodeDisplayName(root.node)
    readonly property string subtitle: {
        if (root.unplugged)
            return Translation.tr("Not plugged in");
        if (root.device)
            return root.node?.description && root.node.description !== root.title ? root.node.description : "";
        return root.node?.properties["media.name"] ?? "";
    }
    readonly property string deviceSymbol: {
        const text = `${root.node?.description ?? ""} ${root.node?.nickname ?? ""}`.toLowerCase();
        if (root.node?.properties["device.api"] === "bluez5")
            return "bluetooth_audio";
        if (/head(phone|set)/.test(text))
            return "headphones";
        if (/hdmi|displayport|\bdp\b/.test(text))
            return "tv";
        return root.isSink ? "speaker" : "mic";
    }
    readonly property string appIcon: {
        const _ = TaskbarApps.iconThemeRevision;
        let icon = AppSearch.guessIcon(root.node?.properties["application.icon-name"] ?? "");
        if (AppSearch.iconExists(icon))
            return Quickshell.iconPath(icon, "");
        icon = AppSearch.guessIcon(root.node?.properties["application.name"] ?? root.node?.properties["node.name"] ?? "");
        return AppSearch.iconExists(icon) ? Quickshell.iconPath(icon, "") : "";
    }

    Layout.fillWidth: true
    implicitHeight: row.implicitHeight + ClockStyle.gap * 2
    radius: ClockStyle.radiusLarge
    color: root.isDefault ? ClockStyle.colActiveCard : ClockStyle.colSurfaceHigh
    opacity: root.muted ? 0.75 : 1

    Behavior on color { ColorAnimation { duration: Appearance.dur(200) } }
    Behavior on opacity { NumberAnimation { duration: Appearance.dur(150) } }

    PwObjectTracker {
        objects: [root.node]
    }

    // Under the row, so the slider and buttons keep their own clicks.
    MouseArea {
        anchors.fill: parent
        enabled: root.device && !root.isDefault && !root.unplugged
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.makeDefault()
    }

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.margins: ClockStyle.gap
        spacing: ClockStyle.gap

        Rectangle {
            Layout.preferredWidth: 48
            Layout.preferredHeight: 48
            radius: root.device ? ClockStyle.radiusFull : ClockStyle.radiusNormal
            color: root.isDefault ? ClockStyle.colPrimary : ClockStyle.colSurfaceHigh

            Image {
                anchors.centerIn: parent
                width: 30
                height: 30
                visible: !root.device && root.appIcon !== ""
                source: root.appIcon
                sourceSize: Qt.size(60, 60)
                asynchronous: true
            }
            MaterialSymbol {
                anchors.centerIn: parent
                visible: root.device || root.appIcon === ""
                text: root.device ? root.deviceSymbol : (root.isSink ? "music_note" : "mic")
                fill: root.isDefault ? 1 : 0
                iconSize: 26
                color: root.isDefault ? ClockStyle.colOnPrimary : ClockStyle.colOnSurfaceVariant
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            RowLayout {
                Layout.fillWidth: true
                spacing: ClockStyle.gapSmall

                StyledText {
                    Layout.fillWidth: true
                    text: root.title
                    color: root.isDefault ? ClockStyle.colOnActiveCard : ClockStyle.colOnBackground
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                }
                StyledText {
                    text: `${Math.round(root.volume * 100)}%`
                    color: root.volume > 1 ? ClockStyle.colTertiary : (root.isDefault ? ClockStyle.colOnActiveCard : ClockStyle.colSubtext)
                    font.family: ClockStyle.fontNumbers
                    font.pixelSize: ClockStyle.textSmall
                }
            }
            StyledText {
                Layout.fillWidth: true
                visible: text.length > 0
                text: root.subtitle
                color: root.isDefault ? ClockStyle.colOnActiveCard : ClockStyle.colSubtext
                font.pixelSize: ClockStyle.textSmall
                elide: Text.ElideRight
            }
            StyledSlider {
                Layout.fillWidth: true
                from: 0
                to: root.maxVolume
                value: root.volume
                dividerValues: [1]
                stopIndicatorValues: []
                configuration: StyledSlider.Configuration.S
                tooltipContent: `${Math.round(value * 100)}%`
                enabled: root.audio !== null
                onMoved: if (root.audio) root.audio.volume = value
            }
            MixerLevel {
                Layout.fillWidth: true
                Layout.topMargin: 2
                visible: root.device
                source: root.levelSource
                color: root.isDefault ? ClockStyle.colOnActiveCard : ClockStyle.colPrimary
            }
            StyledText {
                Layout.fillWidth: true
                Layout.topMargin: 4
                visible: root.listening
                text: Translation.tr("You are hearing this microphone through your speakers. Use headphones to avoid an echo.")
                color: ClockStyle.colTertiary
                font.pixelSize: ClockStyle.textSmall
                wrapMode: Text.Wrap
            }
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: 6
                visible: root.visiblePorts.length > 1
                spacing: ClockStyle.gapSmall
                Repeater {
                    model: root.visiblePorts
                    delegate: ClockChip {
                        required property var modelData
                        label: modelData.description
                        selected: modelData.name === root.portInfo?.active
                        onClicked: MixerTools.setPort(root.isSink, root.node.name, modelData.name)
                    }
                }
            }
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: 6
                visible: root.routeOpen && !root.device
                spacing: ClockStyle.gapSmall
                Repeater {
                    model: root.routeOpen ? root.routeTargets : []
                    delegate: ClockChip {
                        required property var modelData
                        symbol: root.isSink ? Audio.outputDeviceIcon(modelData) : "mic"
                        label: Audio.friendlyDeviceName(modelData)
                        selected: modelData.name === root.currentRoute
                        onClicked: MixerTools.moveStream(root.node, root.isSink, modelData)
                    }
                }
            }
        }

        ClockIconButton {
            visible: root.device && !root.isSink
            symbol: "hearing"
            toggled: root.listening
            tooltip: root.listening ? Translation.tr("Stop listening to this microphone") : Translation.tr("Listen to this microphone through the speakers")
            onClicked: MixerTools.setMonitoring(root.node.name, !root.listening)
        }

        ClockIconButton {
            visible: !root.device
            symbol: "alt_route"
            toggled: root.routeOpen
            tooltip: root.isSink ? Translation.tr("Choose where this app plays") : Translation.tr("Choose which microphone this app uses")
            onClicked: {
                root.routeOpen = !root.routeOpen;
                if (root.routeOpen)
                    MixerTools.refresh();
            }
        }

        ClockIconButton {
            symbol: root.muted ? (root.isSink ? "volume_off" : "mic_off") : (root.isSink ? "volume_up" : "mic")
            toggled: root.muted
            tooltip: root.muted ? Translation.tr("Unmute") : Translation.tr("Mute")
            enabled: root.audio !== null
            onClicked: if (root.audio) root.audio.muted = !root.audio.muted
        }

        ClockIconButton {
            visible: root.device
            symbol: root.isDefault ? "check_circle" : "radio_button_unchecked"
            filled: root.isDefault
            tooltip: root.isDefault ? Translation.tr("Default device") : root.unplugged ? Translation.tr("Nothing is plugged in") : Translation.tr("Make default")
            enabled: !root.isDefault && !root.unplugged
            onClicked: root.makeDefault()
        }
    }
}
