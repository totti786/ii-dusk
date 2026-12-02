// Prints the checker's leaf-module outputs as JSON, for `ii-tilawa selftest` to be diffed against (tools/compare-selftest.py).
//   node selftest-oracle.mjs out.json
import fs from "node:fs";
const E = process.env.TILAWA_ENGINE || process.env.HOME + "/.local/share/ii-quran/tilawa-engine";
const CORE = fs.realpathSync(E + "/node_modules/@tilawa/core");
const imp = (p) => import("file://" + CORE + "/dist/engine/" + p);
const { loadReferenceIndex } = await imp("index.js");
const { lexicalWords, hardConsonantEdits } = await imp("checker-lexical.js");
const { maddSites } = await imp("madd-drops.js");
const { formulaSlots } = await imp("formula-slots.js");
const { legalForms } = await imp("boundary-windows.js");
const { parallelPaths } = await imp("parallel-phrases.js");
const { channelFromCounts, spanLogP } = await imp("noisy-channel.js");
const { LISTENER_CHANNEL } = await imp("listener-channel.js");
const { surplusNasal } = await imp("seam-excision.js");
const { waqfMarked, procliticOnset } = await imp("mushaf-marks.js");
const index = loadReferenceIndex(JSON.parse(fs.readFileSync(CORE + "/assets/ref-v3.json")));
const W = index.words, N = W.length;
const ph = (i) => (i >= 0 && i < N ? index.phonemes.slice(W[i].start, W[i].end) : undefined);
const out = {};
const m = maddSites(index);
out.munfasil = [...m.munfasil].sort((a, b) => a[0] - b[0]);
out.drops = [...m.drops].sort((a, b) => a[0] - b[0]).map(([k, d]) => [k, d.next, d.alt]);
out.formula = [...formulaSlots(index)].sort((a, b) => a[0] - b[0]).map(([k, f]) => [k, f]);
out.legal = []; for (let i = 0; i < N; i += 41) out.legal.push([i, legalForms(index, i)]);
const pp = parallelPaths(index);
out.parallel = [...pp].sort((a, b) => a[0] - b[0]).map(([k, l]) => [k, l.map((p) => [p.start, p.word, p.written, p.alt, p.altWord])]);
out.marks = []; for (let i = 0; i < N; i += 7) out.marks.push((waqfMarked(i) ? 1 : 0) + (procliticOnset(i) ? 2 : 0));
const lex = lexicalWords(index);
const ch = channelFromCounts(LISTENER_CHANNEL);
out.nasal = []; out.pairs = []; out.dropped = [];
for (let wi = 0; wi < N; wi += 53) {
  const own = ph(wi), n1 = ph(wi + 1) ?? "", p1 = ph(wi - 1);
  out.dropped.push([wi, lex.droppedSuffixes(wi)]);
  const cands = [own.slice(0, -1), own.slice(0, -2), own.slice(0, -3), own + n1.slice(0, 2), own + "ا", own.slice(1), n1, ph(Math.min(wi + 7, N - 1)), own.slice(0, -1) + "ن", own.replace(/َ/g, "ُ"), own.replace(/ن/g, "ں")];
  for (const h of cands) {
    const e = lex.ending(wi, h);
    out.pairs.push([wi, h,
      lex.matches(wi, h) ? 1 : 0,
      e ? (e.observedConsonant ? 1 : 0) : null,
      lex.surplusWord(wi, h),
      lex.fragmentOfSeam(wi, h) ? 1 : 0,
      lex.alternative(wi, h, { before: p1, after: ph(wi + 1) }) ? 1 : 0,
      lex.alternative(wi, h) ? 1 : 0,
      hardConsonantEdits(own, h),
      spanLogP([...h], [...own], ch)]);
    out.nasal.push([h, surplusNasal(h)]);
  }
}
fs.writeFileSync(process.argv[2], JSON.stringify(out));
console.log("pairs", out.pairs.length, "parallel keys", out.parallel.length, "drops", out.drops.length);
