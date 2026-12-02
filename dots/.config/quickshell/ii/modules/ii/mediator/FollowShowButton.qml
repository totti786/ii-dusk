pragma ComponentBehavior: Bound

import QtQuick
import qs.services
import qs.modules.ii.clock.components

ClockButton {
    id: root
    required property var entry
    readonly property bool followed: MediatorService.isFollowing(root.entry)

    enabled: MediatorService.followingCanEdit
    iconOnly: true
    symbol: root.followed ? "playlist_add_check" : "playlist_add"
    label: root.followed ? Translation.tr("Unfollow show") : Translation.tr("Follow show in New Episodes")
    variant: "tonal"
    onClicked: MediatorService.toggleFollowing(root.entry)
}
