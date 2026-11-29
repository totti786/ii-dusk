import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions

/**
 * Wide banner for one game: hero art under a scrim that keeps the text readable, the
 * game's logo (or its title), a line of stats and the main actions.
 */
Item {
    id: root

    required property var store
    property var game: null
    property string caption: ""
    property bool compact: false
    property bool showDetailsButton: true
    readonly property bool running: { const _ = root.store.running; return root.game ? root.store.isRunning(root.game.id) : false; }
    readonly property var job: root.game ? (root.store.jobs[root.game.id] ?? null) : null

    signal detailsRequested()

    implicitHeight: root.compact ? 300 : 380

    ClippingRectangle {
        anchors.fill: parent
        radius: Appearance.rounding.verylarge
        color: Appearance.colors.colLayer2

        GcArt {
            id: heroArt
            anchors.fill: parent
            game: root.game
            rev: root.store.artRev
            kind: "hero"
            radius: 0
            showFallbackTitle: false
            scale: heroHover.hovered ? 1.03 : 1.0
            Behavior on scale {
                NumberAnimation {
                    duration: 900
                    easing.type: Easing.OutCubic
                }
            }
        }

        // Scrim: dark from the text side so any artwork stays readable
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: ColorUtils.transparentize("#0b0b0d", 0.08) }
                GradientStop { position: 0.45; color: ColorUtils.transparentize("#0b0b0d", 0.45) }
                GradientStop { position: 1.0; color: ColorUtils.transparentize("#0b0b0d", 1.0) }
            }
        }
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: parent.height * 0.55
            gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 1.0; color: ColorUtils.transparentize("#0b0b0d", 0.25) }
            }
        }
    }

    HoverHandler {
        id: heroHover
    }

    ColumnLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: root.compact ? 28 : 40
        anchors.rightMargin: parent.width * 0.35
        spacing: 14

        StyledText {
            visible: root.caption.length > 0
            text: root.caption
            color: Appearance.m3colors.m3primaryFixedDim
            font.pixelSize: Appearance.font.pixelSize.small
            font.variableAxes: ({ "wght": 620, "wdth": 110 })
        }

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: logo.hasImage ? Math.min(root.compact ? 96 : 130, logoImgH) : titleText.implicitHeight
            readonly property real logoImgH: root.compact ? 96 : 130

            GcArt {
                id: logo
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, 460)
                height: parent.logoImgH
                game: root.game
                rev: root.store.artRev
                kind: "logo"
                visible: hasImage
            }
            StyledText {
                id: titleText
                visible: !logo.hasImage
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                text: root.game?.title ?? ""
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: "#ffffff"
                font.family: Appearance.font.family.title
                font.pixelSize: root.compact ? 40 : 52
                font.variableAxes: ({ "wght": 780, "wdth": 95, "ROND": 100 })
                lineHeight: 0.95
            }
        }

        Flow {
            Layout.fillWidth: true
            spacing: 18
            Repeater {
                model: {
                    const g = root.game;
                    if (!g)
                        return [];
                    const out = [];
                    if (root.running)
                        out.push({ icon: "play_circle", text: root.store.runningText(g.id, Translation.tr("Playing now")) });
                    out.push({ icon: "schedule", text: root.store.playtimeText(g.playtime) });
                    if (g.lastPlayed)
                        out.push({ icon: "history", text: root.store.lastPlayedText(g.lastPlayed) });
                    out.push({ icon: root.store.sourceIcon(g.source), text: g.source === "emulator" ? (g.system || "") : root.store.sourceLabel(g.source) });
                    if (g.size)
                        out.push({ icon: "hard_drive", text: root.store.sizeText(g.size) });
                    const c = root.store.compat[g.id];
                    const label = root.store.compatLabel(c);
                    if (label)
                        out.push({ icon: c.native ? "check_circle" : "verified", text: c.native ? label : "ProtonDB " + label });
                    return out;
                }
                delegate: Row {
                    required property var modelData
                    spacing: 6
                    MaterialSymbol {
                        anchors.verticalCenter: parent.verticalCenter
                        text: parent.modelData.icon
                        iconSize: 18
                        color: ColorUtils.transparentize("#ffffff", 0.2)
                    }
                    StyledText {
                        anchors.verticalCenter: parent.verticalCenter
                        text: parent.modelData.text
                        color: ColorUtils.transparentize("#ffffff", 0.12)
                        font.pixelSize: Appearance.font.pixelSize.normal
                    }
                }
            }
        }

        RowLayout {
            spacing: 10
            Layout.topMargin: 4

            GcButton {
                big: true
                kind: root.running ? "danger" : "filled"
                iconName: root.running ? "stop" : (root.game?.installed ? "play_arrow" : "download")
                label: root.job ? Translation.tr("Installing %1 %").arg(Math.round(root.job.percent ?? 0))
                    : root.running ? Translation.tr("Stop") : (root.game?.installed ? Translation.tr("Play") : Translation.tr("Install"))
                enabled: root.game !== null && root.job === null
                onClicked: root.running ? root.store.stop(root.game.id) : root.store.play(root.game.id)
            }
            GcButton {
                big: true
                kind: "surface"
                iconName: "tune"
                label: Translation.tr("Details")
                visible: root.game !== null && root.showDetailsButton
                colBackground: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.25)
                colBackgroundHover: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.08)
                onClicked: root.detailsRequested()
            }
            // MangoHud for this game in one click (Shift_R+F12 then shows or hides it in game)
            GcButton {
                id: hudBtn
                readonly property bool on: { const _ = root.store.artRev; return root.game ? !!root.store.gameOpt(root.game.id, "mangohud") : false; }
                big: true
                kind: "surface"
                iconName: "monitoring"
                visible: root.game !== null && root.game.source !== "emulator"
                colBackground: hudBtn.on ? Appearance.colors.colSecondaryContainer : ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.25)
                colBackgroundHover: hudBtn.on ? Appearance.colors.colSecondaryContainerHover : ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.08)
                onClicked: root.store.setOption(root.game.id, "mangohud", !hudBtn.on)
                StyledToolTip {
                    text: hudBtn.on ? Translation.tr("MangoHud on for this game (Shift_R+F12 hides it while playing)") : Translation.tr("Turn on MangoHud for this game")
                }
                contentItem: MaterialSymbol {
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    text: "monitoring"
                    iconSize: 24
                    color: hudBtn.on ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurface
                }
            }
            GcButton {
                big: true
                kind: "surface"
                iconName: "favorite"
                visible: root.game !== null
                colBackground: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.25)
                colBackgroundHover: ColorUtils.transparentize(Appearance.m3colors.m3surfaceContainerHighest, 0.08)
                onClicked: root.store.toggleFavourite(root.game.id)
                contentItem: MaterialSymbol {
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    text: "favorite"
                    fill: { const _ = root.store.artRev; return root.game?.favourite ? 1 : 0; }
                    iconSize: 24
                    color: Appearance.colors.colOnSurface
                }
            }
        }
    }
}
