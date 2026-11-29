.pragma library

// Rules for .desktop files, shared by the views and the file manager itself

function isExecutable(e) {
    return /[xst]/.test(String(e?.mode ?? "").slice(1));
}

// An executable launcher is shown as an app, without its extension. Display only: the file
// keeps its name, and renaming shows all of it.
function displayName(e) {
    const name = String(e?.name ?? "");
    if (e?.mime !== "application/x-desktop" || e.isDir || !isExecutable(e))
        return name;
    return name.replace(/(.)\.desktop$/i, "$1");
}
