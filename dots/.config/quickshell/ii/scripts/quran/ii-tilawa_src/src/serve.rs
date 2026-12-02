//! `ii-tilawa serve`: the sidecar `QuranRecite.qml` talks to, in Rust. JSON lines on stdin (commands) and stdout (events),
//! the same protocol the old Node sidecar spoke:
//!   {"cmd":"start","mode":"free"} | {"cmd":"start","mode":"passage","surah":2,"from":255,"to":255}
//! `"tajweed":true` on a start also judges pronunciation, a stretch behind (see `tajweed`).
//!   {"cmd":"install"} | {"cmd":"stop"} | {"cmd":"dismiss"} | {"cmd":"dispose"}
//! Test without a microphone: `--wav take.wav`.

use crate::backend::{Backend, Outputs, OrtBackend, Tensor};
use crate::listener::Manifest;
use crate::reference::{load_phrases, ReferenceIndex};
use crate::session::{Event, Session};
use crate::tajweed;
use crate::events::TrackerState;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::mpsc::{channel, Sender};

const MODEL_URL: &str = "https://tilawa.dev/v2/models/tilawa-v2-full-c16-l128-int8/1/model.onnx";
const MODEL_BYTES: u64 = 67_805_289;
const MODEL_SHA256: &str = "755f72bd74d7a1867823ad1a5849c04439454a0fbf571713a49168a01c157f8a";

/// The model, loaded once and lent to each session: loading 68 MB takes about a second, which a start should not pay.
struct Shared(Rc<RefCell<OrtBackend>>);

impl Backend for Shared {
    fn run(&mut self, feeds: &[(&str, &Tensor)]) -> Result<Outputs, String> {
        self.0.borrow_mut().run(feeds)
    }
}

enum Msg {
    Cmd(Value),
    StdinClosed,
    Audio(u64, Vec<f32>),
    AudioEnd(u64, Option<String>),
    Progress(f64),
    Installed(Result<(), String>),
    Tajweed(Value),
    TajweedModel(Result<(), String>),
}

/// The pronunciation check running beside a session: cuts the audio, hands the pieces to a worker thread.
struct Second {
    segmenter: Option<tajweed::Segmenter>,
    worker: Option<Sender<tajweed::Job>>,
    /// Counts the sessions: a stretch judged late must not land in the next one
    session: u64,
    /// The session of each job sent and not yet answered; the worker answers in order
    pending: std::collections::VecDeque<u64>,
    downloading: bool,
}

impl Second {
    fn begin(&mut self, on: bool, dir: &Path, assets: &Path, tx: &Sender<Msg>) {
        self.session += 1;
        self.segmenter = on.then(tajweed::Segmenter::default);
        if !on {
            return;
        }
        if self.worker.is_none() {
            let tx = tx.clone();
            self.worker = Some(tajweed::worker(dir.join(tajweed::MODEL_FILE), assets.join("tajweed-ref.json"), move |v| {
                let _ = tx.send(Msg::Tajweed(v));
            }));
        }
        if tajweed::model_present(dir) {
            emit(json!({ "type": "tajweed-status", "state": "ready" }));
        } else if !self.downloading {
            self.downloading = true;
            emit(json!({ "type": "tajweed-status", "state": "downloading" }));
            let (dir, tx) = (dir.to_path_buf(), tx.clone());
            std::thread::spawn(move || {
                let _ = tx.send(Msg::TajweedModel(tajweed::download(&dir)));
            });
        }
    }

    fn send(&mut self, job: Option<tajweed::Job>) {
        if let (Some(job), Some(w)) = (job, &self.worker) {
            if w.send(job).is_ok() {
                self.pending.push_back(self.session);
            }
        }
    }

    fn follow(&mut self, e: &Event, texts: &Texts) {
        let (Some(seg), Event::Position(p)) = (self.segmenter.as_mut(), e) else { return };
        if p.state != TrackerState::Locked {
            return;
        }
        let Some(c) = p.observed.first() else { return };
        let job = seg.locked(p.time_ms, c.word, c.span.start, |s, a| texts.words_in(s, a));
        self.send(job);
    }

    fn finish(&mut self) {
        let job = self.segmenter.take().and_then(|mut s| s.finish());
        self.send(job);
    }

    /// A worker's answer, with the reference text of each remarked word
    fn answer(&mut self, mut v: Value, texts: &Texts) {
        if self.pending.pop_front() != Some(self.session) {
            return;
        }
        let (surah, ayah) = (v["surah"].clone(), v["ayah"].clone());
        if let Some(words) = v["words"].as_array_mut() {
            for w in words {
                let t = texts.with_text(&json!({ "surah": surah, "ayah": ayah, "word": w["word"] }));
                w["text"] = t["text"].clone();
            }
        }
        emit(v);
    }
}

fn emit(v: Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{v}");
    let _ = out.flush();
}

fn status(state: &str, extra: Value) {
    let mut v = json!({ "type": "status", "state": state });
    if let (Some(o), Some(e)) = (v.as_object_mut(), extra.as_object()) {
        o.extend(e.clone());
    }
    emit(v);
}

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn data_dir() -> PathBuf {
    let base = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("ii-quran").join("tilawa")
}

fn sha256(path: &Path) -> Result<String, String> {
    let out = Command::new("sha256sum").arg(path).output().map_err(|e| format!("sha256sum: {e}"))?;
    String::from_utf8_lossy(&out.stdout).split_whitespace().next().map(str::to_string).ok_or("sha256sum gave no output".into())
}

/// Download the model once (checksummed) into `dir`, reporting progress as the part file grows.
fn install(dir: PathBuf, tx: Sender<Msg>) {
    std::thread::spawn(move || {
        let result = (|| -> Result<(), String> {
            std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            let part = dir.join("model.onnx.part");
            let mut curl = Command::new("curl")
                .args(["-fsSL", "--retry", "3", "-o"])
                .arg(&part)
                .arg(MODEL_URL)
                .stdin(Stdio::null())
                .spawn()
                .map_err(|e| format!("curl: {e}"))?;
            loop {
                if let Some(st) = curl.try_wait().map_err(|e| e.to_string())? {
                    if !st.success() {
                        return Err(format!("download failed ({st})"));
                    }
                    break;
                }
                let have = std::fs::metadata(&part).map(|m| m.len()).unwrap_or(0);
                let _ = tx.send(Msg::Progress(have as f64 / MODEL_BYTES as f64));
                std::thread::sleep(std::time::Duration::from_millis(250));
            }
            if sha256(&part)? != MODEL_SHA256 {
                let _ = std::fs::remove_file(&part);
                return Err("the downloaded model failed its checksum".into());
            }
            std::fs::rename(&part, dir.join("model.onnx")).map_err(|e| e.to_string())
        })();
        let _ = tx.send(Msg::Installed(result));
    });
}

fn recorder(gen: u64, tx: Sender<Msg>) -> Result<Child, String> {
    let mut child = Command::new("pw-record")
        .args(["--raw", "--rate", "16000", "--channels", "1", "--format", "s16", "-"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("pw-record: {e}"))?;
    let mut out = child.stdout.take().ok_or("pw-record has no stdout")?;
    // Forward audio as it arrives (PipeWire hands over a packet about every 128 ms) instead of waiting for a fixed block:
    // the model takes whatever it is given, and holding samples back only delays the word it is about to hear.
    std::thread::spawn(move || {
        let mut buf = vec![0u8; 8192];
        let mut odd: Option<u8> = None;
        loop {
            let start = if odd.is_some() { 1 } else { 0 };
            if let Some(b) = odd.take() {
                buf[0] = b;
            }
            match out.read(&mut buf[start..]) {
                Ok(0) | Err(_) => {
                    let _ = tx.send(Msg::AudioEnd(gen, None));
                    return;
                }
                Ok(n) => {
                    let have = start + n;
                    let whole = have & !1;
                    if whole < have {
                        odd = Some(buf[whole]);
                    }
                    if whole == 0 {
                        continue;
                    }
                    let f: Vec<f32> = buf[..whole].chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0).collect();
                    if tx.send(Msg::Audio(gen, f)).is_err() {
                        return;
                    }
                }
            }
        }
    });
    Ok(child)
}

struct Texts<'a> {
    /// Audio fed to the session so far, ms; only reported when II_TILAWA_TRACE is set (latency measurements).
    fed_ms: f64,
    trace: bool,
    index: &'a ReferenceIndex,
    by_ref: HashMap<(u32, u32, u32), usize>,
    sent: HashSet<(u32, u32)>,
}

impl<'a> Texts<'a> {
    fn new(index: &'a ReferenceIndex) -> Self {
        let by_ref = index.words.iter().enumerate().map(|(i, w)| ((w.surah, w.ayah, w.word), i)).collect();
        Texts { fed_ms: 0.0, trace: std::env::var_os("II_TILAWA_TRACE").is_some(), index, by_ref, sent: HashSet::new() }
    }

    fn key(w: &Value) -> Option<(u32, u32, u32)> {
        Some((w.get("surah")?.as_u64()? as u32, w.get("ayah")?.as_u64()? as u32, w.get("word")?.as_u64()? as u32))
    }

    fn with_text(&self, w: &Value) -> Value {
        let mut w = w.clone();
        if let (Some(k), Some(o)) = (Self::key(&w), w.as_object_mut()) {
            if let Some(&i) = self.by_ref.get(&k) {
                o.insert("text".into(), json!(self.index.word_text[i]));
            }
        }
        w
    }

    /// The full reference word list of an ayah goes out once, before anything that needs it.
    fn announce(&mut self, surah: u32, ayah: u32) {
        if !self.sent.insert((surah, ayah)) {
            return;
        }
        let words: Vec<&String> = self.index.words.iter().enumerate().filter(|(_, w)| w.surah == surah && w.ayah == ayah).map(|(i, _)| &self.index.word_text[i]).collect();
        if words.is_empty() {
            self.sent.remove(&(surah, ayah));
            return;
        }
        emit(json!({ "type": "words", "surah": surah, "ayah": ayah, "words": words }));
    }

    fn words_in(&self, surah: u32, ayah: u32) -> usize {
        self.index.words.iter().filter(|w| w.surah == surah && w.ayah == ayah).count()
    }

    fn announce_word(&mut self, w: &Value) {
        if let Some((s, a, _)) = Self::key(w) {
            self.announce(s, a);
        }
    }

    fn event(&mut self, e: Event) {
        let v = match &e {
            Event::Position(p) => serde_json::to_value(p),
            Event::Checker(c) => serde_json::to_value(c),
        };
        let Ok(mut v) = v else { return };
        if matches!(e, Event::Position(_)) {
            let first = v["observed"].get(0).map(|o| o["word"].clone());
            if let Some(f) = &first {
                self.announce_word(f);
            }
            if !v["expected"].is_null() {
                let x = v["expected"].clone();
                self.announce_word(&x);
            }
            let observed: Vec<Value> = v["observed"]
                .as_array()
                .map(|a| a.iter().map(|o| json!({ "word": self.with_text(&o["word"]), "confidence": o["confidence"], "span": o["span"] })).collect())
                .unwrap_or_default();
            let expected = if v["expected"].is_null() { Value::Null } else { self.with_text(&v["expected"]) };
            let mut out = json!({ "type": "position", "timeMs": v["timeMs"], "state": v["state"], "observed": observed, "expected": expected });
            if self.trace {
                out["fedMs"] = json!(self.fed_ms);
            }
            emit(out);
        } else {
            let loc = v["location"].clone();
            self.announce_word(&loc);
            v["location"] = self.with_text(&loc);
            emit(v);
        }
    }
}

pub fn run(args: &[String]) -> Result<(), String> {
    let assets = PathBuf::from(arg(args, "--assets").ok_or("missing --assets (the directory with ref-v3.json, phrases-v1.json, manifest.json)")?);
    let dir = arg(args, "--model-dir").map(PathBuf::from).unwrap_or_else(data_dir);
    let wav = arg(args, "--wav");
    let threads: usize = arg(args, "--threads").and_then(|v| v.parse().ok()).unwrap_or(1);
    status("booting", json!({}));
    let read = |name: &str| std::fs::read(assets.join(name)).map_err(|e| format!("{name}: {e}"));
    let index = ReferenceIndex::load(&read("ref-v3.json")?)?;
    let phrases_raw = read("phrases-v1.json")?;
    let manifest_raw = read("manifest.json")?;
    let model = dir.join("model.onnx");
    let (tx, rx) = channel::<Msg>();
    {
        let tx = tx.clone();
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                if line.trim().is_empty() {
                    continue;
                }
                match serde_json::from_str::<Value>(&line) {
                    Ok(v) => {
                        if tx.send(Msg::Cmd(v)).is_err() {
                            return;
                        }
                    }
                    Err(_) => emit(json!({ "type": "log", "msg": format!("bad line: {}", line.chars().take(80).collect::<String>()) })),
                }
            }
            let _ = tx.send(Msg::StdinClosed);
        });
    }
    let mut ready = false;
    let mut installing = false;
    let mut pending: Option<Value> = None;
    let mut gen: u64 = 0;
    let mut child: Option<Child> = None;
    let mut session: Option<Session<Shared>> = None;
    let mut shared: Option<Rc<RefCell<OrtBackend>>> = None;
    let mut texts = Texts::new(&index);
    let mut second = Second { segmenter: None, worker: None, session: 0, pending: Default::default(), downloading: false };

    // A model that is present and whole loads straight to ready; otherwise the shell is asked first.
    let present = |m: &Path| std::fs::metadata(m).map(|x| x.len() == MODEL_BYTES).unwrap_or(false);
    let load = |ready: &mut bool, shared: &mut Option<Rc<RefCell<OrtBackend>>>| -> Result<(), String> {
        // No progress: loading a model from disk has no steps to count.
        status("loading", json!({}));
        let b = OrtBackend::load(&model, threads).map_err(|e| format!("model: {e}"))?;
        *shared = Some(Rc::new(RefCell::new(b)));
        *ready = true;
        status("ready", json!({}));
        Ok(())
    };
    if present(&model) {
        if let Err(e) = load(&mut ready, &mut shared) {
            status("error", json!({ "error": e }));
        }
    } else if wav.is_none() {
        status("needs-install", json!({}));
    } else {
        status("error", json!({ "error": "no model at ".to_string() + &model.display().to_string() }));
    }

    macro_rules! finish {
        () => {{
            if let Some(mut c) = child.take() {
                let _ = c.kill();
                let _ = c.wait();
            }
            gen += 1;
            if let Some(mut s) = session.take() {
                match s.end() {
                    Ok(events) => {
                        for e in events {
                            second.follow(&e, &texts);
                            texts.event(e);
                        }
                        second.finish();
                        let ms: Vec<Value> = s
                            .mistakes()
                            .iter()
                            .filter_map(|m| serde_json::to_value(m).ok())
                            .map(|m| json!({ "errorClass": m["errorClass"], "location": texts.with_text(&m["location"]), "state": m["state"] }))
                            .collect();
                        emit(json!({ "type": "session", "event": "ended", "mistakes": ms }));
                        status("ready", json!({}));
                    }
                    Err(e) => status("error", json!({ "error": e })),
                }
            }
        }};
    }

    macro_rules! start {
        ($req:expr) => {{
            let req: Value = $req;
            if !ready {
                pending = Some(req);
            } else {
                finish!();
                texts.sent.clear();
                texts.fed_ms = 0.0;
                let r = (|| -> Result<(), String> {
                    let passage = if req["mode"] == "passage" {
                        let (s, f, t) = (req["surah"].as_u64().ok_or("surah")? as u32, req["from"].as_u64().ok_or("from")? as u32, req["to"].as_u64().ok_or("to")? as u32);
                        let of = |a: u32| index.words.iter().filter(move |w| w.surah == s && w.ayah == a && w.end > w.start);
                        let first = of(f).next().ok_or_else(|| format!("No passage {s}:{f}-{t}"))?.wref();
                        let last = of(t).last().ok_or_else(|| format!("No passage {s}:{f}-{t}"))?.wref();
                        Some((first, last))
                    } else {
                        None
                    };
                    let manifest: Manifest = serde_json::from_slice(&manifest_raw).map_err(|e| format!("manifest: {e}"))?;
                    let backend = Shared(shared.clone().ok_or("the model is not loaded")?);
                    let tracker_phrases = load_phrases(&phrases_raw)?;
                    let checker_phrases = load_phrases(&phrases_raw)?;
                    let mut s = Session::new(&index, tracker_phrases, &checker_phrases, manifest, backend, passage);
                    if let Some(ms) = req["confirmMs"].as_i64() {
                        s.set_confirm_ms(ms);
                    }
                    session = Some(s);
                    Ok(())
                })();
                match r {
                    Err(e) => status("error", json!({ "error": e })),
                    Ok(()) => {
                        status("listening", json!({ "mode": if req["mode"] == "passage" { "startMemorization" } else { "startFreeRecitation" } }));
                        second.begin(req["tajweed"] == true, &dir, &assets, &tx);
                        if let Some(path) = &wav {
                            let tx = tx.clone();
                            let g = gen;
                            match crate::read_wav(path) {
                                Ok(samples) => {
                                    std::thread::spawn(move || {
                                        for c in samples.chunks(4800) {
                                            if tx.send(Msg::Audio(g, c.to_vec())).is_err() {
                                                return;
                                            }
                                        }
                                        let _ = tx.send(Msg::AudioEnd(g, None));
                                    });
                                }
                                Err(e) => {
                                    session = None;
                                    status("error", json!({ "error": e }));
                                }
                            }
                        } else {
                            match recorder(gen, tx.clone()) {
                                Ok(c) => child = Some(c),
                                Err(e) => {
                                    session = None;
                                    status("error", json!({ "error": e }));
                                }
                            }
                        }
                    }
                }
            }
        }};
    }

    while let Ok(msg) = rx.recv() {
        match msg {
            Msg::Cmd(c) => match c["cmd"].as_str() {
                Some("start") => start!(c),
                Some("stop") => finish!(),
                Some("install") => {
                    if !ready && !installing {
                        installing = true;
                        status("installing", json!({ "progress": 0.0 }));
                        install(dir.clone(), tx.clone());
                    }
                }
                Some("dismiss") | Some("dispose") => break,
                _ => {}
            },
            Msg::StdinClosed => break,
            Msg::Tajweed(v) => second.answer(v, &texts),
            Msg::TajweedModel(r) => {
                second.downloading = false;
                emit(match r {
                    Ok(()) => json!({ "type": "tajweed-status", "state": "ready" }),
                    Err(e) => json!({ "type": "tajweed-status", "state": "error", "error": e }),
                });
            }
            Msg::Progress(p) => status("installing", json!({ "progress": p.min(1.0) })),
            Msg::Installed(r) => {
                installing = false;
                match r.and_then(|_| load(&mut ready, &mut shared)) {
                    Ok(()) => {
                        if let Some(req) = pending.take() {
                            start!(req);
                        }
                    }
                    Err(e) => status("error", json!({ "error": e })),
                }
            }
            Msg::Audio(g, samples) => {
                if g != gen {
                    continue;
                }
                texts.fed_ms += samples.len() as f64 / 16.0;
                if let Some(s) = second.segmenter.as_mut() {
                    s.push(&samples);
                }
                let r = session.as_mut().map(|s| s.push_audio(&samples));
                match r {
                    Some(Ok(events)) => {
                        for e in events {
                            second.follow(&e, &texts);
                            texts.event(e);
                        }
                    }
                    Some(Err(e)) => {
                        if let Some(mut c) = child.take() {
                            let _ = c.kill();
                            let _ = c.wait();
                        }
                        gen += 1;
                        session = None;
                        status("error", json!({ "error": e }));
                    }
                    None => {}
                }
            }
            Msg::AudioEnd(g, err) => {
                if g != gen {
                    continue;
                }
                match err {
                    Some(e) => {
                        session = None;
                        status("error", json!({ "error": e }));
                    }
                    None => finish!(),
                }
            }
        }
    }
    if let Some(mut c) = child.take() {
        let _ = c.kill();
        let _ = c.wait();
    }
    // a test run on a wav ends with stretches still being judged: wait for them
    while wav.is_some() && !second.pending.is_empty() {
        match rx.recv_timeout(std::time::Duration::from_secs(30)) {
            Ok(Msg::Tajweed(v)) => second.answer(v, &texts),
            Ok(_) => {}
            Err(_) => break,
        }
    }
    Ok(())
}
