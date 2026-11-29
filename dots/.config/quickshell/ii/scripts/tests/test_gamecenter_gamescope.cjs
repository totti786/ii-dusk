// The argument editing behind the gamescope picker (apps/gamecenter/GcGamescope.js).
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../../apps/gamecenter/GcGamescope.js"), "utf8");
const context = vm.createContext({});
vm.runInContext(source.replace(".pragma library", ""), context);
const { get, set } = context;
const base = "-W 1920 -H 1080 -f";

assert.equal(get(base, "outputWidth"), "1920");
assert.equal(get(base, "fullscreen"), true);
assert.equal(get(base, "gameWidth"), null);
assert.equal(set(base, { gameWidth: 1280, gameHeight: 720 }), `${base} -w 1280 -h 720`);
assert.equal(set(base, { outputWidth: 1600, outputHeight: 900 }), "-W 1600 -H 900 -f");
assert.equal(set(base, { fullscreen: false, borderless: true }), "-W 1920 -H 1080 -b");
assert.equal(set(set(base, { filter: "fsr" }), { filter: "" }), base);
assert.equal(get("--filter=fsr -W1920", "filter"), "fsr");
assert.equal(get("--filter=fsr -W1920", "outputWidth"), "1920");
assert.equal(set("--filter=nis -F fsr -x", { filter: "sgsr" }), "-F sgsr -x");
assert.equal(get("-F nis -F fsr", "filter"), "fsr");
// Unknown options and quoting are kept
assert.equal(set('--cursor "/a b/c.png" -o 30', { refresh: 60 }), '--cursor "/a b/c.png" -o 30 -r 60');
assert.equal(get("--force-grab-cursor", "fullscreen"), null);
assert.equal(get("--force-windows-fullscreen", "fullscreen"), null);
assert.equal(get("--framerate-limit 30", "filter"), null);
assert.equal(set("", { sharpness: 0 }), "--sharpness 0");
assert.equal(get("--fsr-sharpness 5", "sharpness"), "5");
console.log("gamecenter gamescope arguments: ok");
