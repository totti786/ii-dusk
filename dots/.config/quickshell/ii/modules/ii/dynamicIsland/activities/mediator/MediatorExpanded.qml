pragma ComponentBehavior: Bound

import QtQuick
import qs.modules.ii.bar.popups.mediator
import qs.modules.ii.dynamicIsland.core

// Plain face for AuxiliaryBubble. The host supplies the animated card bounds;
// the shared player card supplies its own preferred size and native controls.
// A click on the card brings mpv's window forward (MediatorPlayerCard).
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
        clickFocusesPlayer: !IslandPolicy.clickToExpand
        onOpenAppRequested: playerCard.openMediatorApp()
    }
}
