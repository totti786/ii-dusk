pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Widgets

import qs.modules.common
import qs.modules.common.widgets

/** Cover art, or a coloured shape standing in for it */
ClippingRectangle {
    id: root

    property string source: ""
    /// What the stand-in colour and shape are picked from
    property string seed: ""
    property string symbol: "music_note"
    property color symbolColor: root.stand.onContainer
    readonly property var stand: AudioPlayerStyle.placeholder(root.seed)
    readonly property bool loaded: img.status === Image.Ready
    readonly property bool large: root.width >= 96

    radius: AudioPlayerStyle.radiusArt
    color: root.stand.container

    // The shape is only worth its canvas on covers big enough to show it
    Loader {
        anchors.centerIn: parent
        active: !root.loaded && root.large
        sourceComponent: MaterialShape {
            implicitSize: Math.round(root.width * 0.62)
            shape: root.stand.shape
            color: Qt.alpha(root.symbolColor, 0.10)
        }
    }

    MaterialSymbol {
        anchors.centerIn: parent
        visible: !root.loaded
        text: root.symbol
        iconSize: Math.max(16, Math.round(root.width * (root.large ? 0.26 : 0.48)))
        fill: 1
        color: root.symbolColor
    }

    Image {
        id: img
        anchors.fill: parent
        source: root.source
        sourceSize.width: Math.max(96, root.width * 2)
        sourceSize.height: Math.max(96, root.height * 2)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: true
        opacity: root.loaded ? 1 : 0
        Behavior on opacity {
            NumberAnimation { duration: Appearance.dur(180) }
        }
    }
}
