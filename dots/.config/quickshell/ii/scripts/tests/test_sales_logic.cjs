const assert = require("assert");
const fs = require("fs");
const path = require("path");
const source = fs.readFileSync(path.join(__dirname, "../../services/sales/SalesLogic.js"), "utf8").replace(/^\.pragma library/m, "");
const L = new Function(source + "\nreturn {normalizeTemplate, normalizeStore, blanks, fill, isNameBlank, looksLikeName, isRtl, search, pickForCopy, noteRows, followUpSchedule, draftPrompt, defaults};")();

assert.deepStrictEqual(L.blanks("Hi {name}, {price} for {name} {}"), ["name", "price"]);
assert.deepStrictEqual(L.blanks("مرحباً {الاسم}"), ["الاسم"]);
assert.strictEqual(L.fill("Hi {name}, {price}", {name: " Sara ", price: ""}), "Hi Sara, {price}");
assert.strictEqual(L.fill("{a}", {a: "$& {b}", b: "x"}), "$& {b}");
assert.ok(L.isNameBlank("الاسم") && L.isNameBlank("Name") && !L.isNameBlank("product"));
assert.ok(L.looksLikeName("Sara Ahmad") && L.looksLikeName("سارة"));
for (const bad of ["hunter2!", "a@b.com", "https://x.io", "two\nlines", "", "one two three four five"])
    assert.ok(!L.looksLikeName(bad), bad);
assert.ok(L.isRtl("{name} مرحباً") && !L.isRtl("Hi {الاسم}"));

const store = L.normalizeStore({templates: [{id: "a", body: "x"}, {id: "a", body: "y"}, {body: "  "}], facts: "f"}, 1);
assert.strictEqual(store.templates.length, 2);
assert.notStrictEqual(store.templates[0].id, store.templates[1].id);
assert.strictEqual(store.templates[0].title, "x");

const list = [
    L.normalizeTemplate({id: "1", title: "Greeting", body: "about price"}, 1),
    L.normalizeTemplate({id: "2", title: "Price", body: "hello", uses: 1}, 1),
    L.normalizeTemplate({id: "3", title: "Other", body: "hello", uses: 9}, 1),
];
assert.deepStrictEqual(L.search(list, "price").map(t => t.id), ["2", "1"]);
assert.deepStrictEqual(L.search(list, "").map(t => t.id), ["3", "2", "1"]);
assert.deepStrictEqual(L.search(list, "price zebra"), []);
assert.deepStrictEqual(L.followUpSchedule(2, new Date(2026, 11, 30, 23, 0).getTime()), {date: "2027-01-01", time: "10:00"});
assert.ok(L.draftPrompt(list, "").includes("(none given)"));
assert.ok(L.defaults(1).every(t => L.blanks(t.body).length > 0));
const notes = [
    {id: "old", title: "Sara", notebookId: "s", pinned: false, modified: 1},
    {id: "new", title: "Omar", notebookId: "s", pinned: false, modified: 3},
    {id: "pin", title: "Rules", notebookId: "s", pinned: true, modified: 0},
    {id: "else", title: "Groceries", notebookId: "x", pinned: false, modified: 9},
];
const ids = (q, book) => L.noteRows(notes, q, book, n => n.id === "new" ? "wants a quote" : "").map(n => n.id);
assert.deepStrictEqual(ids("", "s"), ["pin", "new", "old"]);
assert.deepStrictEqual(ids("quote", "s"), ["new"]);
assert.deepStrictEqual(ids("", null), ["pin", "else", "new", "old"]);
assert.deepStrictEqual(ids("", ""), []);
const picks = L.defaults(1).concat([
    L.normalizeTemplate({id: "hello", title: "Welcome", body: "Welcome, {name}!"}, 1),
    L.normalizeTemplate({id: "ar", title: "ترحيب خاص", body: "أهلاً {الاسم}"}, 1),
    L.normalizeTemplate({id: "plain", title: "Bank details", body: "IBAN on request."}, 1),
]);
assert.deepStrictEqual(L.pickForCopy(picks, "welcome", "Sara Ahmad"), {action: "copy", id: "hello", title: "Welcome", text: "Welcome, Sara Ahmad!"});
assert.strictEqual(L.pickForCopy(picks, "ترحيب خاص", "سارة").text, "أهلاً سارة");
assert.deepStrictEqual(L.pickForCopy(picks, "welcome", ""), {action: "fill", id: "hello"});
assert.deepStrictEqual(L.pickForCopy(picks, "price", "Sara"), {action: "fill", id: "example1"});
assert.deepStrictEqual(L.pickForCopy(picks, "bank", "Sara"), {action: "fill", id: "plain"});
assert.strictEqual(L.pickForCopy(picks, "bank", "").action, "copy");
for (const unsure of ["example", "hi", "zebra", ""])
    assert.deepStrictEqual(L.pickForCopy(picks, unsure, "Sara"), {action: "list"}, unsure);
console.log("sales logic ok");
