// RECORD_EVIDENCE=path also writes the evidence cells the tracker and checker were fed (for `ii-tilawa replay`).
// Dumps the research session's events as JSON lines (position, checker and capabilities), one per line:
//   TILAWA_MANIFEST=manifest.json node session-oracle.mjs in.wav out.jsonl [chunkSamples] [free|surah:from-to]
import fs from "node:fs";
const E = process.env.TILAWA_ENGINE || process.env.HOME + "/.local/share/ii-quran/tilawa-engine";
const CORE = fs.realpathSync(E + "/node_modules/@tilawa/core");
const ort = await import("file://" + E + "/node_modules/onnxruntime-web/dist/ort.all.bundle.min.mjs");
const { createEngine } = await import("file://" + CORE + "/dist/runtime/session.js");
const { loadReferenceIndex } = await import("file://" + CORE + "/dist/engine/index.js");
const { ortBackend } = await import("file://" + CORE + "/dist/runtime/ort.js");
ort.env.wasm.wasmPaths = "file://" + E + "/assets/";
ort.env.wasm.numThreads = 1;
const manifest = JSON.parse(fs.readFileSync(process.env.TILAWA_MANIFEST));
const bytes = new Uint8Array(fs.readFileSync(E + "/assets/model-store/" + fs.readdirSync(E + "/assets/model-store")[0]));
const backend = await ortBackend(ort, bytes, "onnxruntime-web/wasm", { executionProviders: ["wasm"] });
const reference = loadReferenceIndex(JSON.parse(fs.readFileSync(CORE + "/assets/ref-v3.json")));
const phrases = JSON.parse(fs.readFileSync(CORE + "/dist/engine/phrases-v1.json"));
const model = { manifest, backend, supported: manifest.supported };
const engine = createEngine({ reference, phrases, model, recordEvidence: !!process.env.RECORD_EVIDENCE });
const [inp, outp, chunk = "3200", mode = "free"] = process.argv.slice(2);
let session;
if (mode === "free") session = engine.startFreeRecitation();
else {
  const [s, r] = mode.split(":");
  const [from, to] = r.split("-").map(Number);
  session = engine.startMemorization({ surah: Number(s), fromAyah: from, toAyah: to });
}
const buf = fs.readFileSync(inp);
let at = 12, off = -1, len = 0;
while (at + 8 <= buf.length) { const id = buf.toString("latin1", at, at + 4), n = buf.readUInt32LE(at + 4); if (id === "data") { off = at + 8; len = Math.min(n, buf.length - off); break; } at += 8 + n + (n & 1); }
const pcm = new Int16Array(buf.buffer.slice(buf.byteOffset + off, buf.byteOffset + off + (len & ~1)));
const samples = Float32Array.from(pcm, (v) => v / 32768);
const out = fs.createWriteStream(outp);
const dump = (events) => { for (const e of events) out.write(JSON.stringify(e) + "\n"); };
for (let o = 0; o < samples.length; o += Number(chunk)) dump(await session.pushAudio(samples.subarray(o, o + Number(chunk)), 16000));
dump(await session.end());
out.end();
if (process.env.RECORD_EVIDENCE) fs.writeFileSync(process.env.RECORD_EVIDENCE, session.evidence().map((e) => JSON.stringify(e)).join("\n") + "\n");
