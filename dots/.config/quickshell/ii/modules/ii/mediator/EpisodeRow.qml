pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets

Rectangle {
    id: ep
    required property string number
    property string title: ""
    property string thumbnail: ""
    property string overview: ""
    property string releaseLabel: ""
    property string resumeText: ""
    property string downloadText: ""
    property bool downloadFailed: false
    property var watchState: null
    property bool upNext: false
    property bool selected: false
    property bool busy: false
    property bool unreleased: false
    default property alias controls: actionRow.data
    signal playRequested()
    signal hovered()

    readonly property bool partial: !!watchState && !watchState.watched && watchState.position > 5
    readonly property real fraction: partial && Number(watchState.duration) > 0
        ? Math.min(1, watchState.position / watchState.duration) : 0

    Layout.fillWidth: true
    implicitHeight: Math.max(92, contentRow.implicitHeight + 20)
    radius: Appearance.rounding.normal
    color: playArea.containsMouse || ep.selected ? Appearance.colors.colLayer2Hover : Appearance.colors.colLayer1
    border.width: ep.selected ? 2 : 0
    border.color: Appearance.colors.colPrimary
    opacity: ep.unreleased ? 0.6 : 1
    Behavior on color {
        ColorAnimation { duration: Appearance.dur(120) }
    }

    RowLayout {
        id: contentRow
        anchors { fill: parent; margins: 10; rightMargin: 12 }
        spacing: 14

        // Still from the episode, with the resume position along its foot
        RoundedBox {
            Layout.preferredWidth: ep.width < 540 ? 96 : 128
            Layout.preferredHeight: Layout.preferredWidth * 9 / 16
            radius: Appearance.rounding.small
            color: Appearance.colors.colLayer2

            Image {
                id: preview
                anchors.fill: parent
                source: MediatorService.cachedImage(ep.thumbnail)
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                sourceSize.width: 320
                opacity: status === Image.Ready ? (ep.watchState?.watched ? 0.55 : 1) : 0
                Behavior on opacity {
                    NumberAnimation { duration: Appearance.dur(180) }
                }
            }
            StyledText {
                anchors.centerIn: parent
                text: ep.number
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.huge
                font.weight: Font.DemiBold
                visible: preview.status !== Image.Ready
            }
            MaterialSymbol {
                anchors {
                    centerIn: preview.status === Image.Ready ? parent : undefined
                    right: preview.status === Image.Ready ? undefined : parent.right
                    bottom: preview.status === Image.Ready ? undefined : parent.bottom
                    margins: 6
                }
                visible: playArea.containsMouse || ep.selected
                text: "play_arrow"
                fill: 1
                iconSize: preview.status === Image.Ready ? 34 : 20
                color: preview.status === Image.Ready ? "white" : Appearance.colors.colOnLayer2
            }
            Rectangle {
                visible: ep.upNext
                anchors { left: parent.left; top: parent.top; margins: 5 }
                implicitWidth: upText.implicitWidth + 12
                implicitHeight: 18
                radius: Appearance.rounding.full
                color: Appearance.colors.colPrimary
                StyledText {
                    id: upText
                    anchors.centerIn: parent
                    text: ep.partial ? Translation.tr("RESUME") : Translation.tr("UP NEXT")
                    color: Appearance.colors.colOnPrimary
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    font.weight: Font.Bold
                }
            }
            MaterialSymbol {
                visible: ep.watchState?.watched === true
                anchors { right: parent.right; top: parent.top; margins: 4 }
                text: "check_circle"
                fill: 1
                iconSize: 20
                color: Appearance.colors.colPrimary
            }
            Rectangle {
                visible: ep.fraction > 0
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: 4
                color: "#66000000"
                Rectangle {
                    width: parent.width * ep.fraction
                    height: parent.height
                    color: Appearance.colors.colPrimary
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                maximumLineCount: ep.overview === "" ? 2 : 1
                elide: Text.ElideRight
                text: ep.title ? (preview.status === Image.Ready ? ep.number + ". " + ep.title : ep.title)
                    : Translation.tr("Episode %1").arg(ep.number)
                color: Appearance.colors.colOnLayer0
                font.weight: Font.Medium
                Accessible.ignored: true
            }
            StyledText {
                Layout.fillWidth: true
                visible: text.length > 0
                maximumLineCount: 2
                wrapMode: Text.Wrap
                elide: Text.ElideRight
                text: ep.overview
                color: Appearance.colors.colSubtext
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
            Flow {
                Layout.fillWidth: true
                visible: (ep.partial && ep.resumeText !== "") || ep.downloadText !== "" || ep.releaseLabel !== ""
                spacing: 8
                StyledText {
                    visible: ep.partial && ep.resumeText !== ""
                    text: ep.resumeText
                    color: Appearance.colors.colPrimary
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
                StyledText {
                    visible: ep.downloadText !== ""
                    text: ep.downloadText
                    color: ep.downloadFailed ? Appearance.colors.colError : Appearance.colors.colTertiary
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
                StyledText {
                    visible: ep.releaseLabel !== ""
                    text: ep.releaseLabel
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.smaller
                }
            }
        }

        RowLayout {
            id: actionRow
            spacing: 4
        }
    }

    MouseArea {
        id: playArea
        anchors { top: parent.top; bottom: parent.bottom }
        readonly property real controlsLeft: contentRow.x + actionRow.x
        x: ep.LayoutMirroring.enabled ? controlsLeft + actionRow.width : 0
        width: ep.LayoutMirroring.enabled ? ep.width - x : controlsLeft
        hoverEnabled: true
        cursorShape: ep.busy ? Qt.BusyCursor : Qt.PointingHandCursor
        Accessible.role: Accessible.Button
        Accessible.name: ep.title ? Translation.tr("Episode %1").arg(ep.number) + ", " + ep.title
            : Translation.tr("Episode %1").arg(ep.number)
        Accessible.onPressAction: ep.playRequested()
        onClicked: ep.playRequested()
        onContainsMouseChanged: if (containsMouse) ep.hovered()
    }
}
