.pragma library

// tr: Translation.tr, which a library script cannot reach itself
function say(tr, key, a, b) {
    return (tr ? tr(key) : key).replace("%1", a).replace("%2", b);
}

/** 1536 -> "1.5 KiB": sizes the way pacman prints them. */
function bytes(n) {
    n = Number(n) || 0;
    const units = ["B", "KiB", "MiB", "GiB", "TiB"];
    let i = 0;
    while (n >= 1024 && i < units.length - 1) {
        n /= 1024;
        i++;
    }
    return (i === 0 || n >= 100 ? Math.round(n) : n.toFixed(1)) + " " + units[i];
}

/** Packages after which a restart is the safe thing: the kernel and what boots it. */
function needsRestart(name) {
    return /^(linux(-[a-z]+)?|linux-.*-headers|systemd|systemd-libs|glibc|nvidia(-.*)?|mesa|intel-ucode|amd-ucode|linux-firmware.*)$/.test(name);
}

function ago(ms, tr) {
    if (!ms)
        return "";
    const s = Math.max(0, Math.round((Date.now() - ms) / 1000));
    if (s < 60)
        return say(tr, "just now");
    if (s < 3600)
        return say(tr, "%1 min ago", Math.round(s / 60));
    return say(tr, "%1 h ago", Math.round(s / 3600));
}
