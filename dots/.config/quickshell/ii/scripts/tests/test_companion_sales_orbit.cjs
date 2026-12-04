const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const p = vm.createContext({Math});
vm.runInContext(fs.readFileSync(path.resolve(__dirname, '../../modules/ii/aiCompanion/CompanionPlacement.js'), 'utf8').replace(/^\.pragma library\s*/, ''), p);
const bounds = {x: 0, y: 0, width: 1920, height: 1080};
// Without the sales button nothing moves.
assert.equal(p.orbitOffsets(960, 300, bounds, false).length, 4);
assert.equal(p.orbitOffsets(960, 300, bounds, true).length, 5);
// Open space and both side edges, where the orb normally sits.
for (const x of [50, 70, 100, 300, 960, 1620, 1820, 1850, 1870]) {
    for (const y of [150, 300, 700, 900]) {
        for (const screen of [false, true]) {
            const all = p.orbitOffsets(x, y, bounds, screen, true);
            const shown = screen ? all : all.filter((_, slot) => slot !== 4);
            const size = screen ? 40 : 44;
            const spots = shown.map(s => ({x: Math.max(24, Math.min(1896, x + s.x)), y: Math.max(24, Math.min(1056, y + s.y))}));
            for (let i = 0; i < spots.length; i++)
                for (let j = i + 1; j < spots.length; j++) {
                    const gap = Math.hypot(spots[i].x - spots[j].x, spots[i].y - spots[j].y);
                    assert.ok(gap >= size - 1, `overlap at ${x},${y} screen=${screen}: ${gap.toFixed(1)}`);
                }
        }
    }
}
console.log('Orb ring with the sales button: no overlap in the open or at the sides');
