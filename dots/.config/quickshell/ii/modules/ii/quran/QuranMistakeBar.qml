pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets

/// The strip under the pages while you recite and afterwards: the latest mistake large enough to
/// read at a glance, a way back through the earlier ones, and the whole list. It has its own place
/// in the layout, so it covers no text.
Rectangle {
    id: root

    /// Described mistakes, oldest first (see QuranReader.describe)
    property var entries: []
    property bool listening: false
    property string wordFont: "serif"
    property bool listOpen: false
    /// The one on show; -1 follows the newest
    property int pick: -1
    readonly property int shownIndex: root.pick >= 0 && root.pick < root.entries.length ? root.pick : root.entries.length - 1
    readonly property var entry: root.entries[root.shownIndex] ?? null

    signal listToggled()
    signal clearRequested()
    signal jumpRequested(string key)

    onEntriesChanged: if (root.entries.length === 0) root.pick = -1

    implicitHeight: 112
    radius: Appearance.rounding.verylarge
    color: Appearance.colors.colLayer1

    function move(delta: int): void {
        const next = Math.max(0, Math.min(root.entries.length - 1, root.shownIndex + delta));
        root.pick = next === root.entries.length - 1 ? -1 : next;
    }

    StyledText {
        anchors.centerIn: parent
        visible: root.entry === null
        text: Translation.tr("Listening. Mistakes will show here.")
        font.pixelSize: Appearance.font.pixelSize.larger
        color: Appearance.colors.colSubtext
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 14
        spacing: 18
        visible: root.entry !== null

        Text {
            Layout.maximumWidth: root.width * 0.28
            text: root.entry?.word ?? ""
            textFormat: Text.PlainText
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 24
            font.family: root.wordFont
            font.pixelSize: 46
            color: root.entry?.ink ?? "transparent"
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            ColumnLayout {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 2
                RowLayout {
                    spacing: 10
                    StyledText {
                        text: root.entry?.label ?? ""
                        font.pixelSize: Appearance.font.pixelSize.huge
                        font.weight: Font.DemiBold
                        color: root.entry?.ink ?? "transparent"
                    }
                    StyledText {
                        text: root.entry?.ref ?? ""
                        font.pixelSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colSubtext
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    text: (root.entry?.notes ?? []).map(n => n.text).join("\n")
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.larger
                    color: Appearance.colors.colOnLayer1
                }
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.jumpRequested(root.entry.key)
            }
        }
        QuranButton { icon: "chevron_left"; enabled: root.shownIndex > 0; onClicked: root.move(-1) }
        StyledText {
            text: (root.shownIndex + 1) + " / " + root.entries.length
            font.pixelSize: Appearance.font.pixelSize.normal
            color: Appearance.colors.colOnLayer1
        }
        QuranButton { icon: "chevron_right"; enabled: root.shownIndex < root.entries.length - 1; onClicked: root.move(1) }
        QuranPill {
            icon: "list"
            text: Translation.tr("All")
            active: root.listOpen
            onClicked: root.listToggled()
        }
        QuranButton {
            visible: !root.listening
            icon: "close"
            onClicked: root.clearRequested()
            StyledToolTip { text: Translation.tr("Clear the marks") }
        }
    }
}
