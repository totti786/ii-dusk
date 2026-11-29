pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services

/**
 * Phones linked through ii tools. The shell owns the link and the SFTP mount, so this
 * window only asks it over IPC and watches for the answer.
 */
Item {
    id: root

    /// [{id, name, battery, dir, open, mounted, leftover, mounting, error}]
    property var phones: []
    /// The phone being mounted or unmounted, "" when none
    property string waitingFor: ""
    property bool releasing: false
    property var _target: null
    property double _deadline: 0
    property int patience: 25000

    signal opened(string path)
    signal released(var phone)
    signal problem(string text)

    function _command(args: var): var {
        return ["qs", "-c", "ii", "ipc", "call", "iiLink"].concat(args);
    }

    function refresh(): void {
        if (!action.running)
            list.running = true;
    }

    function open(phone: var): void {
        if (phone.mounted) {
            root.opened(phone.open || phone.dir);
            return;
        }
        root._ask(phone, false, "mountFiles");
    }

    function release(phone: var): void {
        root._ask(phone, true, "unmountFiles");
    }

    function _ask(phone: var, releasing: bool, call: string): void {
        if (action.running)
            return;
        // An answer already on its way describes the state before this request
        list.running = false;
        root._target = phone;
        root.releasing = releasing;
        root.waitingFor = phone.id;
        root._deadline = Date.now() + root.patience;
        action.command = root._command([call, phone.id]);
        action.running = true;
    }

    function _fail(text: string): void {
        root.waitingFor = "";
        root.problem(text);
    }

    function _apply(phones: var): void {
        if (JSON.stringify(root.phones) !== JSON.stringify(phones))
            root.phones = phones;
        if (root.waitingFor.length === 0 || action.running)
            return;
        const phone = phones.find(p => p.id === root.waitingFor);
        const late = Date.now() > root._deadline;
        if (root.releasing) {
            if (!phone || (!phone.mounted && !phone.leftover)) {
                root.waitingFor = "";
                root.released(root._target);
            } else if (late) {
                root._fail(Translation.tr("Could not unmount the phone"));
            }
        } else if (!phone) {
            root._fail(Translation.tr("The phone is not sharing its files"));
        } else if (phone.mounted) {
            root.waitingFor = "";
            root.opened(phone.open || phone.dir);
        } else if (!phone.mounting && phone.error.length > 0) {
            root._fail(phone.error === "bad_reply" ? Translation.tr("The phone is not sharing its files") : phone.error);
        } else if (late) {
            // Drops the pending request, so the next try asks the phone again
            Quickshell.execDetached(root._command(["unmountFiles", phone.id]));
            root._fail(Translation.tr("The phone did not answer"));
        }
    }

    Process {
        id: list
        command: root._command(["filesPhones"])
        stdout: StdioCollector {
            onStreamFinished: {
                let phones = [];
                try {
                    phones = JSON.parse(text).phones ?? [];
                } catch (e) {
                    // No shell running, one without the ii tools link, or an answer cut
                    // short. While waiting, the next poll tries again
                    if (root.waitingFor.length > 0)
                        return;
                }
                root._apply(phones);
            }
        }
    }

    Process {
        id: action
        onExited: Qt.callLater(root.refresh)
    }

    Timer {
        interval: 700
        repeat: true
        running: root.waitingFor.length > 0
        onTriggered: {
            if (Date.now() > root._deadline + 5000)
                root._fail(Translation.tr("The phone did not answer"));
            else
                root.refresh();
        }
    }
}
