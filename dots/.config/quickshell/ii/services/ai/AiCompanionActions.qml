pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.UPower
import qs
import qs.services
import qs.modules.common

/**
 * What the voice orb knows about the desktop, and the few things it may do without
 * asking Codex.
 *
 *   snapshot()      a short text block describing the computer right now; it goes in
 *                   front of every spoken turn so "what's playing" or "how much battery"
 *                   needs no tool call.
 *   run(verb, args) one action from a closed table. Arguments are validated and clamped
 *                   here; nothing is ever passed to a shell. Returns {ok, note}.
 *
 * Deliberately absent: typing, files and shell commands. A window title or track name is
 * attacker-controlled text and the model reads it, so almost everything here is something the
 * user can undo with one more sentence. The exceptions (lock, suspend, reboot, shutdown, close)
 * are refused unless `run()` is told the user confirmed out loud; only the voice agent, after a
 * fresh plain "yes", ever says so, and the model's own markers never do.
 */
QtObject {
    id: root

    readonly property var settings: Config.options.ai.voice

    // ── Context ──────────────────────────────────────────────────────────────────
    function two(n) { return (n < 10 ? "0" : "") + n; }
    function clip(text, limit) {
        const value = String(text ?? "").replace(/[\r\n\t]+/g, " ").replace(/\s+/g, " ").trim();
        return value.length > limit ? value.slice(0, limit - 1) + "…" : value;
    }
    function nextAlarmText() {
        const now = new Date();
        const nowMinutes = now.getHours() * 60 + now.getMinutes();
        let best = null, bestWait = 1e9;
        for (const alarm of Array.from(AlarmService.alarms ?? [])) {
            if (!alarm || alarm.enabled === false || !String(alarm.time).match(/^\d{1,2}:\d{2}$/)) continue;
            const parts = String(alarm.time).split(":");
            let wait = Number(parts[0]) * 60 + Number(parts[1]) - nowMinutes;
            if (wait <= 0) wait += 1440;
            if (wait < bestWait) { bestWait = wait; best = alarm; }
        }
        return best ? root.clip(best.time + (best.label ? " " + best.label : ""), 50) : "";
    }
    /** The last few actions that ran, newest last: {text, at}. Kept in memory only. */
    property var recent: []

    function focusedWindowId(): string {
        return String(ToplevelManager.activeToplevel?.HyprlandToplevel?.address ?? "");
    }

    // The automatically attached context the cloud quick model receives, besides the coding sessions'
    // names and states that voice_agent.py adds when a sentence is about them (and reports as shared).
    // Local rules can still answer from the richer desktop snapshot below.
    function contextForModel(text): string {
        const facts = [];
        const question = String(text);
        const sink = Audio.sink?.audio;
        if (/\b(volume|mute|unmute|louder|quieter|softer)\b/i.test(question) && sink)
            facts.push("volume: " + Math.round(sink.volume * 100) + "%" + (sink.muted ? " (muted)" : ""));
        if (/\b(battery|charging|charge)\b/i.test(question) && Battery.available)
            facts.push("battery: " + Math.round(Battery.percentage * 100) + "%" + (Battery.isCharging ? " (charging)" : ""));
        const media = root.mediatorResult;
        if (media && Date.now() - media.at < 5 * 60 * 1000
                && /\b(play\w*|watch\w*|stream\w*|download\w*|episode|movie|show|mediator|work\w*|why|again|retry|try)\b/i.test(question))
            facts.push("mediator: " + media.note);
        return facts.join("\n");
    }

    function snapshot() {
        const now = new Date();
        const lines = [];
        lines.push("time: " + now.toLocaleDateString(Qt.locale("en_US"), "ddd d MMM yyyy") + ", " + root.two(now.getHours()) + ":" + root.two(now.getMinutes()));
        const win = ToplevelManager.activeToplevel;
        const workspace = Hyprland.focusedWorkspace?.id;
        if (win && (win.appId || win.title))
            lines.push("focused: " + root.clip(win.appId, 40) + " — \"" + root.clip(win.title, 90) + "\"" + (workspace ? " (workspace " + workspace + ")" : ""));
        else if (workspace) lines.push("workspace: " + workspace);
        const player = MprisController.activePlayer;
        if (player && (player.trackTitle || player.trackArtist))
            lines.push("playing: " + root.clip(player.trackTitle, 70) + (player.trackArtist ? " — " + root.clip(player.trackArtist, 50) : "")
                + " (" + (MprisController.isPlaying ? "playing" : "paused") + ")");
        else lines.push("playing: nothing");
        const sink = Audio.sink?.audio;
        if (sink) lines.push("volume: " + Math.round(sink.volume * 100) + "%" + (sink.muted ? " (muted)" : ""));
        if (Battery.available)
            lines.push("battery: " + Math.round(Battery.percentage * 100) + "% " + (Battery.isCharging ? "charging" : "discharging"));
        if (Notifications.unread > 0) lines.push("unread notifications: " + Notifications.unread);
        const alarm = root.nextAlarmText();
        if (alarm.length > 0) lines.push("next alarm: " + alarm);
        const reminder = RemindersService.upcoming?.reminder;
        if (reminder?.title) lines.push("reminder soon: " + root.clip(reminder.title, 60));
        const timers = Array.from(TimerService.countdowns ?? []).filter(item => item && !item.paused).slice(0, 2);
        if (timers.length > 0)
            lines.push("timers: " + timers.map(item => {
                const left = Math.max(0, TimerService.countdownSecondsLeft(item));
                return root.clip(item.label, 30) + " " + Math.floor(left / 60) + "m" + root.two(Math.floor(left % 60)) + "s left";
            }).join(", "));
        const open = Array.from(Todo.list ?? []).filter(task => task && task.done !== true);
        if (open.length > 0)
            lines.push("open tasks (" + open.length + "): " + open.slice(0, 3).map(task => root.clip(task.content ?? task.title, 40)).join("; "));
        const glance = Ai.runningIntegration.glance();
        if (glance.length > 0) lines.push(glance);
        const running = Ai.runningIntegration.brief();
        if (running.length > 0) lines.push(running);
        // The shell's own apps and the phone, so "what am I reading" or "is my phone
        // charging" is answered without a tool call.
        const apps = AiCompanionApps.context();
        if (apps.length > 0) lines.push(apps);
        const finished = AiCompanionApps.recentNote();
        if (finished.length > 0) lines.push("just did: " + finished);
        // What the shell just did on request, so "turn it back up" has something to refer to even when an
        // instant command handled the turn and no model saw it.
        const lately = root.recent.filter(item => Date.now() - item.at < 10 * 60 * 1000);
        if (lately.length > 0)
            lines.push("recent actions: " + lately.map(item => item.text + " (" + Math.max(1, Math.round((Date.now() - item.at) / 60000)) + " min ago)").join("; "));
        lines.push(root.pipelineLine());
        return lines.join("\n");
    }

    // What the orb is made of, so it can answer questions about itself instead of guessing.
    function pipelineLine() {
        const voice = Config.options.ai.voice;
        const stt = String(voice.sttModel ?? "auto") + ((voice.language ?? "en") === "en" ? ".en, English only" : "");
        const ears = (voice.vad ?? true) ? "a Silero voice-activity model hears when the user stops talking" : "a loudness threshold hears when the user stops talking";
        const task = String(voice.escalationModel ?? "").length > 0 ? String(voice.escalationModel) : "the sidebar chat model";
        return "your pipeline: ears = " + ears + ", then whisper.cpp (" + (stt === "auto" ? "best installed model" : stt + " model")
            + ") transcribes it on this computer; you = Claude " + String(voice.fastModel ?? "haiku") + " for quick answers and instant commands, "
            + task + " for desktop tasks; voice = the shell speech service (local Kokoro at " + Number(TextToSpeech.options.speed ?? 1.25).toFixed(2) + "x for English, local Phonon for Arabic, a cloud voice only for other scripts and only if allowed)";
    }

    // ── Helpers that answer after the turn has ───────────────────────────────────
    // The session helper says whether it worked; a refusal ("it is showing a permission prompt") is
    // passed on to whoever asked instead of being lost.
    property Component sessionRunner: Component {
        Process {
            id: runner
            property var asker: null
            stdout: StdioCollector {
                onStreamFinished: {
                    let outcome = null;
                    try { outcome = JSON.parse(text); } catch (e) {}
                    if (!outcome || outcome.ok !== true)
                        root.mediatorReported(root.clip(outcome?.error ?? "The coding session command failed.", 220), runner.asker, false);
                }
            }
            onExited: Qt.callLater(() => runner.destroy())
        }
    }
    function sessionCommand(args): void {
        root.sessionRunner.createObject(root, {
            asker: root.actionAsker,
            command: ["python3", Quickshell.shellPath("scripts/ai/agent_sessions.py")].concat(args),
            running: true
        });
    }

    // ── Undo ─────────────────────────────────────────────────────────────────────
    // What "undo that" puts back: {revert, verb, at}, newest last. Only changes with an exact way back.
    property var undoStack: []
    function pushUndo(verb, revert): void {
        const last = root.undoStack[root.undoStack.length - 1];
        // "Louder, louder" in one sentence is one change: keep the oldest way back.
        if (last && last.verb === verb && Date.now() - last.at < 800) return;
        root.undoStack = root.undoStack.concat([{verb: verb, revert: revert, at: Date.now()}]).slice(-6);
    }
    function inverseOf(verb, args): var {
        if (verb === "volume") {
            const sink = Audio.sink?.audio;
            if (!sink) return null;
            const level = sink.volume, muted = sink.muted;
            return () => { sink.volume = level; sink.muted = muted; return root.ok("Volume back to " + Math.round(level * 100) + "%" + (muted ? ", muted" : "")); };
        }
        if (verb === "brightness") {
            const monitor = Brightness.getTargetMonitor();
            if (!monitor) return null;
            const level = monitor.brightness;
            return () => { monitor.setBrightness(level); return root.ok("Brightness back to " + Math.round(level * 100) + "%"); };
        }
        if (verb === "theme") {
            const dark = Appearance.m3colors.darkmode;
            if ((args[0] === "dark") === dark) return null;
            return () => root.table.theme([dark ? "dark" : "light"]);
        }
        if (verb === "toggle") {
            const what = String(args[0] ?? "");
            const on = root.toggleState(what);
            if (on === null) return null;
            return () => root.table.toggle([what, on ? "on" : "off"]);
        }
        if (verb === "power") {
            const profile = PowerProfiles.profile;
            return () => { PowerProfiles.profile = profile; return root.ok("Power profile restored"); };
        }
        if (verb === "wallpaper" && args[0] === "random") {
            const path = String(Wallpapers.effectiveWallpaperPath);
            return () => { Wallpapers.apply(path, Appearance.m3colors.darkmode); return root.ok("Previous wallpaper restored"); };
        }
        return null;
    }
    function toggleState(what): var {
        switch (what) {
        case "wifi": return Network.wifiEnabled;
        case "bluetooth": return BluetoothStatus.enabled;
        case "nightlight": return Hyprsunset.temperatureActive;
        case "dnd": return Notifications.effectiveSilent;
        case "awake": return Idle.inhibit;
        case "mic": return Audio.source?.audio ? !Audio.source.audio.muted : null;
        }
        const entry = root.quickToggles[what];
        if (!entry) return null;
        const model = QuickToggleRegistry.getModel(entry.id);
        return model?.available ? model.toggled : null;
    }

    // The shell's own quick toggles, by the word the rules use. `ownWords` ones reach other devices or
    // the network, so only the user's own sentence may flip them, never a model's marker.
    readonly property var quickToggles: ({
        reducemotion: {id: "reduceMotion", name: "Reduce motion"},
        systemsounds: {id: "systemSounds", name: "System sounds"},
        autodnd: {id: "autoDnd", name: "Auto do not disturb"},
        osk: {id: "onScreenKeyboard", name: "On-screen keyboard"},
        screenfilter: {id: "screenShader", name: "Screen filter"},
        antiflashbang: {id: "antiFlashbang", name: "Anti-flashbang"},
        easyeffects: {id: "easyEffects", name: "Audio effects"},
        vpn: {id: "vpn", name: "VPN", ownWords: true},
        tailscale: {id: "tailscale", name: "Tailscale", ownWords: true},
        quickshare: {id: "quickShare", name: "Quick Share", ownWords: true},
        localsend: {id: "localSend", name: "LocalSend", ownWords: true},
        phonewebcam: {id: "phoneCamera", name: "Phone webcam", ownWords: true},
        phonemic: {id: "phoneMic", name: "Phone mic", ownWords: true}
    })
    function flipQuick(entry, state, asker, retried): var {
        const model = QuickToggleRegistry.getModel(entry.id);
        if (!model || !model.available) {
            // A toggle nobody has shown yet is still finding out whether it can work.
            if (model && !retried) {
                root.after(900, () => {
                    const result = root.flipQuick(entry, state, asker, true);
                    root.mediatorReported(result.note, asker, result.ok);
                });
                return root.ok("Checking " + entry.name);
            }
            return root.no(entry.name + " is not available");
        }
        const want = state === "toggle" ? !model.toggled : state === "on";
        if (want !== model.toggled) model.mainAction();
        return root.ok(entry.name + (want ? " on" : " off"));
    }
    property Component delayed: Component {
        Timer {
            id: delay
            property var task: null
            running: true
            onTriggered: { const task = delay.task; Qt.callLater(() => delay.destroy()); if (task) task(); }
        }
    }
    function after(ms, task): void { root.delayed.createObject(root, {interval: ms, task: task}); }

    // ── Settings ─────────────────────────────────────────────────────────────────
    // The index is large and only loaded when something needs it, so the first request may have to wait.
    function withSettings(asker, task, tries): var {
        if (Ai.settingsIntegration.ready) return task();
        Ai.settingsIntegration.ensureIndex();
        if (tries >= 20) return root.no("The settings index is still loading. Ask again in a moment.");
        root.after(400, () => {
            const result = root.withSettings(asker, task, tries + 1);
            if (result) root.mediatorReported(result.note, asker, result.ok);
        });
        return tries === 0 ? root.ok("One moment") : null;
    }
    function settingText(value, inverted): string {
        if (typeof value === "boolean") return (inverted ? !value : value) ? "on" : "off";
        return String(value);
    }
    function writeSetting(key, value, label, inverted): var {
        const result = Ai.opencodeSettingsSet([{key: key, value: value}]);
        if (result.applied.length === 0)
            return root.no(label + ": " + String(result.skipped[0]?.reason ?? "not changed"));
        const previous = result.applied[0].previous;
        if (previous !== null && previous !== value)
            root.pushUndo("setting", () => {
                const back = Ai.opencodeSettingsSet([{key: key, value: previous}]);
                return back.applied.length > 0 ? root.ok(label + " back to " + root.settingText(previous, inverted))
                    : root.no("Could not restore " + label);
            });
        return root.ok(label + ": " + root.settingText(value, inverted)
            + (previous === null || previous === value ? "" : " (was " + root.settingText(previous, inverted) + ")"));
    }

    // ── Actions ──────────────────────────────────────────────────────────────────
    function ok(note) { return {ok: true, note: note}; }
    function no(note) { return {ok: false, note: note}; }
    function number(text, low, high) {
        const value = Number(String(text ?? "").replace("%", ""));
        return Number.isFinite(value) ? Math.max(low, Math.min(high, value)) : NaN;
    }

    // Mediator searches and opens players after the turn has answered. What it reports is kept
    // for the model's next turn, and a failure is passed on to whoever asked.
    signal mediatorReported(string note, var asker, bool ok)
    property var mediatorResult: null
    property var awaitingMediator: null
    property var actionAsker: null

    function noteMediator(note, asker, announce, ok = true): void {
        root.mediatorResult = {note: root.clip(note, 220), at: Date.now()};
        if (announce && asker) root.mediatorReported(note, asker, ok);
    }

    function followed(plays, start, reportSuccess = false): var {
        let accepted = false;
        const pending = { asker: root.actionAsker };
        const result = start(outcome => {
            if (!accepted) return;
            const ok = outcome.ok === true;
            if (plays && root.awaitingMediator === pending) {
                if (ok)
                    root.noteMediator(outcome.note + " (waiting for playback)", pending.asker, false);
                else
                    root.awaitingMediator = null;
            }
            if (!plays || !ok)
                root.noteMediator(String(outcome.note ?? ""), pending.asker, !ok || reportSuccess, ok);
        });
        accepted = result.ok === true;
        if (accepted && plays) root.awaitingMediator = pending;
        return result;
    }
    property Connections playbackReport: Connections {
        target: AiCompanionApps
        function onPlaybackSettled(ok, note) {
            const pending = root.awaitingMediator;
            root.awaitingMediator = null;
            if (pending) root.noteMediator(note, pending.asker, !ok, ok);
        }
    }

    /** The verbs the model may use; anything else is refused, and the turn goes to the full agent. */
    readonly property var table: ({
        media: args => {
            const player = MprisController.activePlayer;
            const what = String(args[0] ?? "");
            if (!player) return root.no("nothing is playing");
            if (what === "next") { MprisController.next(); return root.ok("Skipped to the next track"); }
            if (what === "previous") { MprisController.previous(); return root.ok("Went back a track"); }
            if (what === "toggle") { MprisController.togglePlaying(); return root.ok(MprisController.isPlaying ? "Paused" : "Playing"); }
            if (what === "play") { if (!MprisController.isPlaying) MprisController.togglePlaying(); return root.ok("Playing"); }
            if (what === "pause") { if (MprisController.isPlaying) MprisController.togglePlaying(); return root.ok("Paused"); }
            return root.no("unknown media action");
        },
        volume: args => {
            const sink = Audio.sink?.audio;
            if (!sink) return root.no("no audio output");
            const what = String(args[0] ?? "");
            if (what === "mute") { sink.muted = true; return root.ok("Muted"); }
            if (what === "unmute") { sink.muted = false; return root.ok("Unmuted"); }
            let target = NaN;
            // Up to 150%, unless the volume protection is on: then its own ceiling holds.
            const protectedMax = Config.options.audio.protection.enable ? Config.options.audio.protection.maxAllowed : 150;
            const limit = Math.min(150, protectedMax);
            const now = Math.round(sink.volume * 100);
            if (what === "set") target = root.number(args[1], 0, limit);
            // "Louder" stays within 100% unless it is already past it.
            else if (what === "up") target = Math.min(now > 100 ? limit : Math.min(100, limit), now + (root.number(args[1], 1, 100) || 10));
            else if (what === "down") target = Math.max(0, now - (root.number(args[1], 1, 100) || 10));
            if (!Number.isFinite(target)) return root.no("bad volume");
            sink.muted = false;
            sink.volume = target / 100;
            const asked = what === "set" ? Number(String(args[1] ?? "").replace("%", "")) : target;
            return root.ok("Set volume to " + Math.round(target) + "%" + (asked > target ? " (the most allowed)" : ""));
        },
        brightness: args => {
            const monitor = Brightness.getTargetMonitor();
            if (!monitor) return root.no("no adjustable screen");
            const what = String(args[0] ?? "");
            let target = NaN;
            if (what === "set") target = root.number(args[1], 5, 100);
            else if (what === "up") target = Math.min(100, Math.round(monitor.brightness * 100) + (root.number(args[1], 1, 100) || 15));
            else if (what === "down") target = Math.max(5, Math.round(monitor.brightness * 100) - (root.number(args[1], 1, 100) || 15));
            if (!Number.isFinite(target)) return root.no("bad brightness");
            monitor.setBrightness(target / 100);
            return root.ok("Set brightness to " + Math.round(target) + "%");
        },
        theme: args => {
            const want = String(args[0] ?? "");
            if (want !== "dark" && want !== "light") return root.no("unknown theme");
            if ((want === "dark") !== Appearance.m3colors.darkmode) MaterialThemeLoader.toggleLightDark();
            return root.ok("Switched to " + want + " mode");
        },
        open: args => AiCompanionApps.launch(args.join(" ")),
        timer: args => {
            if (args[0] === "cancel") {
                const timers = TimerService.countdowns.filter(item => !item.notified);
                if (timers.length !== 1)
                    return root.no(timers.length > 1 ? "More than one timer is active" : "No active timer");
                TimerService.removeCountdown(timers[0].id);
                return root.ok("Timer cancelled");
            }
            const minutes = root.number(args[0], 1, 600);
            if (!Number.isFinite(minutes)) return root.no("bad timer length");
            TimerService.addCountdown(minutes, root.clip(args.slice(1).join(" "), 40));
            return root.ok("Timer set for " + minutes + (minutes === 1 ? " minute" : " minutes"));
        },
        alarm: args => {
            const match = String(args[0] ?? "").match(/^(\d{1,2}):(\d{2})$/);
            if (!match || Number(match[1]) > 23 || Number(match[2]) > 59) return root.no("bad alarm time");
            const time = root.two(Number(match[1])) + ":" + match[2];
            // A spoken alarm rings once, at the next occurrence of that time.
            const now = new Date();
            const target = new Date(now.getFullYear(), now.getMonth(), now.getDate(), Number(match[1]), Number(match[2]));
            const day = target.getTime() <= now.getTime() ? new Date(target.getTime() + 86400000) : target;
            const date = day.getFullYear() + "-" + root.two(day.getMonth() + 1) + "-" + root.two(day.getDate());
            const added = AlarmService.addAlarm(time, root.clip(args.slice(1).join(" "), 40), [false, false, false, false, false, false, false], date);
            return added ? root.ok("Alarm set for " + time) : root.no("could not add the alarm");
        },
        remind: args => {
            const title = root.clip(args.join(" "), 120);
            if (title.length === 0) return root.no("nothing to remind");
            RemindersService.create({title: title});
            return root.ok("Reminder added: " + title);
        },
        task: args => {
            const title = root.clip(args.join(" "), 120);
            if (title.length === 0) return root.no("nothing to add");
            const result = Todo.aiCreateTask({title: title});
            return result?.ok ? root.ok("Added task: " + title) : root.no(result?.error ?? "could not add the task");
        },
        workspace: args => {
            const id = Math.round(root.number(args[0], 1, 20));
            if (!Number.isFinite(id)) return root.no("bad workspace");
            Hyprland.dispatch("hl.dsp.focus({ workspace = " + id + " })");
            return root.ok("Went to workspace " + id);
        }
        ,
        toggle: args => {
            const what = String(args[0] ?? ""), state = String(args[1] ?? "toggle");
            if (!["on", "off", "toggle"].includes(state)) return root.no("bad state");
            // The wanted state, given what is on now (idempotent: "turn it on" twice is not a toggle).
            const want = current => state === "toggle" ? !current : state === "on";
            switch (what) {
            case "wifi": {
                const now = Network.wifiEnabled;
                if (!NetworkState.hasWifiDevice) return root.no("no Wi-Fi adapter");
                Network.enableWifi(want(now));
                return root.ok("Wi-Fi " + (want(now) ? "on" : "off"));
            }
            case "bluetooth": {
                if (!BluetoothStatus.available) return root.no("no Bluetooth adapter");
                const on = want(BluetoothStatus.enabled);
                BluetoothStatus.setEnabled(on);
                return root.ok("Bluetooth " + (on ? "on" : "off"));
            }
            case "nightlight": {
                const on = want(Hyprsunset.temperatureActive);
                if (on !== Hyprsunset.temperatureActive) Hyprsunset.toggleTemperature(on);
                return root.ok("Night light " + (on ? "on" : "off"));
            }
            case "dnd": {
                const on = want(Notifications.effectiveSilent);
                Notifications.silent = on;
                return root.ok("Do not disturb " + (on ? "on" : "off"));
            }
            case "awake": {
                const on = want(Idle.inhibit);
                if (on !== Idle.inhibit) Idle.toggleInhibit(on);
                return root.ok(on ? "Keeping the screen awake" : "Normal sleep");
            }
            case "gamemode": {
                const model = QuickToggleRegistry.getModel("gameMode");
                if (!model) return root.no("no game mode");
                const on = want(model.toggled);
                if (on !== model.toggled) model.mainAction();
                return root.ok("Game mode " + (on ? "on" : "off"));
            }
            case "mic": {
                const audio = Audio.source?.audio;
                if (!audio) return root.no("no microphone");
                const on = want(!audio.muted);
                audio.muted = !on;
                return root.ok(on ? "Mic on" : "Mic muted");
            }
            }
            const entry = root.quickToggles[what];
            if (entry) {
                if (entry.ownWords && root.actionAsker && root.actionAsker.source !== "rules")
                    return root.no(entry.name + " is only switched from your own words");
                return root.flipQuick(entry, state, root.actionAsker, false);
            }
            return root.no("unknown toggle");
        },
        wallpaper: args => {
            if (args[0] === "picker") {
                Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "wallpaperSelector", "toggle"]);
                return root.ok("Opened the wallpapers");
            }
            if (args[0] !== "random") return root.no("unknown wallpaper action");
            Wallpapers.randomFromCurrentFolder();
            return root.ok("Changing the wallpaper");
        },
        undo: args => {
            const last = root.undoStack[root.undoStack.length - 1];
            if (!last || Date.now() - last.at > 10 * 60 * 1000) return root.no("There is nothing recent to undo");
            root.undoStack = root.undoStack.slice(0, -1);
            return last.revert();
        },
        // Read out from the shell's own services; nothing is sent anywhere to answer these.
        tell: args => {
            const what = String(args[0] ?? "");
            if (what === "weather") {
                const d = Weather.data;
                if (!d || !d.wDesc || d.city === "City") return root.no("No weather yet. Check that weather is switched on.");
                return root.ok(d.city + ": " + d.temp + ", " + d.wDesc + (d.tempFeelsLike ? ", feels like " + d.tempFeelsLike : ""));
            }
            if (what === "todo") {
                const open = Array.from(Todo.list ?? []).filter(task => task && task.done !== true);
                if (open.length === 0) return root.ok("Your task list is empty");
                return root.ok(open.length + (open.length === 1 ? " task: " : " tasks: ")
                    + open.slice(0, 5).map(task => root.clip(task.content ?? task.title, 60)).join("; "));
            }
            if (what === "reminders") {
                const open = Array.from(RemindersService.liveReminders ?? []).filter(item => item && !item.completed);
                if (open.length === 0) return root.ok("You have no open reminders");
                return root.ok(open.length + (open.length === 1 ? " reminder: " : " reminders: ")
                    + open.slice(0, 5).map(item => root.clip(item.title, 60)).join("; "));
            }
            return root.no("nothing to read");
        },
        dismiss: args => {
            if (args[0] !== "notifications") return root.no("unknown");
            Notifications.discardAllNotifications();
            return root.ok("Cleared the notifications");
        },
        // Shell settings, only ever from the rules (scripts/ai/voice_settings.py), never a model's marker.
        // The write goes through the same checks and protected list as the assistant's settings tool.
        setting: args => {
            const asker = root.actionAsker;
            if (asker && asker.source !== "rules") return root.no("settings are changed from your own words only");
            const op = String(args[0] ?? "");
            if (op === "open") {
                const page = String(args[1] ?? ""), sub = String(args[2] ?? ""), section = String(args[3] ?? "");
                if (page.length === 0) return root.no("which page?");
                const call = sub.length > 0 ? ["openSubPage", page, sub] : section.length > 0 ? ["openSection", page, section] : ["openPage", page];
                Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "settings"].concat(call));
                return root.ok("Opened the settings");
            }
            if (op === "undo") {
                const index = root.undoStack.map(item => item.verb).lastIndexOf("setting");
                if (index < 0) return root.no("No setting change to undo");
                const item = root.undoStack[index];
                root.undoStack = root.undoStack.filter((_, i) => i !== index);
                return item.revert();
            }
            const key = String(args[1] ?? "");
            if (op === "read") {
                if (Ai.protectedSettingReason(key).length > 0) return root.no("That setting is only for you to look at");
                const label = String(args[2] ?? key), inverted = args[3] === "inverted";
                return root.withSettings(asker, () => {
                    const value = Ai.settingsIntegration.currentValue(key);
                    return value === undefined ? root.no("I could not read " + label) : root.ok(label + " is " + root.settingText(value, inverted));
                }, 0);
            }
            if (op === "set") {
                let value;
                try { value = JSON.parse(String(args[2])); } catch (e) { return root.no("bad value"); }
                const label = String(args[3] ?? key), inverted = args[4] === "inverted";
                return root.withSettings(asker, () => root.writeSetting(key, value, label, inverted), 0);
            }
            return root.no("unknown setting action");
        },
        power: args => {
            const names = {saver: PowerProfile.PowerSaver, balanced: PowerProfile.Balanced, performance: PowerProfile.Performance};
            const name = String(args[0] ?? "");
            if (!Object.prototype.hasOwnProperty.call(names, name)) return root.no("unknown power profile");
            if (name === "performance" && !PowerProfiles.hasPerformanceProfile) return root.no("no performance profile on this computer");
            PowerProfiles.profile = names[name];
            return root.ok("Power profile: " + name);
        },
        capture: args => {
            const what = String(args[0] ?? "");
            if (what === "color") { root.later(null, () => GlobalStates.launchColorPicker()); return root.ok("Color picker"); }
            if (what === "shot") { root.later(["region", "fullscreen"]); return root.ok("Taking a screenshot"); }
            if (what === "area") { root.later(["region", "screenshot"]); return root.ok("Select an area"); }
            const recording = Persistent.states.screenRecord.active;
            if (what === "stop") {
                if (!recording) return root.no("not recording");
                Quickshell.execDetached([Directories.recordScriptPath]);
                return root.ok("Stopped recording");
            }
            if (what === "record" || what === "region") {
                if (recording) return root.no("already recording");
                root.later(null, () => Quickshell.execDetached([Directories.recordScriptPath, what === "record" ? "--fullscreen" : "--region"]));
                return root.ok(what === "record" ? "Recording the screen" : "Select an area to record");
            }
            return root.no("unknown capture");
        },
        session: args => {
            const op = String(args[0] ?? "");
            const tool = String(args[1] ?? "");
            const id = String(args[2] ?? "");
            if (!["send", "stop", "focus", "start", "answer"].includes(op)) return root.no("unknown session action");
            if (!["claude", "codex", "opencode"].includes(tool)) return root.no("unknown coding tool");
            const text = args.slice(3).join(" ").trim();
            if (op === "send") {
                if (text.length === 0) return root.no("nothing to send");
                root.sessionCommand(["send", tool, id, text]);
                return root.ok("Sending to " + tool);
            }
            if (op === "answer") {
                if (!/^[1-9]$/.test(String(args[3] ?? ""))) return root.no("which option?");
                root.sessionCommand(["answer", tool, id, String(args[3]), args.slice(4).join(" ")]);
                return root.ok("Answering " + tool);
            }
            if (op === "start") {
                // `id` is the directory here; the helper checks that it exists.
                if (!id.startsWith("/")) return root.no("which directory?");
                root.sessionCommand(text.length > 0 ? ["start", tool, id, text] : ["start", tool, id]);
                return root.ok("Starting " + tool);
            }
            root.sessionCommand([op === "stop" ? "interrupt" : "focus", tool, id]);
            return root.ok((op === "stop" ? "Stopping " : "Showing ") + tool);
        },
        // The shell's own apps. One table (AiCompanionApps) also serves the assistant's
        // `app_open` tool, so a spoken name and a model's choice take the same route.
        app: args => {
            const name = String(args[0] ?? "");
            if (name.length === 0) return root.no("which app?");
            return AiCompanionApps.open(name, args.slice(1).join(" "));
        },
        files: args => AiCompanionApps.open("files", args.join(" ").trim()),
        music: args => {
            const first = String(args[0] ?? "").toLowerCase();
            const modes = ["open", "play", "search", "next", "previous", "prev", "toggle", "pause"];
            if (modes.includes(first))
                return AiCompanionApps.music(first, args.slice(1).join(" "));
            return AiCompanionApps.music("play", args.join(" "));
        },
        reading: args => {
            const first = String(args[0] ?? "").toLowerCase();
            if (args.length === 0 || first === "continue" || first === "resume")
                return AiCompanionApps.books("");
            if (first === "open" || first === "read")
                return AiCompanionApps.books(args.slice(1).join(" "));
            return AiCompanionApps.books(args.join(" "));
        },
        watch: args => root.followed(AiCompanionApps.parseTitleRequest(args.join(" ")).episode > 0, report => AiCompanionApps.mediatorWatch(args.join(" "), report)),
        stream: args => root.followed(true, report => AiCompanionApps.mediatorStream(args.join(" "), report)),
        download: args => root.followed(false, report => {
            const query = args.join(" ");
            return /^(?:the )?next episode$/i.test(query)
                ? AiCompanionApps.mediatorDownloadNext(report)
                : AiCompanionApps.mediatorDownloadText(query, report);
        }, true),
        mediator: args => {
            const action = String(args[0] ?? "");
            const query = args.slice(1).join(" ");
            if (action === "tab") return AiCompanionApps.mediatorTab(query);
            if (action === "downloads") return AiCompanionApps.open("downloads");
            if (["status", "continue", "watch-later"].includes(action)) return AiCompanionApps.mediatorRead(action);
            if (action === "save-current")
                return root.followed(false, report => AiCompanionApps.mediatorSaveCurrent(report), true);
            if (action === "save" || action === "remove")
                return root.followed(false, report => AiCompanionApps.mediatorWatchLater(query, action === "save", "auto", report), true);
            return AiCompanionApps.mediatorPlayback(action, Number(args[1]));
        },
        browser: args => {
            const first = String(args[0] ?? "").toLowerCase();
            if (first === "search")
                return AiCompanionApps.browser("search", args.slice(1).join(" "));
            if (first === "open" || first === "go" || first === "visit")
                return AiCompanionApps.browser("open", args.slice(1).join(" "));
            return AiCompanionApps.browser("open", args.join(" "));
        },
        phone: args => AiCompanionApps.phone(args[0] ?? "status", args.slice(1).join(" ")),
        calendar: args => AiCompanionApps.calendar(args[0] ?? ""),
        note: args => AiCompanionApps.note(args.join(" ")),
        mode: args => AiCompanionApps.mode(args.join(" ")),
        kitten: args => {
            const name = String(args[0] ?? "");
            const known = ["play", "pet", "come", "hop", "trick", "sleep", "wake", "yawn", "groom", "hide", "knock", "yarn", "gift", "laser", "stop"];
            if (!known.includes(name)) return root.no("unknown kitten trick");
            if (!AiCompanionUi.kittenPlay(name)) return root.no("the kitten is not out (the orb is docked or hidden)");
            return root.ok("Kitten: " + name);
        },
        // Opens the sales helper with something filled in; it has no verb that pastes.
        sales: args => {
            const what = String(args[0] ?? "");
            if (!["open", "search", "followUp", "draft", "notes", "copy"].includes(what)) return root.no("unknown sales request");
            if (Config.options.salesHelper?.enable === false) return root.no("the sales helper is switched off");
            if (what === "copy") {
                // Copies or opens, decided where the templates are; the helper's notification says which.
                Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "sales", "copy",
                    String(args[1] ?? "").slice(0, 60), String(args[2] ?? "").slice(0, 60)]);
                return root.ok("Looking for the template");
            }
            const text = args.slice(1).join(" ").slice(0, 60);
            Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "sales", what]
                .concat(["search", "followUp", "notes"].includes(what) ? [text] : []));
            return root.ok("Opened the sales helper");
        },
        panel: args => {
            const panels = {settings: ["settings", "open", "toggle"], sidebar: ["sidebarRight", "open", "toggle", "close"],
                            cheatsheet: ["cheatsheet", "open", "toggle", "close"], apps: ["appDrawer", "open", "toggle", "close"],
                            power: ["session", "open", "toggle", "close"], clipboard: ["search", "clipboardToggle"],
                            mixer: ["mixer", "toggle", "close"]};
            const name = String(args[0] ?? ""), how = String(args[1] ?? "open");
            if (!Object.prototype.hasOwnProperty.call(panels, name)) return root.no("unknown panel");
            const entry = panels[name];
            const fn = entry[1] === "clipboardToggle" ? "clipboardToggle" : (entry.includes(how) ? how : (how === "open" ? "toggle" : ""));
            if (fn.length === 0) return root.no("cannot " + how + " the " + name);
            Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", entry[0], fn]);
            return root.ok((how === "close" ? "Closed the " : "Opened the ") + name);
        },
        window: args => {
            const what = String(args[0] ?? "");
            if (what === "fullscreen") { Hyprland.dispatch("hl.dsp.window.fullscreen({ mode = 0 })"); return root.ok("Toggled fullscreen"); }
            if (what === "float") { Hyprland.dispatch("hl.dsp.window.float({ action = \"toggle\" })"); return root.ok("Toggled floating"); }
            if (what === "pin") { Hyprland.dispatch("hl.dsp.window.pin({ action = \"toggle\" })"); return root.ok("Toggled pin"); }
            if (what === "move") {
                const id = Math.round(root.number(args[1], 1, 20));
                if (!Number.isFinite(id)) return root.no("bad workspace");
                Hyprland.dispatch("hl.dsp.window.move({ workspace = " + id + " })");
                return root.ok("Moved the window to workspace " + id);
            }
            if (what === "focus") {
                // Resolved here against the real window list: nothing spoken goes into a dispatch string.
                const wanted = args.slice(1).join(" ").toLowerCase().trim();
                if (wanted.length < 2) return root.no("which window?");
                const windows = Array.from(ToplevelManager.toplevels?.values ?? []);
                const rank = w => {
                    const id = String(w.appId ?? "").toLowerCase(), title = String(w.title ?? "").toLowerCase();
                    return id === wanted ? 0 : id.startsWith(wanted) ? 1 : id.includes(wanted) ? 2 : title.includes(wanted) ? 3 : 9;
                };
                const best = windows.map(w => ({w: w, r: rank(w)})).filter(x => x.r < 9).sort((a, b) => a.r - b.r)[0];
                if (!best) return root.no("no window called " + root.clip(wanted, 30));
                best.w.activate();
                return root.ok("Switched to " + root.clip(best.w.appId || best.w.title, 30));
            }
            return root.no("unknown window action");
        },
        // These four-plus-one are the only verbs that need the user's spoken yes (see run()).
        lock: args => { Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", "lock", "activate"]); return root.ok("Locking"); },
        suspend: args => { Quickshell.execDetached(["systemctl", "suspend"]); return root.ok("Going to sleep"); },
        reboot: args => { Quickshell.execDetached(["systemctl", "reboot"]); return root.ok("Restarting"); },
        shutdown: args => { Quickshell.execDetached(["systemctl", "poweroff"]); return root.ok("Shutting down"); },
        close: args => { Quickshell.execDetached([Quickshell.shellPath("scripts/hyprland/close_window.sh")]); return root.ok("Closed the window"); }
    })

    /** Verbs that may only run after the user confirmed out loud. */
    readonly property var needsConfirm: ["lock", "suspend", "reboot", "shutdown", "close", "dismiss"]

    // A short pause before anything that takes a picture, so the orb and its label are not in it.
    property var laterTask: null
    property Timer laterTimer: Timer {
        interval: 450
        onTriggered: { const task = root.laterTask; root.laterTask = null; if (task) task(); }
    }
    function later(ipcCall, task) {
        root.laterTask = task ?? (() => Quickshell.execDetached(["qs", "-p", Quickshell.shellPath(""), "ipc", "call", ipcCall[0], ipcCall[1]]));
        root.laterTimer.restart();
    }

    function run(verb, args, confirmed, asker = null) {
        const name = String(verb);
        if (root.settings.actions === false) return root.no("actions are off");
        if (!Object.prototype.hasOwnProperty.call(root.table, name)) return root.no("unknown action " + root.clip(name, 20));
        const mustConfirm = root.needsConfirm.includes(name) || (name === "session" && ["send", "stop", "start", "answer"].includes(String(args?.[0])));
        if (mustConfirm && confirmed !== true) return root.no(name + " needs the user's confirmation");
        try {
            root.actionAsker = asker;
            const list = Array.from(args ?? []).map(item => String(item));
            const inverse = root.inverseOf(name, list);
            const result = root.table[name](list);
            if (result.ok && inverse) root.pushUndo(name, inverse);
            console.log("[voice] action", name, result.ok ? "completed" : "refused");
            if (result.ok)
                root.recent = root.recent.concat([{text: root.clip(result.note, 60), at: Date.now()}]).slice(-3);
            return result;
        } catch (error) {
            console.log("[voice] action", name, "failed:", String(error));
            return root.no(String(error));
        } finally {
            root.actionAsker = null;
        }
    }
}
