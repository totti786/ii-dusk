pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

import qs
import qs.services
import qs.services.ai
import qs.modules.common
import qs.modules.common.widgets
import "../../../services/sales/SalesLogic.js" as Logic

PanelWindow {
    id: panel

    property var context: ({})
    signal closeRequested
    signal deliverRequested(string text, bool paste)

    /// "list" | "fill" | "edit" | "draft" | "facts" | "notes" | "note"
    property string view: "list"
    property string query: ""
    /// A name given by voice or IPC, used for the name blank
    property string givenName: ""
    property int selected: 0
    property string templateId: ""
    property var values: ({})
    property int followDays: 0
    property var toast: null
    property string noteQuery: ""
    property int noteSelected: 0
    property bool allNotes: false
    /// The open note; "" while a new one has nothing in it yet
    property string noteId: ""
    property bool noteEditable: true
    /// What was last read or written, so a reload never replaces what is being typed
    property string savedNoteText: ""
    readonly property var noteList: panel.view === "notes" ? SalesNotes.rows(panel.noteQuery, panel.allNotes) : []
    readonly property var openedNote: NotesService.notes.find(note => note.id === panel.noteId) ?? null
    /// The customer in front of us, when something names them
    readonly property string knownName: {
        const blank = panel.blankNames.find(name => Logic.isNameBlank(name));
        if (panel.view === "fill" && blank && String(panel.values[blank] ?? "").trim())
            return String(panel.values[blank]).trim();
        if (panel.givenName)
            return panel.givenName;
        return Logic.looksLikeName(panel.context.clipboard) ? String(panel.context.clipboard).trim() : "";
    }

    readonly property var results: Logic.search(SalesTemplates.templates, panel.query)
    readonly property var current: SalesTemplates.templates.find(item => item.id === panel.templateId) ?? null
    readonly property var blankNames: panel.current ? Logic.blanks(panel.current.body) : []
    readonly property string filled: panel.current ? Logic.fill(panel.current.body, panel.values) : ""
    readonly property int unfilled: panel.current ? Logic.blanks(panel.filled).length : 0

    function apply(request: var): void {
        panel.saveNote();
        panel.givenName = request.name;
        panel.query = request.query;
        searchField.text = request.query;
        panel.selected = 0;
        const asked = SalesTemplates.byId(request.id ?? "");
        if (request.view === "fill" && asked) {
            // Rebuilds the fields even when this template is already showing
            panel.view = "list";
            panel.templateId = "";
            panel.choose(asked, true);
        } else if (request.view === "notes") {
            if (request.name)
                panel.openNoteFor(request.name);
            else
                panel.showNotes();
        } else if (request.view === "draft")
            panel.startDraft();
        else
            panel.showList();
    }

    function showList(): void {
        panel.view = "list";
        Qt.callLater(() => searchField.input.forceActiveFocus());
    }

    function startValues(body: string): var {
        const start = {};
        const copied = Logic.looksLikeName(panel.context.clipboard) ? String(panel.context.clipboard).trim() : "";
        for (const name of Logic.blanks(body))
            if (Logic.isNameBlank(name))
                start[name] = panel.givenName || copied;
        return start;
    }

    function choose(item: var, review: bool): void {
        if (!item)
            return;
        panel.templateId = item.id;
        panel.values = panel.startValues(item.body);
        panel.followDays = 0;
        if (!review && Logic.blanks(item.body).length === 0) {
            panel.finish(true);
            return;
        }
        panel.view = "fill";
        Qt.callLater(() => {
            const names = panel.blankNames;
            const first = names.findIndex(name => !String(panel.values[name] ?? ""));
            const field = blankRepeater.itemAt(Math.max(0, first));
            if (field)
                field.input.forceActiveFocus();
            else
                fillView.forceActiveFocus();
        });
    }

    function finish(paste: bool): void {
        const item = panel.current;
        if (!item)
            return;
        const text = panel.filled;
        const nameBlank = panel.blankNames.find(name => Logic.isNameBlank(name));
        const who = nameBlank ? String(panel.values[nameBlank] ?? "") : panel.givenName;
        SalesTemplates.followUp(panel.followDays, who, item.title, text);
        SalesTemplates.markUsed(item.id);
        SalesTemplates.flush();
        panel.deliverRequested(text, paste);
    }

    function edit(item: var, body: string): void {
        panel.templateId = item ? item.id : "";
        titleField.text = item ? item.title : "";
        tagsField.text = item ? item.tags : "";
        bodyArea.text = item ? item.body : body;
        panel.view = "edit";
        Qt.callLater(() => (item || !body ? titleField : bodyArea).input.forceActiveFocus());
    }

    function saveEdit(): void {
        if (!bodyArea.text.trim())
            return;
        const fields = {title: titleField.text, tags: tagsField.text, body: bodyArea.text};
        const ok = panel.templateId ? SalesTemplates.update(panel.templateId, fields) : SalesTemplates.create(fields) !== "";
        if (!ok)
            return;
        searchField.text = "";
        panel.showList();
    }

    function offerUndo(id: string, title: string, undo: var): void {
        panel.toast = {id: id, text: Translation.tr("Deleted “%1”").arg(title), icon: "delete",
            undoLabel: Translation.tr("Undo"), undoFn: () => {
                undo();
                panel.toast = null;
            }};
        toastTimer.restart();
    }

    function remove(item: var): void {
        if (!item)
            return;
        const removed = SalesTemplates.remove(item.id);
        if (removed)
            panel.offerUndo(item.id, item.title, () => SalesTemplates.restore(removed));
    }

    function showNotes(): void {
        panel.saveNote();
        panel.noteId = "";
        panel.noteSelected = 0;
        panel.view = "notes";
        Qt.callLater(() => noteSearch.input.forceActiveFocus());
    }

    function openNote(id: string, title: string): void {
        panel.saveNote();
        const note = id ? NotesService.noteById(id) : null;
        panel.noteId = note ? id : "";
        panel.noteEditable = note ? SalesNotes.editable(id) : true;
        panel.savedNoteText = note ? SalesNotes.preview(note) : "";
        noteTitle.text = note ? note.title : title;
        noteArea.text = panel.savedNoteText;
        panel.view = "note";
        Qt.callLater(() => (note || title ? noteArea : noteTitle).input.forceActiveFocus());
    }

    function openNoteFor(name: string): void {
        // The notes are read a moment after the shell first asks for them
        if (!SalesNotes.ready) {
            panel.noteQuery = name;
            noteSearch.text = name;
            panel.view = "notes";
            return;
        }
        panel.openNote(SalesNotes.findByTitle(name), name);
    }

    function saveNote(): void {
        noteSaveTimer.stop();
        if (panel.view !== "note" || !panel.noteEditable)
            return;
        if (!panel.noteId) {
            // A name alone is not a note worth keeping
            if (!noteArea.text.trim())
                return;
            panel.noteId = SalesNotes.create(noteTitle.text, noteArea.text);
            if (panel.noteId)
                panel.savedNoteText = noteArea.text;
            return;
        }
        if (noteArea.text !== panel.savedNoteText) {
            panel.savedNoteText = noteArea.text;
            SalesNotes.write(panel.noteId, noteArea.text);
        }
        SalesNotes.rename(panel.noteId, noteTitle.text);
    }

    function removeNote(id: string): void {
        const note = id ? NotesService.noteById(id) : null;
        if (!note || note.locked || !SalesNotes.trash(id))
            return;
        panel.offerUndo(id, note.title || Translation.tr("Untitled"), () => SalesNotes.restore(id));
    }

    function openInNotesApp(): void {
        panel.saveNote();
        const id = panel.noteId;
        panel.closeRequested();
        GlobalStates.openNotes(id);
    }

    /// Takes in a change made elsewhere, unless it would replace what is being typed
    function syncNote(): void {
        if (panel.view !== "note" || !panel.noteId || noteSaveTimer.running)
            return;
        const note = NotesService.noteById(panel.noteId);
        if (!note)
            return;
        const editable = SalesNotes.editable(panel.noteId);
        const content = SalesNotes.preview(note);
        if (noteArea.text === panel.savedNoteText && content !== noteArea.text) {
            const cursor = noteArea.input.cursorPosition;
            panel.savedNoteText = content;
            noteArea.text = content;
            noteArea.input.cursorPosition = Math.min(cursor, noteArea.input.length);
        }
        panel.noteEditable = editable;
    }

    function startDraft(): void {
        if (!task.running) {
            customerArea.text = String(panel.context.selection ?? "");
            noteField.text = "";
            replyArea.text = "";
        }
        panel.view = "draft";
        Qt.callLater(() => (customerArea.text ? noteField : customerArea).input.forceActiveFocus());
    }

    function generate(): void {
        if (!customerArea.text.trim() || task.running)
            return;
        replyArea.text = "";
        const note = noteField.text.trim();
        task.start(Logic.draftPrompt(SalesTemplates.templates, SalesTemplates.facts),
            "Customer's message:\n<<<\n" + customerArea.text.trim() + "\n>>>"
            + (note ? "\n\nWhat I want the reply to do: " + note : ""));
    }

    function back(): void {
        if (panel.view === "list") {
            panel.closeRequested();
            return;
        }
        if (panel.view === "note") {
            panel.showNotes();
            return;
        }
        if (panel.view === "facts")
            SalesTemplates.setFacts(factsArea.text);
        panel.showList();
    }

    Component.onDestruction: {
        panel.saveNote();
        NotesService.flush();
        if (panel.view === "facts")
            SalesTemplates.setFacts(factsArea.text);
        if (task.running)
            task.cancel();
    }

    screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell:salesHelper"
    // Kept through the fade: only unmapping hands the keys back to the window (StaleFocusRelease)
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    contentItem.LayoutMirroring.enabled: Translation.isRtl
    contentItem.LayoutMirroring.childrenInherit: true

    AiTextTask {
        id: task
        taskName: "sales-reply"
        scriptName: "sales_reply"
        thinkingLevel: "off"
        temperature: 0.4
        onChunk: replyArea.text = task.resultText
        onFinished: result => replyArea.text = result
    }

    Timer {
        id: noteSaveTimer
        interval: 600
        onTriggered: panel.saveNote()
    }

    Connections {
        target: NotesService
        function onDataChanged() {
            Qt.callLater(panel.syncNote);
        }
        function onNoteChanged() {
            Qt.callLater(panel.syncNote);
        }
    }

    Timer {
        id: toastTimer
        interval: 7000
        onTriggered: panel.toast = null
    }

    Rectangle {
        anchors.fill: parent
        color: Appearance.colors.colScrim
        MouseArea {
            anchors.fill: parent
            onClicked: panel.closeRequested()
        }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(720, parent.width - 48)
        height: Math.min(620, parent.height - 96)
        radius: Appearance.rounding.large
        color: Appearance.m3colors.m3surfaceContainer

        focus: true
        Keys.onPressed: event => {
            const ctrl = (event.modifiers & Qt.ControlModifier) !== 0;
            const enter = event.key === Qt.Key_Return || event.key === Qt.Key_Enter;
            if (event.key === Qt.Key_Escape) {
                panel.back();
            } else if (ctrl && event.key === Qt.Key_Z && panel.toast) {
                panel.toast.undoFn();
            } else if (ctrl && (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) && (panel.view === "list" || panel.view === "notes")) {
                if (panel.view === "list")
                    panel.showNotes();
                else
                    panel.showList();
            } else if (panel.view === "notes") {
                const note = panel.noteList[panel.noteSelected] ?? null;
                if (event.key === Qt.Key_Down)
                    panel.noteSelected = Math.min(panel.noteList.length - 1, panel.noteSelected + 1);
                else if (event.key === Qt.Key_Up)
                    panel.noteSelected = Math.max(0, panel.noteSelected - 1);
                else if (enter && note)
                    panel.openNote(note.id, "");
                else if (ctrl && event.key === Qt.Key_N)
                    panel.openNote("", "");
                else if (ctrl && event.key === Qt.Key_P && note)
                    SalesNotes.togglePin(note.id);
                else if (ctrl && event.key === Qt.Key_D && note)
                    panel.removeNote(note.id);
                else
                    return;
            } else if (panel.view === "note") {
                if (ctrl && (enter || event.key === Qt.Key_S))
                    panel.back();
                else if (ctrl && event.key === Qt.Key_P && panel.noteId)
                    SalesNotes.togglePin(panel.noteId);
                else
                    return;
            } else if (panel.view === "list") {
                const item = panel.results[panel.selected] ?? null;
                if (event.key === Qt.Key_Down)
                    panel.selected = Math.min(panel.results.length - 1, panel.selected + 1);
                else if (event.key === Qt.Key_Up)
                    panel.selected = Math.max(0, panel.selected - 1);
                else if (enter)
                    panel.choose(item, (event.modifiers & Qt.ShiftModifier) !== 0);
                else if (ctrl && event.key === Qt.Key_N)
                    panel.edit(null, "");
                else if (ctrl && event.key === Qt.Key_E && item)
                    panel.edit(item, "");
                else if (ctrl && event.key === Qt.Key_D)
                    panel.remove(item);
                else if (ctrl && event.key === Qt.Key_R)
                    panel.startDraft();
                else
                    return;
            } else if (panel.view === "fill") {
                if (enter)
                    panel.finish(true);
                else if (ctrl && event.key === Qt.Key_F)
                    panel.followDays = Logic.FOLLOW_UPS[(Logic.FOLLOW_UPS.indexOf(panel.followDays) + 1) % Logic.FOLLOW_UPS.length];
                else
                    return;
            } else if (panel.view === "edit") {
                if (ctrl && (enter || event.key === Qt.Key_S))
                    panel.saveEdit();
                else
                    return;
            } else if (panel.view === "draft") {
                if (ctrl && enter) {
                    if (replyArea.text && !task.running)
                        panel.deliverRequested(replyArea.text, true);
                    else
                        panel.generate();
                } else {
                    return;
                }
            } else {
                return;
            }
            event.accepted = true;
        }

        MouseArea {
            anchors.fill: parent
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 20
            spacing: 12

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Action {
                    visible: panel.view !== "list" && panel.view !== "notes"
                    glyph: Translation.isRtl ? "arrow_forward" : "arrow_back"
                    onClicked: panel.back()
                }
                Action {
                    visible: panel.view === "list" || panel.view === "notes"
                    glyph: "chat"
                    label: Translation.tr("Templates")
                    accent: panel.view === "list"
                    onClicked: panel.showList()
                }
                Action {
                    visible: panel.view === "list" || panel.view === "notes"
                    glyph: "sticky_note_2"
                    label: Translation.tr("Notes")
                    accent: panel.view === "notes"
                    tip: Translation.tr("Switch with Ctrl+Tab")
                    onClicked: panel.showNotes()
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnLayer0
                    text: panel.view === "fill" ? (panel.current?.title ?? "")
                        : panel.view === "edit" ? (panel.templateId ? Translation.tr("Edit template") : Translation.tr("New template"))
                        : panel.view === "draft" ? Translation.tr("Draft a reply")
                        : panel.view === "facts" ? Translation.tr("Product facts")
                        : panel.view === "note" ? (panel.noteId ? Translation.tr("Note") : Translation.tr("New note"))
                        : ""
                }
                Action {
                    glyph: "close"
                    onClicked: panel.closeRequested()
                }
            }

            Note {
                visible: SalesTemplates.errorText.length > 0
                color: Appearance.m3colors.m3error
                text: SalesTemplates.errorText
            }

            // ── The list ─────────────────────────────────────────────────────
            ColumnLayout {
                visible: panel.view === "list"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 12

                Field {
                    id: searchField
                    keyTarget: card
                    placeholder: Translation.tr("Search templates")
                    onTextChanged: {
                        panel.query = searchField.text;
                        panel.selected = 0;
                    }
                }

                ListView {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    model: panel.results
                    currentIndex: panel.selected
                    onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
                    delegate: Rectangle {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool active: panel.selected === row.index
                        width: ListView.view.width
                        height: 58
                        radius: Appearance.rounding.normal
                        color: row.active ? Appearance.colors.colSecondaryContainer : Appearance.m3colors.m3surfaceContainerHigh

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: panel.selected = row.index
                            onClicked: panel.choose(row.modelData, false)
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 8
                            spacing: 4
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1
                                Line {
                                    text: row.modelData.title
                                    font.weight: Font.DemiBold
                                    color: row.active ? Appearance.m3colors.m3onSecondaryContainer : Appearance.colors.colOnLayer0
                                }
                                Line {
                                    text: row.modelData.body.replace(/\n+/g, " ")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: row.active ? Appearance.m3colors.m3onSecondaryContainer : Appearance.colors.colSubtext
                                }
                            }
                            Action {
                                visible: row.active
                                glyph: "visibility"
                                tip: Translation.tr("Check before pasting (Shift+Enter)")
                                onClicked: panel.choose(row.modelData, true)
                            }
                            Action {
                                visible: row.active
                                glyph: "edit"
                                tip: Translation.tr("Edit (Ctrl+E)")
                                onClicked: panel.edit(row.modelData, "")
                            }
                            Action {
                                visible: row.active
                                glyph: "delete"
                                tip: Translation.tr("Delete (Ctrl+D)")
                                onClicked: panel.remove(row.modelData)
                            }
                        }
                    }

                    Note {
                        anchors.centerIn: parent
                        width: parent.width - 40
                        horizontalAlignment: Text.AlignHCenter
                        visible: list.count === 0 && SalesTemplates.loaded
                        text: panel.query ? Translation.tr("No template matches. Ctrl+N makes a new one.") : Translation.tr("No templates yet. Ctrl+N makes the first one.")
                    }
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    Action {
                        glyph: "add"
                        label: Translation.tr("New template")
                        accent: true
                        onClicked: panel.edit(null, "")
                    }
                    Action {
                        visible: String(panel.context.selection ?? "").trim().length > 0
                        glyph: "bookmark_add"
                        label: Translation.tr("Save selected text")
                        onClicked: panel.edit(null, String(panel.context.selection))
                    }
                    Action {
                        glyph: "auto_awesome"
                        label: Translation.tr("Draft a reply")
                        onClicked: panel.startDraft()
                    }
                    Action {
                        glyph: "info"
                        label: Translation.tr("Product facts")
                        onClicked: {
                            factsArea.text = SalesTemplates.facts;
                            panel.view = "facts";
                            Qt.callLater(() => factsArea.input.forceActiveFocus());
                        }
                    }
                }
                Note {
                    text: Translation.tr("Enter pastes · Shift+Enter checks first · Ctrl+N new · Ctrl+E edit · Ctrl+D delete")
                }
            }

            // ── Notes ────────────────────────────────────────────────────────
            ColumnLayout {
                visible: panel.view === "notes"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 12

                Field {
                    id: noteSearch
                    keyTarget: card
                    placeholder: Translation.tr("Search notes")
                    onTextChanged: {
                        panel.noteQuery = noteSearch.text;
                        panel.noteSelected = 0;
                    }
                }
                ListView {
                    id: noteView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    model: panel.noteList
                    currentIndex: panel.noteSelected
                    onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
                    delegate: Rectangle {
                        id: noteRow
                        required property var modelData
                        required property int index
                        readonly property bool active: panel.noteSelected === noteRow.index
                        width: ListView.view.width
                        height: 58
                        radius: Appearance.rounding.normal
                        color: noteRow.active ? Appearance.colors.colSecondaryContainer : Appearance.m3colors.m3surfaceContainerHigh

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: panel.noteSelected = noteRow.index
                            onClicked: panel.openNote(noteRow.modelData.id, "")
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 8
                            spacing: 4
                            MaterialSymbol {
                                visible: noteRow.modelData.pinned || noteRow.modelData.locked
                                text: noteRow.modelData.locked ? "lock" : "keep"
                                fill: 1
                                iconSize: Appearance.font.pixelSize.larger
                                color: Appearance.m3colors.m3primary
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1
                                Line {
                                    text: noteRow.modelData.title || Translation.tr("Untitled")
                                    font.weight: Font.DemiBold
                                    color: noteRow.active ? Appearance.m3colors.m3onSecondaryContainer : Appearance.colors.colOnLayer0
                                }
                                Line {
                                    visible: text.length > 0
                                    text: SalesNotes.preview(noteRow.modelData).replace(/\n+/g, " ").slice(0, 200)
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: noteRow.active ? Appearance.m3colors.m3onSecondaryContainer : Appearance.colors.colSubtext
                                }
                            }
                            Action {
                                visible: noteRow.active
                                glyph: noteRow.modelData.pinned ? "keep_off" : "keep"
                                tip: noteRow.modelData.pinned ? Translation.tr("Unpin (Ctrl+P)") : Translation.tr("Keep at the top (Ctrl+P)")
                                onClicked: SalesNotes.togglePin(noteRow.modelData.id)
                            }
                            Action {
                                visible: noteRow.active && !noteRow.modelData.locked
                                glyph: "delete"
                                tip: Translation.tr("Delete (Ctrl+D)")
                                onClicked: panel.removeNote(noteRow.modelData.id)
                            }
                        }
                    }

                    Note {
                        anchors.centerIn: parent
                        width: parent.width - 40
                        horizontalAlignment: Text.AlignHCenter
                        visible: noteView.count === 0
                        text: !SalesNotes.ready ? Translation.tr("Reading your notes…")
                            : panel.noteQuery ? Translation.tr("No note matches. Ctrl+N makes a new one.")
                            : Translation.tr("No sales notes yet. Ctrl+N makes the first one.")
                    }
                }
                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    Action {
                        glyph: "note_add"
                        label: Translation.tr("New note")
                        accent: true
                        onClicked: panel.openNote("", "")
                    }
                    Action {
                        visible: panel.knownName.length > 0
                        glyph: "person"
                        label: Translation.tr("Notes for %1").arg(panel.knownName)
                        onClicked: panel.openNoteFor(panel.knownName)
                    }
                    Action {
                        visible: String(panel.context.selection ?? "").trim().length > 0
                        glyph: "bookmark_add"
                        label: Translation.tr("Note the selected text")
                        onClicked: {
                            panel.openNote("", "");
                            noteArea.text = String(panel.context.selection);
                        }
                    }
                    Action {
                        glyph: "folder_open"
                        label: panel.allNotes ? Translation.tr("Sales notes only") : Translation.tr("Show all notes")
                        onClicked: {
                            panel.allNotes = !panel.allNotes;
                            panel.noteSelected = 0;
                        }
                    }
                }
                Note {
                    text: Translation.tr("Enter opens · Ctrl+N new · Ctrl+P pin · Ctrl+D delete · Ctrl+Tab templates")
                }
            }

            ColumnLayout {
                visible: panel.view === "note"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 10

                Field {
                    id: noteTitle
                    keyTarget: card
                    enabled: panel.noteEditable
                    placeholder: Translation.tr("Customer or title")
                    onTextChanged: if (noteTitle.input.activeFocus) noteSaveTimer.restart()
                }
                Area {
                    id: noteArea
                    keyTarget: card
                    readOnly: !panel.noteEditable
                    placeholder: Translation.tr("What to remember: what they asked for, the price you gave, the next step.")
                    onTextChanged: if (noteArea.input.activeFocus) noteSaveTimer.restart()
                }
                Note {
                    visible: !panel.noteEditable
                    text: Translation.tr("This note can't be edited here: it is locked, still loading, or holds more than text.")
                }
                RowLayout {
                    spacing: 8
                    Action {
                        glyph: "check"
                        label: Translation.tr("Done (Ctrl+S)")
                        accent: true
                        onClicked: panel.back()
                    }
                    Action {
                        visible: panel.noteId.length > 0
                        glyph: panel.openedNote?.pinned ? "keep_off" : "keep"
                        label: panel.openedNote?.pinned ? Translation.tr("Unpin") : Translation.tr("Keep at top")
                        onClicked: SalesNotes.togglePin(panel.noteId)
                    }
                    Action {
                        visible: panel.noteId.length > 0
                        glyph: "open_in_new"
                        label: Translation.tr("Open in Notes")
                        onClicked: panel.openInNotesApp()
                    }
                    Action {
                        visible: panel.noteId.length > 0 && !(panel.openedNote?.locked ?? false)
                        glyph: "delete"
                        label: Translation.tr("Delete")
                        onClicked: {
                            const id = panel.noteId;
                            noteSaveTimer.stop();
                            panel.view = "notes";
                            panel.removeNote(id);
                            panel.showNotes();
                        }
                    }
                }
            }

            // ── Filling the blanks ───────────────────────────────────────────
            ColumnLayout {
                id: fillView
                visible: panel.view === "fill"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 10

                GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: 10
                    rowSpacing: 8
                    Repeater {
                        id: blankRepeater
                        model: panel.view === "fill" ? panel.blankNames : []
                        delegate: Field {
                            required property string modelData
                            keyTarget: card
                            placeholder: modelData
                            Component.onCompleted: text = String(panel.values[modelData] ?? "")
                            onTextChanged: {
                                if (String(panel.values[modelData] ?? "") !== text)
                                    panel.values = Object.assign({}, panel.values, {[modelData]: text});
                            }
                        }
                    }
                }
                Area {
                    readOnly: true
                    text: panel.filled
                }
                Note {
                    visible: panel.unfilled > 0
                    text: Translation.tr("Empty blanks are pasted as written, in braces.")
                }
                RowLayout {
                    spacing: 6
                    Note {
                        Layout.fillWidth: false
                        text: Translation.tr("Remind me to follow up")
                    }
                    Repeater {
                        model: Logic.FOLLOW_UPS
                        delegate: Action {
                            required property int modelData
                            label: modelData === 0 ? Translation.tr("No") : modelData === 1 ? Translation.tr("Tomorrow")
                                : modelData === 7 ? Translation.tr("In a week") : Translation.tr("In %1 days").arg(modelData)
                            accent: panel.followDays === modelData
                            onClicked: panel.followDays = modelData
                        }
                    }
                }
                RowLayout {
                    spacing: 8
                    Action {
                        glyph: "content_paste"
                        label: Translation.tr("Paste (Enter)")
                        accent: true
                        onClicked: panel.finish(true)
                    }
                    Action {
                        glyph: "content_copy"
                        label: Translation.tr("Copy only")
                        onClicked: panel.finish(false)
                    }
                    Action {
                        visible: panel.knownName.length > 0
                        glyph: "sticky_note_2"
                        label: Translation.tr("Notes for %1").arg(panel.knownName)
                        onClicked: panel.openNoteFor(panel.knownName)
                    }
                }
            }

            // ── Editing ──────────────────────────────────────────────────────
            ColumnLayout {
                visible: panel.view === "edit"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 10

                Field {
                    id: titleField
                    keyTarget: card
                    placeholder: Translation.tr("Name of the template")
                }
                Area {
                    id: bodyArea
                    keyTarget: card
                    placeholder: Translation.tr("The message. Put blanks in braces: Hi {name}, the price is {price}.")
                }
                Field {
                    id: tagsField
                    keyTarget: card
                    placeholder: Translation.tr("Search words (optional)")
                }
                RowLayout {
                    spacing: 8
                    Action {
                        glyph: "check"
                        label: Translation.tr("Save (Ctrl+S)")
                        accent: true
                        enabled: bodyArea.text.trim().length > 0 && SalesTemplates.loaded
                        onClicked: panel.saveEdit()
                    }
                    Action {
                        visible: panel.templateId.length > 0
                        glyph: "delete"
                        label: Translation.tr("Delete")
                        onClicked: {
                            panel.remove(panel.current);
                            panel.showList();
                        }
                    }
                }
            }

            // ── Drafting a reply ─────────────────────────────────────────────
            ColumnLayout {
                visible: panel.view === "draft"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 10

                Area {
                    id: customerArea
                    keyTarget: card
                    Layout.preferredHeight: 120
                    Layout.fillHeight: false
                    placeholder: Translation.tr("The customer's message. Select it before opening and it appears here.")
                }
                Field {
                    id: noteField
                    keyTarget: card
                    placeholder: Translation.tr("What should the reply do? (optional)")
                }
                Area {
                    id: replyArea
                    keyTarget: card
                    placeholder: task.running ? Translation.tr("Writing…") : Translation.tr("The draft appears here. Edit it before you paste.")
                    readOnly: task.running
                }
                Note {
                    visible: task.status === "error"
                    color: Appearance.m3colors.m3error
                    text: task.errorText
                }
                Note {
                    text: Translation.tr("Drafting sends this message, your product facts and your templates to %1.").arg(task.modelName)
                }
                RowLayout {
                    spacing: 8
                    Action {
                        glyph: task.running ? "stop" : "auto_awesome"
                        label: task.running ? Translation.tr("Stop") : replyArea.text ? Translation.tr("Draft again") : Translation.tr("Draft (Ctrl+Enter)")
                        accent: !replyArea.text
                        onClicked: task.running ? task.cancel() : panel.generate()
                    }
                    Action {
                        visible: replyArea.text.length > 0 && !task.running
                        glyph: "content_paste"
                        label: Translation.tr("Paste (Ctrl+Enter)")
                        accent: true
                        onClicked: panel.deliverRequested(replyArea.text, true)
                    }
                    Action {
                        visible: replyArea.text.length > 0 && !task.running
                        glyph: "bookmark_add"
                        label: Translation.tr("Save as template")
                        onClicked: panel.edit(null, replyArea.text)
                    }
                }
            }

            // ── Product facts ────────────────────────────────────────────────
            ColumnLayout {
                visible: panel.view === "facts"
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 10

                Note {
                    text: Translation.tr("Prices, offers, requirements and links. Drafted replies use only what is written here.")
                }
                Area {
                    id: factsArea
                    keyTarget: card
                    placeholder: Translation.tr("One fact per line")
                }
                Action {
                    glyph: "check"
                    label: Translation.tr("Done")
                    accent: true
                    onClicked: panel.back()
                }
            }
        }

        M3ESnackbar {
            toast: panel.toast
        }
    }

    component Line: StyledText {
        Layout.fillWidth: true
        elide: Text.ElideRight
        maximumLineCount: 1
        LayoutMirroring.enabled: false
        horizontalAlignment: Logic.isRtl(text) ? Text.AlignRight : Text.AlignLeft
    }

    component Note: StyledText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        font.pixelSize: Appearance.font.pixelSize.smaller
        color: Appearance.colors.colSubtext
    }

    component Action: RippleButtonWithIcon {
        id: button
        property string glyph: ""
        property string label: ""
        property string tip: ""
        property bool accent: false
        materialIcon: button.glyph
        mainText: button.label
        opacity: button.enabled ? 1 : 0.4
        buttonRadius: Appearance.rounding.full
        colBackground: button.accent ? Appearance.m3colors.m3primary : button.label ? Appearance.m3colors.m3surfaceContainerHighest : "transparent"
        colBackgroundHover: button.accent ? Appearance.colors.colPrimaryHover : Appearance.colors.colLayer2Hover
        colText: button.accent ? Appearance.m3colors.m3onPrimary : Appearance.colors.colOnLayer0
        StyledToolTip {
            extraVisibleCondition: button.tip.length > 0
            text: button.tip
        }
    }

    component Field: Rectangle {
        id: field
        /// Gets keys before the text does, for the panel's shortcuts
        property Item keyTarget: null
        property alias text: fieldInput.text
        property alias input: fieldInput
        property string placeholder: ""
        Layout.fillWidth: true
        implicitHeight: 44
        radius: Appearance.rounding.normal
        color: fieldInput.activeFocus ? Appearance.m3colors.m3surfaceContainerHighest : Appearance.m3colors.m3surfaceContainerHigh

        TextInput {
            id: fieldInput
            Keys.forwardTo: field.keyTarget ? [field.keyTarget] : []
            anchors.fill: parent
            anchors.leftMargin: 14
            anchors.rightMargin: 14
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            activeFocusOnTab: true
            selectByMouse: true
            LayoutMirroring.enabled: false
            horizontalAlignment: Logic.isRtl(text || field.placeholder) ? TextInput.AlignRight : TextInput.AlignLeft
            color: Appearance.colors.colOnLayer0
            selectionColor: Appearance.m3colors.m3primary
            selectedTextColor: Appearance.m3colors.m3onPrimary
            font.family: Appearance.font.family.main
            font.pixelSize: Appearance.font.pixelSize.normal

            StyledText {
                anchors.fill: parent
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                horizontalAlignment: fieldInput.horizontalAlignment
                visible: fieldInput.text.length === 0
                color: Appearance.colors.colSubtext
                text: field.placeholder
            }
        }
    }

    component Area: Rectangle {
        id: area
        /// Gets keys before the text does, for the panel's shortcuts
        property Item keyTarget: null
        property alias text: areaInput.text
        property alias input: areaInput
        property alias readOnly: areaInput.readOnly
        property string placeholder: ""
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: Appearance.rounding.normal
        color: areaInput.activeFocus ? Appearance.m3colors.m3surfaceContainerHighest : Appearance.m3colors.m3surfaceContainerHigh

        Flickable {
            id: flick
            anchors.fill: parent
            anchors.margins: 12
            clip: true
            contentWidth: width
            contentHeight: areaInput.height
            boundsBehavior: Flickable.StopAtBounds

            TextEdit {
                id: areaInput
                Keys.forwardTo: area.keyTarget ? [area.keyTarget] : []
                width: flick.width
                height: Math.max(implicitHeight, flick.height)
                wrapMode: TextEdit.Wrap
                textFormat: TextEdit.PlainText
                activeFocusOnTab: !readOnly
                selectByMouse: true
                LayoutMirroring.enabled: false
                horizontalAlignment: Logic.isRtl(text || area.placeholder) ? TextEdit.AlignRight : TextEdit.AlignLeft
                color: Appearance.colors.colOnLayer0
                selectionColor: Appearance.m3colors.m3primary
                selectedTextColor: Appearance.m3colors.m3onPrimary
                font.family: Appearance.font.family.main
                font.pixelSize: Appearance.font.pixelSize.normal
                // Tab moves between fields instead of typing a tab
                KeyNavigation.priority: KeyNavigation.BeforeItem
                Keys.onTabPressed: nextItemInFocusChain(true)?.forceActiveFocus()
                onCursorRectangleChanged: {
                    if (cursorRectangle.y < flick.contentY)
                        flick.contentY = cursorRectangle.y;
                    else if (cursorRectangle.y + cursorRectangle.height > flick.contentY + flick.height)
                        flick.contentY = cursorRectangle.y + cursorRectangle.height - flick.height;
                }

                StyledText {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    horizontalAlignment: areaInput.horizontalAlignment
                    visible: areaInput.text.length === 0
                    color: Appearance.colors.colSubtext
                    text: area.placeholder
                }
            }
        }
    }
}
