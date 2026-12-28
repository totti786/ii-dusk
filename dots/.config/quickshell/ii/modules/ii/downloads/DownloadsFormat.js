.pragma library

// tr: Translation.tr, which a library script cannot reach itself
function say(tr, key, a, b) {
    return (tr ? tr(key) : key).replace("%1", a).replace("%2", b);
}

/// A figure with its unit, kept in one piece inside a right to left sentence
function whole(text) {
    return text ? `\u2068${text}\u2069` : "";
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

/// Which of the sidebar's places a download belongs to
function category(job) {
    const file = job.file || "";
    if (job.tag)
        return "shows"; // queued by Mediator
    if (job.preset === "mp3" || job.preset === "opus" || /\.(mp3|opus|m4a|flac|ogg|wav|aac)$/i.test(file))
        return "music";
    if (job.kind === "gallery" || (job.kind === "file" && !/\.(mp4|mkv|webm|mov)$/i.test(file)))
        return "files";
    return "videos";
}

function symbol(job) {
    switch (category(job)) {
    case "shows": return "live_tv";
    case "music": return "music_note";
    case "files": return job.kind === "gallery" ? "image" : "draft";
    }
    return "movie";
}

/// "Barry · S01E04" → {name: "Barry", season: 1, episode: 4}. Titles from other sites stay whole.
function parts(job) {
    const title = job.title || "";
    const cut = job.tag ? title.lastIndexOf(" · ") : -1;
    if (cut < 0)
        return { name: title, label: "", season: -1, episode: -1 };
    const name = title.slice(0, cut), label = title.slice(cut + 3);
    let m = label.match(/^S(\d+)E(\d+)$/i);
    if (m)
        return { name: name, label: label, season: Number(m[1]), episode: Number(m[2]) };
    m = label.match(/^E(?:pisode )?(\d+)/i);
    return { name: name, label: label, season: m ? 0 : -1, episode: m ? Number(m[1]) : -1 };
}

/// One line under a running download: how far, how fast, how long
function progressLine(job, tr) {
    switch (job.status) {
    case "queued": return say(tr, "Waiting for a free slot");
    case "processing": return job.phase === "Converting" ? say(tr, "Converting") : say(tr, "Merging and tagging");
    }
    const out = [];
    if (job.count > 1) out.push(say(tr, "Item %1 of %2", job.index, job.count));
    if (job.total) out.push(say(tr, "%1 of %2", whole(bytes(job.downloaded)), whole(bytes(job.total))));
    if (job.speed) out.push(whole(`${bytes(job.speed)}/s`));
    if (job.eta) out.push(say(tr, "%1 left", whole(duration(job.eta))));
    return out.length ? out.join(" · ") : say(tr, "Starting");
}

/// The tools' own wording without the parts that mean nothing on screen
function errorLine(text) {
    return String(text || "")
        .replace(/\s*\(caused by .*\)\s*$/, "")
        .replace(/^\S*[0-9a-f_=?]{8,}\S*:\s*/i, "");
}

/// The finished downloads as tiles: the episodes of one season share a tile once there are two
function tiles(jobs) {
    const groups = new Map();
    const out = [];
    for (const job of jobs) {
        const p = parts(job);
        const key = p.season >= 0 ? `${String(job.tag).split("|")[0]}:${p.season}` : "";
        if (!key) {
            out.push({ key: String(job.id), name: p.name, season: -1, jobs: [job], finished: job.finished });
            continue;
        }
        let group = groups.get(key);
        if (!group) {
            group = { key: key, name: p.name, season: p.season, jobs: [], finished: job.finished };
            groups.set(key, group);
            out.push(group);
        }
        group.jobs.push(job);
        group.finished = Math.max(group.finished, job.finished);
    }
    // One episode saved twice shows once: the copy still on disk, the newest of those
    for (const group of groups.values()) {
        const best = new Map();
        for (const job of group.jobs) {
            const n = parts(job).episode, held = best.get(n);
            if (!held || (held.missing && !job.missing) || (!!held.missing === !!job.missing && job.finished > held.finished))
                best.set(n, job);
        }
        group.jobs = [...best.values()].sort((a, b) => parts(a).episode - parts(b).episode);
    }
    return out.sort((a, b) => b.finished - a.finished);
}

/// Tiles split by age, empty parts left out
function byAge(list, tr) {
    const midnight = new Date();
    midnight.setHours(0, 0, 0, 0);
    const today = midnight.getTime() / 1000, week = today - 6 * 86400;
    return [
        { title: say(tr, "Today"), items: list.filter(t => t.finished >= today) },
        { title: say(tr, "This week"), items: list.filter(t => t.finished < today && t.finished >= week) },
        { title: say(tr, "Earlier"), items: list.filter(t => t.finished < week) }
    ].filter(s => s.items.length > 0);
}

/// An address Image can load for a local path, whatever characters its name has
function fileUrl(path) {
    return "file://" + path.split("/").map(encodeURIComponent).join("/");
}
