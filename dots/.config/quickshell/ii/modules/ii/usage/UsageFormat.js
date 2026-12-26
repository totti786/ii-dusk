.pragma library

// tr: Translation.tr, which a library script cannot reach itself
function say(tr, key, a, b) {
    return (tr ? tr(key) : key).replace("%1", a).replace("%2", b);
}

/**
 * Number formatting for the usage overlay.
 *
 * Every figure here is read at a glance next to a dozen others, so precision is
 * traded for scannability: two significant parts at most, and a unit that changes
 * with the magnitude rather than a long string of zeroes.
 */

/// Seconds as "3 h 12 min" / "12 min" / "48 s". Anything under a second reads as
/// nothing rather than "0 s" — a rounding artefact is not information.
function duration(seconds, tr) {
    const s = Math.round(seconds ?? 0);
    if (s <= 0)
        return "—";
    if (s < 60)
        return say(tr, "%1 s", s);
    const minutes = Math.floor(s / 60);
    if (minutes < 60)
        return say(tr, "%1 min", minutes);
    const hours = Math.floor(minutes / 60);
    const rest = minutes % 60;
    return rest === 0 ? say(tr, "%1 h", hours) : say(tr, "%1 h %2 min", hours, rest);
}

/// Compact form for chart axes and dense rows: "3h12", "12m", "48s".
function durationShort(seconds, tr) {
    const s = Math.round(seconds ?? 0);
    if (s <= 0)
        return "";
    if (s < 60)
        return say(tr, "%1s", s);
    const minutes = Math.floor(s / 60);
    if (minutes < 60)
        return say(tr, "%1m", minutes);
    const hours = Math.floor(minutes / 60);
    const rest = minutes % 60;
    return rest === 0 ? say(tr, "%1h", hours) : say(tr, "%1h%2", hours, rest);
}

/// Watt-hours, switching to mWh below 1 Wh. Battery figures span three orders of
/// magnitude between a daemon and a browser, so a fixed unit would waste the column.
function energy(wh) {
    const value = wh ?? 0;
    if (value <= 0)
        return "—";
    if (value < 0.001)
        return "<1 mWh";
    if (value < 1)
        return `${Math.round(value * 1000)} mWh`;
    if (value < 10)
        return `${value.toFixed(2)} Wh`;
    return `${value.toFixed(1)} Wh`;
}

function energyFromMj(mj) {
    return energy((mj ?? 0) / 3600000);
}

/// MiB as stored by the sampler.
function memory(mib) {
    const value = mib ?? 0;
    if (value <= 0)
        return "—";
    if (value < 1024)
        return `${Math.round(value)} MiB`;
    return `${(value / 1024).toFixed(1)} GiB`;
}

/// Bytes in decimal SI units ("840 kB", "1.2 GB"), as network data is quoted: a
/// gigabyte of traffic is 10^9 bytes, unlike a gibibyte of memory.
function bytes(b) {
    const value = b ?? 0;
    if (value <= 0)
        return "—";
    const units = ["B", "kB", "MB", "GB", "TB"];
    let unit = 0;
    let scaled = value;
    while (scaled >= 1000 && unit < units.length - 1) {
        scaled /= 1000;
        unit++;
    }
    if (unit === 0)
        return `${Math.round(scaled)} B`;
    return `${scaled < 10 ? scaled.toFixed(1) : Math.round(scaled)} ${units[unit]}`;
}

/// KiB as stored by the sampler.
function bytesFromKib(kib) {
    return bytes((kib ?? 0) * 1024);
}

function count(n) {
    return (n ?? 0) <= 0 ? "—" : `${Math.round(n)}`;
}

/// "14:00" for an hour-of-day bucket index.
function hourLabel(hour) {
    return `${hour < 10 ? "0" : ""}${hour}:00`;
}

/// Day of month for a "YYYY-MM-DD" key. `withMonth` spells the month out as well,
/// for the days one starts and for the ends of the range — a bare number repeats
/// every four weeks and never says which side of a boundary it falls on.
function dayLabel(dateKey, withMonth, format) {
    const parts = dateKey.split("-");
    const day = parseInt(parts[2]);
    if (!withMonth)
        return `${day}`;
    return format(new Date(parseInt(parts[0]), parseInt(parts[1]) - 1, day), "d MMM");
}
