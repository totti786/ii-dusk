import QtQuick
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * One game in the library grid: the 2:3 cover, title and one line of state under it.
 * Hover rounds the corners further and brings up the play button; click opens the game,
 * the play button (or a double click) starts it.
 */
Item {
    id: root

    required property var game
    required property var store
    property bool focusedByKeys: false

    readonly property bool running: { const _ = root.store.running; return root.store.isRunning(root.game.id); }
    readonly property var job: root.store.jobs[root.game.id] ?? null
    readonly property var compat: root.store.compat[root.game.id] ?? null
    readonly property bool hot: mouse.containsMouse || playBtn.hovered || root.focusedByKeys

    signal activated()
    signal contextRequested(real x, real y)

    implicitHeight: cover.height + meta.implicitHeight + 10

    GcArt {
        id: cover
        width: parent.width
        height: Math.round(parent.width * 1.5)
        game: root.game
        rev: root.store.artRev
        kind: "cover"
        radius: root.hot ? Appearance.rounding.verylarge : Appearance.rounding.normal
        opacity: root.game.installed || root.running ? 1 : 0.62
        Behavior on radius {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: 180
            }
        }
    }

    // State chips on the cover
    Row {
        anchors.left: cover.left
        anchors.top: cover.top
        anchors.margins: 10
        spacing: 6

        Rectangle {
            visible: root.running
            height: 26
            width: playingRow.implicitWidth + 18
            radius: 13
            color: Appearance.colors.colTertiary
            Row {
                id: playingRow
                anchors.centerIn: parent
                spacing: 4
                MaterialSymbol {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "play_arrow"
                    fill: 1
                    iconSize: 16
                    color: Appearance.colors.colOnTertiary
                }
                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.store.stages[root.game.id] ? Translation.tr("Starting") : Translation.tr("Playing")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    font.variableAxes: ({ "wght": 650 })
                    color: Appearance.colors.colOnTertiary
                }
            }
        }

        Rectangle {
            visible: !root.game.installed && !root.running && !root.job
            width: 28
            height: 28
            radius: 14
            color: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.1)
            MaterialSymbol {
                anchors.centerIn: parent
                text: "download"
                iconSize: 17
                color: Appearance.colors.colOnSurface
            }
        }
    }

    MaterialSymbol {
        visible: root.game.favourite
        anchors.right: cover.right
        anchors.top: cover.top
        anchors.margins: 10
        text: "favorite"
        fill: 1
        iconSize: 20
        color: Appearance.m3colors.m3primaryFixed
        style: Text.Raised
        styleColor: ColorUtils.transparentize("#000000", 0.6)
    }

    // Install progress along the bottom of the cover
    Rectangle {
        visible: root.job !== null
        anchors.left: cover.left
        anchors.right: cover.right
        anchors.bottom: cover.bottom
        anchors.margins: 10
        height: 6
        radius: 3
        color: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.15)
        Rectangle {
            width: parent.width * Math.max(0.03, (root.job?.percent ?? 0) / 100)
            height: parent.height
            radius: 3
            color: Appearance.colors.colPrimary
        }
    }

    // Play button that grows in on hover
    RippleButton {
        id: playBtn
        anchors.right: cover.right
        anchors.bottom: cover.bottom
        anchors.margins: 12
        width: 52
        height: 52
        buttonRadius: Appearance.rounding.full
        visible: scale > 0.01 && root.job === null
        scale: root.hot ? 1 : 0.4
        opacity: root.hot ? 1 : 0
        colBackground: root.running ? Appearance.colors.colErrorContainer : Appearance.colors.colPrimary
        colBackgroundHover: root.running ? Appearance.colors.colErrorContainerHover : Appearance.colors.colPrimaryHover
        colRipple: root.running ? Appearance.colors.colErrorContainerActive : Appearance.colors.colPrimaryActive
        Behavior on scale {
            NumberAnimation {
                duration: 280
                easing.type: Easing.OutBack
                easing.overshoot: 1.6
            }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: 160
            }
        }
        onClicked: root.running ? root.store.stop(root.game.id) : root.store.play(root.game.id)
        contentItem: MaterialSymbol {
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: root.running ? "stop" : (root.game.installed ? "play_arrow" : "download")
            fill: 1
            iconSize: 28
            color: root.running ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnPrimary
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: cover
        z: -1
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onClicked: ev => {
            if (ev.button === Qt.RightButton)
                root.contextRequested(ev.x, ev.y);
            else
                root.activated();
        }
        onDoubleClicked: ev => {
            if (ev.button === Qt.LeftButton)
                root.store.play(root.game.id);
        }
    }

    ColumnLayout {
        id: meta
        anchors.top: cover.bottom
        anchors.topMargin: 10
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 4
        anchors.rightMargin: 4
        spacing: 1

        StyledText {
            Layout.fillWidth: true
            text: root.game.title
            elide: Text.ElideRight
            color: Appearance.colors.colOnLayer1
            font.pixelSize: Appearance.font.pixelSize.normal
            font.variableAxes: ({ "wght": 600, "ROND": 100 })
        }
        RowLayout {
        Layout.fillWidth: true
        spacing: 8
        StyledText {
            Layout.fillWidth: true
            elide: Text.ElideRight
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: {
                if (root.job)
                    return (root.job.percent !== null && root.job.percent !== undefined ? Math.round(root.job.percent) + " % · " : "") + (root.job.text ?? "");
                if (root.running)
                    return root.store.runningText(root.game.id, Translation.tr("Playing now"));
                if (!root.game.installed)
                    return root.store.sourceLabel(root.game.source) + " · " + Translation.tr("Not installed");
                const parts = [root.game.source === "emulator" ? (root.game.system || root.store.sourceLabel("emulator")) : root.store.sourceLabel(root.game.source)];
                if (root.game.playtime)
                    parts.push(root.store.playtimeText(root.game.playtime));
                return parts.join(" · ");
            }
        }
        // Linux compatibility in a word: ProtonDB's tier, or Native; a shield when anti-cheat
        // keeps online play from working
        MaterialSymbol {
            visible: root.store.antiCheatBlocks(root.compat)
            text: "shield"
            iconSize: 15
            color: Appearance.colors.colError
        }
        Row {
            visible: tierText.text.length > 0
            spacing: 5
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 7
                height: 7
                radius: 3.5
                color: root.store.tierColor(root.compat?.native ? "native" : (root.compat?.protondb?.tier ?? ""))
            }
            StyledText {
                id: tierText
                anchors.verticalCenter: parent.verticalCenter
                text: root.store.compatLabel(root.compat)
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }
        }
    }
}
