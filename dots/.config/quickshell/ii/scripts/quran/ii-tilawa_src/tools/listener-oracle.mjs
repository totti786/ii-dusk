// Run in any cwd: TILAWA_MANIFEST=manifest.json node listener-oracle.mjs ...
// Dumps the research listener's evidence per push as JSON lines: node listener-oracle.mjs in.wav out.jsonl [chunkSamples]
import fs from "node:fs";
const E = process.env.TILAWA_ENGINE || process.env.HOME + "/.local/share/ii-quran/tilawa-engine";
const CORE = (await import("node:fs")).realpathSync(E + "/node_modules/@tilawa/core");
const ort = await import("file://" + E + "/node_modules/onnxruntime-web/dist/ort.all.bundle.min.mjs");
const { createListener } = await import("file://" + CORE + "/dist/runtime/listener.js");
const { ortBackend } = await import("file://" + CORE + "/dist/runtime/ort.js");
ort.env.wasm.wasmPaths = "file://" + E + "/assets/";
ort.env.wasm.numThreads = 1;
const tier = { manifest: JSON.parse(fs.readFileSync(process.env.TILAWA_MANIFEST)), supported: [] };
const bytes = new Uint8Array(fs.readFileSync(E + "/assets/model-store/" + fs.readdirSync(E + "/assets/model-store")[0]));
const backend = await ortBackend(ort, bytes, "onnxruntime-web/wasm", { executionProviders: ["wasm"] });
const [inp, outp, chunk] = [process.argv[2], process.argv[3], Number(process.argv[4] ?? 3200)];
const buf = fs.readFileSync(inp);
let at = 12, off = -1, len = 0;
while (at + 8 <= buf.length) { const id = buf.toString("latin1", at, at + 4), n = buf.readUInt32LE(at + 4); if (id === "data") { off = at + 8; len = Math.min(n, buf.length - off); break; } at += 8 + n + (n & 1); }
const pcm = new Int16Array(buf.buffer.slice(buf.byteOffset + off, buf.byteOffset + off + (len & ~1)));
const samples = Float32Array.from(pcm, (v) => v / 32768);
const L = createListener({ manifest: tier.manifest, backend, supported: tier.supported }, { posteriors: true, heads: true });
const out = fs.createWriteStream(outp);
const dump = (e) => out.write(JSON.stringify(e) + "\n");
for (let o = 0; o < samples.length; o += chunk) {
  const e = await L.push(samples.subarray(o, o + chunk), 16000);
  dump(e);
}
dump(await L.end());
out.end();
console.log("frames", L.frames);
