pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/** What plays next, in order. */
Item {
    id: root

    M3EEmptyState {
        visible: MusicService.queue.length === 0
        anchors.centerIn: parent
        shape: MaterialShape.Shape.Sunny
        icon: "queue_music"
        title: Translation.tr("The queue is empty")
        subtitle: Translation.tr("Play something, or add songs with the + button on a song")
    }

    ListView {
        WheelScroll {}
        id: list
        anchors.fill: parent
        anchors.margins: 10
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: MusicService.queue
        currentIndex: MusicService.queueIndex
        ScrollBar.vertical: StyledScrollBar {}
        Component.onCompleted: positionViewAtIndex(Math.max(0, MusicService.queueIndex), ListView.Beginning)
        delegate: TrackRow {
            required property var modelData
            required property int index
            width: ListView.view.width
            track: modelData
            rowIndex: index
            removable: true
            showIndex: true
            current: index === MusicService.queueIndex
            onActivated: MusicService.jump(index)
            onRemoveRequested: MusicService.removeFromQueue(index)
        }
    }
}
