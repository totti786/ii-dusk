//! Streaming phoneme listener: fbank, then the streaming Zipformer one window at a time, then a greedy CTC decode.
//! A chunk covers every frame decoded so far. A token run cut by a window's end is emitted with that window, its end
//! frame where the window ended. Port of tilawa-core's `runtime/listener.ts`.

use crate::backend::{Backend, Data, Tensor};
use crate::evidence::{Aux, MultiHead, Phoneme, PhonemeEvidence, Posteriors};
use crate::fbank::{Fbank, Frame, MELS};
use crate::heads::{aux_set, AuxKey, HeadsBuffer};
use crate::snr::SnrEstimator;
use serde::Deserialize;

#[derive(Deserialize, Clone, Debug)]
pub struct StateSpec {
    pub name: String,
    pub shape: Vec<i64>,
    pub dtype: String,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct FbankSpec {
    pub mels: usize,
    pub pad_value: f32,
}

/// The parts of the model's `manifest.json` the listener reads.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Manifest {
    pub inventory: String,
    pub tokens: String,
    pub frame_ms: u32,
    pub sample_rate: u32,
    pub fbank: FbankSpec,
    pub window: usize,
    pub shift: usize,
    pub states: Vec<StateSpec>,
}

#[derive(Clone, Copy)]
pub struct ListenerOptions {
    pub posteriors: bool,
    pub top_k: usize,
    pub heads: Option<bool>,
}

impl Default for ListenerOptions {
    fn default() -> Self {
        ListenerOptions { posteriors: false, top_k: 5, heads: None }
    }
}

const V2_HEADS: [&str; 8] =
    ["inter1_log_probs", "timing_log_probs", "gem", "boundary", "conf", "tafkheem", "ghunna", "qalqalah"];

fn sigmoid(x: f64) -> f64 {
    1.0 / (1.0 + (-x).exp())
}

fn round4(x: f64) -> f64 {
    (x * 1e4).round() / 1e4
}

fn softmax3(d: &[f32]) -> Vec<f64> {
    let mut o = Vec::with_capacity(d.len());
    for c in d.chunks_exact(3) {
        let (a, b, cc) = (c[0] as f64, c[1] as f64, c[2] as f64);
        let m = a.max(b).max(cc);
        let e = [(a - m).exp(), (b - m).exp(), (cc - m).exp()];
        let z = e[0] + e[1] + e[2];
        o.extend([e[0] / z, e[1] / z, e[2] / z]);
    }
    o
}

/// The `k` most likely entries of a log-probability row, as (id, probability), best first.
pub fn top_k(row: &[f32], k: usize) -> Vec<(usize, f64)> {
    let mut best: Vec<(usize, f32)> = Vec::with_capacity(k);
    for (i, &v) in row.iter().enumerate() {
        if best.len() < k || v > best[best.len() - 1].1 {
            let mut j = if best.len() < k { best.len() } else { k - 1 };
            if best.len() < k {
                best.push((i, v));
            }
            while j > 0 && best[j - 1].1 < v {
                best[j] = best[j - 1];
                j -= 1;
            }
            best[j] = (i, v);
        }
    }
    best.into_iter().map(|(i, v)| (i, (v as f64).exp())).collect()
}

pub struct Listener<B: Backend> {
    m: Manifest,
    tokens: Vec<char>,
    backend: B,
    opts: ListenerOptions,
    k: usize,
    vocab: usize,
    want_heads: bool,
    fbank: Fbank,
    states: Vec<Tensor>,
    feats: Vec<Frame>,
    consumed: usize,
    fbank_frames: usize,
    out_frames: i64,
    emitted: i64,
    prev: usize,
    open: Option<Phoneme>,
    carried: bool,
    done: Vec<Phoneme>,
    ids: Vec<usize>,
    probs: Vec<f64>,
    multi: bool,
    heads: HeadsBuffer,
    snr: SnrEstimator,
    snr_frames: Vec<f64>,
    snr_from: i64,
}

impl<B: Backend> Listener<B> {
    pub fn new(m: Manifest, backend: B, opts: ListenerOptions) -> Self {
        let tokens: Vec<char> = m.tokens.chars().collect();
        let states = m.states.iter().map(|s| Tensor::zeros(&s.shape, s.dtype == "int64")).collect();
        Listener {
            vocab: tokens.len() + 1,
            tokens,
            k: opts.top_k,
            want_heads: opts.heads.unwrap_or(opts.posteriors),
            opts,
            backend,
            fbank: Fbank::new(),
            states,
            feats: Vec::new(),
            consumed: 0,
            fbank_frames: 0,
            out_frames: 0,
            emitted: 0,
            prev: 0,
            open: None,
            carried: false,
            done: Vec::new(),
            ids: Vec::new(),
            probs: Vec::new(),
            multi: false,
            heads: HeadsBuffer::default(),
            snr: SnrEstimator::default(),
            snr_frames: Vec::new(),
            snr_from: 0,
            m,
        }
    }

    /// Fbank frames consumed so far; audio time is `frames * 10 ms`.
    pub fn frames(&self) -> usize {
        self.fbank_frames
    }

    /// Output frames before this one are final.
    pub fn decoded(&self) -> i64 {
        self.emitted
    }

    fn collect_heads(&mut self, out: &crate::backend::Outputs, n: usize, at: i64) {
        let vocab = self.vocab;
        let rows = |name: &str, w: usize, frames: usize| -> Option<Vec<f32>> {
            let t = out.get(name)?;
            let d = t.f32();
            Some(d[..(frames * w).min(d.len())].to_vec())
        };
        let mut h = MultiHead { start_frame: at, n_frames: n as i64, vocab, ..Default::default() };
        h.inter1 = rows("inter1_log_probs", vocab, n).map(|d| d.iter().map(|&v| v as f64).collect());
        // Output frame t covers fbank frames 4t..4t+3; a frame past the audio reads 0 dB.
        let snr: Vec<f64> = (0..n as i64)
            .map(|t| {
                let a = 4 * (at + t) - self.snr_from;
                let (lo, hi) = (a.max(0) as usize, (a + 4).max(0) as usize);
                let xs = &self.snr_frames[lo.min(self.snr_frames.len())..hi.min(self.snr_frames.len())];
                if xs.is_empty() { 0.0 } else { xs.iter().sum::<f64>() / xs.len() as f64 }
            })
            .collect();
        h.snr = Some(snr);
        let drop = 4 * (at + n as i64) - self.snr_from;
        if drop > 0 {
            let d = (drop as usize).min(self.snr_frames.len());
            self.snr_frames.drain(..d);
            self.snr_from += drop;
        }
        let n_aux = 2 * n;
        let mut aux = Aux { start_frame: 2 * at, n_frames: n_aux as i64, ..Default::default() };
        let mut any = false;
        let mut put = |k: AuxKey, v: Option<Vec<f64>>| {
            if let Some(v) = v {
                aux_set(&mut aux, k, v);
                any = true;
            }
        };
        put(AuxKey::Timing, rows("timing_log_probs", vocab, n_aux).map(|d| d.iter().map(|&v| v as f64).collect()));
        put(
            AuxKey::Gem,
            rows("gem", 2, n_aux).map(|d| d.chunks_exact(2).map(|c| sigmoid(c[1] as f64 - c[0] as f64)).collect()),
        );
        put(AuxKey::Boundary, rows("boundary", 1, n_aux).map(|d| d.iter().map(|&v| sigmoid(v as f64)).collect()));
        put(AuxKey::Conf, rows("conf", 1, n_aux).map(|d| d.iter().map(|&v| sigmoid(v as f64)).collect()));
        put(AuxKey::Tafkheem, rows("tafkheem", 3, n_aux).map(|d| softmax3(&d)));
        put(AuxKey::Ghunna, rows("ghunna", 3, n_aux).map(|d| softmax3(&d)));
        put(AuxKey::Qalqalah, rows("qalqalah", 3, n_aux).map(|d| softmax3(&d)));
        if any {
            h.aux = Some(aux);
        }
        self.heads.add(h);
    }

    fn step(&mut self, window: &[Frame], keep: usize) -> Result<(), String> {
        let mels = self.m.fbank.mels;
        let mut x = Vec::with_capacity(self.m.window * mels);
        for f in window {
            x.extend_from_slice(&f[..mels]);
        }
        let x = Tensor { dims: vec![1, self.m.window as i64, mels as i64], data: Data::F32(x) };
        let mut feeds: Vec<(&str, &Tensor)> = vec![("x", &x)];
        for (s, t) in self.m.states.iter().zip(&self.states) {
            feeds.push((s.name.as_str(), t));
        }
        let mut out = self.backend.run(&feeds)?;
        drop(feeds);
        for (s, slot) in self.m.states.iter().zip(self.states.iter_mut()) {
            *slot = out.remove(&format!("new_{}", s.name)).ok_or_else(|| format!("model returned no new_{}", s.name))?;
        }
        let lp = out.get("log_probs").ok_or("model returned no log_probs")?.f32().to_vec();
        let vocab = self.vocab;
        let n = keep.min(lp.len() / vocab);
        self.multi = self.multi || V2_HEADS.iter().any(|h| out.contains_key(*h));
        if self.multi && self.want_heads {
            self.collect_heads(&out, n, self.out_frames);
        } else {
            self.snr_frames.clear();
        }
        for t in 0..n {
            let row = &lp[t * vocab..(t + 1) * vocab];
            let top = top_k(row, self.k);
            if self.opts.posteriors {
                for (id, p) in &top {
                    self.ids.push(*id);
                    self.probs.push(round4(*p));
                }
            }
            let (id, p) = top[0];
            let frame = self.out_frames + t as i64;
            if id != 0 && id == self.prev && self.open.is_some() {
                let o = self.open.as_mut().unwrap();
                o.end = frame;
                o.conf = o.conf.max(round4(p));
            } else if !(id != 0 && id == self.prev && self.carried) {
                if let Some(o) = self.open.take() {
                    self.done.push(o);
                }
                self.open = (id != 0).then(|| Phoneme {
                    p: self.tokens[id - 1].to_string(),
                    start: frame,
                    end: frame,
                    conf: round4(p),
                });
                self.carried = false;
            }
            if id != self.prev {
                self.carried = false;
            }
            self.prev = id;
        }
        self.out_frames += n as i64;
        // A run still open at the window's end goes out with it: continuing it in the next window can't change the token.
        if let Some(o) = self.open.take() {
            self.done.push(o);
            self.carried = true;
        }
        Ok(())
    }

    fn flush(&mut self, final_: bool) -> Option<PhonemeEvidence> {
        if final_ {
            if let Some(o) = self.open.take() {
                self.done.push(o);
            }
        }
        let until = self.open.as_ref().map_or(self.out_frames, |o| o.start);
        if until <= self.emitted && self.done.is_empty() {
            return None;
        }
        let mut e = PhonemeEvidence {
            inventory: self.m.inventory.clone(),
            frame_ms: self.m.frame_ms,
            phonemes: std::mem::take(&mut self.done),
            posteriors: None,
            heads: None,
            decoded_to: None,
        };
        if self.opts.posteriors {
            let n = (until - self.emitted).max(0);
            let cut = (n as usize * self.k).min(self.ids.len());
            e.posteriors = Some(Posteriors {
                k: self.k,
                start_frame: self.emitted,
                n_frames: n,
                ids: self.ids.drain(..cut).collect(),
                probs: self.probs.drain(..cut).collect(),
            });
        }
        if self.multi && self.want_heads {
            e.heads = self.heads.take(until - self.emitted);
        }
        self.emitted = until;
        Some(e)
    }

    fn drain(&mut self) -> Result<(), String> {
        let w = self.m.window;
        while self.feats.len() - self.consumed >= w {
            let win: Vec<Frame> = self.feats[self.consumed..self.consumed + w].to_vec();
            self.step(&win, usize::MAX)?;
            self.consumed += self.m.shift;
        }
        if self.consumed > 4 * w {
            self.feats.drain(..self.consumed);
            self.consumed = 0;
        }
        Ok(())
    }

    /// 16 kHz audio; returns the evidence that became final, or None when none did.
    pub fn push(&mut self, samples: &[f32]) -> Result<Option<PhonemeEvidence>, String> {
        let f = self.fbank.push(samples);
        self.fbank_frames += f.len();
        if self.want_heads && (self.multi || self.out_frames == 0) {
            for x in &f {
                let v = self.snr.push(x);
                self.snr_frames.push(v);
            }
        }
        self.feats.extend(f);
        self.drain()?;
        Ok(self.flush(false))
    }

    /// Pads and drains the stream: the rest of the evidence.
    pub fn end(&mut self) -> Result<Option<PhonemeEvidence>, String> {
        let outputs_for = |frames: usize| ((frames as i64 - 7).div_euclid(2) + 1).div_euclid(2).max(0);
        let total = outputs_for(self.fbank_frames);
        let pad: Frame = [self.m.fbank.pad_value; MELS];
        let w = self.m.window;
        while self.out_frames < total {
            while self.feats.len() - self.consumed < w {
                self.feats.push(pad);
            }
            let win: Vec<Frame> = self.feats[self.consumed..self.consumed + w].to_vec();
            self.step(&win, (total - self.out_frames) as usize)?;
            self.consumed += self.m.shift;
        }
        Ok(self.flush(true))
    }
}
