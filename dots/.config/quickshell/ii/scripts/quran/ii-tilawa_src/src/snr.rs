//! Local SNR per fbank frame, from the log-mel energies the listener already computes. Port of `runtime/snr.ts`.

use crate::fbank::Frame;

const DB: f64 = 10.0 / std::f64::consts::LN_10;

pub struct SnrEstimator {
    floor: f64,
    rise_db: f64,
    max_db: f64,
}

impl Default for SnrEstimator {
    fn default() -> Self {
        SnrEstimator { floor: f64::INFINITY, rise_db: 0.02, max_db: 60.0 }
    }
}

impl SnrEstimator {
    /// One fbank frame (natural-log mel energies); returns its SNR in dB.
    pub fn push(&mut self, log_mel: &Frame) -> f64 {
        let m = log_mel.iter().fold(f64::NEG_INFINITY, |a, &v| a.max(v as f64));
        let s: f64 = log_mel.iter().map(|&v| (v as f64 - m).exp()).sum();
        let db = DB * (m + (s / log_mel.len() as f64).ln());
        self.floor = db.min(self.floor + self.rise_db);
        self.max_db.min((db - self.floor).max(0.0))
    }
}
