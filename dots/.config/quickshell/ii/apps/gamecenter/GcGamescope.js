.pragma library

// Reads and edits a gamescope argument string for the options picker. Only the options listed
// here are ever touched; everything else the user typed stays as it was, quotes included.

// Every spelling of each option; `takesValue` ones are followed by a value.
var OPTIONS = {
    outputWidth: { names: ["-W", "--output-width"], takesValue: true },
    outputHeight: { names: ["-H", "--output-height"], takesValue: true },
    gameWidth: { names: ["-w", "--nested-width"], takesValue: true },
    gameHeight: { names: ["-h", "--nested-height"], takesValue: true },
    refresh: { names: ["-r", "--nested-refresh"], takesValue: true },
    filter: { names: ["-F", "--filter"], takesValue: true },
    scaler: { names: ["-S", "--scaler"], takesValue: true },
    sharpness: { names: ["--sharpness", "--fsr-sharpness"], takesValue: true },
    fullscreen: { names: ["-f", "--fullscreen"], takesValue: false },
    borderless: { names: ["-b", "--borderless"], takesValue: false },
    grabCursor: { names: ["--force-grab-cursor"], takesValue: false },
    grabKeyboard: { names: ["-g", "--grab"], takesValue: false },
    adaptiveSync: { names: ["--adaptive-sync"], takesValue: false },
    hdr: { names: ["--hdr-enabled"], takesValue: false },
    forceFullscreen: { names: ["--force-windows-fullscreen"], takesValue: false }
};

function tokens(args) {
    return String(args || "").match(/(?:"(?:\\.|[^"\\])*"|'[^']*'|\\.|[^\s"'\\])+/g) || [];
}

/** The places `key` appears in `list`: [{at, count, value}]. */
function find(list, key) {
    const option = OPTIONS[key];
    const found = [];
    for (let i = 0; i < list.length; i++) {
        const token = list[i];
        for (const name of option.names) {
            const long = name.startsWith("--");
            if (token === name) {
                if (!option.takesValue)
                    found.push({ at: i, count: 1, value: true });
                else if (i + 1 < list.length)
                    found.push({ at: i, count: 2, value: list[++i] });
                else
                    found.push({ at: i, count: 1, value: "" });
                break;
            }
            // --filter=fsr and -W1920
            const attached = long ? token.startsWith(name + "=")
                : token.length > 2 && !token.startsWith("--") && token.startsWith(name);
            if (option.takesValue && attached) {
                found.push({ at: i, count: 1, value: token.slice(name.length + (long ? 1 : 0)) });
                break;
            }
        }
    }
    return found;
}

/** The value of `key` (true for a switch), or null. The last one wins, as in gamescope. */
function get(args, key) {
    const found = find(tokens(args), key);
    return found.length ? found[found.length - 1].value : null;
}

/** `args` with each change applied: a value or true sets the option, "", false or null removes it. */
function set(args, changes) {
    const list = tokens(args);
    for (const key in changes) {
        const option = OPTIONS[key];
        const value = changes[key];
        const keep = value !== null && value !== undefined && value !== false && value !== "";
        const found = find(list, key);
        const next = !keep ? [] : option.takesValue ? [option.names[0], String(value)] : [option.names[0]];
        // From the end, so earlier positions stay valid; the first one is replaced in place
        for (let i = found.length - 1; i >= 0; i--) {
            if (i === 0)
                list.splice(found[i].at, found[i].count, ...next);
            else
                list.splice(found[i].at, found[i].count);
        }
        if (!found.length)
            list.push(...next);
    }
    return list.join(" ");
}
