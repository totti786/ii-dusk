.pragma library

// tr: Translation.tr, which a library script cannot reach itself
function say(tr, key, a, b) {
    return (tr ? tr(key) : key).replace("%1", a).replace("%2", b);
}

function duration(sec) {
    sec = Math.round(Number(sec) || 0);
    if (sec <= 0)
        return "";
    const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
    const pad = n => (n < 10 ? "0" : "") + n;
    return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

function bytes(n) {
    n = Number(n) || 0;
    if (n <= 0)
        return "";
    const units = ["B", "KB", "MB", "GB", "TB"];
    let i = 0;
    while (n >= 1024 && i < units.length - 1) {
        n /= 1024;
        i++;
    }
    return `${n >= 100 || i === 0 ? Math.round(n) : n.toFixed(1)} ${units[i]}`;
}

function ago(ts, tr) {
    const s = Math.max(0, Date.now() / 1000 - ts);
    if (s < 60) return say(tr, "just now");
    if (s < 3600) return say(tr, "%1 min ago", Math.floor(s / 60));
    if (s < 86400) return say(tr, "%1 h ago", Math.floor(s / 3600));
    return say(tr, "%1 d ago", Math.floor(s / 86400));
}

/// One line under a job's title: what it is doing right now
function jobLine(job, tr) {
    const parts = [];
    switch (job.status) {
    case "queued": return say(tr, "Waiting for a free slot");
    case "processing": return say(tr, "Merging and tagging");
    case "cancelled": return say(tr, "Cancelled");
    case "error": return job.error || say(tr, "Failed");
    case "done":
        if (job.count > 1) parts.push(say(tr, "%1 items", job.count));
        if (job.total) parts.push(bytes(job.total));
        parts.push(ago(job.finished, tr));
        return parts.join(" · ");
    }
    if (job.count > 1) parts.push(say(tr, "Item %1 of %2", job.index, job.count));
    parts.push(`${job.percent.toFixed(0)}%`);
    if (job.total) parts.push(say(tr, "%1 of %2", bytes(job.downloaded), bytes(job.total)));
    if (job.speed) parts.push(`${bytes(job.speed)}/s`);
    if (job.eta) parts.push(say(tr, "%1 left", duration(job.eta)));
    return parts.join(" · ");
}
