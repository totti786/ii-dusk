# On-device Quran recitation tracking (Tilawa) — handover

*December 2026. Feature: recite from memory, the mushaf follows you word by word and flags memorization mistakes. Runs entirely on-device through the Tilawa engine, integrated into the ii QuickShell Quran reader.*

## What was built

The Quran app can now track the user's own recitation. The Tilawa v2 engine (`@tilawa/core`, MIT, models CC-BY-4.0) runs as a Node sidecar; the microphone is captured with PipeWire; the mushaf highlights the recited word in real time and tints confirmed mistakes per error class. Nothing ships with the configs: engine and model are runtime downloads behind an explicit first-use confirmation.

```
QuranReader.qml ── QuranRecite.qml ── Process(stdin/stdout JSON lines) ── tilawa.mjs ── @tilawa/core
     (UI)              (tracker)              (line protocol)             (sidecar)       (wasm ONNX)
                                                                         └─ pw-record ── mic
```

## Files

**In the dots repo** (`~/Projects/ii-dusk/dots/.config/quickshell/ii/`, deployed to `~/.config/quickshell/ii/` by rsync — repo is the source of truth):

| File | Role |
|---|---|
| `scripts/quran/tilawa/tilawa.mjs` | The sidecar: line protocol, engine install/bootstrap, model cache, mic capture, reference text attachment |
| `modules/ii/quran/QuranRecite.qml` | Tracker: spawns the sidecar, translates events into word keys, alignment, mistake bookkeeping, `phase` state machine |
| `modules/ii/quran/QuranReader.qml` | Recite pill in the top bar, `R` key, first-use prompt panel, mistake chips strip, page-follow, player/tracker multiplexing |
| `modules/ii/quran/QuranPageView.qml` | Per-class mistake tints on the mushaf (QCF word-level + Hafs ayah-level) |
| `modules/ii/quran/QuranCore.js` | `MISTAKE_KINDS` / `mistakeKind()` — error class → mark kind |
| `defaults/dependencies.json` | Optional feature `quran-recite` (needs `node`, `pw-record` binaries) |

**Runtime data** (not in the repo, created on first use):

- `~/.local/share/ii-quran/tilawa-engine/` — the engine install: `node_modules` (28 MB: `@tilawa/core` + pruned `onnxruntime-web`), `assets/` (28 MB wasm pair + `model-store/` with the 65 MB model), `entry-web.mjs` (generated shim), `wasm-test.mjs` (diagnostic). **Total ≈ 119 MB.**
- There is deliberately nothing in `~/.cache/tilawa` (that was the native-runtime path; removed).

## Sidecar protocol

JSON lines both ways, same pattern as the mpv IPC and `mpris.py`.

**In (stdin):** `{"cmd":"start","mode":"free"}` · `{"cmd":"start","mode":"passage","surah":N,"from":N,"to":N}` · `{"cmd":"stop"}` · `{"cmd":"install"}` (first use only) · `{"cmd":"dismiss"}` · `{"cmd":"dispose"}`

**Out (stdout):**

- `status` — `booting → needs-install → installing → loading (progress) → ready → listening → ready`; `error` carries a message
- `capabilities` — model id, supported/unsupported error classes
- `words` — full reference word list of an ayah, sent once before anything needs it (QML alignment runs over both lists from the start)
- `position` — `observed[{word:{surah,ayah,word,text},confidence}]`, `state` (`acquiring|locked|ambiguous|lost`), `expected` (passage mode); each word carries the Tanzil text from `ref-v3.json`
- `checker` — mistakes, `state` `suspected → confirmed | resolved | uncertain`, `errorClass`, `location:{surah,ayah,word,text}`, `expected`/`observed` phonemes, stable `id`, `occurrence`
- `session` — `ended` with the final mistakes list

Lifecycle: the sidecar stays alive across sessions (engine loads once); closing stdin or killing the process tears it down. `QuranRecite` kills it when the reader closes, which stops the microphone.

## Engine & runtime decisions

- **WASM backend of `onnxruntime-web` 1.30.0, not `onnxruntime-node`.** The native package ships every OS/arch plus a 271 MB CUDA provider (566 MB before pruning) and adds pnpm build-script pain. The wasm pair (28 MB) works under Node via `ort.env.wasm.wasmPaths = "file://<assets>/"`, `numThreads = 1`. Measured **5.7× realtime** on a full surah take — the same backend the tilawa.dev browser demo runs live. Trade: ~9 s boot vs 1.4 s native, hidden by preloading (below).
- **Model cache through the engine's own path:** `loadWebModel({ storage })` gets a disk-backed `ModelStorage` (`assets/model-store/`, keys sanitized `[^A-Za-z0-9._@-]→_`). The engine fetches from `https://tilawa.dev/v2/` (registry `base` is page-relative; the sidecar rewrites each tier's base to absolute), verifies sha256, writes through to disk, and reports `onProgress` as `loading` status. Downloads are not resumable across restarts (partial files are deleted and refetched) — fine in practice since the sidecar stays alive.
- **Install bootstrap** (`ensureDeps`): `pnpm add @tilawa/core@^2.0.1 onnxruntime-web@1.30.0` (npm fallback; npm is not installed on this machine). Then `unpackOrt()` copies the wasm pair (`ort-wasm-simd-threaded.jsep.{mjs,wasm}`) out of the package dist into `assets/` and prunes the dist to `ort.all.bundle.min.mjs` + `ort.node.min.js` (the package ships ~136 MB of unused variants). Readiness = files exist **and** `import('onnxruntime-web/all')` + `import('@tilawa/core')` succeed in the deps dir.
- **pnpm 12 gotchas that shaped this code:** `pnpm add` exits 1 with `ERR_PNPM_IGNORED_BUILDS` even when files land (so the check is the import, not the exit code); `onlyBuiltDependencies` lives in `pnpm-workspace.yaml` and is still ignored on `add` (kept as policy for the future; nothing builds now). `pnpm approve-builds <pkg>` works non-interactively with explicit package args.
- The `@tilawa/core` repo also has a browser/web build and a React Native entry (experimental). The repo's Python is research/training harness only — there is no Python runtime port, which is why the shell's existing Python onnxruntime (kokoro TTS, openWakeWord, depth) can't be reused.

## QML integration notes

- **State is `phase`, not `state`** — `state` is reserved by `QQuickItem`. Values: `idle | needs-install | loading | ready | listening | error`. `listening` is derived.
- **Word alignment:** engine word indexes are Tanzil-based; the reader lends `localWordsFor` (page words, same lambda it gives the player). `QuranRecite.localIndex()` maps through `Core.alignWordIndexes(local, refWords)` per ayah, cached; falls back to `word − 1` while the ref list hasn't arrived.
- **Highlight multiplexing:** while tracking, the tracker's `currentKey`/`activeWordKey`/`mistakeKeys` replace the player's in both page views and the translation view. Starting recitation stops the audio player first (the mic would otherwise track mpv's output).
- **Page follow:** `ayahStarted(surah, ayah)` fires only on `locked` positions (never while `ambiguous`); honours `Config.options.quran.followAudio`, same as the player.
- **Mistakes:** `mistakeKeys` maps page key → error class. Kinds 4–7 in `QuranPageView`'s mark system: `wrong_word` filled theme-red, `omitted_word` amber **outline** (the gap it left), `added_word` teal, `skipped_passage` violet. Hafs fallback tints the whole ayah. Chips strip (bottom of the page area) shows up to 4 with the same hues; `resolved` events remove notes.
- **First use:** `needs-install` shows the prompt panel under the page ("about 120 MB, downloaded once…") with Download once / Not now. "Not now" → `dismiss` → sidecar exits, phase back to `idle`. After confirm, a `start` queued as `pendingStart` fires automatically when the engine is ready.
- **Preload:** `QuranReader.Component.onCompleted → recite.preload()` spawns the sidecar (no mic) so the ~9 s wasm boot happens while the reader is opening.
- **Keys:** `R` toggles recitation (`toggleRecite`); Space still plays, N/P step, B bookmarks.

## Verified

- Full Al-Fatiha take through free recitation: locks on (~1 s), word-by-word to 1:7:9, confidence 0.87–1.0, zero mistakes — native and wasm paths
- Wrong passage audio (Ayat al-Kursi against declared Fatiha): checker events flow (`suspected → uncertain`, phonemes attached)
- Real microphone through `pw-record` (the exact production path): clean session start/stop
- Cold bootstrap from an empty `XDG_DATA_HOME`: confirm → install → model download with progress → ready, 119 MB total
- Sidecar wav-mode regression: 36 position events per run
- `qmllint` clean on all touched files (remaining warnings are pre-existing shell import-path noise)

Quick diagnostics:

```sh
# engine only (no mic), full take, watch the event stream
printf '{"cmd":"start","mode":"free"}\n' | sleep 4 && ... \
  node ~/.config/quickshell/ii/scripts/quran/tilawa/tilawa.mjs --wav take.wav
# faster: keep stdin open, then {"cmd":"stop"}
```

## Known limitations

- No pronunciation/tajweed grading — the model doesn't do it (its `unsupported` list: short vowels, madd, shadda, letter-pair confusions). It grades *what* was recited, not *how*.
- Fast *hadr* recitation and kids' voices not supported by the model.
- `skipped_passage` tints only the word where the skip was detected, not the whole span.
- Model downloads restart from zero if the sidecar dies mid-download.
- `Translation.tr` keys are English fallbacks; no `.ts` translations were added.

## Future work

- **Passage-bound sessions** (`mode:"passage"` already in the sidecar) — bind tracking to the displayed spread, surface the `expected` word, stop at the passage end.
- **Session summaries** — `ayahsRecited` + mistake counts as a recitation log/heatmap.
- **Settings integration** — a Quran card shaped like `DictationConfig` (voxtype pattern): engine state, download, delete model, tier choice; would replace the inline prompt.
- **`lite` tier** — 25 MB model, near-identical accuracy (93.3% precision / 80.0% recall vs full's 91.9/81.4): one-line change (`tier` in `loadWebModel`), would cut total to ~75 MB.
- **Upstream asks:** WASM-in-Node support for `@tilawa/core` (already proven feasible — the sidecar does it manually); Python runtime to reuse the shell's venv onnxruntime; resumable model downloads.
- Translation keys for the new UI strings.

## Rust port (in progress)

Goal: drop `nodejs`/`npm` and the 56 MB of runtime downloads. Node stays the shipping path until the Rust helper passes the gate.

**Runtime decision (measured 2026-12-02, scratchpad spikes):** `tract` (pure Rust, musl) loads and runs the int8 model but is ~270 ms per 320 ms chunk with a 23 s optimise at load. `ort` 2.0.0-rc.10 with `download-binaries` is ~25 ms per chunk (≈12.8× realtime on one thread), loads in 0.64 s, and links ONNX Runtime into the binary (21 MB stripped, dynamic glibc + libstdc++, so it joins `health_watch` as a non-musl helper).

**Crate:** `scripts/quran/ii-tilawa_src/` (binary `quran/ii-tilawa`, in `HELPERS` of `rust-helpers.sh`, not yet in `PREBUILT`, so nothing is published). Stages:

1. **Listener — done.** `fbank.rs`, `snr.rs`, `heads.rs`, `listener.rs`, `backend.rs` (ort), `evidence.rs`; `ii-tilawa listen --model --manifest --wav` prints one evidence JSON line per 200 ms push. Port of `runtime/{fbank,snr,listener}.ts` and `HeadsBuffer`.
2. **Tracker — done.** `tracker.rs` (+ `reference`, `align`, `fuzzy`, `local`, `slots`, `hypotheses`, `ctc`, `events`, `session` with the evidence grid). `ii-tilawa track` runs wav → listener → grid → tracker and prints position events; `ii-tilawa replay` feeds recorded evidence cells straight to the tracker. Left out on purpose: the debug `trace` option, `prior`/`priorRange` (the session never sets them) and the posterior-reranking path (`trackerInput` strips posteriors, so it is never active in a session).
3. Checker (`checker.ts` 2.7k lines, `checker-lexical`, `noisy-channel`, `gap-decode`, …) → `checker` events. Not started.
4. Sidecar line protocol, model/reference download (`ref-v3.json` 8.5 MB, licence unchecked), mic via `pw-record`, `QuranRecite.qml` spawns the helper, then CI (`dusk-helpers.yml` glibc target) and `PREBUILT`.

**Parity oracle:** `ii-tilawa_src/tools/listener-oracle.mjs` runs the research listener (WASM) on a wav and dumps the same JSON; `tools/compare-listener.py a.jsonl b.jsonl` compares per field. Needs `TILAWA_MANIFEST=<manifest.json>` (dump `MODEL_REGISTRY.tiers[full].manifest` from the engine dir). Wavs: 16 kHz mono 16-bit; mind the `LIST` chunk, the header is not 44 bytes.

**Stage 2 result:** with the evidence the Node session recorded (`RECORD_EVIDENCE=… tools/session-oracle.mjs`, then `ii-tilawa replay`), position events match the Node tracker exactly (1e-6) on Fatiha (4 events), the 52 s Fatiha take (36) and Kursi (51). End to end from audio (`ii-tilawa track`) the same takes match except one event that is 1 frame (40 ms) off on the Fatiha take, from the int8 numerics below.

**Test tools** (`ii-tilawa_src/tools/`): `session-oracle.mjs` (Node session events, `RECORD_EVIDENCE` for the cells), `compare-events.py` (exact words/states, numeric tolerance), `make-takes.py` (splices a clean take at word boundaries into omit/add/wrong/repeat/skip/tail variants with known mistakes, for checker parity), `listener-oracle.mjs` + `compare-listener.py` (stage 1).

**Stage 1 result:** fbank is bit-exact (SNR diff 0.00000). Fatiha (6 s): phonemes identical, top-1 id identical on every frame, rank swaps only below p=0.0004. Kursi (52 s): 4 of ~260 chunks differ in a phoneme edge or an extra/missing phoneme at near-undecided frames (post.probs up to 0.31 apart). Cause is int8 kernel numerics (ORT-web WASM 1.30 vs native rc.10); graph optimisation level 0-3 makes no better match (default is closest). Whether it matters is decided by comparing tracker/checker events end to end once those exist, not here.

## Deployment

Edit in `~/Projects/ii-dusk/dots/...`, then `rsync -a` the touched dirs to `~/.config/quickshell/ii/` (the live config is a plain copy, not a symlink — **stale live copies were the cause of one confusing test round**). Quickshell picks up file changes automatically.

Disposable artifacts from this work: `/tmp/opencode/tilawa` (upstream clone), `/tmp/opencode/ort-test`, `/tmp/opencode/fake*` (bootstrap test homes).

## Rust port: stage 3 (checker) result, 2026-12-02

`ii-tilawa` now runs the whole engine: listener, tracker and checker, wired into `Session` in `session.rs` in the same order as `session.ts`. `track` and `replay` accept `--declared S:FROM-TO` for memorization.

- Recorded evidence replayed through tracker + checker matches the Node oracle exactly on 14 memorization takes and 3 free takes (event ids, times, confidences).
- Full audio through ORT gives the same events (count, words, states, classes) on 7 takes. Confidences differ by up to 0.004 and some timestamps by one 40 ms frame: ORT versus WASM numeric noise.
- Left out on purpose: seam insertion/excision in `judge` (never active without auxiliary certificates), `durations()`, session.ts end-of-session auxiliary review.
- Still to test: a wrong declared passage, the other 7 takes through audio, long sessions that exercise commit.
- Next is stage 4: the line protocol for `QuranRecite.qml`, model and reference download with the ref-v3 licence check, `pw-record` capture, removing nodejs/npm from `dependencies.json`, a glibc CI target and `PREBUILT`.


## Rust port: stage 4 (shipping) result, 2026-12-02

The shell now runs `scripts/quran/ii-tilawa serve --assets scripts/quran/tilawa/assets`; `tilawa.mjs` is deleted and nodejs/npm are gone from the Quran entry in `defaults/dependencies.json`.

- **Protocol:** `serve` speaks the old sidecar's JSON lines unchanged (`start` free/passage, `install`, `stop`, `dismiss`, `dispose`; `status`, `words`, `position`, `checker`, `session`). `QuranRecite.qml` changed only in how it spawns the process. A missing binary shows an error with the `rust-helpers.sh install ii-tilawa` command.
- **Capture:** `pw-record` (raw s16, 16 kHz, 300 ms chunks) read on a thread; stop kills it. Verified: wav mode, live mic start/stop, no leftover process.
- **Files shipped in git:** `scripts/quran/tilawa/assets/` = `ref-v3.json` (8.5 MB), `phrases-v1.json`, `manifest.json`, `NOTICE.md` (Tanzil and CC BY credits). Only the 68 MB model downloads (curl, progress from the part file, SHA-256 checked, `~/.local/share/ii-quran/tilawa/model.onnx`), after the shell asks.
- **No more 56 MB npm/WASM runtime:** the old `~/.local/share/ii-quran/tilawa-engine` can be deleted.
- **Build/CI:** `ii-tilawa` is in `PREBUILT`. It links ONNX Runtime (C++), so `dusk-helpers.yml` builds it natively (x86_64 on ubuntu-22.04, aarch64 on ubuntu-22.04-arm; needs libc and libstdc++) in `build-native`/`publish-native`. **The workflow was not run and its YAML was not validated** (no parser here); check it on the first push to dev.
- **Parity:** 14 memorization takes exact on recorded evidence; full audio through ORT same events, confidences within 0.004 (ORT vs WASM noise).
- **Open:** nothing committed; signing deferred; wrong-passage take only checked for no crash; no long-session test; the QML change is untested in the running shell.
