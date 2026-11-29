pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io
import qs.services
import qs.modules.common

/**
 * The assistant's game tools. Each call is one run of `ii-games profile tool`, the same
 * command the CLI agents' tools use: it checks every change, records it and can undo it.
 * Nothing here touches the library itself.
 *
 * Before a tool that changes something runs, `ensurePreview` asks the same command what it
 * would do, and `describe` turns that into the words the approval card and the orb show.
 */
QtObject {
    id: root

    readonly property string scriptPath: Directories.scriptPath + "/gamecenter/gc_profile.py"
    /// An asynchronous tool finished; Ai settles the broker call with it.
    signal resultReady(string key, var outcome)
    /// call key → what the command said it would do (or {error})
    property var previews: ({})
    property var asked: ({})

    property Component runner: Component {
        Process {
            id: worker
            property string key: ""
            property bool preview: false
            stdout: StdioCollector {
                onStreamFinished: root.finished(worker, text)
            }
        }
    }

    function start(key: string, tool: string, args: var, preview: bool): bool {
        const command = ["python3", root.scriptPath, "tool", tool, JSON.stringify(args ?? ({}))];
        const worker = root.runner.createObject(root, {
            key: key,
            preview: preview,
            command: preview ? command.concat(["--preview"]) : command
        });
        if (!worker)
            return false;
        worker.running = true;
        return true;
    }

    function run(key, tool, args): var {
        if (!root.start(String(key), String(tool), args, false))
            return { status: "error", summary: Translation.tr("Could not start the games command"), data: null, retryable: true };
        return { status: "pending" };
    }

    function ensurePreview(key, tool, args): void {
        const id = String(key);
        if (root.asked[id])
            return;
        root.asked[id] = true;
        // After the caller's binding: this is called while a card or the orb is being built
        Qt.callLater(() => root.start(id, String(tool), args, true));
    }

    /// Call ids can come round again (a provider without ids): ask afresh
    function forget(key): void {
        const id = String(key);
        delete root.asked[id];
        if (root.previews[id] !== undefined) {
            const next = Object.assign({}, root.previews);
            delete next[id];
            root.previews = next;
        }
    }

    function finished(worker, output: string): void {
        let answer = null;
        try {
            answer = JSON.parse(String(output).trim());
        } catch (error) {
            answer = { error: Translation.tr("The games command did not answer") };
        }
        if (worker.preview)
            root.previews = Object.assign({}, root.previews, { [worker.key]: answer });
        else
            root.resultReady(worker.key, root.outcome(answer));
        worker.destroy();
    }

    function outcome(answer: var): var {
        if (answer.error)
            return { status: "error", summary: String(answer.error), data: answer, retryable: true };
        if (answer.ok === false)
            return { status: "error", summary: String(answer.message || Translation.tr("It did not work")), data: answer, retryable: false };
        let summary = Translation.tr("Done");
        if (answer.outcome ?? answer.tried?.outcome)
            summary = root.outcomeText(answer.outcome ?? answer.tried.outcome);
        else if (answer.stillInstalling)
            summary = Translation.tr("Still installing");
        return { status: "success", summary: summary, data: answer };
    }

    function outcomeText(value: string): string {
        switch (value) {
        case "running": return Translation.tr("The game is running");
        case "failed": return Translation.tr("The game did not start properly");
        case "exited": return Translation.tr("The game ran and closed");
        case "stopped": return Translation.tr("The game was closed");
        case "preparing": return Translation.tr("The game is still getting ready");
        default: return Translation.tr("The game could not be started");
        }
    }

    function shown(value: var): string {
        if (value === null || value === undefined)
            return Translation.tr("default");
        if (value === true)
            return Translation.tr("on");
        if (value === false)
            return Translation.tr("off");
        const text = String(value);
        // A build is saved as its folder; its name is what people know
        return text.startsWith("/") ? text.slice(text.lastIndexOf("/") + 1) : text;
    }

    function changeLines(changes: var): var {
        return Object.keys(changes ?? ({})).map(key => {
            const name = key.startsWith("env.") ? key.slice(4) : key;
            return `${name}: ${root.shown(changes[key][0])} → ${root.shown(changes[key][1])}`;
        });
    }

    /**
     * {title, lines, ready, blocked, strict} for a call that waits to be allowed.
     * `blocked`: the command already refused it. `strict`: only a tap may allow it, since it
     * cannot be undone or comes from somebody else's file.
     */
    function describe(tool: string, input: var, preview: var): var {
        const args = input ?? ({});
        const game = String(preview?.title || args.game || args.file || "");
        const action = String(args.action ?? "");
        const strict = tool === "game_winetricks" || (tool === "game_share" && action === "import");
        let title = Translation.tr("Use a game tool?");
        if (tool === "game_change")
            title = action === "revert" ? Translation.tr("Undo changes to %1?").arg(game) : Translation.tr("Change settings of %1?").arg(game);
        else if (tool === "game_run")
            title = action === "stop" ? Translation.tr("Close %1?").arg(game) : Translation.tr("Start %1?").arg(game);
        else if (tool === "game_winetricks")
            title = Translation.tr("Install components into %1?").arg(game);
        else if (tool === "game_share")
            title = action === "import" ? Translation.tr("Import settings into %1?").arg(game) : Translation.tr("Export the settings of %1?").arg(game);

        if (!preview)
            return { title: title, lines: [Translation.tr("Checking…")], ready: false, blocked: false, strict: strict };
        if (preview.error)
            return { title: title, lines: [String(preview.error)], ready: true, blocked: true, strict: strict };

        let lines = [];
        const verbs = Array.from((tool === "game_winetricks" ? preview.verbs : preview.winetricks) ?? []);
        if (tool === "game_change" && action === "revert") {
            lines = root.changeLines(preview.restored);
            const kept = Object.keys(preview.keptBecauseChangedSince ?? ({}));
            if (kept.length)
                lines.push(Translation.tr("Left as it is, changed since: %1").arg(kept.join(", ")));
            if (Array.from(preview.notReversible ?? []).length)
                lines.push(Translation.tr("Stays installed: %1").arg(Array.from(preview.notReversible).join(", ")));
        } else if (tool === "game_change") {
            lines = root.changeLines(preview.changes);
            if (args.note)
                lines.push(Translation.tr("Note: %1").arg(String(args.note)));
            if (args.thenTry === true)
                lines.push(Translation.tr("Then starts the game"));
        } else if (tool === "game_winetricks") {
            lines = [Translation.tr("Installs %1").arg(verbs.join(", ")), Translation.tr("This cannot be undone.")];
        } else if (tool === "game_share" && action === "import") {
            lines = root.changeLines(preview.changes);
            if (verbs.length)
                lines.push(args.withWinetricks === true
                    ? Translation.tr("Installs %1. This cannot be undone.").arg(verbs.join(", "))
                    : Translation.tr("Lists %1, which will not be installed").arg(verbs.join(", ")));
            for (const text of Array.from(preview.skipped ?? []).concat(Array.from(preview.adjusted ?? []), Array.from(preview.warnings ?? [])))
                lines.push(String(text));
        } else if (tool === "game_share") {
            const options = preview.profile?.options ?? ({});
            lines = [Translation.tr("Writes a file in Documents/game-profiles with: %1").arg(
                    Object.keys(options).concat(Array.from(preview.profile?.winetricks ?? [])).join(", "))];
            if (preview.profile?.notes)
                lines.push(Translation.tr("Note: %1").arg(String(preview.profile.notes)));
        }
        if (args.why)
            lines.push(Translation.tr("Why: %1").arg(String(args.why)));
        if (lines.length === 0)
            lines = tool === "game_run" ? [] : [Translation.tr("Nothing would change.")];
        return { title: title, lines: lines, ready: true, blocked: false, strict: strict };
    }
}
