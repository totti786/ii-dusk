.pragma library
// The words a button shows, for assistive tools and the orb's "click X". A button that draws
// its own label has no accessible name otherwise.

// Icon glyphs are text too ("arrow_back"), so anything with an iconSize is passed over.
function find(item, depth) {
    if (!item || depth > 4)
        return "";
    if (item.iconSize === undefined && typeof item.text === "string") {
        const text = item.text.replace(/<[^>]*>/g, "").trim();
        if (text.length > 0)
            return text.slice(0, 80);
    }
    const children = item.children;
    for (let i = 0; children && i < children.length; i++) {
        const found = find(children[i], depth + 1);
        if (found.length > 0)
            return found;
    }
    return "";
}
