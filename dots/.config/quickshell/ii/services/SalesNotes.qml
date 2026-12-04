pragma Singleton
pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import Quickshell
import QtQuick
import "notes/NotesDocument.js" as Doc
import "sales/SalesLogic.js" as Logic

/**
 * The sales helper's view of the shell's own notes: the same notes as the Notes app and the
 * overlay's notes widget, with new ones filed in a "Sales" notebook. Plain text only; a note
 * holding more than text can be read here but not saved over.
 */
Singleton {
    id: root

    readonly property bool ready: NotesService.ready
    readonly property var richTypes: ["image", "table", "linkPreview", "fileLink", "audio", "embed"]

    readonly property var notebook: NotesService.notebooks.find(book => book.title === "Sales" || book.title === Translation.tr("Sales")) ?? null

    function rows(query: string, everything: bool): var {
        const book = root.notebook?.id ?? "";
        return Logic.noteRows(NotesService.notes, query, everything ? null : book, note => root.preview(note));
    }

    function preview(note: var): string {
        if (note.locked)
            return "";
        const tab = (NotesService.tabsData.tabs ?? []).find(entry => entry.noteId === note.id);
        return String(tab?.content ?? note.preview ?? "");
    }

    function isRich(id: string): bool {
        const document = NotesService.documentOf(id);
        return !!document && (document.blocks ?? []).some(block => root.richTypes.includes(block.type));
    }

    /** Whether saving plain text over this note loses nothing: loaded, unlocked, text only. */
    function editable(id: string): bool {
        const note = NotesService.noteById(id);
        return !!note && !note.locked && NotesService.documentOf(id) !== null && !root.isRich(id);
    }

    /** The note called `title`, preferring one in the Sales notebook, or "". */
    function findByTitle(title: string): string {
        const wanted = title.trim().toLowerCase();
        if (!wanted)
            return "";
        const found = NotesService.notes.filter(note => String(note.title).trim().toLowerCase() === wanted);
        const book = root.notebook?.id ?? "";
        return (found.find(note => note.notebookId === book) ?? found[0])?.id ?? "";
    }

    function ensureNotebook(): var {
        if (root.notebook)
            return root.notebook;
        NotesService.ensureNotebook();
        const book = Doc.normalizeNotebook({title: Translation.tr("Sales"), icon: "storefront",
            sections: [{title: Translation.tr("General")}]});
        NotesService.commitIndex(NotesService.allNoteRecords(), Array.from(NotesService.notebooks).concat([book]));
        return book;
    }

    /** A new note with this title and text, in the Sales notebook. Returns its id, or "". */
    function create(title: string, text: string): string {
        if (!root.ready || (!title.trim() && !text.trim()))
            return "";
        const book = root.ensureNotebook();
        const id = NotesService.createNote({
            title: (title.trim() || text.trim().split("\n")[0]).slice(0, 120),
            notebookId: book.id,
            sectionId: book.sections?.[0]?.id ?? ""
        });
        if (text.length > 0)
            root.write(id, text);
        return id;
    }

    function write(id: string, text: string): void {
        NotesService.updateTabById(id, text);
        NotesService.rebuildProjection();
    }

    function rename(id: string, title: string): void {
        const note = NotesService.noteById(id);
        if (note && title.trim() && note.title !== title.trim())
            NotesService.updateMeta(id, {title: title.trim().slice(0, 120)});
    }

    function togglePin(id: string): void {
        const note = NotesService.noteById(id);
        if (note)
            NotesService.updateMeta(id, {pinned: !note.pinned});
    }

    /** To the Notes app's bin; `restore` brings the same note back. */
    function trash(id: string): bool {
        return NotesService.deleteNote(id);
    }

    function restore(id: string): void {
        NotesService.restoreNote(id);
    }
}
