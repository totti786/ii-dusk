import QtQuick
import Quickshell
import qs.services
import qs.services.ai
import qs.modules.common

/**
 * This chat's view of the tools, and the record of what they did.
 *
 * What a tool *is* lives in `AiToolRegistry`, once. What lives here is what
 * changes per chat and per user: which model is answering, what the policy
 * allows right now, the standing permission the user gave each tool, and the
 * log of calls. Splitting the two is what stopped the schema sent to the
 * model, the Tools page and the dispatcher from each carrying their own
 * slightly different copy of the rules.
 *
 * Nothing here executes a tool. The broker does that, and calls back in to
 * record what happened.
 */
Scope {
    id: root

    // ── This chat's situation ─────────────────────────────────────────────
    /** API dialect of the model in use, and whether it has search of its own. */
    property string apiFormat: "openai"
    property bool searchAvailable: false
    /** Profile-level exposure; permissions below remain per-tool approvals. */
    property string functionExposure: "all"
    property bool localOnly: false
    /** Whether the current policy lets anything reach the network at all. */
    property bool online: true
    /** off | auto | on — this chat's web mode, separate from the network policy above. */
    property string webMode: ""
    /** What the model itself can do, when it has been resolved. Null means unknown. */
    property var modelCapabilities: null

    /** Everything `AiToolRegistry.availability()` needs to decide. */
    readonly property var availabilityContext: ({
            format: root.apiFormat,
            searchAvailable: root.searchAvailable,
            exposure: root.functionExposure,
            localOnly: root.localOnly,
            online: root.online,
            webMode: root.webMode,
            capabilities: root.modelCapabilities,
            services: root.serviceAvailability
        })

    /**
     * Services a tool may depend on, by the name it declares in
     * `requiredServices`.
     *
     * Getters, not plain values: this object is built when `Ai` is, and an
     * eagerly-read property would construct `EmailService` (thirteen
     * processes), `NotesService` or `AiRagService` just to answer a question
     * about a tool the current turn may never be offered. `availability()`
     * reads a key only for a tool that declares that service, and a scoped
     * run (the Modes agent) never even reaches the keys it cannot see.
     */
    readonly property var serviceAvailability: ({
        get memory() { return AiMemory.enabled; },
        get files() { return Ai.filesIntegration.rootsConfigured; },
        get ocr() { return Ai.ocrAvailable; },
        get sports() { return true; },
        get gmail() { return EmailService.authenticated; },
        get notes() { return NotesService.ready; },
        get tasks() { return true; },
        get modes() { return Modes.ready; },
        get health() { return HealthService.running; },
        get rag() { return Ai.ragIntegration.isReady(); }
    })

    // ── Registry, passed through ──────────────────────────────────────────
    // Kept as this object's own API so every existing caller keeps working;
    // the definitions themselves are the registry's.
    readonly property var definitions: AiToolRegistry.definitions

    function definitionFor(id: string): var {
        return AiToolRegistry.definitionFor(id);
    }

    function titleFor(id: string): string {
        return AiToolRegistry.titleFor(id);
    }

    function describeArgs(id: string, args: var): string {
        return AiToolRegistry.describeArgs(id, args);
    }

    /** Why a tool is not on offer right now, empty when it is. */
    function unavailableReason(id: string): string {
        const def = AiToolRegistry.definitionFor(id);
        if (!def)
            return Translation.tr("Unknown tool");
        const verdict = AiToolRegistry.availability(def, root.contextFor(id));
        return verdict.available ? "" : verdict.reason;
    }

    function isAvailable(id: string): bool {
        const def = AiToolRegistry.definitionFor(id);
        if (!def)
            return false;
        return AiToolRegistry.availability(def, root.contextFor(id)).available;
    }

    /** The shared context plus this tool's standing permission. */
    function contextFor(id: string): var {
        return Object.assign({}, root.availabilityContext, {
            permission: root.permission(id)
        });
    }

    // ── Modes ─────────────────────────────────────────────────────────────
    readonly property string mode: Config.options?.ai?.tools?.mode ?? "functions"

    function modesFor(format: string): var {
        return AiToolRegistry.modesFor(format);
    }

    readonly property var availableModes: AiToolRegistry.modesFor(root.apiFormat)
    readonly property var modeDescriptions: AiToolRegistry.modeDescriptions
    readonly property var modeLabels: AiToolRegistry.modeLabels
    readonly property var searchPayloads: AiToolRegistry.searchPayloads

    // ── Permissions ───────────────────────────────────────────────────────
    // Two lists rather than a map: JsonAdapter stores list<string> honestly,
    // where a map with tool ids for keys has no schema to repair against.
    // A tool in neither list asks.
    readonly property var permissionValues: ["allow", "ask", "deny"]
    /** Conversation-scoped choices are supplied and persisted by Ai.qml. */
    property bool perConversationScope: false
    property var conversationPermissions: ({ "alwaysAllow": [], "alwaysDeny": [] })
    signal conversationPermissionsCommitted(var permissions)

    function permissionsForScope(): var {
        if (root.perConversationScope)
            return root.conversationPermissions ?? ({ "alwaysAllow": [], "alwaysDeny": [] });
        return Config.options?.ai?.tools ?? null;
    }

    /**
     * The answers a given tool may be given.
     *
     * A tool marked `neverAutoApprove` — the generic shell, today — cannot be
     * granted standing permission at all. It is not one capability that can be
     * trusted once; it is every capability, and the command differs each time.
     */
    function permissionValuesFor(id: string): var {
        const def = AiToolRegistry.definitionFor(id);
        if (def?.neverAutoApprove === true)
            return ["ask", "deny"];
        return root.permissionValues;
    }

    function permission(id: string): string {
        const def = AiToolRegistry.definitionFor(id);
        const tools = root.permissionsForScope();
        if (!tools)
            return def?.neverAutoApprove === true ? "ask" : "ask";
        if (Array.from(tools.alwaysDeny ?? []).indexOf(id) !== -1)
            return "deny";
        if (Array.from(tools.alwaysAllow ?? []).indexOf(id) !== -1) {
            // A standing "allow" left over in the config from before this rule
            // existed is read as "ask" rather than honoured.
            return def?.neverAutoApprove === true ? "ask" : "allow";
        }
        return "ask";
    }

    function setPermission(id: string, value: string) {
        const tools = root.permissionsForScope();
        if (!tools || root.permissionValuesFor(id).indexOf(value) === -1)
            return;
        const allow = Array.from(tools.alwaysAllow ?? []).filter(entry => entry !== id);
        const deny = Array.from(tools.alwaysDeny ?? []).filter(entry => entry !== id);
        if (value === "allow")
            allow.push(id);
        else if (value === "deny")
            deny.push(id);
        if (root.perConversationScope) {
            root.conversationPermissionsCommitted({
                "alwaysAllow": allow,
                "alwaysDeny": deny
            });
            return;
        }
        tools.alwaysAllow = allow;
        tools.alwaysDeny = deny;
    }

    readonly property var permissionLabels: ({
            "allow": Translation.tr("Always"),
            "ask": Translation.tr("Ask first"),
            "deny": Translation.tr("Never")
        })

    /** Whether a settings change is shown before it is written. */
    readonly property bool reviewsConfigChanges: Config.options?.ai?.tools?.reviewConfigChanges ?? true

    // ── Wire format ───────────────────────────────────────────────────────
    /** Tools offered to a model of this dialect, minus the refused ones. */
    function enabledFor(format: string, domains = null): var {
        return AiToolRegistry.definitions.filter(def => AiToolRegistry.availability(def, Object.assign({}, root.availabilityContext, {
            format: format,
            domains: domains,
            permission: root.permission(def.id)
        })).available);
    }

    function functionSchema(def: var, format: string): var {
        return AiToolRegistry.functionSchema(def, format);
    }

    /**
     * What a model has to be told about working in other applications, written from the tools
     * this turn really offers so that it never promises one it was not given. "" without them.
     */
    function desktopGuide(format: string, mode: string, domains = null, excluded = []): string {
        if (mode !== "functions")
            return "";
        const offered = root.enabledFor(format, domains).map(def => def.id).filter(id => !excluded.includes(id));
        const has = id => offered.includes(id);
        const lines = [];
        if (has("desktop_app_open"))
            lines.push("- Open any installed application with desktop_app_open" + (has("app_open") ? ", and the shell's own apps with app_open." : "."));
        if (has("window_control"))
            lines.push("- Manage windows with windows_list, window_focus, workspace_switch, window_control (also moves a window) and window_close, and read the monitors with display_info.");
        if (has("desktop_controls"))
            lines.push("- To press a button, link, tab or menu item, call desktop_activate with the control's exact name; call desktop_controls first only when you do not know the names. Pass names to press several in a row. This needs no screenshot and no coordinates. It reads another window if you pass its address from windows_list as window, and the result of desktop_activate lists the controls now on screen and which windows opened or closed, so you rarely need a screenshot or a second list. Use desktop_capture and desktop_input only when the app exposes no controls (for example a browser with accessibility off) or for typing and scrolling.");
        if (has("desktop_input")) {
            lines.push("- You can work inside open applications: " + (has("companion_status") ? "find the window with companion_status, then " : "")
                + "use desktop_input to focus it, click, type and press keys, one step at a time. The user approves each step.");
            lines.push(has("desktop_capture")
                ? "- Look with desktop_capture before acting in an application and again to check the result. To click, capture with window so items are numbered, then act with that capture, window, mark and its exact text as label. The result shows the window again, so continue from it."
                : "- You cannot see the screen in this turn. Work by keyboard, for example with the application's search shortcut, never guess coordinates, and have the user confirm what is on screen before you go on.");
            lines.push("- A line break typed into a chat application sends the message. Type it without line breaks, and ask the user before sending, buying or deleting anything.");
        } else if (lines.length > 0) {
            lines.push("- With this model you cannot click or type inside other applications. When asked to, open the application, write out the text for them, and say that the Claude Code, Codex and OpenCode models can do the typing.");
        }
        if (lines.length === 0)
            return "";
        return "## Working on this desktop\nYou can act on this computer. Never claim you cannot do what these tools allow.\n" + lines.join("\n");
    }

    /**
     * `domains` optionally narrows the offer to whole domains (["modes"]);
     * null or empty means every tool the policy allows, as always.
     */
    function wireTools(format: string, mode: string, domains = null, excluded = []): var {
        if (mode === "none")
            return [];
        if (mode === "search")
            return AiToolRegistry.searchPayloads[format] ?? [];
        const enabled = root.enabledFor(format, domains).filter(def => !excluded.includes(def.id));
        if (enabled.length === 0)
            return [];
        if (format === "gemini")
            return [
                {
                    functionDeclarations: enabled.map(def => AiToolRegistry.functionSchema(def, format))
                }
            ];
        return enabled.map(def => AiToolRegistry.functionSchema(def, format));
    }

    // ── Call log ──────────────────────────────────────────────────────────
    // A tool call is the one thing the assistant does that outlives the chat
    // it was asked in, so it is worth a record that is not a chat bubble.
    readonly property int logSize: Math.max(0, Config.options?.ai?.tools?.logSize ?? 50)
    property var callLog: []
    property int callSerial: 0
    signal callCheckpointChanged(var entry)

    /** Records a call as it starts and returns the handle to finish it with. */
    function noteCall(id: string, args: var): int {
        if (root.logSize === 0)
            return -1;
        root.callSerial += 1;
        const def = AiToolRegistry.definitionFor(id);
        const entry = {
            serial: root.callSerial,
            id: id,
            title: AiToolRegistry.titleFor(id),
            icon: def?.icon ?? "build",
            detail: AiToolRegistry.describeArgs(id, args),
            status: "running",
            outcome: "",
            at: Date.now(),
            network: def?.network === "required",
            writes: def?.writes === true
        };
        root.callLog = [entry].concat(Array.from(root.callLog)).slice(0, root.logSize);
        root.callCheckpointChanged(entry);
        return entry.serial;
    }

    /** status: "done" | "refused" | "failed". */
    function finishCall(serial: int, status: string, outcome: string) {
        if (serial < 0)
            return;
        root.callLog = Array.from(root.callLog).map(entry => {
            if (entry.serial !== serial)
                return entry;
            const updated = {};
            for (const key in entry) {
                updated[key] = entry[key];
            }
            updated.status = status;
            updated.outcome = outcome;
            root.callCheckpointChanged(updated);
            return updated;
        });
    }

    function clearLog() {
        root.callLog = [];
    }
}
