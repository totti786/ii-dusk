pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Now playing, expanded inside the auxiliary bubble's card: the game's cover, its name
 * and how long this session has run, a button to open it in the Game Center and, for games
 * the Game Center runs itself, one to stop it (Steam games are Steam's to stop).
 *
 * Self-contained on purpose: the bubble loads faces by URL, and such a file gets none of
 * its directory's types.
 */
Item {
    id: root

    readonly property var game: GameCenterSession.current
    readonly property var heroItems: [cover]

    readonly property real margin: 14
    readonly property real preferredExpandedWidth: 320
    readonly property real preferredExpandedHeight: row.implicitHeight + 2 * root.margin

    RowLayout {
        id: row
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: root.margin
        }
        spacing: 12

        Rectangle {
            id: cover
            Layout.preferredWidth: 48
            Layout.preferredHeight: 64
            radius: Appearance.rounding.small
            color: Appearance.colors.colPrimaryContainer
            clip: true

            MaterialSymbol {
                anchors.centerIn: parent
                visible: coverImage.status !== Image.Ready
                text: "sports_esports"
                fill: 1
                iconSize: 24
                color: Appearance.colors.colOnPrimaryContainer
            }

            Image {
                id: coverImage
                anchors.fill: parent
                source: (root.game?.cover ?? "") !== "" ? "file://" + root.game.cover : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                sourceSize.width: 96
                sourceSize.height: 128
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            StyledText {
                Layout.fillWidth: true
                text: Translation.tr("Now playing")
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: Appearance.colors.colSubtext
            }

            StyledText {
                Layout.fillWidth: true
                text: root.game?.title ?? ""
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.normal
                font.weight: Font.DemiBold
                color: Appearance.colors.colOnSurface
            }

            StyledText {
                Layout.fillWidth: true
                text: GameCenterSession.elapsedText(GameCenterSession.elapsedSec)
                font.pixelSize: Appearance.font.pixelSize.smaller
                font.features: ({ "tnum": 1 })
                color: Appearance.colors.colSubtext
            }
        }

        CornerButton {
            visible: (root.game?.pid ?? 0) > 0
            glyph: "stop"
            tip: Translation.tr("Stop the game")
            onClicked: GameCenterSession.stop()
        }

        CornerButton {
            glyph: "open_in_new"
            tip: Translation.tr("Open in the Game Center")
            onClicked: GameCenterSession.openInGameCenter()
        }
    }

    component CornerButton: RippleButton {
        id: cornerButton
        property string glyph
        property string tip

        implicitWidth: 32
        implicitHeight: 32
        buttonRadius: Appearance.rounding.full
        colBackground: Appearance.colors.colSurfaceContainerHigh
        colBackgroundHover: Appearance.colors.colSurfaceContainerHighest

        contentItem: Item {
            MaterialSymbol {
                anchors.centerIn: parent
                text: cornerButton.glyph
                iconSize: 18
                color: Appearance.colors.colOnSurface
            }
        }

        StyledToolTip {
            text: cornerButton.tip
        }
    }
}
