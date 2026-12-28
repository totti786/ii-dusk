pragma ComponentBehavior: Bound

import QtQuick
import Qt5Compat.GraphicalEffects

import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import "DownloadsFormat.js" as Fmt

/**
 * The picture of a download: the site's own, else the one made from the file, else an icon
 * for what it is.
 */
Rectangle {
    id: root

    required property var job
    property real iconSize: 32
    property bool missing: false

    readonly property string remote: root.job.thumbnail ?? ""
    readonly property string local: (root.job.poster ?? "") !== "" ? Fmt.fileUrl(root.job.poster) : ""
    property bool remoteFailed: false
    onRemoteChanged: root.remoteFailed = false

    radius: ClockStyle.radiusNormal
    color: ClockStyle.colSurfaceHighest

    MaterialSymbol {
        anchors.centerIn: parent
        visible: image.status !== Image.Ready || root.missing
        z: 1
        text: root.missing ? "link_off" : Fmt.symbol(root.job)
        iconSize: root.iconSize
        color: ClockStyle.colSubtext
    }

    Image {
        id: image
        anchors.fill: parent
        source: root.remote !== "" && !root.remoteFailed ? root.remote : root.local
        sourceSize.width: 480
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        opacity: root.missing ? 0.25 : 1
        // Sites that sign their picture addresses let them expire
        onStatusChanged: if (status === Image.Error && !root.remoteFailed) root.remoteFailed = true
        layer.enabled: status === Image.Ready
        layer.effect: OpacityMask {
            maskSource: Rectangle {
                width: image.width
                height: image.height
                radius: root.radius
            }
        }
    }
}
