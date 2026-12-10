pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.modules.common

/**
 * Slim Todo stand-in for standalone apps: watches the shell's todo.json directly
 * without booting GoogleTasksService, TickTickService, or Notifications.
 *
 * The file is shared with the shell's Todo service (the sidebar To Do list),
 * so tasks are read and written in its schema: `id`, `content`, `done`,
 * `hasDate`, `date`, `dueDate` ("yyyy-MM-dd"), `notes`, `priority`, `tags`.
 * The shell stores `date` as a UTC ISO string of local midnight, so a due day
 * is always worked out in local time, never by cutting the string.
 */
Singleton {
    id: root

    property var list: []
    property var tasksByDay: ({})
    property bool _loaded: false

    /** A date-like value as a local Date, or null. Same rules as the shell's parseLocalDate. */
    function _parseLocalDate(value) {
        if (!value)
            return null;
        if (value instanceof Date)
            return isNaN(value.getTime()) ? null : value;
        const str = String(value).trim();
        const match = str.match(/^(\d{4})-(\d{2})-(\d{2})(?:[T\s](\d{2}):(\d{2})(?::(\d{2}))?)?/);
        if (match) {
            const hours = match[4] !== undefined ? Number(match[4]) : 0;
            const minutes = match[5] !== undefined ? Number(match[5]) : 0;
            const seconds = match[6] !== undefined ? Number(match[6]) : 0;
            if (!match[4] || (hours === 0 && minutes === 0 && seconds === 0))
                return new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
            const parsed = new Date(str);
            return isNaN(parsed.getTime()) ? new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3])) : parsed;
        }
        const parsed = new Date(str);
        return isNaN(parsed.getTime()) ? null : parsed;
    }

    /** A date-like value as a local "yyyy-MM-dd" key, or "". */
    function _dateKey(dateValue) {
        const date = root._parseLocalDate(dateValue);
        return date ? Qt.formatDate(date, "yyyy-MM-dd") : "";
    }

    /** The local day a task is due, or "" for an undated task. */
    function _taskDayKey(task) {
        if (!task || task.hasDate === false)
            return "";
        return root._dateKey(task.dueDate ?? task.date);
    }

    function _rebuildIndex() {
        const map = {};
        for (let i = 0; i < root.list.length; i++) {
            const item = root.list[i];
            if (!item)
                continue;
            const entry = Object.assign({ originalIndex: i }, item);
            const key = root._taskDayKey(item);
            if (!key)
                continue;
            if (!map[key])
                map[key] = [];
            map[key].push(entry);
        }
        root.tasksByDay = map;
    }

    function _save() {
        todoFile.setText(JSON.stringify(root.list));
    }

    function _applyText(text) {
        let parsed = null;
        try {
            parsed = JSON.parse(text);
        } catch (e) {
            console.warn("[To Do] Error parsing todo file:", e);
        }
        // After a good read, an unreadable change keeps the list: saving
        // an emptied list here would wipe the shell's tasks.
        if (!Array.isArray(parsed) && root._loaded)
            return;
        root.list = Array.isArray(parsed) ? parsed : [];
        root._loaded = true;
        root._rebuildIndex();
    }

    /**
     * The singleton is created on first use, and that use can be a save
     * (Notes' "Promote to Todo"). Read the file first, or the save would
     * replace every task with the one being added.
     */
    function _ensureLoaded() {
        if (!root._loaded)
            root._applyText(todoFile.text());
    }

    function getTasksByDate(date) {
        const key = root._dateKey(date);
        return key ? (root.tasksByDay[key] ?? []) : [];
    }

    function getOverdueTasks(referenceDate = new Date()) {
        const refKey = root._dateKey(referenceDate);
        if (!refKey)
            return [];
        const out = [];
        for (let i = 0; i < root.list.length; i++) {
            const item = root.list[i];
            if (!item || item.done)
                continue;
            const key = root._taskDayKey(item);
            if (key && key < refKey)
                out.push(Object.assign({ originalIndex: i }, item));
        }
        return out;
    }

    function getUndatedTasks() {
        const out = [];
        for (let i = 0; i < root.list.length; i++) {
            const item = root.list[i];
            if (!item || item.done)
                continue;
            if (!root._taskDayKey(item))
                out.push(Object.assign({ originalIndex: i }, item));
        }
        return out;
    }

    /**
     * Adds a task. Takes a task object (as the shell's Todo.addItem does) or,
     * for older callers, a title with an optional due date and priority.
     * Returns false when there is no title.
     */
    function addItem(itemOrContent, dueDate = null, priority = 0) {
        const item = (itemOrContent && typeof itemOrContent === "object")
            ? itemOrContent
            : { content: itemOrContent, dueDate: dueDate, priority: priority };
        const text = String(item.content ?? item.title ?? "").trim();
        if (!text)
            return false;
        root._ensureLoaded();
        const due = item.hasDate === false ? null : root._parseLocalDate(item.dueDate ?? item.date);
        const task = Object.assign({}, item, {
            id: String(item.id || ("local-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 8))),
            content: text,
            done: item.done === true,
            hasDate: due !== null,
            date: due,
            dueDate: due ? Qt.formatDate(due, "yyyy-MM-dd") : null,
            notes: String(item.notes ?? ""),
            priority: Number(item.priority) || 0,
            tags: Array.isArray(item.tags) ? item.tags.map(String) : [],
            createdAt: item.createdAt ?? new Date().toISOString()
        });
        delete task.originalIndex;
        const next = Array.from(root.list);
        next.push(task);
        root.list = next;
        root._rebuildIndex();
        root._save();
        return true;
    }

    /** Index of a task given as an index, an id, or a task object; -1 if absent. */
    function _indexOf(taskOrIndex) {
        if (typeof taskOrIndex === "number")
            return Number.isInteger(taskOrIndex) && taskOrIndex >= 0 && taskOrIndex < root.list.length ? taskOrIndex : -1;
        const id = typeof taskOrIndex === "string" ? taskOrIndex : String(taskOrIndex?.id ?? "");
        if (id.length > 0) {
            const byId = root.list.findIndex(item => String(item?.id ?? "") === id);
            if (byId >= 0)
                return byId;
        }
        if (taskOrIndex && typeof taskOrIndex === "object") {
            const i = taskOrIndex.originalIndex;
            if (Number.isInteger(i) && i >= 0 && i < root.list.length
                    && String(root.list[i]?.content ?? "") === String(taskOrIndex.content ?? ""))
                return i;
            return root.list.findIndex(item => !item?.done && String(item?.content ?? "") === String(taskOrIndex.content ?? ""));
        }
        return -1;
    }

    function markDone(taskOrIndex) {
        root._ensureLoaded();
        const i = root._indexOf(taskOrIndex);
        if (i < 0)
            return false;
        const next = Array.from(root.list);
        next[i] = Object.assign({}, next[i], { done: true, completedAt: Date.now() });
        root.list = next;
        root._rebuildIndex();
        root._save();
        return true;
    }

    FileView {
        id: todoFile
        path: Qt.resolvedUrl(Directories.todoPath)
        // text() waits for the first read (see _ensureLoaded).
        blockLoading: true
        watchChanges: true
        atomicWrites: true
        onFileChanged: reload()
        onLoaded: root._applyText(todoFile.text())
        onLoadFailed: {
            if (root._loaded)
                return;
            root.list = [];
            root._rebuildIndex();
        }
    }
}
