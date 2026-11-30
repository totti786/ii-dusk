pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

import qs.modules.common
import qs.modules.common.widgets
import qs.services

/** What plays next */
Item {
    id: root

    required property var controller

    onVisibleChanged: if (root.visible) {
        const entries = root.controller.queueEntries;
        for (let i = 0; i < entries.length; ++i)
            if (String(entries[i].entryId ?? "") === root.controller.currentEntryId) {
                list.positionViewAtIndex(i, ListView.Center);
                break;
            }
    }

    ListView {
        id: list
        anchors.fill: parent
        anchors.margins: 10
        clip: true
        model: root.controller.queueEntries
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: StyledScrollBar {}
        WheelScroll {}

        delegate: AudioTrackRow {
            required property var modelData
            required property int index
            width: ListView.view.width
            number: index + 1
            title: String(modelData.title ?? "")
            artist: String(modelData.artist ?? "")
            durationSec: Number(modelData.durationSec ?? 0)
            artUrl: String(modelData.artUrl ?? "")
            current: String(modelData.entryId ?? "") === root.controller.currentEntryId
            playing: root.controller.player.isPlaying
            removable: true
            onActivated: LocalMediaService.playQueueEntry(String(modelData.entryId))
            onRemoveRequested: LocalMediaService.removeQueueEntries([String(modelData.entryId)])
        }
    }

    M3EEmptyState {
        anchors.centerIn: parent
        visible: root.controller.queueEntries.length === 0
        shape: MaterialShape.Shape.Cookie6Sided
        icon: "queue_music"
        title: Translation.tr("The queue is empty")
        subtitle: Translation.tr("Play a song and the ones after it line up here.")
        actionLabel: Translation.tr("Browse songs")
        onActionTriggered: root.controller.go("songs")
    }
}
