pragma ComponentBehavior: Bound

import QtQuick
import qs.services

/**
 * A game the Game Center started, as an island activity: present for as long as it runs.
 * GameCenterSession works out what is running; the glance and the card read it themselves,
 * and the per-activity toggle is resolved by IslandSource.allowed.
 */
ContinuousSource {
    id: source

    activityId: "gameCenter"

    condition: GameCenterSession.active
}
