pragma Singleton
pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.functions
import Quickshell
import Quickshell.Io
import QtQuick
import "sales/SalesLogic.js" as Logic

/**
 * The sales helper's templates and product facts, in $STATE/user/sales_templates.json.
 * This service is the file's only writer. A file it cannot parse is left untouched and
 * nothing is saved over it.
 */
Singleton {
    id: root

    property var templates: []
    property string facts: ""
    property bool loaded: false
    property string errorText: ""

    readonly property string path: FileUtils.trimFileProtocol(`${Directories.state}/user/sales_templates.json`)
    property int retries: 0

    function byId(id: string): var {
        return root.templates.find(item => item.id === id) ?? null;
    }

    /** Adds a template and returns its id, or "" when it has no text or the list is not loaded. */
    function create(draft: var): string {
        if (!root.loaded || !String(draft?.body ?? "").trim())
            return "";
        const item = Logic.normalizeTemplate(Object.assign({}, draft, {id: ""}), Date.now());
        root.templates = [item].concat(root.templates);
        root.saveSoon();
        return item.id;
    }

    function update(id: string, fields: var): bool {
        const old = root.byId(id);
        if (!root.loaded || !old || (fields?.body !== undefined && !String(fields.body).trim()))
            return false;
        const next = Logic.normalizeTemplate(Object.assign({}, old, fields, {id: id}), Date.now());
        root.templates = root.templates.map(item => item.id === id ? next : item);
        root.saveSoon();
        return true;
    }

    /** Removes a template and returns what is needed to put it back. */
    function remove(id: string): var {
        const index = root.templates.findIndex(item => item.id === id);
        if (!root.loaded || index < 0)
            return null;
        const item = root.templates[index];
        root.templates = root.templates.filter(entry => entry.id !== id);
        root.saveSoon();
        return {item: item, index: index};
    }

    function restore(removed: var): void {
        if (!root.loaded || !removed || root.byId(removed.item.id))
            return;
        const next = root.templates.slice();
        next.splice(Math.min(removed.index, next.length), 0, removed.item);
        root.templates = next;
        root.saveSoon();
    }

    function markUsed(id: string): void {
        const old = root.byId(id);
        if (old)
            root.update(id, {uses: old.uses + 1, lastUsed: Date.now()});
    }

    function setFacts(text: string): void {
        if (!root.loaded || text === root.facts)
            return;
        root.facts = text;
        root.saveSoon();
    }

    /** A reminder at ten in the morning, `days` from today. */
    function followUp(days: int, who: string, about: string, message: string): void {
        if (days <= 0)
            return;
        const title = who.trim()
            ? Translation.tr("Follow up with %1").arg(who.trim())
            : Translation.tr("Follow up: %1").arg(about);
        RemindersService.create({title: title, notes: message, schedule: Logic.followUpSchedule(days, Date.now())});
        Quickshell.execDetached(["notify-send", "-a", Translation.tr("Sales helper"), "-h", "boolean:suppress-sound:true",
            "-i", "event_upcoming", title, days === 1 ? Translation.tr("Tomorrow at 10:00") : Translation.tr("In %1 days at 10:00").arg(days)]);
    }

    function saveSoon(): void {
        saveTimer.restart();
    }

    function flush(): void {
        if (!saveTimer.running)
            return;
        saveTimer.stop();
        storeFile.setText(JSON.stringify({version: Logic.VERSION, templates: root.templates, facts: root.facts}, null, 1));
    }

    Component.onDestruction: root.flush()

    Timer {
        id: saveTimer
        interval: 250
        onTriggered: storeFile.setText(JSON.stringify({version: Logic.VERSION, templates: root.templates, facts: root.facts}, null, 1))
    }

    Timer {
        id: retryTimer
        interval: 300
        onTriggered: storeFile.reload()
    }

    FileView {
        id: storeFile
        path: root.path
        atomicWrites: true
        onLoaded: {
            let parsed = null;
            try {
                parsed = JSON.parse(storeFile.text());
                if (!parsed || !Array.isArray(parsed.templates))
                    throw new Error("no template list");
            } catch (error) {
                console.warn("[Sales] Unreadable templates file, keeping it untouched:", error);
                root.errorText = Translation.tr("Your templates file can't be read, so nothing will be changed: %1").arg(root.path);
                return;
            }
            const store = Logic.normalizeStore(parsed, Date.now());
            root.templates = store.templates;
            root.facts = store.facts;
            root.errorText = "";
            root.loaded = true;
        }
        onLoadFailed: error => {
            if (error !== FileViewError.FileNotFound) {
                root.errorText = Translation.tr("Your templates file can't be read, so nothing will be changed: %1").arg(root.path);
                return;
            }
            // Transiently missing during a hot reload: look again before starting over.
            if (root.retries < 2) {
                root.retries++;
                retryTimer.restart();
                return;
            }
            root.templates = Logic.defaults(Date.now());
            root.loaded = true;
            root.saveSoon();
        }
    }
}
