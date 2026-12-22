.pragma library

// What an OpenCode chat shows for each call it makes through the shell's tools: one line saying what
// was looked at or changed, and a few lines of detail. Pure, so it can be tested without the shell.

var ICONS = {
    memory_search: "psychology", remember_fact: "bookmark_add", memory_forget: "delete_sweep",
    skill_search: "school", skill_save: "auto_awesome", conversation_search: "history",
    desktop_context: "desktop_windows", wallpaper_search: "image_search", wallpaper_set: "wallpaper",
    companion_status: "computer", browser_tools: "language", browser_call: "language",
    desktop_capture: "screenshot_monitor", desktop_input: "mouse", desktop_controls: "checklist", desktop_activate: "touch_app", speak_text: "volume_up",
    get_environment: "computer", system_get_status: "monitor_heart", system_health: "monitor_heart", running_now: "pending_actions",
    windows_list: "window", keybinds_search: "keyboard", settings_search: "manage_search", settings_get: "settings",
    settings_set: "tune", read_file: "description", list_directory: "folder_open", read_logs: "receipt_long",
    list_changes: "history", write_file: "edit_document", undo_change: "undo", brightness_set: "brightness_6",
    run_shell_command: "terminal", run_privileged_command: "admin_panel_settings",
    game_inspect: "sports_esports", game_change: "tune", game_run: "play_arrow", game_winetricks: "deployed_code",
    game_share: "ios_share",
    desktop_app_open: "rocket_launch", window_focus: "select_window", workspace_switch: "view_carousel",
    display_info: "monitor", window_control: "select_window", window_close: "close",
    sessions_list: "terminal", session_read: "terminal", session_focus: "open_in_new", session_send: "send",
    session_stop: "stop_circle", session_start: "add_circle"
};

function clip(text, limit) {
    var value = String(text === undefined || text === null ? "" : text);
    return value.length > limit ? value.slice(0, limit - 1) + "…" : value;
}

function firstLine(text) {
    return String(text || "").split("\n")[0];
}

function parse(text) {
    try { return JSON.parse(text); } catch (e) { return null; }
}

function show(value) {
    return value === null || value === undefined ? "unset" : JSON.stringify(value);
}

/** The words for a call that is under way, from its input alone. */
function running(tool, input) {
    input = input || {};
    switch (tool) {
    case "memory_search": return "Recalling relevant facts";
    case "remember_fact": return "Remembering a fact";
    case "memory_forget": return "Removing saved knowledge";
    case "skill_search": return "Finding learned skills";
    case "skill_save": return "Saving a verified skill";
    case "conversation_search": return "Searching earlier conversations";
    case "desktop_context": return "Reading desktop context";
    case "wallpaper_search": return "Searching the wallpaper library";
    case "wallpaper_set": return "Applying wallpaper through QuickShell";
    case "companion_status": return "Checking companion capabilities";
    case "browser_tools": return "Discovering browser tools";
    case "browser_call": return "Browser action: " + clip(input.name, 60);
    case "desktop_capture": return "Looking at the screen";
    case "desktop_input": return "Desktop action: " + clip(input.action, 20);
    case "desktop_controls": return "Reading the app's controls";
    case "desktop_activate": return "Pressing " + clip(Array.isArray(input.names) ? input.names.join(", ") : input.name, 40);
    case "speak_text": return "Speaking aloud";
    case "get_environment": return "Looking at the system";
    case "system_get_status": return "Checking system status";
    case "system_health": return "Checking system health";
    case "running_now": return "Checking what is running";
    case "windows_list": return "Listing open windows";
    case "desktop_app_open": return "Opening " + clip(input.name, 60);
    case "window_focus": return "Bringing a window to the front";
    case "workspace_switch": return "Showing workspace " + clip(input.workspace, 4);
    case "display_info": return "Reading the displays";
    case "window_control": return "Changing a window: " + clip(input.action, 20);
    case "window_close": return "Closing a window";
    case "sessions_list": return "Looking at the coding sessions";
    case "session_read": return "Reading a coding session: " + clip(input.session, 60);
    case "session_focus": return "Showing a coding session: " + clip(input.session, 60);
    case "session_send": return "Sending to " + clip(input.session, 40) + ": " + clip(input.text, 120);
    case "session_stop": return "Stopping a coding session: " + clip(input.session, 60);
    case "session_start": return "Starting a " + clip(input.tool, 12) + " session in " + clip(input.directory, 60);
    case "keybinds_search": return "Searching keybindings: " + clip(input.query, 60);
    case "settings_search": return "Searching settings: " + clip(input.query, 60);
    case "settings_get": return "Reading settings: " + clip((input.keys || []).join(", "), 80);
    case "settings_set": return "Changing settings";
    case "game_inspect": return input.action === "list" ? "Listing games"
        : (input.action === "log" ? "Reading the log of " : input.action === "preview" ? "Reading a game profile " : "Looking at ")
            + clip(input.action === "preview" ? input.file : input.game, 60);
    case "game_change": return (input.action === "revert" ? "Undoing a change to " : "Changing settings of ") + clip(input.game, 60);
    case "game_run": return (input.action === "stop" ? "Closing " : "Trying ") + clip(input.game, 60);
    case "game_winetricks": return "Installing " + clip((input.verbs || []).join(", "), 60) + " into " + clip(input.game, 40);
    case "game_share": return input.action === "import" ? "Importing " + clip(input.file, 70) : "Exporting the profile of " + clip(input.game, 60);
    case "read_file": return "Reading " + clip(input.path, 80);
    case "list_directory": return "Listing " + clip(input.path, 80);
    case "read_logs": return "Reading the " + clip(input.source, 20) + " log";
    case "list_changes": return "Listing its changes";
    case "write_file": return "Editing " + clip(input.path, 80);
    case "undo_change": return "Undoing " + clip(input.id, 30);
    case "brightness_set": return "Setting brightness to " + clip(input.percent, 6) + "%";
    case "run_shell_command":
    case "run_privileged_command": return "Running " + clip(firstLine(input.command), 80);
    }
    return "Using " + tool;
}

/**
 * The finished card: {title, detail, ok, icon}. `resultText` is the tool's answer, `failure` the error
 * message when the call failed. ok is false when the call failed or changed nothing it was asked to.
 */
function finished(tool, input, resultText, failure) {
    input = input || {};
    var icon = ICONS[tool] || "build";
    var title = running(tool, input);
    if (failure) {
        return { title: title, detail: clip(failure, 300), ok: false, icon: icon };
    }
    var result = parse(resultText);
    if (tool === "wallpaper_set" && result) {
        return { title: "Wallpaper apply requested", detail: clip(result.ref || "", 160), ok: result.requested === true && result.configured === true, icon: icon };
    }
    if (tool === "settings_set" && result) {
        var applied = result.applied || [];
        var skipped = result.skipped || [];
        var lines = applied.map(function (c) { return c.key + ": " + show(c.previous) + " → " + show(c.value); })
            .concat(skipped.map(function (c) { return c.key + ": not changed (" + clip(c.reason, 90) + ")"; }));
        var heading = applied.length > 0
            ? "Changed " + applied.length + (applied.length === 1 ? " setting" : " settings")
            : "Changed nothing";
        return { title: heading, detail: clip(lines.join("\n"), 600), ok: applied.length > 0, icon: icon };
    }
    if ((tool === "settings_search" || tool === "keybinds_search") && result && result.matches) {
        var found = result.matches.length;
        return { title: title, detail: found === 0 ? "No match" : found + (found === 1 ? " match" : " matches"), ok: true, icon: icon };
    }
    if (tool === "write_file" && resultText) {
        return { title: clip(firstLine(resultText), 140), detail: "Ask to undo it, or open Settings › AI for the change list", ok: true, icon: icon };
    }
    if (tool === "undo_change" || tool === "brightness_set") {
        return { title: clip(firstLine(resultText) || title, 140), detail: "", ok: true, icon: icon };
    }
    if (tool === "run_shell_command" || tool === "run_privileged_command") {
        var body = String(resultText || "");
        var code = /Exit code (\d+)/.exec(body);
        return { title: title, detail: code ? "Exit code " + code[1] : "", ok: !code || code[1] === "0", icon: icon };
    }
    return { title: title, detail: "", ok: true, icon: icon };
}
