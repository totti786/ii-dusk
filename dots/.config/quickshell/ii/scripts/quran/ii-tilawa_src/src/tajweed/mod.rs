//! A second opinion on pronunciation: HisnLabs/tajweed-v2 (Apache-2.0, https://huggingface.co/HisnLabs/tajweed-v2)
//! writes how a recited stretch sounded, and `imam` turns the differences from a correct reading into remarks. It is
//! not live: the tracker's positions cut the audio at ayah ends (or at a pause in a long ayah) and a worker thread
//! judges each piece.

mod imam;
mod lev;
mod mel;

use crate::backend::{Backend, Data, OrtBackend, Tensor};
use crate::reference::WordRef;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc::{channel, Sender};

const MODEL_URL: &str = "https://huggingface.co/HisnLabs/tajweed-v2/resolve/b3b0503d32b4d9a8a0447880b4564fd3e9d69c15/onnx/model-fp32.onnx";
const MODEL_BYTES: u64 = 82_523_204;
const MODEL_SHA256: &str = "44851c4df6bccc718ea56f843693b343539f268a2b340c80abad26cbee8f684d";
pub const MODEL_FILE: &str = "tajweed-v2.onnx";

const RATE: usize = 16000;
/// The silence the model's training clips start and end with
const LEAD: usize = RATE * 2 / 5;
const MIN_PROB: f64 = 0.3;
const MIN_PROB_JALI: f64 = 0.7;
const SYMBOLS: [char; 42] = ['ء', 'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص', 'ض', 'ط', 'ظ', 'ع', 'غ', 'ف', 'ق', 'ك', 'ل', 'م',
    'ن', 'ه', 'و', 'ي', 'ا', 'ۦ', 'ۥ', '\u{64e}', '\u{64f}', '\u{650}', '۪', 'ـ', 'ٲ', 'ڇ', 'ں', '۾', 'ۜ', 'ؙ'];

#[derive(Default)]
pub struct Heard {
    pub symbols: Vec<char>,
    pub probs: Vec<f64>,
    /// The time of each symbol in seconds, plus the end of the last
    pub times: Vec<f64>,
}

/// The model's reading of `audio` (16 kHz mono, at most about 29 s).
pub fn hear(model: &mut OrtBackend, audio: &[f32]) -> Result<Heard, String> {
    let mut padded = vec![0f32; LEAD];
    padded.extend_from_slice(audio);
    padded.resize(padded.len() + LEAD, 0.0);
    let (mel, frames) = mel::log_mel(&padded);
    if frames == 0 {
        return Ok(Heard::default());
    }
    let mel = Tensor { dims: vec![1, mel::MELS as i64, frames as i64], data: Data::F32(mel) };
    let riwaya = Tensor { dims: vec![1], data: Data::I64(vec![0]) };
    let out = model.run(&[("mel", &mel), ("riwaya", &riwaya)])?;
    let lp = out.get("logprobs").ok_or("the tajweed model gave no logprobs")?;
    let (f, v) = (lp.dims[1] as usize, lp.dims[2] as usize);
    let step = padded.len() as f64 / RATE as f64 / f as f64;
    let lead = LEAD as f64 / RATE as f64;
    let mut h = Heard::default();
    let (mut prev, mut last) = (0usize, None);
    for (t, row) in lp.f32().chunks_exact(v).enumerate() {
        let mut best = 0;
        for (i, x) in row.iter().enumerate() {
            if *x > row[best] {
                best = i;
            }
        }
        if best != prev && best != 0 {
            h.symbols.push(SYMBOLS[(best - 1).min(SYMBOLS.len() - 1)]);
            h.probs.push((row[best] as f64).exp());
            h.times.push((t as f64 + 0.5) * step - lead);
        }
        prev = best;
        if best != 0 {
            last = Some(t);
        }
    }
    h.times.push(last.map_or(0.0, |t| (t + 1) as f64 * step - lead));
    Ok(h)
}

fn load_table(path: &Path) -> Result<imam::Table, String> {
    let raw = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_slice(&raw).map_err(|e| format!("{}: {e}", path.display()))
}

/// One stretch of one ayah to judge. Words are 1-based and inclusive.
pub struct Job {
    pub surah: u32,
    pub ayah: u32,
    pub from: usize,
    pub to: usize,
    pub audio: Vec<f32>,
    /// The audio was cut where no pause was found at its start / end: remarks on that edge word are not trustworthy
    pub rough_start: bool,
    pub rough_end: bool,
    /// The cut lies inside the recitation, not at a word the tracker is sure of: the range overlaps its neighbour
    pub split_start: bool,
    pub split_end: bool,
}

/// A stretch is cut generously, so it can carry the end of the words before and the start of those after: keep what
/// lies between where the expected script best begins and best ends in the heard one.
fn trim(h: &mut Heard, expected: &[char]) {
    const K: usize = 14;
    const SLACK: usize = 5;
    let n = h.symbols.len();
    let k = K.min(expected.len());
    if k < 6 || n <= expected.len() + SLACK {
        return;
    }
    let extra = n - expected.len() + SLACK;
    let head = (0..=extra.min(n - k)).min_by_key(|&o| (lev::distance(&expected[..k], &h.symbols[o..o + k]), o)).unwrap_or(0);
    let tail = (n.saturating_sub(extra).max(head + k)..=n)
        .min_by_key(|&e| (lev::distance(&expected[expected.len() - k..], &h.symbols[e - k..e]), n - e))
        .unwrap_or(n);
    // only a clear match moves an edge
    if tail < n && lev::distance(&expected[expected.len() - k..], &h.symbols[tail - k..tail]) <= k / 4 {
        h.symbols.truncate(tail);
        h.probs.truncate(tail);
        h.times.truncate(tail + 1);
    }
    if head > 0 && lev::distance(&expected[..k], &h.symbols[head..head + k]) <= k / 4 {
        h.symbols.drain(..head);
        h.probs.drain(..head);
        h.times.drain(..head);
    }
}

struct Judge {
    table: imam::Table,
    model: OrtBackend,
    /// The reciter's natural madds, for the pace
    pace: Vec<f64>,
}

impl Judge {
    /// `{type:"tajweed", surah, ayah, from, to, words:[{word, notes}]}`; only words with remarks are listed
    fn judge(&mut self, job: &Job) -> Result<Value, String> {
        let words = self.table.ayahs.get(&format!("{}:{}", job.surah, job.ayah)).ok_or("no such ayah")?;
        let (a, b) = (job.from.saturating_sub(1), job.to.min(words.len()));
        if a >= b {
            return Err("empty word range".into());
        }
        let mut h = hear(&mut self.model, &job.audio)?;
        trim(&mut h, &imam::expected(words, a, b).phonemes);
        let r = imam::recited(words, a, b, &h.symbols);
        let notes = imam::listen(&r, &h.symbols, &h.probs, &h.times, &mut self.pace, MIN_PROB, MIN_PROB_JALI);
        // a word repeated after a stop is judged by its last reading
        let mut per: Vec<Vec<imam::Note>> = vec![Vec::new(); b - a];
        for (k, n) in notes.into_iter().enumerate() {
            per[r.index[k]] = n;
        }
        // At a cut inside the recitation the range reaches past the audio on purpose: the words that were not in it
        // are dropped, and without a real pause the edge word may be half there
        let missing = |n: &Vec<imam::Note>| n.iter().any(|x| x.rule == "word");
        let (mut lo, mut hi) = (0, b - a);
        if job.split_start {
            while lo < hi && missing(&per[lo]) {
                lo += 1;
            }
        }
        if job.split_end {
            while hi > lo && missing(&per[hi - 1]) {
                hi -= 1;
            }
        }
        // what was reported as dropped from the edge word is the stretch that lies beyond the cut
        if hi < b - a && lo < hi {
            per[hi - 1].retain(|n| n.rule != "dropped");
        }
        if lo > 0 && lo < hi {
            per[lo].retain(|n| n.rule != "dropped");
        }
        if job.rough_start && lo < hi {
            lo += 1;
        }
        if job.rough_end && lo < hi {
            hi -= 1;
        }
        let listed: Vec<Value> = (lo..hi).filter(|&k| !per[k].is_empty()).map(|k| json!({ "word": a + k + 1, "notes": per[k] })).collect();
        Ok(json!({ "type": "tajweed", "surah": job.surah, "ayah": job.ayah, "from": a + lo + 1, "to": a + hi, "words": listed,
            "heard": h.symbols.iter().collect::<String>() }))
    }
}

/// The worker thread: jobs go in, one value per job comes out of `reply`.
pub fn worker(model: PathBuf, table: PathBuf, reply: impl Fn(Value) + Send + 'static) -> Sender<Job> {
    let (tx, rx) = channel::<Job>();
    std::thread::spawn(move || {
        let mut judge: Option<Judge> = None;
        for job in rx {
            let r = (|| -> Result<Value, String> {
                if judge.is_none() {
                    if std::fs::metadata(&model).map(|m| m.len()).unwrap_or(0) != MODEL_BYTES {
                        return Err("the tajweed model is not downloaded yet".into());
                    }
                    judge = Some(Judge { table: load_table(&table)?, model: OrtBackend::load_lean(&model, 2)?, pace: Vec::new() });
                }
                judge.as_mut().ok_or("not loaded")?.judge(&job)
            })();
            reply(r.unwrap_or_else(|e| json!({ "type": "tajweed-error", "surah": job.surah, "ayah": job.ayah, "error": e })));
        }
    });
    tx
}

pub fn model_present(dir: &Path) -> bool {
    std::fs::metadata(dir.join(MODEL_FILE)).map(|m| m.len()).unwrap_or(0) == MODEL_BYTES
}

/// Download the model once (checksummed) into `dir`; blocks.
pub fn download(dir: &Path) -> Result<(), String> {
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let part = dir.join(format!("{MODEL_FILE}.part"));
    let st = Command::new("curl").args(["-fsSL", "--retry", "3", "-o"]).arg(&part).arg(MODEL_URL).stdin(Stdio::null()).status().map_err(|e| format!("curl: {e}"))?;
    if !st.success() {
        return Err(format!("download failed ({st})"));
    }
    let out = Command::new("sha256sum").arg(&part).output().map_err(|e| format!("sha256sum: {e}"))?;
    if String::from_utf8_lossy(&out.stdout).split_whitespace().next() != Some(MODEL_SHA256) {
        let _ = std::fs::remove_file(&part);
        return Err("the downloaded tajweed model failed its checksum".into());
    }
    std::fs::rename(&part, dir.join(MODEL_FILE)).map_err(|e| e.to_string())
}

struct Segment {
    surah: u32,
    ayah: u32,
    first: usize,
    last: usize,
    start: usize,
    rough: bool,
    /// Started by a cut inside an ayah, or by the session's first lock
    split: bool,
    /// (sample the lock arrived at, word)
    marks: Vec<(usize, usize)>,
}

/// Cuts the session's audio into judgeable stretches from the tracker's locked positions.
#[derive(Default)]
pub struct Segmenter {
    audio: Vec<f32>,
    /// The sample index of `audio[0]` within the session
    base: usize,
    current: Option<Segment>,
}

/// The longest stretch before a long ayah is cut, and the audio kept for it
const LONG: usize = RATE * 24;
const KEEP: usize = RATE * 32;

impl Segmenter {
    pub fn push(&mut self, samples: &[f32]) {
        self.audio.extend_from_slice(samples);
        if self.audio.len() > KEEP + RATE * 4 {
            let drop = self.audio.len() - KEEP;
            self.audio.drain(..drop);
            self.base += drop;
        }
    }

    /// The quietest 180 ms between two session samples (shorter dips are inside words), and whether it is really a pause
    fn pause(&self, from: usize, to: usize) -> (usize, bool) {
        const W: usize = RATE * 18 / 100;
        let end = self.base + self.audio.len();
        let (from, to) = (from.max(self.base), to.min(end));
        let energy = |s: &[f32]| s.iter().map(|x| x * x).sum::<f32>() / s.len().max(1) as f32;
        let mut best = (to, f32::MAX);
        let mut at = from;
        while at + W <= to {
            let e = energy(&self.audio[at - self.base..at - self.base + W]);
            if e < best.1 {
                best = (at + W / 2, e);
            }
            at += W / 6;
        }
        let mut loud: Vec<f32> = self.audio.chunks(W).map(energy).collect();
        loud.sort_by(f32::total_cmp);
        let typical = loud.get(loud.len() * 3 / 4).copied().unwrap_or(0.0);
        (best.0, best.1 < typical * 0.08)
    }

    fn job(&self, s: &Segment, to_word: usize, end: usize, rough_end: bool, split_end: bool) -> Option<Job> {
        let a = s.start.saturating_sub(RATE * 3 / 20).max(self.base).max(end.saturating_sub(RATE * 29));
        let b = (end + RATE * 3 / 20).min(self.base + self.audio.len());
        if b < a + RATE * 3 / 5 || to_word < s.first {
            return None;
        }
        Some(Job { surah: s.surah, ayah: s.ayah, from: s.first, to: to_word, audio: self.audio[a - self.base..b - self.base].to_vec(), rough_start: s.rough, rough_end, split_start: s.split, split_end })
    }

    /// A locked position: `word` is the word just heard, `since` where the evidence for it starts. `words_in` counts the
    /// words of an ayah. Returns a stretch that is now complete.
    pub fn locked(&mut self, time_ms: i64, word: WordRef, since: WordRef, words_in: impl Fn(u32, u32) -> usize) -> Option<Job> {
        let now = (time_ms.max(0) as usize * (RATE / 1000)).min(self.base + self.audio.len());
        let (surah, ayah, w) = (word.surah, word.ayah, word.word as usize);
        let first_of = |s: u32, a: u32| if since.surah == s && since.ayah == a { (since.word as usize).min(w) } else { 1 };
        let Some(mut seg) = self.current.take() else {
            let start = now.saturating_sub(RATE * 28);
            self.current = Some(Segment { surah, ayah, first: first_of(surah, ayah), last: w, start, rough: false, split: true, marks: vec![(now, w)] });
            return None;
        };
        if seg.surah == surah && seg.ayah == ayah {
            seg.first = seg.first.min(w);
            seg.last = seg.last.max(w);
            seg.marks.push((now, w));
            if now.saturating_sub(seg.start) <= LONG {
                self.current = Some(seg);
                return None;
            }
            // a long ayah: cut at the quietest point of the last seconds
            let (cut, real) = self.pause(now.saturating_sub(RATE * 8), now.saturating_sub(RATE / 2));
            let upto = seg.marks.iter().filter(|m| m.0 <= cut + RATE / 2).map(|m| m.1).max().unwrap_or(seg.first);
            // the locks trail the voice, so both sides of the cut reach two words over it
            let job = self.job(&seg, (upto + 2).min(words_in(surah, ayah)), cut, !real, true);
            let marks = seg.marks.into_iter().filter(|m| m.1 > upto).collect();
            let first = upto.saturating_sub(1).max(1).min(w);
            self.current = Some(Segment { surah, ayah, first, last: w, start: cut, rough: !real, split: true, marks });
            return job;
        }
        let onward = (surah == seg.surah && ayah == seg.ayah + 1) || (surah == seg.surah + 1 && ayah == 1);
        let upto = if onward { words_in(seg.surah, seg.ayah) } else { seg.last };
        let (cut, real) = self.pause((seg.start + RATE / 2).max(now.saturating_sub(RATE * 5 / 2)), now);
        let job = self.job(&seg, upto, cut, !real, false);
        self.current = Some(Segment { surah, ayah, first: first_of(surah, ayah), last: w, start: cut, rough: !real, split: false, marks: vec![(now, w)] });
        job
    }

    /// The session is over: whatever was being recited
    pub fn finish(&mut self) -> Option<Job> {
        let seg = self.current.take()?;
        let end = self.base + self.audio.len();
        // the reciter may have stopped partway
        self.job(&seg, seg.last, end, false, true)
    }
}

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

/// `ii-tilawa tajweed --ref tajweed-ref.json [--model m.onnx --wav take.wav --surah 2 --ayah 255 --from 1 --to 9]`
/// judges a wav; without `--wav` it reads JSON lines `{key, from, to, heard, probs, times}` and prints the remarks
/// (parity with the Python engine).
pub fn cli(args: &[String]) -> Result<(), String> {
    let table = PathBuf::from(arg(args, "--ref").ok_or("missing --ref")?);
    if let Some(wav) = arg(args, "--wav") {
        let num = |n: &str, d: usize| arg(args, n).and_then(|v| v.parse().ok()).unwrap_or(d);
        let samples = crate::read_wav(&wav)?;
        let secs = |n: &str, d: f64| (arg(args, n).and_then(|v| v.parse().ok()).unwrap_or(d) * RATE as f64) as usize;
        let (a, b) = (secs("--start", 0.0), secs("--end", samples.len() as f64 / RATE as f64).min(samples.len()));
        let model = arg(args, "--model").ok_or("missing --model")?;
        let mut judge = Judge { table: load_table(&table)?, model: OrtBackend::load(Path::new(&model), 2)?, pace: Vec::new() };
        let job = Job { surah: num("--surah", 1) as u32, ayah: num("--ayah", 1) as u32, from: num("--from", 1), to: num("--to", 999), audio: samples[a..b].to_vec(), rough_start: false, rough_end: false, split_start: false, split_end: false };
        let t = std::time::Instant::now();
        println!("{}", judge.judge(&job)?);
        eprintln!("{:?}", t.elapsed());
        return Ok(());
    }
    let table = load_table(&table)?;
    for line in std::io::stdin().lines() {
        let v: Value = serde_json::from_str(&line.map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
        let words = table.ayahs.get(v["key"].as_str().unwrap_or("")).ok_or("no such ayah")?;
        let heard: Vec<char> = v["heard"].as_str().unwrap_or("").chars().collect();
        let list = |n: &str| v[n].as_array().map(|a| a.iter().filter_map(Value::as_f64).collect::<Vec<_>>()).unwrap_or_default();
        let r = imam::recited(words, v["from"].as_u64().unwrap_or(0) as usize, v["to"].as_u64().unwrap_or(0) as usize, &heard);
        let notes = imam::listen(&r, &heard, &list("probs"), &list("times"), &mut Vec::new(), MIN_PROB, MIN_PROB_JALI);
        let out: Vec<Value> = notes.iter().enumerate().map(|(k, n)| json!({ "index": r.index[k], "notes": n })).collect();
        println!("{}", json!({ "phonemes": r.phonemes.iter().collect::<String>(), "words": out }));
    }
    Ok(())
}
