pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.music

// Listen Together: start or join a room, and see who is in it. Rooms work with Metrolist's.
// Laid out like the app's other pages: a hero that says where you are, then panes and rows.
MusicPage {
    id: root

    readonly property var room: MusicTogether.room
    readonly property string status: root.room.status ?? "off"
    readonly property bool offline: root.status === "off"
    readonly property bool inRoom: root.status === "in"
    readonly property bool hosting: root.inRoom && root.room.role === "host"
    readonly property var members: root.inRoom ? (root.room.users ?? []) : []
    readonly property var requests: root.hosting ? (root.room.requests ?? []) : []
    readonly property var suggestions: root.hosting ? (root.room.suggestions ?? []) : []
    readonly property string problem: MusicTogether.failure || root.room.error || ""
    property bool otherServer: false
    property string copied: ""

    // What was typed is kept here: every update from the room replaces `room`.
    property string typedName: ""
    property string typedCode: ""
    property string typedServer: ""
    readonly property string name: root.typedName.length > 0 ? root.typedName : (root.room.name ?? "")
    readonly property bool named: root.name.trim().length > 0

    function start(op: string): void {
        MusicTogether.command(op, { name: root.name, code: root.typedCode,
            server: root.otherServer ? root.typedServer : "" });
    }

    function set(key: string, value: var): void {
        MusicTogether.command("set", { key: key, value: value });
    }

    // Asks for the saved name and any room already open
    Component.onCompleted: MusicTogether.command("hello", null)

    model: []

    Timer {
        id: copiedTimer
        interval: 1800
        onTriggered: root.copied = ""
    }

    component Rows: Column {
        width: parent?.width ?? 0
        spacing: MusicStyle.rowGap
    }

    component Section: MusicSectionHead {
        width: parent?.width ?? 0
    }

    header: Column {
        width: root.width
        spacing: MusicStyle.gapLarge

        MusicHero {
            width: parent.width
            spec: ({ title: 80, right: 260, min: 260 })
            caption: root.hosting ? Translation.tr("You're hosting")
                : root.inRoom ? Translation.tr("Listening along") : Translation.tr("With friends")
            title: root.inRoom ? (root.room.code ?? "")
                : root.offline ? Translation.tr("Listen together")
                : root.status === "waiting" ? Translation.tr("Almost in") : Translation.tr("Connecting")
            meta: root.hosting ? Translation.tr("Share this code. Your music plays for everyone in the room.")
                : root.inRoom ? Translation.tr("The host chooses the music. Play any song to suggest it to them.")
                : root.status === "waiting" ? Translation.tr("Waiting for the host to let you in.")
                : root.offline ? Translation.tr("Hear the same song at the same moment. Rooms also work with Metrolist on phones.")
                : ""
            side: artwork

            MusicButton {
                visible: root.inRoom
                kind: "filled"
                size: MusicStyle.heroActionSize
                symbol: root.copied ? "check" : "content_copy"
                label: root.copied ? Translation.tr("Copied") : Translation.tr("Copy code")
                onClicked: {
                    Quickshell.clipboardText = root.room.code ?? "";
                    root.copied = "code";
                    copiedTimer.restart();
                }
            }
            MusicButton {
                visible: root.inRoom && !root.hosting
                kind: "tonal"
                size: MusicStyle.heroActionSize
                symbol: "sync"
                label: Translation.tr("Catch up")
                onClicked: MusicTogether.command("resync", null)
            }
            MusicButton {
                visible: !root.offline
                kind: root.inRoom ? "error" : "tonal"
                size: MusicStyle.heroActionSize
                symbol: root.inRoom ? "logout" : "close"
                label: root.inRoom ? Translation.tr("Leave room") : Translation.tr("Cancel")
                onClicked: MusicTogether.command("leave", null)
            }
        }

        MusicFormRow {
            width: parent.width
            visible: root.problem.length > 0 || (root.inRoom && !!root.room.note)
            symbol: root.problem.length > 0 ? "error" : "info"
            title: {
                const text = root.problem.length > 0 ? root.problem : (root.room.note ?? "");
                return text ? Translation.tr(text) : "";
            }
        }

        // ── not in a room ──
        MusicPane {
            width: parent.width
            visible: root.offline
            title: Translation.tr("Your name")
            description: Translation.tr("What the others in the room see")
            MusicField {
                Layout.fillWidth: true
                leadingSymbol: "person"
                placeholder: Translation.tr("Type a name")
                text: root.name
                onTextEdited: value => root.typedName = value.slice(0, 30)
            }
        }
        GridLayout {
            width: parent.width
            visible: root.offline
            columns: root.width < MusicStyle.narrowBreakpoint ? 1 : 2
            columnSpacing: MusicStyle.gap
            rowSpacing: MusicStyle.gap

            MusicPane {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                title: Translation.tr("Join a friend")
                description: Translation.tr("Their room code, or the invite link they sent")
                MusicField {
                    Layout.fillWidth: true
                    leadingSymbol: "key"
                    placeholder: Translation.tr("Code or link")
                    text: root.typedCode
                    onTextEdited: value => root.typedCode = value
                    onAccepted: if (root.named && root.typedCode.trim().length > 0) root.start("join")
                }
                MusicButton {
                    Layout.alignment: Qt.AlignRight
                    Layout.topMargin: MusicStyle.gapSmall
                    kind: "filled"
                    size: MusicStyle.iconButtonMedium
                    symbol: "login"
                    label: Translation.tr("Join")
                    isEnabled: root.named && root.typedCode.trim().length > 0
                    onClicked: root.start("join")
                }
            }
            MusicPane {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                title: Translation.tr("Start a room")
                description: Translation.tr("You choose the music and everyone hears it")
                MusicField {
                    Layout.fillWidth: true
                    visible: root.otherServer
                    leadingSymbol: "dns"
                    placeholder: "wss://"
                    text: root.typedServer.length > 0 ? root.typedServer : (root.room.custom ? root.room.server : "")
                    onTextEdited: value => root.typedServer = value
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: MusicStyle.gapSmall
                    spacing: MusicStyle.gapSmall
                    MusicButton {
                        kind: "text"
                        size: MusicStyle.iconButtonMedium
                        label: root.otherServer ? Translation.tr("Usual server") : Translation.tr("Other server")
                        onClicked: root.otherServer = !root.otherServer
                    }
                    Item { Layout.fillWidth: true }
                    MusicButton {
                        kind: "tonal"
                        size: MusicStyle.iconButtonMedium
                        symbol: "add"
                        label: Translation.tr("Start a room")
                        isEnabled: root.named
                        onClicked: root.start("create")
                    }
                }
            }
        }

        // ── in a room ──
        Section {
            visible: root.requests.length > 0
            title: Translation.tr("Waiting to come in")
        }
        Rows {
            visible: root.requests.length > 0
            Repeater {
                model: root.requests
                delegate: MusicFormRow {
                    id: request
                    required property var modelData
                    required property int index
                    width: parent?.width ?? 0
                    first: index === 0
                    last: index === root.requests.length - 1
                    on: true
                    symbol: "person_add"
                    title: request.modelData.name
                    description: Translation.tr("Wants to join")
                    MusicButton {
                        kind: "text"
                        size: MusicStyle.iconButtonMedium
                        label: Translation.tr("Decline")
                        onClicked: MusicTogether.command("reject", { user: request.modelData.id })
                    }
                    MusicButton {
                        kind: "filled"
                        size: MusicStyle.iconButtonMedium
                        label: Translation.tr("Let in")
                        onClicked: MusicTogether.command("approve", { user: request.modelData.id })
                    }
                }
            }
        }

        Section {
            visible: root.suggestions.length > 0
            title: Translation.tr("Suggestions")
        }
        Rows {
            visible: root.suggestions.length > 0
            Repeater {
                model: root.suggestions
                delegate: MusicFormRow {
                    id: suggestion
                    required property var modelData
                    required property int index
                    width: parent?.width ?? 0
                    first: index === 0
                    last: index === root.suggestions.length - 1
                    symbol: "queue_music"
                    title: suggestion.modelData.title
                    description: Translation.tr("%1 · suggested by %2").arg(suggestion.modelData.artist).arg(suggestion.modelData.from)
                    MusicButton {
                        kind: "text"
                        size: MusicStyle.iconButtonMedium
                        label: Translation.tr("Dismiss")
                        onClicked: MusicTogether.command("dismiss", { suggestion: suggestion.modelData.id })
                    }
                    MusicButton {
                        kind: "tonal"
                        size: MusicStyle.iconButtonMedium
                        symbol: "queue_play_next"
                        label: Translation.tr("Play next")
                        onClicked: MusicTogether.command("accept", { suggestion: suggestion.modelData.id })
                    }
                }
            }
        }

        Section {
            visible: root.inRoom
            title: Translation.tr("In the room")
            subtitle: root.members.length === 1 ? Translation.tr("Just you so far")
                : Translation.tr("%1 people").arg(root.members.length)
        }
        Rows {
            visible: root.inRoom
            Repeater {
                model: root.members
                delegate: MusicFormRow {
                    id: member
                    required property var modelData
                    required property int index
                    readonly property bool me: member.modelData.id === root.room.me
                    width: parent?.width ?? 0
                    first: index === 0
                    last: index === root.members.length - 1
                    on: member.modelData.host === true
                    symbol: member.modelData.host ? "star" : "person"
                    title: member.me ? Translation.tr("%1 (you)").arg(member.modelData.name) : member.modelData.name
                    description: member.modelData.connected === false ? Translation.tr("Away")
                        : member.modelData.host ? Translation.tr("Host") : Translation.tr("Listening")
                    MusicIconButton {
                        visible: root.hosting && !member.me
                        symbol: "star"
                        label: Translation.tr("Make host")
                        onClicked: MusicTogether.command("host", { user: member.modelData.id })
                    }
                    MusicIconButton {
                        visible: root.hosting && !member.me
                        symbol: "person_remove"
                        label: Translation.tr("Remove from room")
                        onClicked: MusicTogether.command("kick", { user: member.modelData.id })
                    }
                }
            }
        }

        MusicPane {
            width: parent.width
            visible: root.inRoom
            title: Translation.tr("Room settings")
            MusicSwitchRow {
                Layout.fillWidth: true
                visible: root.hosting
                last: false
                symbol: "how_to_reg"
                title: Translation.tr("Let people in without asking")
                checked: root.room.auto_approve ?? false
                onToggled: value => root.set("auto_approve", value)
            }
            MusicSwitchRow {
                Layout.fillWidth: true
                visible: root.hosting
                first: false
                symbol: "playlist_add_check"
                title: Translation.tr("Queue suggestions automatically")
                checked: root.room.auto_accept ?? false
                onToggled: value => root.set("auto_accept", value)
            }
            MusicSwitchRow {
                Layout.fillWidth: true
                visible: !root.hosting
                last: false
                symbol: "volume_up"
                title: Translation.tr("Follow the host's volume")
                checked: root.room.sync_volume ?? false
                onToggled: value => root.set("sync_volume", value)
            }
            MusicFormRow {
                id: timing
                readonly property int offset: root.room.offset ?? 0
                Layout.fillWidth: true
                visible: !root.hosting
                first: false
                symbol: "timer"
                title: Translation.tr("Timing")
                description: Translation.tr("Add if you hear the others first, take away if you're ahead")
                MusicIconButton {
                    symbol: "remove"
                    label: Translation.tr("Later")
                    onClicked: root.set("offset", timing.offset - 50)
                }
                MusicText {
                    text: (timing.offset > 0 ? "+" : "") + timing.offset + " ms"
                    color: MusicStyle.colOnSurface
                    font.pixelSize: MusicStyle.textLabelSize
                }
                MusicIconButton {
                    symbol: "add"
                    label: Translation.tr("Earlier")
                    onClicked: root.set("offset", timing.offset + 50)
                }
            }
        }
    }

    Component {
        id: artwork
        Item {
            implicitHeight: MusicStyle.heroAccountPhoto
            readonly property string cover: root.inRoom ? (MusicPlayer.current?.coverUrl ?? "") : ""
            MusicShapeIcon {
                anchors.right: parent.right
                visible: parent.cover.length === 0
                size: MusicStyle.heroAccountPhoto
                shape: "Cookie9Sided"
                symbol: "group"
            }
            MusicCover {
                anchors.right: parent.right
                visible: parent.cover.length > 0
                size: MusicStyle.heroAccountPhoto
                shape: "Sunny"
                url: parent.cover
            }
        }
    }
}
