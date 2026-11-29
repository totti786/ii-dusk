pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Couch mode: fullscreen, the focused game's art fills the screen, titled covers run along
 * the bottom. Keyboard or controller: ←/→ move, Enter/A play (twice to stop), Y/F favourite,
 * LB/RB or Tab change the shelf, X/I details, Esc/B leaves. The controller is ignored while
 * another window, such as the game, has focus. Focus is shown by size and brightness only.
 * Sizes follow the screen (`u`), so it reads the same on a laptop and a television.
 */
FocusScope {
    id: root

    property var store
    property string shelf: "recent"
    property int index: 0
    /// The focused game's id, so focus follows it when the shelf is re-sorted
    property string selectedId: ""
    /// The running game Play was pressed on once; a second press stops it
    property string stopArmed: ""

    readonly property real u: Math.max(0.8, Math.min(width / 1920, height / 1080))
    readonly property real edge: Math.round(64 * root.u)
    readonly property real coverWidth: Math.round(200 * root.u)
    readonly property real coverHeight: Math.round(300 * root.u)
    readonly property real focusScale: 1.12
    readonly property bool padConnected: (root.store?.pads ?? []).length > 0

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

    readonly property var emptyText: {
        if (root.store && !root.store.loadedOnce)
            return [Translation.tr("Reading your library…"), ""];
        const favouriteKey = root.padConnected ? "Y" : "F";
        return ({
                recent: [Translation.tr("Nothing played yet"), Translation.tr("Games you install or play appear here.")],
                installed: [Translation.tr("Nothing installed"), Translation.tr("Pick a game on the All shelf to install it.")],
                favourites: [Translation.tr("No favourites yet"), Translation.tr("Press %1 on a game to keep it here.").arg(favouriteKey)],
                all: [Translation.tr("Your library is empty"), Translation.tr("Leave couch mode to add a game or sign in to a store.")]
            })[root.shelf];
    }

    onGamesChanged: {
        const found = root.games.findIndex(g => g.id === root.selectedId);
        root.select(found >= 0 ? found : root.index);
    }
    onCurrentChanged: {
        if (root.current?.id !== root.stopArmed)
            root.stopArmed = "";
        bgTimer.restart();
    }

    function select(i: int): void {
        root.index = Math.max(0, Math.min(root.games.length - 1, i));
        root.selectedId = root.games[root.index]?.id ?? "";
    }
    function move(d: int): void {
        root.select(root.index + d);
    }
    /// ←/→ on screen, which run the other way in a right-to-left layout
    function step(d: int): void {
        root.move(Translation.isRtl ? -d : d);
    }
    function setShelf(key: string): void {
        if (key === root.shelf)
            return;
        root.selectedId = "";
        root.index = 0;
        root.shelf = key;
        rail.positionViewAtBeginning();
    }
    function nextShelf(d: int): void {
        let i = root.shelves.findIndex(s => s.key === root.shelf);
        i = (i + d + root.shelves.length) % root.shelves.length;
        root.setShelf(root.shelves[i].key);
    }
    function activate(): void {
        if (!root.current)
            return;
        if (!root.running) {
            root.store.play(root.current.id);
        } else if (root.stopArmed === root.current.id) {
            root.stopArmed = "";
            root.store.stop(root.current.id);
        } else {
            root.stopArmed = root.current.id;
            disarm.restart();
        }
    }
    Timer {
        id: disarm
        interval: 4000
        onTriggered: root.stopArmed = ""
    }
    function details(): void {
        if (!root.current)
            return;
        const gid = root.current.id;
        root.store.couch = false;
        root.store.openGame(gid, "");
    }

    Keys.onLeftPressed: root.step(-1)
    Keys.onRightPressed: root.step(1)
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
            root.select(0);
            ev.accepted = true;
        } else if (ev.key === Qt.Key_End) {
            root.select(root.games.length - 1);
            ev.accepted = true;
        }
    }

    Connections {
        target: root.store
        function onPadButton(button: string): void {
            // The pad is read from the device, so presses meant for a game arrive here too
            if (!root.Window.active)
                return;
            switch (button) {
            case "left": root.step(-1); break;
            case "right": root.step(1); break;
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
        visible: !!root._bgA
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
        visible: !!root._bgB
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

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Math.round(170 * root.u)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(0.03, 0.03, 0.04, 0.7) }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }

    // Top bar
    RowLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: root.edge
        anchors.rightMargin: root.edge
        anchors.topMargin: Math.round(36 * root.u)
        spacing: Math.round(10 * root.u)

        Repeater {
            model: root.shelves
            delegate: Rectangle {
                id: shelfTab
                required property var modelData
                readonly property bool active: root.shelf === shelfTab.modelData.key
                implicitHeight: Math.round(44 * root.u)
                implicitWidth: shelfLabel.implicitWidth + Math.round(36 * root.u)
                radius: height / 2
                color: shelfTab.active ? "#ffffff" : (shelfMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(1, 1, 1, 0.06))
                Behavior on color { ColorAnimation { duration: 160 } }
                StyledText {
                    id: shelfLabel
                    anchors.centerIn: parent
                    text: shelfTab.modelData.label
                    color: shelfTab.active ? "#111114" : "#ffffff"
                    font.pixelSize: Math.round(17 * root.u)
                    font.variableAxes: shelfTab.active ? ({ "wght": 700 }) : ({ "wght": 500 })
                }
                MouseArea {
                    id: shelfMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.setShelf(shelfTab.modelData.key)
                }
            }
        }

        Item { Layout.fillWidth: true }

        MaterialSymbol {
            visible: root.padConnected
            text: "sports_esports"
            iconSize: Math.round(26 * root.u)
            color: "#ffffff"
        }
        StyledText {
            text: DateTime.time
            color: "#ffffff"
            font.family: Appearance.font.family.numbers
            font.pixelSize: Math.round(24 * root.u)
            font.variableAxes: ({ "wght": 600 })
        }
        GcButton {
            kind: "surface"
            iconName: "close"
            implicitHeight: Math.round(44 * root.u)
            implicitWidth: implicitHeight
            colBackground: Qt.rgba(1, 1, 1, 0.08)
            colBackgroundHover: Qt.rgba(1, 1, 1, 0.18)
            onClicked: root.store.couch = false
            contentItem: MaterialSymbol {
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: "close"
                iconSize: Math.round(22 * root.u)
                color: "#ffffff"
            }
        }
    }

    // Focused game
    ColumnLayout {
        anchors.left: parent.left
        anchors.bottom: rail.top
        anchors.leftMargin: root.edge
        anchors.bottomMargin: Math.round(30 * root.u)
        width: Math.min(parent.width - 2 * root.edge, 1100 * root.u)
        spacing: Math.round(18 * root.u)

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: couchLogo.hasImage ? Math.round(150 * root.u) : couchTitle.implicitHeight
            GcArt {
                id: couchLogo
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, 560 * root.u)
                height: Math.round(150 * root.u)
                game: root.current
                rev: root.store?.artRev ?? 0
                kind: "logo"
                visible: root.current !== null && hasImage
            }
            StyledText {
                id: couchTitle
                visible: root.current === null || !couchLogo.hasImage
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, 760 * root.u)
                text: root.current?.title ?? root.emptyText[0]
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: "#ffffff"
                font.family: Appearance.font.family.title
                font.pixelSize: Math.round((root.current ? 64 : 40) * root.u)
                font.variableAxes: ({ "wght": 800, "wdth": 92, "ROND": 100 })
                lineHeight: 0.92
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: text.length > 0
            wrapMode: Text.Wrap
            color: Qt.rgba(1, 1, 1, 0.82)
            font.pixelSize: Math.round(19 * root.u)
            text: {
                const g = root.current;
                if (!g)
                    return root.emptyText[1];
                const _ = root.store.artRev;
                const parts = [];
                if (root.running)
                    parts.push(root.store.runningText(g.id, Translation.tr("Playing now")));
                parts.push(g.playtime ? Translation.tr("%1 played").arg(root.store.playtimeText(g.playtime)) : root.store.playtimeText(0));
                if (g.lastPlayed)
                    parts.push(Translation.tr("Last played: %1").arg(root.store.lastPlayedText(g.lastPlayed)));
                parts.push(g.source === "emulator" ? (g.system || "") : root.store.sourceLabel(g.source));
                const c = root.store.compat[g.id];
                const rating = root.store.compatLabel(c);
                if (rating)
                    parts.push(c.native ? rating : "ProtonDB " + rating);
                if (!g.installed)
                    parts.push(Translation.tr("Not installed"));
                return parts.filter(x => x).join("   ·   ");
            }
        }

        RowLayout {
            spacing: 14
            visible: root.current !== null
            Rectangle {
                implicitHeight: Math.round(64 * root.u)
                implicitWidth: playRow.implicitWidth + Math.round(56 * root.u)
                radius: height / 2
                color: playMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.86) : "#ffffff"
                RowLayout {
                    id: playRow
                    anchors.centerIn: parent
                    spacing: 12
                    MaterialSymbol {
                        text: root.running ? "stop" : (root.current?.installed ? "play_arrow" : "download")
                        fill: 1
                        iconSize: Math.round(30 * root.u)
                        color: "#111114"
                    }
                    StyledText {
                        text: !root.running ? (root.current?.installed ? Translation.tr("Play") : Translation.tr("Install"))
                            : root.stopArmed === root.current?.id ? Translation.tr("Press again to stop") : Translation.tr("Stop")
                        color: "#111114"
                        font.pixelSize: Math.round(22 * root.u)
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

    // Cover rail: every cover with its title, the focused one larger and brighter
    ListView {
        id: rail
        readonly property real labelHeight: Math.round(30 * root.u)
        // The focused cover grows from its bottom edge; this keeps it inside the margin
        readonly property real overhang: Math.round(root.coverWidth * (root.focusScale - 1) / 2)
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hints.top
        anchors.bottomMargin: Math.round(22 * root.u)
        height: Math.round(root.coverHeight * root.focusScale + 12 * root.u) + rail.labelHeight
        orientation: ListView.Horizontal
        spacing: Math.round(26 * root.u)
        leftMargin: root.edge + rail.overhang
        rightMargin: root.edge + rail.overhang
        model: root.games
        highlightMoveDuration: 320
        highlightRangeMode: ListView.ApplyRange
        preferredHighlightBegin: root.edge + rail.overhang
        preferredHighlightEnd: width - root.edge - rail.overhang
        boundsBehavior: Flickable.StopAtBounds
        clip: false
        interactive: true

        // Set by hand rather than bound: a new model resets the view's own index
        function follow(): void {
            rail.currentIndex = root.index;
        }
        onModelChanged: resync.restart()
        // A timer rather than Qt.callLater, so it dies with the view when couch mode closes
        Timer {
            id: resync
            interval: 0
            onTriggered: {
                rail.follow();
                rail.positionViewAtIndex(root.index, ListView.Contain);
            }
        }
        Component.onCompleted: rail.follow()
        Connections {
            target: root
            function onIndexChanged(): void {
                rail.follow();
            }
        }

        WheelScroll {}

        delegate: Item {
            id: railItem
            required property var modelData
            required property int index
            readonly property bool focused: railItem.index === root.index
            width: root.coverWidth
            height: rail.height

            GcArt {
                id: railCover
                anchors.bottom: railTitle.top
                anchors.bottomMargin: Math.round(12 * root.u)
                anchors.horizontalCenter: parent.horizontalCenter
                width: root.coverWidth
                height: root.coverHeight
                game: railItem.modelData
                rev: root.store?.artRev ?? 0
                kind: "cover"
                radius: railItem.focused ? Appearance.rounding.verylarge : Appearance.rounding.normal
                scale: railItem.focused ? root.focusScale : 0.94
                transformOrigin: Item.Bottom
                opacity: railItem.focused ? 1 : 0.6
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
                iconSize: Math.round(22 * root.u)
                color: "#ffffff"
                style: Text.Raised
                styleColor: Qt.rgba(0, 0, 0, 0.6)
            }

            StyledText {
                id: railTitle
                anchors.bottom: parent.bottom
                anchors.horizontalCenter: parent.horizontalCenter
                width: root.coverWidth + (railItem.focused ? rail.spacing : 0)
                height: rail.labelHeight
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: railItem.modelData.title
                elide: Text.ElideRight
                color: railItem.focused ? "#ffffff" : Qt.rgba(1, 1, 1, 0.62)
                font.pixelSize: Math.round(16 * root.u)
                font.variableAxes: railItem.focused ? ({ "wght": 700, "ROND": 100 }) : ({ "wght": 500, "ROND": 100 })
            }

            MouseArea {
                anchors.fill: railCover
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (railItem.focused)
                        root.activate();
                    else
                        root.select(railItem.index);
                }
            }
        }
    }

    // Button hints, only the ones that do something here
    RowLayout {
        id: hints
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: root.edge
        anchors.bottomMargin: Math.round(32 * root.u)
        spacing: Math.round(26 * root.u)
        Repeater {
            model: (root.current ? [
                    { key: "A", kb: "Enter", label: root.running ? Translation.tr("Stop") : (root.current.installed ? Translation.tr("Play") : Translation.tr("Install")) },
                    { key: "X", kb: "I", label: Translation.tr("Details") },
                    { key: "Y", kb: "F", label: Translation.tr("Favourite") }
                ] : []).concat([
                    { key: "LB RB", kb: "↑ ↓", label: Translation.tr("Shelf") },
                    { key: "B", kb: "Esc", label: Translation.tr("Back") }
                ])
            delegate: RowLayout {
                id: hint
                required property var modelData
                spacing: Math.round(8 * root.u)
                Rectangle {
                    implicitHeight: Math.round(28 * root.u)
                    implicitWidth: Math.max(implicitHeight, hintKey.implicitWidth + Math.round(16 * root.u))
                    radius: height / 2
                    color: Qt.rgba(1, 1, 1, 0.16)
                    StyledText {
                        id: hintKey
                        anchors.centerIn: parent
                        text: root.padConnected ? hint.modelData.key : hint.modelData.kb
                        color: "#ffffff"
                        font.pixelSize: Math.round(13 * root.u)
                        font.variableAxes: ({ "wght": 700 })
                    }
                }
                StyledText {
                    text: hint.modelData.label
                    color: Qt.rgba(1, 1, 1, 0.8)
                    font.pixelSize: Math.round(15 * root.u)
                }
            }
        }
    }
}
