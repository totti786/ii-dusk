pragma ComponentBehavior: Bound

import QtQuick

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * Something saved, or a season's worth of it: its picture, its name, and on hover what a
 * click does.
 */
Item {
    id: root

    required property var job
    property string title: ""
    property string meta: ""
    /// Above one, the tile stands for a group and opens it
    property int count: 1
    readonly property bool group: root.count > 1
    property bool missing: false
    readonly property bool hot: hover.hovered

    signal opened()
    signal menuRequested(Item anchor)

    implicitHeight: art.y + art.height + text.implicitHeight + ClockStyle.gapSmall

    HoverHandler { id: hover }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onClicked: event => {
            if (!root.group && (event.button === Qt.RightButton || root.missing))
                root.menuRequested(more);
            else
                root.opened();
        }
    }

    // The edge of the cards behind: this one holds several
    Rectangle {
        visible: root.group
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - 28
        height: 20
        radius: ClockStyle.radiusNormal
        color: ClockStyle.colSurfaceHigh
    }

    PosterArt {
        id: art
        y: 7
        width: parent.width
        height: Math.round(width * 9 / 16)
        iconSize: 36
        job: root.job
        missing: root.missing

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: "#66000000"
            opacity: root.hot && !root.missing ? 1 : 0
            z: 2
            Behavior on opacity {
                animation: ClockStyle.motionFast.numberAnimation.createObject(this)
            }

            Rectangle {
                anchors.centerIn: parent
                width: 52
                height: 52
                radius: 26
                color: ClockStyle.colPrimary
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: root.group ? "video_library" : "play_arrow"
                    iconSize: 28
                    fill: 1
                    color: ClockStyle.colOnPrimary
                }
            }
        }

        Rectangle {
            visible: root.group
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: 8
            z: 3
            radius: height / 2
            color: "#cc000000"
            implicitWidth: countText.implicitWidth + 18
            implicitHeight: countText.implicitHeight + 6
            StyledText {
                id: countText
                anchors.centerIn: parent
                text: Translation.tr("%1 episodes").arg(root.count)
                color: "white"
                font.pixelSize: ClockStyle.textSmall
            }
        }

        ClockIconButton {
            id: more
            visible: !root.group
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 6
            z: 3
            size: 34
            opacity: root.hot || root.missing ? 1 : 0
            symbol: "more_vert"
            colIcon: "white"
            colBackground: "#99000000"
            colBackgroundHover: "#cc000000"
            onClicked: root.menuRequested(more)
        }
    }

    Column {
        id: text
        anchors.top: art.bottom
        anchors.topMargin: ClockStyle.gapSmall
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: ClockStyle.gapTiny
        anchors.rightMargin: ClockStyle.gapTiny
        spacing: 1

        StyledText {
            width: parent.width
            text: root.title
            color: ClockStyle.colOnBackground
            font.weight: Font.Medium
            elide: Text.ElideRight
        }
        StyledText {
            width: parent.width
            text: root.meta
            color: root.missing ? ClockStyle.colError : ClockStyle.colSubtext
            font.pixelSize: ClockStyle.textSmall
            elide: Text.ElideRight
        }
    }
}
