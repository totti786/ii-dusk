pragma ComponentBehavior: Bound
import QtQuick
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import ".."

Item {
    required property var host
    id: mediator

    readonly property bool active: MediatorService.nativeActive
        && !MediatorService.nativePaused
    readonly property bool opening: MediatorService.streamResolving || MediatorService.nativeLoading
        || (MediatorService.streamBusy && !MediatorService.nativeActive)
    // No play button while a stream is opening, nor while a torrent
    // is being offered: it would start the last thing that did play
    readonly property bool paused: MediatorService.displayHasState && !MediatorService.directFailedStart
        && !mediator.opening
        && (!MediatorService.nativeActive || MediatorService.nativePaused)
    readonly property real buttonWidth: Math.round(host.diameter * 1.3)
    readonly property real progress: Math.max(0, Math.min(1,
        Number(MediatorService.nativeDuration) > 0
            ? Number(MediatorService.nativePosition) / Number(MediatorService.nativeDuration)
            : 0))
    readonly property real preferredWidth: host.glanceOnly || !mediator.paused
        ? host.diameter : host.diameter + mediator.buttonWidth + 4

    // A Syncplay room you are in rides on this bubble too (Watch Together plays
    // through the native player): the count of people watching.
    Component.onCompleted: if (Config.options.syncplay?.enable ?? true) SyncplayService.watch()
    Component.onDestruction: if (Config.options.syncplay?.enable ?? true) SyncplayService.unwatch()
    readonly property real balanceWidth: 2 * host.diameter
    readonly property string posterSource: MediatorService.posterUrl(MediatorService.displayState?.poster)
    // Hand off the same poster item that the expanded card uses. The
    // rim is chrome around this item and must not become the hero.
    readonly property var heroItems: [animeRing.artItem]

    Item {
        id: animeDisc
        width: host.diameter
        height: host.diameter
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter

        MediaRingVisual {
            id: animeRing
            anchors.centerIn: parent
            diameter: host.diameter - 4
            progress: MediatorService.directFailedStart ? 0 : mediator.progress
            chromeOpacity: 1 - Math.min(1, host.handOff / 0.2)
            artSource: mediator.posterSource
            loading: !MediatorService.directFailedStart
                && (mediator.opening || (mediator.active && MediatorService.nativeBuffering))
            icon: MediatorService.directFailedStart ? "error"
                : (mediator.active ? "play_circle" : "movie")
            primaryColor: Appearance.colors.colPrimary
            iconColor: MediatorService.directFailedStart ? Appearance.colors.colError
                : mediator.active ? Appearance.colors.colOnPrimaryContainer : host.colText
        }
    }

    RippleButton {
        id: playButton
        x: host.diameter
        anchors.verticalCenter: parent.verticalCenter
        width: mediator.buttonWidth
        height: host.diameter - 8
        enabled: host.interactive && mediator.paused && !host.glanceOnly
        readonly property real revealed: Math.max(0, Math.min(1,
            (host.revealedWidth - playButton.x - playButton.width * 0.3)
                / (playButton.width * 0.7)))
        opacity: mediator.paused && !host.glanceOnly ? playButton.revealed : 0
        scale: 0.85 + 0.15 * playButton.revealed
        visible: opacity > 0
        buttonRadius: Appearance.rounding.full
        colBackground: Appearance.colors.colPrimary
        colBackgroundHover: Appearance.colors.colPrimaryHover
        colRipple: Appearance.colors.colPrimaryActive
        onClicked: MediatorService.nativeActive
            ? MediatorService.nativeControl("toggle")
            : MediatorService.playRememberedNative()

        contentItem: MaterialSymbol {
            anchors.centerIn: parent
            text: "play_arrow"
            fill: 1
            iconSize: Math.round(host.diameter * 0.5)
            color: Appearance.colors.colOnPrimary
        }
    }

    CountBadge {
        diameter: host.diameter
        visible: SyncplayService.connected && !host.glanceOnly
        glyph: "group"
        label: ""
    }
}

