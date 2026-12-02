//! ii-tilawa: Quran recitation tracking for the ii shell. Stage 1: the listener, on a wav file.
//!
//!   ii-tilawa listen --model model.onnx --manifest manifest.json --wav take.wav [--chunk 3200] [--threads 1]
//!
//! Prints one JSON line of phoneme evidence per pushed chunk (null when none became final).

#![allow(dead_code)]
mod align;
mod backend;
mod checker;
mod checker_lexical;
mod checker_support;
mod gating;
mod multihead;
mod parallel_phrases;
mod noisy_channel;
mod ctc;
mod events;
mod evidence;
mod fbank;
mod fuzzy;
mod heads;
mod hypotheses;
mod listener;
mod local;
mod reference;
mod slots;
mod serve;
mod session;
mod tajweed;
mod snr;
mod tracker;

use backend::OrtBackend;
use listener::{Listener, ListenerOptions, Manifest};
use std::path::PathBuf;

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

/// 16 kHz mono 16-bit PCM wav, to floats in [-1, 1].
fn read_wav(path: &str) -> Result<Vec<f32>, String> {
    let b = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    if b.len() < 12 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return Err(format!("{path}: not a wav file"));
    }
    let (mut at, mut fmt_ok) = (12, false);
    while at + 8 <= b.len() {
        let id = &b[at..at + 4];
        let len = u32::from_le_bytes(b[at + 4..at + 8].try_into().unwrap()) as usize;
        let body = &b[at + 8..(at + 8 + len).min(b.len())];
        if id == b"fmt " && body.len() >= 16 {
            let ch = u16::from_le_bytes([body[2], body[3]]);
            let rate = u32::from_le_bytes(body[4..8].try_into().unwrap());
            let bits = u16::from_le_bytes([body[14], body[15]]);
            if ch != 1 || rate != 16000 || bits != 16 {
                return Err(format!("{path}: need 16 kHz mono 16-bit, got {rate} Hz, {ch} ch, {bits} bit"));
            }
            fmt_ok = true;
        } else if id == b"data" {
            if !fmt_ok {
                return Err(format!("{path}: data before fmt"));
            }
            return Ok(body.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0).collect());
        }
        at += 8 + len + (len & 1);
    }
    Err(format!("{path}: no data chunk"))
}

fn listen(args: &[String]) -> Result<(), String> {
    let need = |n: &str| arg(args, n).ok_or(format!("missing {n}"));
    let manifest: Manifest = serde_json::from_slice(
        &std::fs::read(need("--manifest")?).map_err(|e| e.to_string())?,
    )
    .map_err(|e| format!("manifest: {e}"))?;
    let threads = arg(args, "--threads").and_then(|v| v.parse().ok()).unwrap_or(1);
    let chunk: usize = arg(args, "--chunk").and_then(|v| v.parse().ok()).unwrap_or(3200);
    let samples = read_wav(&need("--wav")?)?;
    let backend = OrtBackend::load(&PathBuf::from(need("--model")?), threads)?;
    let mut l = Listener::new(
        manifest,
        backend,
        ListenerOptions { posteriors: true, top_k: 5, heads: Some(true) },
    );
    let emit = |e: Option<evidence::PhonemeEvidence>| println!("{}", serde_json::to_string(&e).unwrap());
    for c in samples.chunks(chunk) {
        emit(l.push(c)?);
    }
    emit(l.end()?);
    eprintln!("frames {}", l.frames());
    Ok(())
}

/// `--declared S:FROM-TO`: a memorization passage, first to last word.
fn declared_passage(index: &reference::ReferenceIndex, args: &[String]) -> Result<Option<(reference::WordRef, reference::WordRef)>, String> {
    let Some(spec) = arg(args, "--declared") else { return Ok(None) };
    let (s, r) = spec.split_once(':').ok_or("--declared S:FROM-TO")?;
    let (from, to) = r.split_once('-').ok_or("--declared S:FROM-TO")?;
    let (s, from, to): (u32, u32, u32) = (s.parse().map_err(|_| "surah")?, from.parse().map_err(|_| "from")?, to.parse().map_err(|_| "to")?);
    let words_of = |ayah: u32| index.words.iter().filter(move |w| w.surah == s && w.ayah == ayah && w.end > w.start);
    let first = words_of(from).next().ok_or("no such passage")?.wref();
    let last = words_of(to).last().ok_or("no such passage")?.wref();
    Ok(Some((first, last)))
}

fn track(args: &[String]) -> Result<(), String> {
    let need = |n: &str| arg(args, n).ok_or(format!("missing {n}"));
    let manifest: Manifest = serde_json::from_slice(&std::fs::read(need("--manifest")?).map_err(|e| e.to_string())?)
        .map_err(|e| format!("manifest: {e}"))?;
    let index = reference::ReferenceIndex::load(&std::fs::read(need("--reference")?).map_err(|e| e.to_string())?)?;
    let phrases = reference::load_phrases(&std::fs::read(need("--phrases")?).map_err(|e| e.to_string())?)?;
    let chunk: usize = arg(args, "--chunk").and_then(|v| v.parse().ok()).unwrap_or(3200);
    let samples = read_wav(&need("--wav")?)?;
    let backend = OrtBackend::load(&PathBuf::from(need("--model")?), arg(args, "--threads").and_then(|v| v.parse().ok()).unwrap_or(1))?;
    let checker_phrases = reference::load_phrases(&std::fs::read(need("--phrases")?).map_err(|e| e.to_string())?)?;
    let passage = declared_passage(&index, args)?;
    let mut s = session::Session::new(&index, phrases, &checker_phrases, manifest, backend, passage);
    if let Some(ms) = arg(args, "--confirm-ms").and_then(|v| v.parse().ok()) {
        s.set_confirm_ms(ms);
    }
    let emit = |events: Vec<session::Event>| {
        for e in events {
            println!("{}", serde_json::to_string(&e).unwrap());
        }
    };
    for c in samples.chunks(chunk) {
        emit(s.push_audio(c)?);
    }
    emit(s.end()?);
    Ok(())
}

/// Prints the checker's leaf-module outputs as JSON, to diff against `tools/selftest-oracle.mjs`.
fn selftest(args: &[String]) -> Result<(), String> {
    use serde_json::{json, Value};
    let need = |n: &str| arg(args, n).ok_or(format!("missing {n}"));
    let index = reference::ReferenceIndex::load(&std::fs::read(need("--reference")?).map_err(|e| e.to_string())?)?;
    let s = |p: &[char]| reference::string(p);
    let nw = index.words.len();
    let ph = |i: i64| -> Option<reference::Ph> {
        (i >= 0 && (i as usize) < nw).then(|| index.phonemes[index.words[i as usize].start..index.words[i as usize].end].to_vec())
    };
    let mut out = serde_json::Map::new();
    let sites = checker_support::madd_sites(&index);
    let mut mf: Vec<_> = sites.munfasil.iter().map(|(a, b)| (*a, *b)).collect();
    mf.sort();
    out.insert("munfasil".into(), json!(mf));
    let mut dr: Vec<_> = sites.drops.iter().collect();
    dr.sort_by_key(|(k, _)| **k);
    out.insert("drops".into(), json!(dr.iter().map(|(k, d)| json!([k, d.next, s(&d.alt)])).collect::<Vec<_>>()));
    let fs_ = checker_support::formula_slots(&index);
    let mut fk: Vec<_> = fs_.iter().collect();
    fk.sort_by_key(|(k, _)| **k);
    out.insert("formula".into(), json!(fk.iter().map(|(k, f)| json!([k, f.iter().map(|x| s(x)).collect::<Vec<_>>()])).collect::<Vec<_>>()));
    let mut legal = vec![];
    let mut i = 0;
    while i < nw {
        legal.push(json!([i, checker_support::legal_forms(&index, i).iter().map(|x| s(x)).collect::<Vec<_>>()]));
        i += 41;
    }
    out.insert("legal".into(), Value::Array(legal));
    let pp = parallel_phrases::parallel_paths(&index);
    let mut pk: Vec<_> = pp.iter().collect();
    pk.sort_by_key(|(k, _)| **k);
    out.insert(
        "parallel".into(),
        json!(pk.iter().map(|(k, l)| json!([k, l.iter().map(|p| json!([p.start, p.word, s(&p.written), s(&p.alt), s(&p.alt_word)])).collect::<Vec<_>>()])).collect::<Vec<_>>()),
    );
    let marks = checker_support::MushafMarks::load();
    out.insert("marks".into(), json!((0..nw).step_by(7).map(|i| marks.waqf_marked(i as i64) as u8 + 2 * marks.proclitic_onset(i as i64) as u8).collect::<Vec<_>>()));
    let lex = checker_lexical::Lexical::new(&index);
    let ch = noisy_channel::listener_channel();
    let (mut pairs, mut nasal, mut dropped) = (vec![], vec![], vec![]);
    let mut wi = 0usize;
    while wi < nw {
        let own = ph(wi as i64).unwrap();
        let n1 = ph(wi as i64 + 1).unwrap_or_default();
        let p1 = ph(wi as i64 - 1);
        let nx = ph(wi as i64 + 1);
        dropped.push(json!([wi, lex.dropped_suffixes(wi).iter().map(|x| s(x)).collect::<Vec<_>>()]));
        let cat = |a: &[char], b: &[char]| -> reference::Ph { [a, b].concat() };
        let sub = |a: &reference::Ph, from: usize, to: usize| -> reference::Ph { a[from.min(a.len())..to.min(a.len()).max(from.min(a.len()))].to_vec() };
        let _ = sub;
        let l = own.len();
        let cands: Vec<reference::Ph> = vec![
            own[..l.saturating_sub(1)].to_vec(),
            own[..l.saturating_sub(2)].to_vec(),
            own[..l.saturating_sub(3)].to_vec(),
            cat(&own, &n1[..n1.len().min(2)]),
            cat(&own, &['ا']),
            own[l.min(1)..].to_vec(),
            n1.clone(),
            ph((wi as i64 + 7).min(nw as i64 - 1)).unwrap(),
            cat(&own[..l.saturating_sub(1)], &['ن']),
            own.iter().map(|&c| if c == 'َ' { 'ُ' } else { c }).collect(),
            own.iter().map(|&c| if c == 'ن' { 'ں' } else { c }).collect(),
        ];
        for h in cands {
            let e = lex.ending(wi, &h);
            pairs.push(json!([
                wi,
                s(&h),
                lex.matches(wi, &h) as u8,
                e.map(|b| b as u8),
                lex.surplus_word(wi, &h).map(|x| s(&x)),
                lex.fragment_of_seam(wi, &h) as u8,
                lex.alternative(wi, &h, p1.as_deref(), nx.as_deref(), true) as u8,
                lex.alternative(wi, &h, None, None, false) as u8,
                checker_lexical::hard_consonant_edits(&own, &h),
                noisy_channel::span_log_p(&h, &own, &ch)
            ]));
            nasal.push(json!([s(&h), s(&checker_support::surplus_nasal(&h))]));
        }
        wi += 53;
    }
    out.insert("pairs".into(), Value::Array(pairs));
    out.insert("nasal".into(), Value::Array(nasal));
    out.insert("dropped".into(), Value::Array(dropped));
    std::fs::write(need("--out")?, serde_json::to_string(&out).unwrap()).map_err(|e| e.to_string())
}

/// Feed recorded evidence cells (JSON lines, as the Node session recorded them) through tracker and checker, mirroring
/// `runtime/session.ts`: per cell the tracker's events, then the checker's. `--declared S:FROM-TO` is memorization.
fn replay(args: &[String]) -> Result<(), String> {
    let need = |n: &str| arg(args, n).ok_or(format!("missing {n}"));
    let index = reference::ReferenceIndex::load(&std::fs::read(need("--reference")?).map_err(|e| e.to_string())?)?;
    let phrase_bytes = std::fs::read(need("--phrases")?).map_err(|e| e.to_string())?;
    let phrases = reference::load_phrases(&phrase_bytes)?;
    let phrases2 = reference::load_phrases(&phrase_bytes)?;
    let text = std::fs::read_to_string(need("--evidence")?).map_err(|e| e.to_string())?;
    let passage = declared_passage(&index, args)?;
    let mut t = tracker::Tracker::new(
        &index,
        tracker::TrackerOptions { memorization: passage.is_some(), acquire_ms: Some(tracker::TRACKER_ACQUIRE_MS), phrases },
    );
    let mut c = checker::Checker::new(
        &index,
        checker::CheckerOptions { confirm: None, count_resolved: false, min_confidence: None, finalise_free: None, phrases: &phrases2, passage },
    );
    fn emit<T: serde::Serialize>(events: &[T]) {
        for e in events {
            println!("{}", serde_json::to_string(e).unwrap());
        }
    }
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let e: evidence::PhonemeEvidence = serde_json::from_str(line).map_err(|e| format!("evidence: {e}"))?;
        let out = t.push(&tracker::tracker_input(&e))?;
        emit(&out);
        emit(&c.push(&e, &out)?);
    }
    let out = t.end();
    emit(&out);
    emit(&c.end(&out));
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let r = match args.first().map(String::as_str) {
        Some("listen") => listen(&args[1..]),
        Some("track") => track(&args[1..]),
        Some("replay") => replay(&args[1..]),
        Some("selftest") => selftest(&args[1..]),
        Some("serve") => serve::run(&args[1..]),
        Some("tajweed") => tajweed::cli(&args[1..]),
        _ => Err("usage: ii-tilawa listen --model M --manifest J --wav W".into()),
    };
    if let Err(e) = r {
        eprintln!("ii-tilawa: {e}");
        std::process::exit(1);
    }
}
