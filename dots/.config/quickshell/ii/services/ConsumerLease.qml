import QtQuick

/**
 * Holds a single balanced consumer lease on any service exposing `requestConsumer(bool)`.
 * Releases its lease automatically when `active` flips false or the host item is destroyed.
 */
QtObject {
    id: lease

    required property var service
    property bool active: true
    property bool _held: false

    function _sync(): void {
        if (!lease.service || typeof lease.service.requestConsumer !== "function")
            return;
        const want = Boolean(lease.active);
        if (want === lease._held)
            return;
        lease._held = want;
        lease.service.requestConsumer(want);
    }

    onActiveChanged: lease._sync()
    Component.onCompleted: lease._sync()
    Component.onDestruction: {
        if (lease._held && lease.service && typeof lease.service.requestConsumer === "function") {
            lease._held = false;
            lease.service.requestConsumer(false);
        }
    }
}
