pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import "../../../services/sales/SalesLogic.js" as Logic

/**
 * The sales helper: message templates that paste into the window you came from, follow-up
 * reminders and drafted replies. The keybind and IPC target live here; the panel is built
 * only while open. It never presses Send.
 *
 *   qs -c ii ipc call sales toggle|open|close|draft
 *   qs -c ii ipc call sales search <words>
 *   qs -c ii ipc call sales followUp <name>
 *   qs -c ii ipc call sales copy <words> <name>   (copies when only one template fits)
 *   qs -c ii ipc call sales notes [name]   ("" for the list)
 */
Scope {
    id: root

    property bool open: false
    property bool pasting: false
    /// What the next opening should show
    property var request: ({view: "list", query: "", name: "", id: ""})
    /// The window, selection and clipboard as they were when the panel was asked for
    property var context: ({address: "", appClass: "", selection: "", clipboard: ""})

    function show(view: string, query: string, name: string, templateId = ""): void {
        if (GlobalStates.screenLocked)
            return;
        root.request = {view: view, query: query, name: name, id: templateId};
        if (root.open) {
            loader.item?.apply(root.request);
            return;
        }
        contextProc.running = false;
        contextProc.running = true;
    }

    /// A copy asked for by voice, waiting for the templates to be read
    property var wanted: null

    function copy(query: string, name: string): void {
        if (GlobalStates.screenLocked)
            return;
        root.wanted = {query: query, name: name};
        if (SalesTemplates.loaded)
            root.copyWanted();
        else
            loadTimeout.restart();
    }

    function copyWanted(): void {
        const wanted = root.wanted;
        if (!wanted)
            return;
        root.wanted = null;
        loadTimeout.stop();
        const pick = SalesTemplates.loaded ? Logic.pickForCopy(SalesTemplates.templates, wanted.query, wanted.name) : {action: "list"};
        if (pick.action !== "copy") {
            root.show(pick.action, wanted.query, wanted.name, pick.id ?? "");
            return;
        }
        copyProc.picked = pick;
        copyProc.command = ["wl-copy", "--type", "text/plain", "--", pick.text];
        copyProc.running = false;
        copyProc.running = true;
    }

    Connections {
        target: SalesTemplates
        function onLoadedChanged() {
            root.copyWanted();
        }
    }

    Timer {
        id: loadTimeout
        interval: 3000
        onTriggered: root.copyWanted()
    }

    Process {
        id: copyProc
        property var picked: null
        onExited: code => {
            if (code !== 0) {
                root.notice(Translation.tr("Could not copy the message"), Translation.tr("The clipboard did not accept it."));
                return;
            }
            SalesTemplates.markUsed(copyProc.picked.id);
            SalesTemplates.flush();
            // The whole text, so a misheard name is seen before it is sent
            root.notice(Translation.tr("Copied: %1").arg(copyProc.picked.title), copyProc.picked.text);
        }
    }

    function toggle(): void {
        if (root.open)
            root.open = false;
        else
            root.show("list", "", "");
    }

    /// Closes at once, gives the keyboard back to the window we came from, then pastes
    function deliver(text: string, paste: bool): void {
        const address = String(root.context.address);
        const terminal = /kitty|foot|alacritty|wezterm|konsole|ghostty|terminal|xterm/i.test(String(root.context.appClass));
        const send = paste && !terminal && /^0x[0-9a-f]+$/.test(address);
        root.pasting = true;
        root.open = false;
        pasteProc.command = ["bash", "-c",
            'printf %s "$1" | wl-copy --type text/plain || exit 2\n'
            + '[ -n "$2" ] || exit 0\n'
            + 'sleep 0.25\n'
            // Once the panel is gone: the compositor may have focused whatever is under the cursor
            + 'hyprctl dispatch "hl.dsp.focus({ window = \\"address:$2\\" })" >/dev/null\n'
            + 'sleep 0.05\n'
            + '[ "$(hyprctl activewindow -j | jq -r .address)" = "$2" ] || exit 3\n'
            + 'wtype -M ctrl -k v -m ctrl || exit 4', "sales-paste", text, send ? address : ""];
        pasteProc.paste = paste;
        pasteProc.running = false;
        pasteProc.running = true;
    }

    function notice(title: string, body: string): void {
        Quickshell.execDetached(["notify-send", "-a", Translation.tr("Sales helper"), "-h", "boolean:suppress-sound:true",
            "-i", "content_paste", title, body]);
    }

    Connections {
        target: GlobalStates
        function onScreenLockedChanged() {
            if (GlobalStates.screenLocked)
                root.open = false;
        }
    }

    Process {
        id: contextProc
        command: ["bash", "-c",
            'jq -n --argjson window "$(hyprctl activewindow -j)" '
            + '--arg selection "$(timeout 1 wl-paste --primary --no-newline --type text 2>/dev/null | head -c 6000)" '
            + '--arg clipboard "$(timeout 1 wl-paste --no-newline --type text 2>/dev/null | head -c 200)" '
            + "'{address: ($window.address // \"\"), appClass: ($window.class // \"\"), selection: $selection, clipboard: $clipboard}'"]
        stdout: StdioCollector {
            id: contextOut
        }
        onExited: {
            try {
                root.context = JSON.parse(contextOut.text);
            } catch (e) {
                root.context = {address: "", appClass: "", selection: "", clipboard: ""};
            }
            root.pasting = false;
            root.open = true;
        }
    }

    Process {
        id: pasteProc
        property bool paste: true
        onExited: code => {
            if (code === 2)
                root.notice(Translation.tr("Could not copy the message"), Translation.tr("The clipboard did not accept it."));
            else if (code !== 0)
                root.notice(Translation.tr("Copied, not pasted"), Translation.tr("Press Ctrl+V where you want it."));
            else if (pasteProc.paste && pasteProc.command[pasteProc.command.length - 1] === "")
                root.notice(Translation.tr("Copied, not pasted"), Translation.tr("Terminals are left to you: press Ctrl+Shift+V."));
        }
    }

    ShellPopupLoader {
        id: loader
        wanted: root.open
        replaced: root.pasting
        fadeIn: true
        sourceComponent: SalesHelperPanel {
            context: root.context
            Component.onCompleted: apply(root.request)
            onCloseRequested: root.open = false
            onDeliverRequested: (text, paste) => root.deliver(text, paste)
        }
    }

    GlobalShortcut {
        name: "salesNotesToggle"
        description: "Opens the sales helper on its notes"
        onPressed: {
            if (root.open)
                root.open = false;
            else
                root.show("notes", "", "");
        }
    }

    GlobalShortcut {
        name: "salesHelperToggle"
        description: "Toggles the sales helper"
        onPressed: root.toggle()
    }

    IpcHandler {
        target: "sales"

        function open(): void { root.show("list", "", ""); }
        function close(): void { root.open = false; }
        function toggle(): void { root.toggle(); }
        function isOpen(): bool { return root.open; }
        function search(words: string): void { root.show("list", words, ""); }
        function followUp(name: string): void { root.show("list", "follow up", name); }
        function notes(name: string): void { root.show("notes", "", name); }
        function copy(words: string, name: string): void { root.copy(words, name); }
        function draft(): void { root.show("draft", "", ""); }
    }
}
