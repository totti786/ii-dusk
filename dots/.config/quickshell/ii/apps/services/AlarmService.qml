pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import qs.modules.common

/**
 * Standalone AlarmService bridge: reads live alarms/missed state from Persistent
 * (states.json) and forwards all mutations to the running shell via IPC.
 */
Singleton {
    id: root

    readonly property var alarms: Array.from(Persistent.states?.alarms ?? [])
    readonly property var missedAlarms: Array.from(Persistent.states?.alarmState?.missed ?? [])
    property int ringingAlarmIndex: -1
    property var wakeScheduledFor: null
    property bool mismatch: false

    function _call(method, args) {
        Quickshell.execDetached([
            "qs", "-c", "ii", "ipc", "call", "alarmService", "callJson",
            JSON.stringify({ m: String(method), a: args ?? [] })
        ]);
        Persistent.scheduleReload();
    }

    // ── When ────────────────────────────────────────────────────────────
    // The same rules as the shell's own AlarmService (services/AlarmService.qml): a dated
    // alarm rings on its date, a repeating one on its days, and a skipped day is passed over.
    function alarmDateAt(alarm, day) {
        const parts = String(alarm?.time ?? "00:00").split(":");
        return new Date(day.getFullYear(), day.getMonth(), day.getDate(), parseInt(parts[0]) || 0, parseInt(parts[1]) || 0, 0);
    }

    function nextOccurrence(alarm, from) {
        if (!alarm || !alarm.enabled)
            return null;
        const now = from instanceof Date ? from : new Date();
        const dated = String(alarm.date ?? "");
        if (dated.length > 0) {
            const parts = dated.split("-").map(Number);
            const at = root.alarmDateAt(alarm, new Date(parts[0], parts[1] - 1, parts[2]));
            return at.getTime() > now.getTime() ? at : null;
        }
        const repeats = (alarm.days ?? []).includes(true);
        const skip = String(alarm.skipDate ?? "");
        for (let i = 0; i <= 14; i++) {
            const day = new Date(now.getFullYear(), now.getMonth(), now.getDate() + i);
            const at = root.alarmDateAt(alarm, day);
            if (at.getTime() <= now.getTime())
                continue;
            if (repeats && !alarm.days[day.getDay()])
                continue;
            if (Qt.formatDate(day, "yyyy-MM-dd") === skip)
                continue;
            return at;
        }
        return null;
    }

    function nextAlarm(from) {
        let best = null;
        for (let i = 0; i < root.alarms.length; i++) {
            const at = root.nextOccurrence(root.alarms[i], from);
            if (at && (!best || at.getTime() < best.at.getTime()))
                best = { index: i, alarm: root.alarms[i], at: at };
        }
        return best;
    }

    readonly property var nextAt: {
        const upcoming = root.nextAlarm(new Date());
        return upcoming ? upcoming.at : null;
    }

    function isSkipped(alarm) {
        return String(alarm?.skipDate ?? "").length > 0;
    }

    /** "In 7h 12m" style countdown to the alarm's next ring, or "" when it is off. */
    function untilText(alarm, from) {
        const now = from instanceof Date ? from : new Date();
        const next = root.nextOccurrence(alarm, now);
        if (!next)
            return "";
        const minutes = Math.max(1, Math.ceil((next.getTime() - now.getTime()) / 60000));
        const d = Math.floor(minutes / 1440);
        const h = Math.floor((minutes % 1440) / 60);
        const m = minutes % 60;
        let parts = [];
        if (d > 0) parts.push(d + Translation.tr("d"));
        if (h > 0) parts.push(h + Translation.tr("h"));
        if (m > 0 && d === 0) parts.push(m + Translation.tr("m"));
        return Translation.tr("In %1").arg(parts.join(" "));
    }

    function alarmIndexForEvent(event) {
        const uid = String(event?.uid ?? "");
        const start = event?.startDate ? Qt.formatDate(event.startDate, "yyyy-MM-dd") : "";
        if (uid.length === 0)
            return -1;
        return root.alarms.findIndex(alarm => String(alarm.eventUid ?? "") === uid
            && String(alarm.date ?? "").length > 0 && String(alarm.date) <= start);
    }

    function hasAlarmForEvent(event) {
        const index = root.alarmIndexForEvent(event);
        return index >= 0 && Boolean(root.alarms[index]?.enabled);
    }

    function addAlarm(time, label, days, date = "") {
        _call("addAlarm", [time, label, days, date]);
        return true;
    }
    function editAlarm(index, time, label, days) { _call("editAlarm", [index, time, label, days]); }
    function updateAlarm(index, patch) { _call("updateAlarm", [index, patch]); }
    function deleteAlarm(index) { _call("deleteAlarm", [index]); }
    function toggleAlarm(index) { _call("toggleAlarm", [index]); }
    function duplicateAlarm(index) { _call("duplicateAlarm", [index]); }
    function skipNext(index) { _call("skipNext", [index]); }
    function unskip(index) { _call("unskip", [index]); }
    function dismissMissed(index) { _call("dismissMissed", [index]); }
    function addAlarmForEvent(event, leadMinutes) {
        if (!event) return false;
        _call("addAlarmForEvent", [event, leadMinutes]);
        return true;
    }
    function removeAlarmForEvent(event) {
        const idx = root.alarmIndexForEvent(event);
        if (idx >= 0) _call("deleteAlarm", [idx]);
        return idx >= 0;
    }
    function setAlarmForTask(task, time, date) { _call("setAlarmForTask", [task, time, date ?? ""]); return true; }
}
