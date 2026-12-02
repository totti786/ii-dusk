//! Streaming 80-dim log-mel fbank at 16 kHz, identical to the student's training features:
//! `torchaudio.compliance.kaldi.fbank(w, num_mel_bins=80, dither=0, energy_floor=1e-10, high_freq=-400)` on float
//! samples in [-1, 1]: 25 ms povey window, 10 ms shift, snip_edges, per-frame DC removal, pre-emphasis 0.97.
//! A line-for-line port of tilawa-core's `runtime/fbank.ts`, in f64 as the original.

use std::f64::consts::PI;

pub const SAMPLE_RATE: usize = 16000;
const WIN: usize = 400;
const HOP: usize = 160;
const NFFT: usize = 512;
pub const MELS: usize = 80;
const EPS: f64 = 1.1920928955078125e-7;

pub type Frame = [f32; MELS];

fn mel(hz: f64) -> f64 {
    1127.0 * (1.0 + hz / 700.0).ln()
}

struct MelBin {
    start: usize,
    weights: Vec<f64>,
}

fn make_mel_bank(high_frequency: f64) -> Vec<MelBin> {
    let lo = mel(20.0);
    let hi = mel(high_frequency);
    let step = (hi - lo) / (MELS as f64 + 1.0);
    (0..MELS)
        .map(|m| {
            let (l, c, r) = (
                lo + m as f64 * step,
                lo + (m as f64 + 1.0) * step,
                lo + (m as f64 + 2.0) * step,
            );
            let mut bins = Vec::new();
            let mut weights = Vec::new();
            for k in 0..NFFT / 2 {
                let f = mel(k as f64 * SAMPLE_RATE as f64 / NFFT as f64);
                let v = ((f - l) / (c - l)).min((r - f) / (r - c));
                if v > 0.0 {
                    bins.push(k);
                    weights.push(v);
                }
            }
            MelBin { start: bins.first().copied().unwrap_or(0), weights }
        })
        .collect()
}

pub struct Fbank {
    bank: Vec<MelBin>,
    povey: Vec<f64>,
    cos: Vec<f64>,
    sin: Vec<f64>,
    reversed: Vec<usize>,
    pending: Vec<f32>,
    re: Vec<f64>,
    im: Vec<f64>,
}

impl Default for Fbank {
    fn default() -> Self {
        Self::new()
    }
}

impl Fbank {
    pub fn new() -> Self {
        let povey = (0..WIN)
            .map(|i| (0.5 - 0.5 * (2.0 * PI * i as f64 / (WIN as f64 - 1.0)).cos()).powf(0.85))
            .collect();
        let cos = (0..NFFT / 2).map(|k| (-2.0 * PI * k as f64 / NFFT as f64).cos()).collect();
        let sin = (0..NFFT / 2).map(|k| (-2.0 * PI * k as f64 / NFFT as f64).sin()).collect();
        let reversed = (0..NFFT)
            .map(|i| {
                let (mut r, mut b, mut x) = (0usize, 1usize, i);
                while b < NFFT {
                    r = (r << 1) | (x & 1);
                    b <<= 1;
                    x >>= 1;
                }
                r
            })
            .collect();
        Fbank {
            bank: make_mel_bank(SAMPLE_RATE as f64 / 2.0 - 400.0),
            povey,
            cos,
            sin,
            reversed,
            pending: Vec::new(),
            re: vec![0.0; NFFT],
            im: vec![0.0; NFFT],
        }
    }

    fn fft(&mut self) {
        let (re, im) = (&mut self.re, &mut self.im);
        for i in 0..NFFT {
            let j = self.reversed[i];
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }
        let mut len = 2;
        while len <= NFFT {
            let half = len >> 1;
            let stride = NFFT / len;
            let mut i = 0;
            while i < NFFT {
                for k in 0..half {
                    let (wr, wi) = (self.cos[k * stride], self.sin[k * stride]);
                    let (a, b) = (i + k, i + k + half);
                    let xr = re[b] * wr - im[b] * wi;
                    let xi = re[b] * wi + im[b] * wr;
                    re[b] = re[a] - xr;
                    im[b] = im[a] - xi;
                    re[a] += xr;
                    im[a] += xi;
                }
                i += len;
            }
            len <<= 1;
        }
    }

    /// Accepts 16 kHz float samples in [-1, 1]; returns every newly complete frame.
    pub fn push(&mut self, samples: &[f32]) -> Vec<Frame> {
        let mut buf = std::mem::take(&mut self.pending);
        buf.extend_from_slice(samples);
        let mut out = Vec::new();
        let mut off = 0;
        while off + WIN <= buf.len() {
            self.re.iter_mut().for_each(|v| *v = 0.0);
            self.im.iter_mut().for_each(|v| *v = 0.0);
            let mut mean = 0.0f64;
            for i in 0..WIN {
                mean += buf[off + i] as f64;
            }
            mean /= WIN as f64;
            for i in (0..WIN).rev() {
                let x = buf[off + i] as f64 - mean;
                let prev = if i > 0 { buf[off + i - 1] as f64 - mean } else { x };
                self.re[i] = (x - 0.97 * prev) * self.povey[i];
            }
            self.fft();
            let mut frame = [0f32; MELS];
            for (m, slot) in frame.iter_mut().enumerate() {
                let bin = &self.bank[m];
                let mut e = 0.0f64;
                for (j, w) in bin.weights.iter().enumerate() {
                    let k = bin.start + j;
                    e += w * (self.re[k] * self.re[k] + self.im[k] * self.im[k]);
                }
                *slot = e.max(EPS).ln() as f32;
            }
            out.push(frame);
            off += HOP;
        }
        self.pending = buf.split_off(off);
        out
    }
}
