import QtQuick
import QtQuick.Layouts
import Quickshell.Io

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components

/**
 * A question over the page, answered with a button; Escape or a click outside says no.
 * A removal first asks pacman what would go, lists it, and marks what the desktop relies on.
 */
Item {
    id: root

    property string title: ""
    property string message: ""
    property string confirmLabel: Translation.tr("Continue")
    property bool danger: false
    property var onConfirmed: null
    /// The packages a removal question is about; empty for any other question.
    property var names: []
    /// What pacman says would be removed; null while it is being asked.
    property var preview: null
    readonly property bool removal: root.names.length > 0
    readonly property bool ready: !root.removal || (root.preview !== null && !root.preview.blocked)

    function ask(title, message, confirmLabel, danger, callback): void {
        root.title = title;
        root.message = message;
        root.confirmLabel = confirmLabel;
        root.danger = danger;
        root.onConfirmed = callback;
        root.names = [];
        root.preview = null;
        root.visible = true;
        card.forceActiveFocus();
    }

    function askRemoval(title, names, callback): void {
        const wanted = Array.from(names);
        root.ask(title, "", Translation.tr("Remove"), true, () => callback(wanted));
        root.names = wanted;
        previewProc.running = false;
        previewProc.command = ["python3", "-I", `${Directories.scriptPath}/programs/programs.py`, "preview", "--"].concat(wanted);
        previewProc.running = true;
    }

    function removalText(): string {
        const answer = root.preview;
        if (!answer)
            return Translation.tr("Checking what would be removed…");
        if (answer.blocked === "needed")
            return Translation.tr("Other packages need this: %1").arg(answer.detail.join(", "));
        if (answer.blocked)
            return String(answer.detail) || Translation.tr("pacman could not work out what to remove");
        return Translation.tr("%1 packages will be removed. Your files and settings stay.").arg(answer.removes.length);
    }

    Process {
        id: previewProc
        stdout: StdioCollector {
            onStreamFinished: {
                let answer = null;
                try {
                    answer = JSON.parse(text);
                } catch (e) {}
                // An answer to an earlier question is not this one's.
                if (answer && answer.names.join(" ") !== root.names.join(" "))
                    return;
                root.preview = answer ?? { "blocked": "error", "detail": "", "removes": [], "protected": [] };
            }
        }
    }

    function close(): void {
        root.visible = false;
        root.onConfirmed = null;
    }

    visible: false
    z: 20

    Rectangle {
        anchors.fill: parent
        color: ClockStyle.colScrim
        opacity: 0.5
        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(460, root.width - ClockStyle.gapHuge * 2)
        implicitHeight: col.implicitHeight + ClockStyle.gapHuge * 2
        height: implicitHeight
        radius: ClockStyle.radiusExtraLarge
        color: ClockStyle.colSheet
        focus: root.visible
        Keys.onEscapePressed: root.close()

        ColumnLayout {
            id: col
            anchors.fill: parent
            anchors.margins: ClockStyle.gapHuge
            spacing: ClockStyle.gap

            StyledText {
                Layout.fillWidth: true
                text: root.title
                color: ClockStyle.colOnBackground
                font.pixelSize: ClockStyle.textLarge
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            StyledText {
                Layout.fillWidth: true
                text: root.removal ? root.removalText() : root.message
                color: ClockStyle.colSubtext
                wrapMode: Text.WordWrap
            }
            Rectangle {
                Layout.fillWidth: true
                visible: root.removal && !root.preview?.blocked && (root.preview?.removes.length ?? 0) > 0
                implicitHeight: Math.min(180, removeList.implicitHeight + ClockStyle.gap * 2)
                radius: ClockStyle.radiusNormal
                color: ClockStyle.colPane

                Flickable {
                    WheelScroll {}
                    anchors.fill: parent
                    anchors.margins: ClockStyle.gap
                    contentWidth: width
                    contentHeight: removeList.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    StyledText {
                        id: removeList
                        width: parent.width
                        text: (root.preview?.removes ?? []).join(", ")
                        textFormat: Text.PlainText
                        color: ClockStyle.colOnSurfaceVariant
                        font.pixelSize: ClockStyle.textSmall
                        wrapMode: Text.Wrap
                    }
                }
            }
            // An icon as well as the colour: some palettes give errors the accent's colour.
            RowLayout {
                Layout.fillWidth: true
                visible: root.removal && (root.preview?.protected.length ?? 0) > 0
                spacing: ClockStyle.gapSmall
                MaterialSymbol {
                    text: "warning"
                    fill: 1
                    iconSize: 22
                    color: ClockStyle.colError
                }
                StyledText {
                    Layout.fillWidth: true
                    text: Translation.tr("The desktop relies on: %1").arg((root.preview?.protected ?? []).join(", "))
                    color: ClockStyle.colError
                    wrapMode: Text.Wrap
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: ClockStyle.gapSmall
                Item { Layout.fillWidth: true }
                ClockButton {
                    variant: "text"
                    label: Translation.tr("Cancel")
                    onClicked: root.close()
                }
                ClockButton {
                    variant: "filled"
                    danger: root.danger
                    label: root.confirmLabel
                    enabled: root.ready
                    onClicked: {
                        const run = root.onConfirmed;
                        root.close();
                        if (run)
                            run();
                    }
                }
            }
        }
    }
}
