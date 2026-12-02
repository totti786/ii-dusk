//! Multi-head rows the checker reads. Port of the `HeadFrames`, `rowEntropy`, `mergeBoundaryIntoBlank` and
//! `splitBoundaries` parts of `engine/multihead.ts` (`HeadsBuffer` is in `heads.rs`).

use crate::ctc::{ctc_nll, log_add};
use crate::evidence::{MultiHead, Phoneme, PhonemeEvidence};
use std::collections::HashMap;

/// Merges the word-boundary token into blank in one log-probability row, then renormalizes in f64.
pub fn merge_boundary_into_blank(row: &[f64], boundary_id: usize) -> Vec<f64> {
    let mut out = row.to_vec();
    if boundary_id == 0 || boundary_id >= out.len() {
        return out;
    }
    out[0] = log_add(out[0], out[boundary_id]);
    out[boundary_id] = f64::NEG_INFINITY;
    let mut lse = f64::NEG_INFINITY;
    for &v in &out {
        lse = log_add(lse, v);
    }
    if lse.is_finite() && lse != 0.0 {
        for v in out.iter_mut() {
            *v -= lse;
        }
    }
    out
}

/// Shannon entropy, in nats, of one log-probability row.
pub fn row_entropy(row: &[f64]) -> f64 {
    let mut h = 0.0;
    for &lp in row {
        if lp > f64::NEG_INFINITY {
            h -= lp.exp() * lp;
        }
    }
    h
}

/// Splits word-boundary tokens out of the decoded phonemes; the boundary is timing, returned as the frame where each
/// `|` started. Returns None when there is nothing to split (the caller keeps the same evidence).
pub fn split_boundaries(e: &PhonemeEvidence, boundary: Option<char>) -> Option<(PhonemeEvidence, Vec<i64>)> {
    let b = boundary?;
    if !e.phonemes.iter().any(|p| p.p.chars().eq(std::iter::once(b))) {
        return None;
    }
    let mut phonemes: Vec<Phoneme> = Vec::new();
    let mut boundaries = Vec::new();
    for p in &e.phonemes {
        if p.p.chars().eq(std::iter::once(b)) {
            boundaries.push(p.start);
        } else {
            phonemes.push(p.clone());
        }
    }
    let mut out = e.clone();
    out.phonemes = phonemes;
    Some((out, boundaries))
}

#[derive(Clone, Copy, Debug, Default)]
pub struct FrameStats {
    pub entropy: Option<f64>,
    pub conf_mean: Option<f64>,
    pub conf_min: Option<f64>,
    pub snr: Option<f64>,
}

#[derive(Default)]
struct Seen {
    inter1: bool,
    conf: bool,
    snr: bool,
    timing: bool,
    gem: bool,
}

/// Multi-head rows accumulated across a session, by absolute frame.
pub struct HeadFrames {
    inter1: HashMap<i64, Vec<f64>>,
    snr: HashMap<i64, f64>,
    conf: HashMap<i64, f64>,
    boundary_id: Option<usize>,
    vocab: usize,
    seen: Seen,
    pub aux_end: i64,
    pub end: i64,
}

impl HeadFrames {
    pub fn new(boundary_id: Option<usize>) -> Self {
        HeadFrames {
            inter1: HashMap::new(),
            snr: HashMap::new(),
            conf: HashMap::new(),
            boundary_id,
            vocab: 0,
            seen: Seen::default(),
            aux_end: 0,
            end: 0,
        }
    }
    pub fn has_inter1(&self) -> bool {
        self.seen.inter1
    }
    pub fn has_conf(&self) -> bool {
        self.seen.conf
    }
    pub fn has_snr(&self) -> bool {
        self.seen.snr
    }
    pub fn has_timing(&self) -> bool {
        self.seen.timing
    }
    pub fn has_any(&self) -> bool {
        let s = &self.seen;
        s.inter1 || s.conf || s.snr || s.timing || s.gem
    }

    pub fn append(&mut self, h: &MultiHead) -> Result<(), String> {
        if self.vocab != 0 && h.vocab != self.vocab {
            return Err(format!("Head vocab changed from {} to {} within a session", self.vocab, h.vocab));
        }
        self.vocab = h.vocab;
        let v = h.vocab;
        if h.inter1.as_ref().is_some_and(|x| !x.is_empty()) {
            self.seen.inter1 = true;
        }
        if h.snr.as_ref().is_some_and(|x| !x.is_empty()) {
            self.seen.snr = true;
        }
        if let Some(a) = &h.aux {
            if a.conf.as_ref().is_some_and(|x| !x.is_empty()) {
                self.seen.conf = true;
            }
            if a.timing.as_ref().is_some_and(|x| !x.is_empty()) {
                self.seen.timing = true;
            }
            if a.gem.as_ref().is_some_and(|x| !x.is_empty()) {
                self.seen.gem = true;
            }
        }
        if let Some(i) = &h.inter1 {
            if i.len() as i64 != h.n_frames * v as i64 {
                return Err(format!("inter1 holds {} values, expected nFrames x vocab = {}", i.len(), h.n_frames * v as i64));
            }
        }
        for t in 0..h.n_frames {
            let f = h.start_frame + t;
            if let Some(i) = &h.inter1 {
                let row = i[t as usize * v..(t as usize + 1) * v].to_vec();
                self.inter1.insert(f, match self.boundary_id {
                    None => row,
                    Some(b) => merge_boundary_into_blank(&row, b),
                });
            }
            if let Some(s) = &h.snr {
                if (t as usize) < s.len() {
                    self.snr.insert(f, s[t as usize]);
                }
            }
        }
        self.end = self.end.max(h.start_frame + h.n_frames);
        if let Some(a) = &h.aux {
            for t in 0..a.n_frames {
                let f = a.start_frame + t;
                if let Some(c) = &a.conf {
                    if (t as usize) < c.len() {
                        self.conf.insert(f, c[t as usize]);
                    }
                }
            }
            self.aux_end = self.aux_end.max(a.start_frame + a.n_frames);
        }
        Ok(())
    }

    /// Forget 40 ms rows before `frame` (and their 20 ms rows).
    pub fn drop_before(&mut self, frame: i64) {
        self.inter1.retain(|&f, _| f >= frame);
        self.snr.retain(|&f, _| f >= frame);
        self.conf.retain(|&f, _| f >= 2 * frame);
    }

    pub fn inter1_row(&self, frame: i64) -> Option<&Vec<f64>> {
        self.inter1.get(&frame)
    }

    /// CTC NLL on the early-layer head over `[from, to)`; None when any row is missing.
    pub fn inter1_nll(&self, labels: &[usize], from: i64, to: i64) -> Option<f64> {
        for f in from..to {
            if !self.inter1.contains_key(&f) {
                return None;
            }
        }
        let row_at = |f: i64| -> &[f64] { self.inter1.get(&f).unwrap().as_slice() };
        Some(ctc_nll(&row_at, labels, from, to, &[], None))
    }

    /// `conf` and SNR over the 40 ms frames `[from, to)`; fields stay None where the head is absent.
    pub fn stats(&self, from: i64, to: i64) -> FrameStats {
        let mut out = FrameStats::default();
        let (mut n, mut sum, mut min) = (0u32, 0.0, f64::INFINITY);
        for f in 2 * from..2 * to {
            let Some(&c) = self.conf.get(&f) else { continue };
            n += 1;
            sum += c;
            min = min.min(c);
        }
        if n > 0 {
            out.conf_mean = Some(sum / n as f64);
            out.conf_min = Some(min);
        }
        let (mut m, mut s) = (0u32, 0.0);
        for f in from..to {
            if let Some(&v) = self.snr.get(&f) {
                m += 1;
                s += v;
            }
        }
        if m > 0 {
            out.snr = Some(s / m as f64);
        }
        out
    }
}
