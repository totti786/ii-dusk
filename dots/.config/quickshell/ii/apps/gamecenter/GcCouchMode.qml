pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Couch mode: fullscreen, the focused game's art fills the screen, covers run along the
 * bottom. Keyboard or controller: ←/→ move, Enter/A play, Y/F favourite, LB/RB or Tab change
 * the shelf, X/I details, Esc/B leaves. Focus is shown by size and brightness only.
 */
FocusScope {
    id: root

    property var store
    property string shelf: "recent"
    property int index: 0

    readonly property var shelves: [
        { key: "recent", label: Translation.tr("Recent") },
        { key: "installed", label: Translation.tr("Installed") },
        { key: "favourites", label: Translation.tr("Favourites") },
        { key: "all", label: Translation.tr("All") }
    ]

    readonly property var games: {
        if (!root.store)
            return [];
        let list = root.store.games.filter(g => !g.hidden);
        if (root.shelf === "installed")
            list = list.filter(g => g.installed);
        else if (root.shelf === "favourites")
            list = list.filter(g => g.favourite);
        else if (root.shelf === "recent")
            list = list.filter(g => g.installed || g.lastPlayed > 0);
        list = list.slice();
        if (root.shelf === "all")
            list.sort((a, b) => String(a.title).localeCompare(String(b.title)));
        else
            list.sort((a, b) => (b.lastPlayed - a.lastPlayed) || (b.installed - a.installed) || String(a.title).localeCompare(String(b.title)));
        return list;
    }
    readonly property var current: root.games[Math.min(root.index, root.games.length - 1)] ?? null
    readonly property bool running: { const _ = root.store?.running; return root.current ? root.store.isRunning(root.current.id) : false; }

    onShelfChanged: {
        root.index = 0;
        rail.positionViewAtBeginning();
    }

    function move(d: int): void {
        root.index = Math.max(0, Math.min(root.games.length - 1, root.index + d));
    }
    function nextShelf(d: int): void {
        let i = root.shelves.findIndex(s => s.key === root.shelf);
        i = (i + d + root.shelves.length) % root.shelves.length;
        root.shelf = root.shelves[i].key;
    }
    function activate(): void {
        if (!root.current)
            return;
        if (root.running)
            root.store.stop(root.current.id);
        else
            root.store.play(root.current.id);
    }
    function details(): void {
        if (!root.current)
            return;
        const gid = root.current.id;
        root.store.couch = false;
        root.store.openGame(gid, "");
    }

    Keys.onLeftPressed: root.move(Translation.isRtl ? 1 : -1)
    Keys.onRightPressed: root.move(Translation.isRtl ? -1 : 1)
    Keys.onUpPressed: root.nextShelf(-1)
    Keys.onDownPressed: root.nextShelf(1)
    Keys.onTabPressed: root.nextShelf(1)
    Keys.onBacktabPressed: root.nextShelf(-1)
    Keys.onReturnPressed: root.activate()
    Keys.onEnterPressed: root.activate()
    Keys.onEscapePressed: root.store.couch = false
    Keys.onPressed: ev => {
        if (ev.key === Qt.Key_F || ev.key === Qt.Key_Y) {
            if (root.current)
                root.store.toggleFavourite(root.current.id);
            ev.accepted = true;
        } else if (ev.key === Qt.Key_I || ev.key === Qt.Key_X) {
            root.details();
            ev.accepted = true;
        } else if (ev.key === Qt.Key_Home) {
            root.index = 0;
            ev.accepted = true;
        } else if (ev.key === Qt.Key_End) {
            root.index = root.games.length - 1;
            ev.accepted = true;
        }
    }

    Connections {
        target: root.store
        function onPadButton(button: string): void {
            switch (button) {
            case "left": root.move(-1); break;
            case "right": root.move(1); break;
            case "up": case "lb": root.nextShelf(-1); break;
            case "down": case "rb": root.nextShelf(1); break;
            case "a": case "start": root.activate(); break;
            case "b": case "select": root.store.couch = false; break;
            case "y": if (root.current) root.store.toggleFavourite(root.current.id); break;
            case "x": root.details(); break;
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "#08080a"
    }

    // Background art, crossfaded between two layers
    property bool _flip: false
    property var _bgA: null
    property var _bgB: null
    onCurrentChanged: bgTimer.restart()
    Timer {
        id: bgTimer
        interval: 120
        onTriggered: {
            root._flip = !root._flip;
            if (root._flip)
                root._bgA = root.current;
            else
                root._bgB = root.current;
        }
    }

    GcArt {
        anchors.fill: parent
        game: root._bgA
        rev: root.store?.artRev ?? 0
        kind: "hero"
        radius: 0
        showFallbackTitle: false
        opacity: root._flip ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
    }
    GcArt {
        anchors.fill: parent
        game: root._bgB
        rev: root.store?.artRev ?? 0
        kind: "hero"
        radius: 0
        showFallbackTitle: false
        opacity: root._flip ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Qt.rgba(0.03, 0.03, 0.04, 0.92) }
            GradientStop { position: 0.55; color: Qt.rgba(0.03, 0.03, 0.04, 0.45) }
            GradientStop { position: 1.0; color: Qt.rgba(0.03, 0.03, 0.04, 0.15) }
        }
    }
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: parent.height * 0.6
        gradient: Gradient {
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 1.0; color: Qt.rgba(0.03, 0.03, 0.04, 0.95) }
        }
    }

    // Top bar
    RowLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 48
        anchors.topMargin: 36
        spacing: 10

        Repeater {
            model: root.shelves
            delegate: Rectangle {
                id: shelfTab
                required property var modelData
                readonly property bool active: root.shelf === shelfTab.modelData.key
                implicitHeight: 44
                implicitWidth: shelfLabel.implicitWidth + 36
                radius: 22
                color: shelfTab.active ? "#ffffff" : (shelfMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(1, 1, 1, 0.06))
                Behavior on color { ColorAnimation { duration: 160 } }
                StyledText {
                    id: shelfLabel
                    anchors.centerIn: parent
                    text: shelfTab.modelData.label
                    color: shelfTab.active ? "#111114" : "#ffffff"
                    font.pixelSize: 17
                    font.variableAxes: shelfTab.active ? ({ "wght": 700 }) : ({ "wght": 500 })
                }
                MouseArea {
                    id: shelfMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.shelf = shelfTab.modelData.key
                }
            }
        }

        Item { Layout.fillWidth: true }

        MaterialSymbol {
            visible: (root.store?.pads ?? []).length > 0
            text: "sports_esports"
            iconSize: 26
            color: "#ffffff"
        }
        StyledText {
            id: clock
            text: Qt.formatTime(new Date(), "hh:mm")
            color: "#ffffff"
            font.family: Appearance.font.family.numbers
            font.pixelSize: 24
            font.variableAxes: ({ "wght": 600 })
            Timer {
                interval: 10000
                running: true
                repeat: true
                onTriggered: clock.text = Qt.formatTime(new Date(), "hh:mm")
            }
        }
        GcButton {
            kind: "surface"
            iconName: "close"
            colBackground: Qt.rgba(1, 1, 1, 0.08)
            colBackgroundHover: Qt.rgba(1, 1, 1, 0.18)
            onClicked: root.store.couch = false
            contentItem: MaterialSymbol {
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: "close"
                iconSize: 22
                color: "#ffffff"
            }
        }
    }

    // Focused game
    ColumnLayout {
        anchors.left: parent.left
        anchors.bottom: rail.top
        anchors.leftMargin: 64
        anchors.bottomMargin: 40
        width: Math.min(parent.width * 0.5, 760)
        spacing: 18

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: couchLogo.hasImage ? 150 : couchTitle.implicitHeight
            GcArt {
                id: couchLogo
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, 560)
                height: 150
                game: root.current
                rev: root.store?.artRev ?? 0
                kind: "logo"
                visible: hasImage
            }
            StyledText {
                id: couchTitle
                visible: !couchLogo.hasImage
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                text: root.current?.title ?? Translation.tr("Nothing on this shelf")
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: "#ffffff"
                font.family: Appearance.font.family.title
                font.pixelSize: 64
                font.variableAxes: ({ "wght": 800, "wdth": 92, "ROND": 100 })
                lineHeight: 0.92
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.current !== null
            color: Qt.rgba(1, 1, 1, 0.82)
            font.pixelSize: 19
            text: {
                const g = root.current;
                if (!g)
                    return "";
                const parts = [];
                if (root.running)
                    parts.push(Translation.tr("Playing now"));
                parts.push(root.store.playtimeText(g.playtime));
                if (g.lastPlayed)
                    parts.push(root.store.lastPlayedText(g.lastPlayed));
                parts.push(g.source === "emulator" ? (g.system || "") : root.store.sourceLabel(g.source));
                if (!g.installed)
                    parts.push(Translation.tr("Not installed"));
                return parts.join("   ·   ");
            }
        }

        RowLayout {
            spacing: 14
            visible: root.current !== null
            Rectangle {
                implicitHeight: 64
                implicitWidth: playRow.implicitWidth + 56
                radius: 32
                color: playMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.86) : "#ffffff"
                RowLayout {
                    id: playRow
                    anchors.centerIn: parent
                    spacing: 12
                    MaterialSymbol {
                        text: root.running ? "stop" : (root.current?.installed ? "play_arrow" : "download")
                        fill: 1
                        iconSize: 30
                        color: "#111114"
                    }
                    StyledText {
                        text: root.running ? Translation.tr("Stop") : (root.current?.installed ? Translation.tr("Play") : Translation.tr("Install"))
                        color: "#111114"
                        font.pixelSize: 22
                        font.variableAxes: ({ "wght": 720 })
                    }
                }
                MouseArea {
                    id: playMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activate()
                }
            }
        }
    }

    // Cover rail
    ListView {
        id: rail
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hints.top
        anchors.bottomMargin: 26
        height: 330
        orientation: ListView.Horizontal
        spacing: 22
        leftMargin: 64
        rightMargin: 64
        model: root.games
        currentIndex: root.index
        highlightMoveDuration: 320
        highlightRangeMode: ListView.ApplyRange
        preferredHighlightBegin: 64
        preferredHighlightEnd: width - 360
        boundsBehavior: Flickable.StopAtBounds
        clip: false
        interactive: true

        WheelScroll {}

        delegate: Item {
            id: railItem
            required property var modelData
            required property int index
            readonly property bool focused: railItem.index === root.index
            width: 200
            height: rail.height

            GcArt {
                id: railCover
                anchors.bottom: parent.bottom
                anchors.horizontalCenter: parent.horizontalCenter
                width: 200
                height: 300
                game: railItem.modelData
                rev: root.store?.artRev ?? 0
                kind: "cover"
                radius: railItem.focused ? Appearance.rounding.verylarge : Appearance.rounding.normal
                scale: railItem.focused ? 1.1 : 0.94
                transformOrigin: Item.Bottom
                opacity: railItem.focused ? 1 : 0.55
                Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.3 } }
                Behavior on opacity { NumberAnimation { duration: 200 } }
                Behavior on radius { NumberAnimation { duration: 240 } }
            }

            MaterialSymbol {
                visible: railItem.modelData.favourite
                anchors.right: railCover.right
                anchors.top: railCover.top
                anchors.margins: 12
                text: "favorite"
                fill: 1
                iconSize: 22
                color: "#ffffff"
            }

            MouseArea {
                anchors.fill: railCover
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (railItem.focused)
                        root.activate();
                    else
                        root.index = railItem.index;
                }
            }
        }
    }

    // Button hints
    RowLayout {
        id: hints
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: 64
        anchors.bottomMargin: 36
        spacing: 26
        Repeater {
            model: [
                { key: "A", kb: "Enter", label: root.running ? Translation.tr("Stop") : Translation.tr("Play") },
                { key: "X", kb: "I", label: Translation.tr("Details") },
                { key: "Y", kb: "F", label: Translation.tr("Favourite") },
                { key: "LB RB", kb: "↑ ↓", label: Translation.tr("Shelf") },
                { key: "B", kb: "Esc", label: Translation.tr("Back") }
            ]
            delegate: RowLayout {
                id: hint
                required property var modelData
                spacing: 8
                Rectangle {
                    implicitHeight: 28
                    implicitWidth: Math.max(28, hintKey.implicitWidth + 16)
                    radius: 14
                    color: Qt.rgba(1, 1, 1, 0.16)
                    StyledText {
                        id: hintKey
                        anchors.centerIn: parent
                        text: (root.store?.pads ?? []).length > 0 ? hint.modelData.key : hint.modelData.kb
                        color: "#ffffff"
                        font.pixelSize: 13
                        font.variableAxes: ({ "wght": 700 })
                    }
                }
                StyledText {
                    text: hint.modelData.label
                    color: Qt.rgba(1, 1, 1, 0.8)
                    font.pixelSize: 15
                }
            }
        }
    }
}
