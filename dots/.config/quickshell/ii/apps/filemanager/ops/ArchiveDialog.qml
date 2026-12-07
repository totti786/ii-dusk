pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.clock.components
import qs.modules.ii.fileManager
import ".."

/// What is inside an archive: walk its folders, open one file, or take some of it out.
FmDialog {
    id: root

    property string path: ""
    /// Where "Extract" puts things
    property string dest: ""

    signal extractedTo(string folder)
    signal openRequested(string file)
    signal extractAllRequested()

    property var entries: []
    property string folder: ""
    property var picked: ({})
    property bool busy: true
    property string failure: ""
    property string note: ""
    property bool needsPassword: false
    property bool encrypted: false

    readonly property string helper: Quickshell.shellPath("scripts/filemanager/archive_helper.py")
    readonly property string cache: `${Quickshell.env("HOME")}/.cache/ii-archive`
    readonly property int pickedCount: Object.keys(root.picked).length

    /// The current folder's own entries, folders first
    readonly property var rows: {
        const prefix = root.folder.length > 0 ? root.folder + "/" : "";
        return root.entries.filter(e => e.path.startsWith(prefix) && e.path.indexOf("/", prefix.length) === -1)
            .sort((a, b) => (b.dir - a.dir) || a.path.localeCompare(b.path));
    }

    title: root.path.slice(root.path.lastIndexOf("/") + 1)
    cardWidth: 720

    function nameOf(p: string): string {
        return p.slice(p.lastIndexOf("/") + 1);
    }

    function sizeText(bytes: real): string {
        const units = ["B", "KB", "MB", "GB"];
        let n = bytes, i = 0;
        while (n >= 1024 && i < units.length - 1) {
            n /= 1024;
            i++;
        }
        return `${i > 0 ? n.toFixed(1) : n} ${units[i]}`;
    }

    function enter(p: string): void {
        root.folder = p;
        root.picked = ({});
    }

    function toggle(p: string): void {
        const next = Object.assign({}, root.picked);
        if (next[p])
            delete next[p];
        else
            next[p] = true;
        root.picked = next;
    }

    function run(args: var, done: var): void {
        if (job.running)
            return;
        root.busy = true;
        root.failure = "";
        job.done = done;
        // system python: the shell's 3.12 one cannot read .tar.zst
        job.command = ["/usr/bin/python3", "-I", root.helper].concat(args);
        job.running = true;
    }

    function load(): void {
        root.run(["list", root.path], result => {
            root.entries = result.entries;
            root.encrypted = result.encrypted;
            root.needsPassword = result.encrypted && passwordField.text.length === 0;
            root.note = result.truncated ? Translation.tr("Only the first 20000 items are shown.") : "";
        });
    }

    function openFile(p: string): void {
        // a folder of its own per archive and member, so same names never collide
        const into = `${root.cache}/${Qt.md5(root.path + "\n" + p)}`;
        root.run(["extract", root.path, into, p], result => root.openRequested(result.made[0]));
    }

    function extractPicked(): void {
        const chosen = Object.keys(root.picked);
        root.run(["extract", root.path, root.dest].concat(chosen), result => {
            root.picked = ({});
            root.note = Translation.tr("Extracted %1 items.").arg(result.made.length);
            root.extractedTo(root.dest);
        });
    }

    Process {
        id: job
        property var done: null
        stdinEnabled: true
        onStarted: {
            write(passwordField.text + "\n");
            stdinEnabled = false;
        }
        onExited: stdinEnabled = true
        stdout: StdioCollector {
            onStreamFinished: {
                root.busy = false;
                let result;
                try {
                    result = JSON.parse(this.text);
                } catch (error) {
                    root.failure = Translation.tr("This archive can't be read.");
                    return;
                }
                if (!result.ok) {
                    root.failure = result.error;
                    root.needsPassword = result.password;
                    return;
                }
                job.done(result);
            }
        }
    }

    Component.onCompleted: root.load()

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        ClockButton {
            visible: root.folder.length > 0
            label: Translation.tr("Up")
            onClicked: root.enter(root.folder.slice(0, Math.max(0, root.folder.lastIndexOf("/"))))
        }
        StyledText {
            Layout.fillWidth: true
            text: "/" + root.folder
            color: ClockStyle.colOnSurfaceVariant
            elide: Text.ElideMiddle
        }
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.needsPassword
        spacing: 8

        ToolbarTextField {
            id: passwordField
            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: Translation.tr("Password")
            onAccepted: root.load()
        }
    }

    StyledText {
        Layout.fillWidth: true
        visible: text.length > 0
        text: root.failure || (root.busy ? Translation.tr("Working…") : root.note)
        color: root.failure.length > 0 ? ClockStyle.colError : ClockStyle.colOnSurfaceVariant
        wrapMode: Text.WordWrap
    }

    ListView {
        id: list
        Layout.fillWidth: true
        Layout.preferredHeight: 420
        Layout.fillHeight: true
        clip: true
        model: root.rows
        spacing: 2

        delegate: Rectangle {
            id: row
            required property var modelData
            readonly property bool chosen: !!root.picked[modelData.path]
            width: list.width
            height: 40
            radius: Appearance.rounding.small
            color: chosen ? Appearance.colors.colSecondaryContainer
                : area.containsMouse ? Appearance.colors.colLayer2Hover : "transparent"

            // Click: enter a folder or open a file. The box on the left picks it.
            MouseArea {
                id: area
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: row.modelData.dir ? root.enter(row.modelData.path) : root.openFile(row.modelData.path)
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 12
                spacing: 10

                MaterialSymbol {
                    text: row.chosen ? "check_box" : "check_box_outline_blank"
                    iconSize: 20
                    color: row.chosen ? Appearance.colors.colPrimary : ClockStyle.colOnSurfaceVariant
                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -8
                        onClicked: root.toggle(row.modelData.path)
                    }
                }
                MaterialSymbol {
                    text: row.modelData.dir ? "folder" : "draft"
                    iconSize: 20
                    color: Appearance.colors.colPrimary
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.nameOf(row.modelData.path)
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                }
                StyledText {
                    visible: !row.modelData.dir
                    text: root.sizeText(row.modelData.size)
                    color: ClockStyle.colOnSurfaceVariant
                    font.pixelSize: Appearance.font.pixelSize.small
                }
            }
        }
    }

    actions: [
        ClockButton {
            label: Translation.tr("Close")
            variant: "text"
            onClicked: root.close()
        },
        ClockButton {
            label: Translation.tr("Extract all")
            onClicked: root.extractAllRequested()
        },
        ClockButton {
            visible: root.pickedCount > 0
            label: Translation.tr("Extract %1 selected").arg(root.pickedCount)
            variant: "filled"
            onClicked: root.extractPicked()
        }
    ]
}
