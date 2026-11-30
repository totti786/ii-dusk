pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

import qs.modules.common
import qs.modules.common.widgets

/** Albums or artists as a grid of covers */
Item {
    id: root

    property var entries: []
    property bool round: false
    property string emptyTitle: ""
    property var detailFor: entry => ""
    signal picked(string name)

    GridView {
        id: grid
        anchors.fill: parent
        anchors.margins: 8
        clip: true
        model: root.entries
        boundsBehavior: Flickable.StopAtBounds
        readonly property int columns: Math.max(2, Math.floor(width / 196))
        cellWidth: Math.floor(width / columns)
        cellHeight: cellWidth + 52
        cacheBuffer: 800
        ScrollBar.vertical: StyledScrollBar {}
        WheelScroll {}

        delegate: AudioCoverCard {
            required property var modelData
            width: grid.cellWidth
            height: grid.cellHeight
            round: root.round
            name: modelData.name
            detail: root.detailFor(modelData)
            artUrl: modelData.artUrl
            onActivated: root.picked(modelData.name)
        }
    }

    M3EEmptyState {
        anchors.centerIn: parent
        visible: root.entries.length === 0
        shape: MaterialShape.Shape.Clover4Leaf
        icon: root.round ? "artist" : "album"
        title: root.emptyTitle
    }
}
