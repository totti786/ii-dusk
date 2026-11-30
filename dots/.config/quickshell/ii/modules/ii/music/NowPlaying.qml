pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.audioPlayer.components

/**
 * The big view: the song on a banner tinted from its cover, and the lyrics beside it. The
 * controls are the player bar's, under the page.
 */
Item {
    id: root

    readonly property var track: MusicService.track
    readonly property bool wide: root.width > 700
    /// The lyrics column, which the user can switch off; the banner then takes the page
    readonly property bool lyricsWanted: MusicService.settings.show_lyrics ?? true
    readonly property bool lyricsShown: root.wide && root.lyricsWanted

    M3EEmptyState {
        anchors.centerIn: parent
        visible: root.track === null
        shape: MaterialShape.Shape.Flower
        icon: "music_note"
        title: Translation.tr("Nothing playing")
        subtitle: Translation.tr("Search for a song to start")
    }

    RowLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 10
        visible: root.track !== null

        ClippingRectangle {
            id: hero
            Layout.fillHeight: true
            Layout.fillWidth: !root.lyricsShown
            Layout.preferredWidth: root.lyricsShown ? Math.round(Math.min(520, root.width * 0.46)) : -1
            radius: AudioPlayerStyle.radiusBlock
            color: MusicTone.container
            Behavior on color { ColorAnimation { duration: Appearance.dur(400) } }

            readonly property real coverSize: Math.round(Math.max(90, Math.min(400, width - 56,
                height - 56 - details.implicitHeight - 20)))

            MaterialShape {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: -110
                anchors.topMargin: -100
                implicitSize: 360
                shape: MaterialShape.Shape.Cookie12Sided
                color: Qt.alpha(MusicTone.containerContent, 0.07)
            }
            MaterialShape {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.leftMargin: -60
                anchors.bottomMargin: -70
                implicitSize: 200
                shape: MaterialShape.Shape.Clover8Leaf
                color: Qt.alpha(MusicTone.containerContent, 0.05)
            }

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width - 56
                spacing: 20

                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: hero.coverSize
                    Layout.preferredHeight: hero.coverSize
                    // Eases back while paused
                    scale: MusicService.playing ? 1 : 0.94
                    Behavior on scale {
                        enabled: !Appearance.reducedMotion
                        animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                    }
                    StyledRectangularShadow {
                        target: cover
                        radius: cover.radius
                    }
                    RoundedCover {
                        id: cover
                        anchors.fill: parent
                        path: root.track?.cover || root.track?.thumb || ""
                        seed: root.track?.album || root.track?.title || ""
                        symbol: "album"
                        color: MusicTone.surfaceHigh
                        symbolColor: MusicTone.content
                        radius: MusicService.playing ? AudioPlayerStyle.radiusPane : Math.round(width * 0.16)
                        Behavior on radius {
                            enabled: !Appearance.reducedMotion
                            animation: Appearance.animation.elementMove.numberAnimation.createObject(this)
                        }
                    }
                }

                ColumnLayout {
                    id: details
                    Layout.fillWidth: true
                    spacing: 4
                    StyledText {
                        Layout.fillWidth: true
                        text: root.track?.title ?? ""
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        font.family: Appearance.font.family.title
                        font.pixelSize: hero.width < 300 ? 20 : 28
                        font.variableAxes: AudioPlayerStyle.axesDisplay
                        color: MusicTone.containerContent
                    }
                    // Only as wide as its text, so it can sit in the middle
                    Item {
                        Layout.fillWidth: true
                        implicitHeight: names.implicitHeight
                        ArtistLink {
                            id: names
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.min(implicitWidth, parent.width)
                            height: implicitHeight
                            track: root.track
                            suffix: root.track?.album ? " · " + root.track.album : ""
                            pixelSize: 15
                            color: MusicTone.containerContent
                            hoverColor: MusicTone.primary
                        }
                    }
                }
            }

            AudioIconButton {
                visible: root.wide
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: 10
                symbol: "lyrics"
                foreground: root.lyricsWanted ? MusicTone.onPrimary : MusicTone.containerContent
                colBackground: root.lyricsWanted ? MusicTone.primary : Qt.alpha(MusicTone.containerContent, 0.08)
                colBackgroundHover: root.lyricsWanted ? MusicTone.primary : Qt.alpha(MusicTone.containerContent, 0.16)
                colBackgroundActive: colBackgroundHover
                tip: root.lyricsWanted ? Translation.tr("Hide lyrics") : Translation.tr("Show lyrics")
                onClicked: MusicService.saveSettings({ "show_lyrics": !root.lyricsWanted })
            }
        }

        Item {
            visible: root.lyricsShown
            Layout.fillWidth: true
            Layout.fillHeight: true

            Loader {
                anchors.fill: parent
                anchors.margins: 8
                active: root.lyricsShown
                sourceComponent: LyricsView { accent: MusicTone.primary }
            }
        }
    }
}
