pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import Quickshell.Widgets

Item {
    required property var host
    id: discord
    readonly property string stateGlyph: discord.muted
        ? (DiscordVoiceActivity.deafened ? "headset_off" : "mic_off") : "headset_mic"
    readonly property color stateColor: discord.muted ? Appearance.colors.colError
        : Appearance.colors.colOnLayer2
    readonly property real preferredWidth: host.diameter

    readonly property var participants: DiscordVoiceActivity.participants ?? []
    readonly property bool anyoneSpeaking: discord.participants.some(user => user?.speaking === true)
    readonly property bool muted: DiscordVoiceActivity.muted || DiscordVoiceActivity.deafened
    readonly property var speaker: {
        const talking = discord.participants.find(user => user?.speaking === true);
        const selfId = String(DiscordVoiceActivity.currentUser?.id ?? "");
        return talking ?? discord.participants.find(user => String(user?.id ?? "") === selfId)
            ?? discord.participants[0] ?? null;
    }

    Rectangle {
        anchors.centerIn: parent
        width: host.diameter
        height: width
        radius: width / 2
        color: "transparent"
        // A ring only while there is something to say with it (speaking, muted). At
        // rest the 1px outline was nearly the colour of what is behind the bubble, so
        // it showed as a faint arc on whichever side the backdrop differed.
        readonly property bool ringed: discord.anyoneSpeaking || discord.muted
        border.width: ringed ? 3 : 0
        border.color: discord.anyoneSpeaking ? Appearance.colors.colPrimary : Appearance.colors.colError

        ClippingRectangle {
            anchors.centerIn: parent
            width: host.diameter - (parent.ringed ? 10 : 4)
            height: width
            Behavior on width {
                animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
            }
            radius: width / 2
            color: Appearance.colors.colLayer2

            MaterialSymbol {
                anchors.centerIn: parent
                visible: speakerImage.status !== Image.Ready
                text: discord.stateGlyph
                fill: 1
                iconSize: Math.max(16, Math.round(host.diameter * 0.46))
                color: discord.stateColor
            }

            Image {
                id: speakerImage
                anchors.fill: parent
                source: DiscordVoiceActivity.avatarUrl(discord.speaker, 64)
                sourceSize: Qt.size(64, 64)
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: status === Image.Ready
            }
        }
    }
}

