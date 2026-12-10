pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services

/**
 * The state of every drive, and the way to change it.
 *
 * All of it goes through scripts/disks/diskctl.py, which talks to udisks2 (the
 * service gnome-disks uses). The list is re-read on a timer while the window is
 * shown and straight after every operation, so a stick being plugged in or a
 * mount done from a terminal shows up without a refresh button.
 */
Singleton {
    id: root

    readonly property string helper: Quickshell.shellPath("scripts/disks/diskctl.py")

    property var drives: []
    property bool loaded: false
    property bool listing: false
    property string loadError: ""
    property var fsTypes: []
    property bool encryptionAvailable: false

    // Where the page is looking.
    property string selectedDriveId: ""
    // A volume's object path, or "free:<offset>" for an unallocated stretch.
    property string selectedItem: ""
    // The window is on show: the list refreshes only then.
    property bool active: true

    // One operation at a time keeps the page honest about what it is waiting for.
    property bool busy: false
    property string busyLabel: ""
    property string lastError: ""
    property string lastNotice: ""

    readonly property var selectedDrive: root.drives.find(d => d.id === root.selectedDriveId) ?? root.drives[0] ?? null

    function itemOf(drive: var, key: string): var {
        if (!drive)
            return null;
        if (key.startsWith("free:")) {
            const offset = Number(key.slice(5));
            const gap = drive.free.find(g => g.offset === offset);
            return gap ? Object.assign({ isFree: true }, gap) : null;
        }
        const flat = [];
        for (const volume of drive.volumes) {
            flat.push(volume);
            if (volume.cleartext)
                flat.push(volume.cleartext);
        }
        return flat.find(v => v.path === key) ?? null;
    }

    readonly property var selectedVolume: {
        const drive = root.selectedDrive;
        if (!drive)
            return null;
        const found = root.itemOf(drive, root.selectedItem);
        if (found)
            return found;
        return drive.volumes[0] ?? (drive.free[0] ? Object.assign({ isFree: true }, drive.free[0]) : null);
    }

    function selectDrive(id: string): void {
        root.selectedDriveId = id;
        root.selectedItem = "";
    }

    function selectItem(key: string): void {
        root.selectedItem = key;
    }

    function refresh(): void {
        if (root.listing)
            return;
        root.listing = true;
        root.call(["list"], "", (code, data) => {
            root.listing = false;
            if (code !== 0 || !data) {
                root.loadError = data?.error ?? "";
                return;
            }
            root.loadError = "";
            root.drives = data.drives;
            root.loaded = true;
            if (!root.drives.some(d => d.id === root.selectedDriveId))
                root.selectedDriveId = root.drives[0]?.id ?? "";
        });
    }

    function loadTypes(): void {
        root.call(["types"], "", (code, data) => {
            if (code === 0 && data) {
                root.fsTypes = data.types;
                root.encryptionAvailable = data.encryption;
            }
        });
    }

    /**
     * Runs the helper and hands back the parsed JSON. `stdin` carries secrets, so a
     * passphrase never appears in a process listing.
     */
    function call(args: var, stdin: string, callback): void {
        const proc = runner.createObject(root, { args: args, input: stdin, done: callback });
        proc.running = true;
    }

    /**
     * A change to a disk: marks the page busy, reports the helper's error in plain
     * words, and re-reads the list afterwards. `callback(ok, data)` runs last.
     */
    function operate(label: string, args: var, stdin = "", callback = null): void {
        if (root.busy)
            return;
        root.busy = true;
        root.busyLabel = label;
        root.lastError = "";
        root.lastNotice = "";
        root.call(args, stdin, (code, data) => {
            root.busy = false;
            root.busyLabel = "";
            const ok = code === 0 && data && !data.error;
            if (!ok)
                root.lastError = data?.error ?? Translation.tr("The operation failed");
            root.refresh();
            settle.restart();
            if (callback)
                callback(ok, data);
        });
    }

    function mount(path: string): void {
        root.operate(Translation.tr("Mounting"), ["mount", path], "", (ok, data) => {
            if (ok)
                root.lastNotice = Translation.tr("Mounted at %1").arg(data.mountPoint);
        });
    }

    function unmount(path: string): void {
        root.operate(Translation.tr("Unmounting"), ["unmount", path]);
    }

    Timer {
        id: settle
        interval: 1200
        onTriggered: root.refresh()
    }

    Timer {
        running: root.active
        interval: 4000
        repeat: true
        onTriggered: if (!root.busy) root.refresh()
    }

    Component {
        id: runner

        Process {
            id: proc

            required property var args
            required property string input
            required property var done
            property string collected: ""
            property int code: -1
            property bool exited: false
            property bool read: false

            command: [root.helper, ...proc.args]
            stdinEnabled: proc.input.length > 0
            environment: ({ LANG: "C.UTF-8", LC_ALL: "C.UTF-8" })

            stdout: StdioCollector {
                onStreamFinished: {
                    proc.collected = this.text;
                    proc.read = true;
                    proc.finish();
                }
            }

            onStarted: {
                if (proc.input.length > 0) {
                    proc.write(proc.input + "\n");
                    proc.stdinEnabled = false;
                }
            }

            onExited: (exitCode, exitStatus) => {
                proc.code = exitCode;
                proc.exited = true;
                proc.finish();
            }

            function finish(): void {
                if (!proc.read || !proc.exited)
                    return;
                let data = null;
                try {
                    data = JSON.parse(proc.collected);
                } catch (e) {
                    data = { error: proc.collected.trim().split("\n").pop() || Translation.tr("No answer from the disk service") };
                }
                proc.done(proc.code, data);
                proc.destroy();
            }
        }
    }

    Component.onCompleted: {
        root.refresh();
        root.loadTypes();
    }
}
