pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import ".."

/// A patch, one line per row. Code reads left to right in every language.
Rectangle {
    id: root

    property var lines: []
    property bool truncated: false
    property string emptyText: ""
    property bool loading: false

    color: FileManagerStyle.colSurfaceContainer
    radius: 18
    clip: true

    onLinesChanged: view.contentY = view.originY

    StyledText {
        anchors.centerIn: parent
        width: parent.width - 48
        visible: root.lines.length === 0
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: root.loading ? Translation.tr("Loading…") : root.emptyText
        font.pixelSize: 13
        color: FileManagerStyle.colSubtext
    }

    ListView {
        id: view
        anchors.fill: parent
        anchors.margins: 8
        clip: true
        interactive: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.lines
        reuseItems: true
        LayoutMirroring.enabled: false
        LayoutMirroring.childrenInherit: true

        WheelScroll {}
        ScrollBar.vertical: StyledScrollBar {}

        delegate: Rectangle {
            id: line
            required property string modelData
            readonly property bool added: modelData.startsWith("+") && !modelData.startsWith("+++")
            readonly property bool removed: modelData.startsWith("-") && !modelData.startsWith("---")
            readonly property bool hunk: modelData.startsWith("@@")
            readonly property bool header: modelData.startsWith("diff --git")
            width: view.width
            height: code.implicitHeight + (header ? 12 : 2)
            radius: 4
            color: added ? Qt.alpha(Git.colAdded, 0.18)
                : removed ? Qt.alpha(Git.colRemoved, 0.2) : "transparent"

            StyledText {
                id: code
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 1
                anchors.leftMargin: 6
                anchors.rightMargin: 12
                horizontalAlignment: Text.AlignLeft
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
                text: line.modelData.replace(/\t/g, "    ")
                font.family: FileManagerStyle.fontMono
                font.pixelSize: 12
                font.weight: line.header ? Font.Bold : Font.Normal
                color: line.hunk ? FileManagerStyle.colSubtext : FileManagerStyle.colOnSurface
            }
        }

        footer: StyledText {
            visible: root.truncated
            height: visible ? implicitHeight + 16 : 0
            verticalAlignment: Text.AlignBottom
            text: Translation.tr("The rest is too long to show here")
            font.pixelSize: 12
            color: FileManagerStyle.colSubtext
        }
    }
}
