.pragma library

// "Allow for this task": which later desktop calls may run without their own card.
// The grant is one window, for one reply, for a limited number of actions and minutes.
// Anything not recognised as harmless still asks.

var ACTIONS = 30;
var MINUTES = 10;

// A terminal runs what is typed, and these hold secrets or are the shell and the system asking.
var GUARDED_APPS = /alacritty|kitty|foot|wezterm|konsole|terminal|ghostty|xterm|quickshell|polkit|pinentry|keepass|bitwarden|1password|seahorse|keyring/i;

// Wording that sends, pays, deletes, publishes, signs away or confirms. Whole words.
var RISKY = new RegExp("\\b(send|submit|post|publish|reply|share|forward|invite|"
    + "buy|pay|payment|purchase|order|checkout|subscribe|donate|transfer|withdraw|deposit|trade|sell|"
    + "delete|remove|erase|discard|trash|destroy|clear|empty|wipe|format|reset|revoke|drop|kill|close|quit|exit|"
    + "uninstall|install|update|upgrade|run|execute|merge|push|deploy|commit|"
    + "sign ?out|log ?out|sign ?in|log ?in|password|unsubscribe|block|report|leave|end|"
    + "ok|okay|yes|confirm|accept|agree|allow|authori[sz]e|approve|grant|continue|proceed|finish|apply|save|replace|overwrite|move|"
    + "senden|abschicken|kaufen|bezahlen|bestellen|l(ö|oe)schen|entfernen|ja|best(ä|ae)tigen|zustimmen|akzeptieren)\\b", "i");
var RISKY_ARABIC = /(ارسال|ارسل|نشر|مشاركه|رد|شراء|اشتر|دفع|ادفع|طلب|اشتراك|تحويل|سحب|ايداع|بيع|حذف|احذف|مسح|امسح|ازاله|ازل|افراغ|تفريغ|اغلاق|انهاء|خروج|دخول|كلمه المرور|تثبيت|تحديث|تشغيل|تاكيد|اكد|موافق|اوافق|قبول|نعم|متابعه|حفظ|استبدال|نقل|حظر|ابلاغ|مغادره)/;

function normalise(text) {
    return String(text).normalize("NFKC")
        .replace(/[\u064B-\u065F\u0670\u0640]/g, "")
        .replace(/[\u0622\u0623\u0625]/g, "\u0627")
        .replace(/\u0629/g, "\u0647")
        .replace(/_/g, " ");
}

/** Whether pressing something with this name can be left unasked. Icons and unknown scripts cannot. */
function harmlessLabel(label) {
    if (typeof label !== "string")
        return false;
    var text = normalise(label).trim();
    var readable = text.match(/[A-Za-z0-9\u00C0-\u024F\u0620-\u064A\u0660-\u0669]/g);
    if (!readable || (readable.length < 2 && !/^[0-9\u0660-\u0669]$/.test(text)))
        return false;
    return !RISKY.test(text) && !RISKY_ARABIC.test(text);
}

var KEYS = /^\s*(SHIFT)?\s*,\s*(TAB|UP|DOWN|LEFT|RIGHT|HOME|END|PAGE_?UP|PAGE_?DOWN|ESCAPE)\s*$/i;

/** Whether this one call is harmless inside the window it names. */
function harmless(tool, input) {
    if (!input || !/^0x[0-9a-fA-F]+$/.test(String(input.window || "")))
        return false;
    if (tool === "desktop_capture")
        return true;
    if (tool === "desktop_activate") {
        var names = Array.isArray(input.names) ? input.names : [input.name];
        return names.length > 0 && names.every(harmlessLabel);
    }
    if (tool !== "desktop_input" || input.x !== undefined || input.y !== undefined)
        return false;
    var marked = input.mark !== undefined && input.mark !== null;
    switch (input.action) {
    case "focus":
        return true;
    case "click":
    case "double_click":
        return marked && harmlessLabel(input.label);
    case "scroll":
        return true;
    case "type":
        // A line break or Tab can send a form or move to a button, so those ask.
        return typeof input.text === "string" && input.text.length <= 500 && !/[\u0000-\u001F\u007F\u2028\u2029]/.test(input.text)
            && (!marked || harmlessLabel(input.label));
    case "key":
        return KEYS.test(String(input.key || ""));
    }
    return false; // drag moves things, and move needs coordinates
}

/** Whether a card for this call may offer the task grant. */
function offerable(tool, input, windowClass) {
    return !!windowClass && !GUARDED_APPS.test(windowClass) && harmless(tool, input);
}

function create(input, windowClass, owner, now) {
    return {window: String(input.window), windowClass: windowClass, owner: owner, left: ACTIONS, until: now + MINUTES * 60000};
}

function covers(grant, tool, input, windowClass, owner, now) {
    return !!grant && grant.owner === owner && grant.left > 0 && now < grant.until
        && String(input && input.window) === grant.window && windowClass === grant.windowClass
        && offerable(tool, input, windowClass);
}
