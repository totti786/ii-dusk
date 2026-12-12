pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Templates as T
import qs
import qs.services
import qs.modules.ii.bar.popups.mediator
import qs.modules.ii.dynamicIsland.core

// Plain face for AuxiliaryBubble. The host supplies the animated card bounds;
// the shared player card supplies its own preferred size and native controls.
Item {
    id: root

    property string activityId: "mediator"
    property bool cardExpanded: false
    readonly property real preferredExpandedWidth: playerCard.implicitWidth
    readonly property real preferredExpandedHeight: playerCard.implicitHeight
    readonly property var heroItems: [playerCard.heroItem]

    MediatorPlayerCard {
        id: playerCard
        cardWidth: 360
        contentPadding: 16
        anchors.fill: parent
        onOpenAppRequested: root.openApp()
    }

    // Singletons only: it also runs after a window lookup, when this face may be gone.
    readonly property var openApp: () => MediatorService.localPlaying
        ? GlobalStates.openMediatorApp("", true, String(MediatorService.localSession.title_id))
        : GlobalStates.openMediatorApp("stream", true, "", MediatorService.nativeState)

    /**
     * Whether a point is on one of the card's own controls: a button, the seek bar, the
     * episode or quality list. The card has too many to name one by one, and a tap
     * handler here sees their clicks too.
     */
    function onControl(x: real, y: real): bool {
        let item = playerCard;
        let point = root.mapToItem(playerCard, x, y);
        while (item) {
            const child = item.childAt(point.x, point.y);
            if (!child)
                return false;
            if (child instanceof T.Control || child instanceof MouseArea || child instanceof Flickable)
                return true;
            point = item.mapToItem(child, point.x, point.y);
            item = child;
        }
        return false;
    }

    // A click on the card, off its controls, brings mpv's window forward and switches to
    // its workspace; with no player window it opens Mediator, like the card's own button.
    // Under click-to-expand the click belongs to the island surface.
    HoverHandler {
        enabled: !IslandPolicy.clickToExpand
        cursorShape: Qt.PointingHandCursor
    }

    TapHandler {
        enabled: !IslandPolicy.clickToExpand
        acceptedButtons: Qt.LeftButton
        onTapped: eventPoint => {
            if (root.onControl(eventPoint.position.x, eventPoint.position.y))
                return;
            const player = MediatorService.nativeMprisPlayer;
            if (player)
                MprisController.focusPlayerWindow(player, root.openApp);
            else
                root.openApp();
        }
    }
}
