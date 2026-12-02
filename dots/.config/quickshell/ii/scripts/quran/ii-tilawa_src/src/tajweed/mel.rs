//! Whisper's 80-band log-mel features without the 30 s padding, as faster-whisper's FeatureExtractor computes them.

const N_FFT: usize = 400;
const HOP: usize = 160;
const BINS: usize = N_FFT / 2 + 1;
pub const MELS: usize = 80;
pub const MAX_FRAMES: usize = 3000;

/// Slaney mel filters: [band][bin].
fn filters() -> Vec<[f32; BINS]> {
    let f_sp = 200.0 / 3.0;
    let min_log_mel = 1000.0 / f_sp;
    let logstep = (6.4f64).ln() / 27.0;
    let max_mel = 45.245640471924965;
    let freqs: Vec<f64> = (0..MELS + 2)
        .map(|i| {
            let m = max_mel * i as f64 / (MELS + 1) as f64;
            if m >= min_log_mel { 1000.0 * (logstep * (m - min_log_mel)).exp() } else { f_sp * m }
        })
        .collect();
    (0..MELS)
        .map(|b| {
            let mut row = [0f32; BINS];
            let norm = 2.0 / (freqs[b + 2] - freqs[b]);
            for (k, w) in row.iter_mut().enumerate() {
                let hz = k as f64 * 16000.0 / N_FFT as f64;
                let lower = (hz - freqs[b]) / (freqs[b + 1] - freqs[b]);
                let upper = (freqs[b + 2] - hz) / (freqs[b + 2] - freqs[b + 1]);
                *w = (lower.min(upper).max(0.0) * norm) as f32;
            }
            row
        })
        .collect()
}

/// `(features [MELS * frames], frames)`, frames even and at most `MAX_FRAMES`. `audio` is 16 kHz mono, longer than 25 ms.
pub fn log_mel(audio: &[f32]) -> (Vec<f32>, usize) {
    let pad = N_FFT / 2;
    let n = audio.len();
    if n <= pad {
        return (Vec::new(), 0);
    }
    let mut x = Vec::with_capacity(n + 2 * pad);
    x.extend((1..=pad).rev().map(|i| audio[i]));
    x.extend_from_slice(audio);
    x.extend((1..=pad).map(|i| audio[n - 1 - i]));
    let all = 1 + (x.len() - N_FFT) / HOP;
    let total = all - 1; // the last frame is dropped
    let window: Vec<f64> = (0..N_FFT).map(|i| (0.5 - 0.5 * (std::f64::consts::TAU * i as f64 / N_FFT as f64).cos()) as f32 as f64).collect();
    let table: Vec<(f64, f64)> = (0..N_FFT).map(|i| { let a = std::f64::consts::TAU * i as f64 / N_FFT as f64; (a.cos(), a.sin()) }).collect();
    let bank = filters();
    let mut spec = vec![0f32; MELS * total];
    let mut frame = [0f64; N_FFT];
    let mut power = [0f32; BINS];
    for t in 0..total {
        for i in 0..N_FFT {
            frame[i] = x[t * HOP + i] as f64 * window[i];
        }
        for (k, p) in power.iter_mut().enumerate() {
            let (mut re, mut im, mut at) = (0f64, 0f64, 0usize);
            for v in frame.iter() {
                re += v * table[at].0;
                im -= v * table[at].1;
                at += k;
                if at >= N_FFT {
                    at -= N_FFT;
                }
            }
            *p = (re * re + im * im) as f32;
        }
        for (b, row) in bank.iter().enumerate() {
            spec[b * total + t] = row.iter().zip(power.iter()).map(|(a, b)| a * b).sum();
        }
    }
    let mut top = f32::MIN;
    for v in spec.iter_mut() {
        *v = v.max(1e-10).log10();
        top = top.max(*v);
    }
    for v in spec.iter_mut() {
        *v = (v.max(top - 8.0) + 4.0) / 4.0;
    }
    let keep = (total / 2 * 2).min(MAX_FRAMES);
    let mut out = Vec::with_capacity(MELS * keep);
    for b in 0..MELS {
        out.extend_from_slice(&spec[b * total..b * total + keep]);
    }
    (out, keep)
}
