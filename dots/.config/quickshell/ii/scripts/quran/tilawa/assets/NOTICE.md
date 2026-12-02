# Recitation tracking data

These files are used by `ii-tilawa` (the Rust port of the Tilawa engine, https://github.com/yazinsai/tilawa, MIT).

- `ref-v3.json`, `phrases-v1.json`: from `@tilawa/core` 2.0.0 (MIT). The reference is phonemized from the Uthmani text of **Tanzil** (https://tanzil.net) with `quran-transcript` (MIT). The Quran text is reproduced as Tanzil asks: verbatim, with Tanzil as its source.
- `manifest.json`: the description of the model `tilawa-v2-full-c16-l128-int8`.
- The model itself (`model.onnx`, 68 MB) is not shipped. It is downloaded once from https://tilawa.dev, checked against its SHA-256 and kept in `~/.local/share/ii-quran/tilawa/`. Its weights are released under **CC BY 4.0** and were trained on tarteel-ai/tlog (CC-BY-4.0) and other open sources listed in `manifest.json` (`trainingSources`).
- Inference: ONNX Runtime (MIT).
