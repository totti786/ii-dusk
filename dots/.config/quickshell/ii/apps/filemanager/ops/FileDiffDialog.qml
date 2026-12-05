pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.modules.ii.fileManager
import ".."

/// Two text files side by side with the changed lines marked. It only reads them.
FmDialog {
    id: root

    property var backend: null
    property string a: ""
    property string b: ""
    property bool hasBack: false
    property var result: null
    property bool busy: true
    property string failure: ""
    property bool changesOnly: false
    property int current: -1
    property int jobId: -1

    readonly property int context: 3

    title: Translation.tr("Compare files")
    cardWidth: 1500

    /// The rows to list. With only changes shown, each long run of equal lines becomes one "gap"
    readonly property var rows: {
        const all = root.result?.rows ?? [];
        if (!root.changesOnly)
            return all;
        const keep = new Array(all.length).fill(false);
        for (let i = 0; i < all.length; i++) {
            if (all[i].t === "same")
                continue;
            for (let k = Math.max(0, i - root.context); k <= Math.min(all.length - 1, i + root.context); k++)
                keep[k] = true;
        }
        const out = [];
        let skipped = 0;
        for (let i = 0; i <= all.length; i++) {
            if (i < all.length && !keep[i]) {
                skipped++;
                continue;
            }
            if (skipped > 0)
                out.push({ t: "gap", count: skipped });
            skipped = 0;
            if (i < all.length)
                out.push(all[i]);
        }
        return out;
    }

    /// Where each run of changed lines starts
    readonly property var starts: {
        const out = [];
        const list = root.rows;
        for (let i = 0; i < list.length; i++) {
            const changed = list[i].t !== "same" && list[i].t !== "gap";
            if (changed && (i === 0 || list[i - 1].t === "same" || list[i - 1].t === "gap"))
                out.push(i);
        }
        return out;
    }
    onStartsChanged: root.current = -1

    readonly property string note: {
        const r = root.result;
        if (root.failure.length > 0)
            return root.failure;
        if (root.busy)
            return Translation.tr("Comparing…");
        if (!r)
            return "";
        if (r.identical)
            return Translation.tr("The files are identical");
        if (r.binary)
            return Translation.tr("The files differ. They are not text, so there are no lines to show");
        if (r.changes === 0)
            return Translation.tr("Only line endings, the last newline or the text encoding differ");
        return "";
    }
    readonly property bool listed: !!root.result && !root.result.binary && !root.result.identical && root.result.changes > 0

    function step(d: int): void {
        const n = root.starts.length;
        if (n === 0)
            return;
        root.current = root.current < 0 ? (d > 0 ? 0 : n - 1) : (root.current + d + n) % n;
        list.positionViewAtIndex(root.starts[root.current], ListView.Center);
    }

    function scrollBy(d: real): void {
        list.contentY = Math.max(list.originY, Math.min(list.originY + Math.max(0, list.contentHeight - list.height), list.contentY + d));
    }

    function markup(parts: var, mark: color): string {
        const esc = s => s.replace(/\t/g, "    ").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
        return "<span style='white-space:pre-wrap'>" + esc(parts[0])
            + "<span style='background-color:" + mark + "'>" + esc(parts[1]) + "</span>" + esc(parts[2]) + "</span>";
    }

    component Side: Rectangle {
        id: side
        property int number: 0
        property string content: ""
        property bool rich: false
        property color tint: "transparent"
        implicitHeight: body.implicitHeight + 4
        color: tint

        Text {
            x: 4
            y: 2
            width: 42
            horizontalAlignment: Text.AlignRight
            text: side.number > 0 ? side.number : ""
            font.family: FileManagerStyle.fontMono
            font.pixelSize: 12
            color: ClockStyle.colSubtext
        }
        Text {
            id: body
            x: 58
            y: 2
            width: side.width - 64
            textFormat: side.rich ? Text.RichText : Text.PlainText
            text: side.content
            wrapMode: Text.WrapAnywhere
            horizontalAlignment: Text.AlignLeft
            font.family: FileManagerStyle.fontMono
            font.pixelSize: 12
            color: ClockStyle.colOnSurface
        }
    }

    function shown(plain: var, parts: var): string {
        return parts ? root.markup(parts, Qt.alpha(ClockStyle.colPrimary, 0.45)) : String(plain ?? "").replace(/\t/g, "    ");
    }

    Component.onCompleted: {
        root.jobId = root.backend.request("filediff", { a: root.a, b: root.b }, {
            done: m => {
                root.result = m;
                root.busy = false;
                Qt.callLater(() => {
                    list.forceActiveFocus();
                    root.step(1);
                });
            },
            error: e => {
                root.failure = e;
                root.busy = false;
            }
        });
    }
    onClosed: if (root.busy) root.backend.cancel(root.jobId)

    RowLayout {
        Layout.fillWidth: true
        spacing: 12
        LayoutMirroring.enabled: false
        LayoutMirroring.childrenInherit: true
        Repeater {
            model: [root.a, root.b]
            StyledText {
                required property string modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                text: modelData
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: ClockStyle.colSubtext
                elide: Text.ElideMiddle
            }
        }
    }

    StyledText {
        Layout.fillWidth: true
        visible: root.note.length > 0
        text: root.note
        wrapMode: Text.WordWrap
        color: root.failure.length > 0 ? ClockStyle.colError : ClockStyle.colSubtext
        font.pixelSize: Appearance.font.pixelSize.small
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.listed
        spacing: 8
        FmChip { text: Translation.tr("Whole files"); checked: !root.changesOnly; onClicked: root.changesOnly = false }
        FmChip { text: Translation.tr("Changes only"); checked: root.changesOnly; onClicked: root.changesOnly = true }
        Item { Layout.fillWidth: true }
        StyledText {
            text: root.current < 0 ? Translation.tr("%1 changes").arg(root.starts.length)
                : Translation.tr("Change %1 of %2").arg(root.current + 1).arg(root.starts.length)
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: ClockStyle.colSubtext
        }
        FmChip { text: Translation.tr("Previous (P)"); onClicked: root.step(-1) }
        FmChip { text: Translation.tr("Next (N)"); onClicked: root.step(1) }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.max(160, root.height - 300)
        visible: root.listed
        radius: 16
        color: FileManagerStyle.colSurfaceContainer
        clip: true
        // Code reads left to right in every language
        LayoutMirroring.enabled: false
        LayoutMirroring.childrenInherit: true

        ListView {
            id: list
            anchors.fill: parent
            anchors.margins: 8
            clip: true
            model: root.rows
            reuseItems: true
            boundsBehavior: Flickable.StopAtBounds
            WheelScroll {}
            ScrollBar.vertical: StyledScrollBar {}
            focus: true

            // On the list, so the dialog's own arrows and Space (which press Close) never see these.
            // Escape and Enter go on to the dialog
            Keys.onPressed: event => {
                const k = event.key;
                if (k === Qt.Key_N || k === Qt.Key_F8)
                    root.step(1);
                else if (k === Qt.Key_P || k === Qt.Key_F7)
                    root.step(-1);
                else if (k === Qt.Key_PageDown || k === Qt.Key_Space)
                    root.scrollBy(list.height * 0.9);
                else if (k === Qt.Key_PageUp)
                    root.scrollBy(-list.height * 0.9);
                else if (k === Qt.Key_Down)
                    root.scrollBy(60);
                else if (k === Qt.Key_Up)
                    root.scrollBy(-60);
                else if (k === Qt.Key_Home)
                    list.positionViewAtBeginning();
                else if (k === Qt.Key_End)
                    list.positionViewAtEnd();
                else
                    return;
                event.accepted = true;
            }

            delegate: Item {
                id: line
                required property var modelData
                required property int index
                readonly property bool gap: modelData.t === "gap"
                readonly property bool atCurrent: root.current >= 0 && root.starts[root.current] === index
                width: list.width
                height: gap ? 28 : Math.max(left.implicitHeight, right.implicitHeight)

                StyledText {
                    anchors.centerIn: parent
                    visible: line.gap
                    text: Translation.tr("Equal lines: %1").arg(line.modelData.count ?? 0)
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: ClockStyle.colSubtext
                }

                readonly property color removed: Qt.alpha(ClockStyle.colError, 0.18)
                readonly property color added: Qt.alpha(ClockStyle.colPrimary, 0.18)
                readonly property color missing: Qt.alpha(ClockStyle.colOnSurface, 0.04)

                Side {
                    id: left
                    visible: !line.gap
                    width: (line.width - 2) / 2
                    height: line.height
                    number: line.modelData.ln ?? 0
                    content: root.shown(line.modelData.l, line.modelData.lp)
                    rich: !!line.modelData.lp
                    tint: line.modelData.t === "del" || line.modelData.t === "chg" ? line.removed : line.modelData.t === "add" ? line.missing : "transparent"
                }
                Side {
                    id: right
                    visible: !line.gap
                    x: left.width + 2
                    width: left.width
                    height: line.height
                    number: line.modelData.rn ?? 0
                    content: root.shown(line.modelData.r, line.modelData.rp)
                    rich: !!line.modelData.rp
                    tint: line.modelData.t === "add" || line.modelData.t === "chg" ? line.added : line.modelData.t === "del" ? line.missing : "transparent"
                }
                Rectangle {
                    visible: line.atCurrent
                    width: line.width
                    height: 2
                    color: ClockStyle.colPrimary
                }
            }
        }
    }

    actions: [
        FmButton { text: root.hasBack ? Translation.tr("Back") : Translation.tr("Close"); kind: "tonal"; onClicked: root.close() }
    ]
}
