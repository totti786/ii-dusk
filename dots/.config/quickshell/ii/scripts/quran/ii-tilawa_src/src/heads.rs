//! Contiguous multi-head rows, appended per window and cut into chunks of whole 40 ms frames (with their two 20 ms
//! frames each). Port of `HeadsBuffer` in tilawa-core's `engine/multihead.ts`.

use crate::evidence::{Aux, MultiHead};

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum AuxKey {
    Timing,
    Gem,
    Boundary,
    Conf,
    Tafkheem,
    Ghunna,
    Qalqalah,
}

pub const AUX_KEYS: [AuxKey; 7] = [
    AuxKey::Timing,
    AuxKey::Gem,
    AuxKey::Boundary,
    AuxKey::Conf,
    AuxKey::Tafkheem,
    AuxKey::Ghunna,
    AuxKey::Qalqalah,
];

impl AuxKey {
    fn idx(self) -> usize {
        AUX_KEYS.iter().position(|k| *k == self).unwrap()
    }
    /// Floats per 20 ms frame.
    fn width(self, vocab: usize) -> usize {
        match self {
            AuxKey::Timing => vocab,
            AuxKey::Gem | AuxKey::Boundary | AuxKey::Conf => 1,
            _ => 3,
        }
    }
}

pub fn aux_get(a: &Aux, k: AuxKey) -> &Option<Vec<f64>> {
    match k {
        AuxKey::Timing => &a.timing,
        AuxKey::Gem => &a.gem,
        AuxKey::Boundary => &a.boundary,
        AuxKey::Conf => &a.conf,
        AuxKey::Tafkheem => &a.tafkheem,
        AuxKey::Ghunna => &a.ghunna,
        AuxKey::Qalqalah => &a.qalqalah,
    }
}

pub fn aux_set(a: &mut Aux, k: AuxKey, v: Vec<f64>) {
    let slot = match k {
        AuxKey::Timing => &mut a.timing,
        AuxKey::Gem => &mut a.gem,
        AuxKey::Boundary => &mut a.boundary,
        AuxKey::Conf => &mut a.conf,
        AuxKey::Tafkheem => &mut a.tafkheem,
        AuxKey::Ghunna => &mut a.ghunna,
        AuxKey::Qalqalah => &mut a.qalqalah,
    };
    *slot = Some(v);
}

pub struct HeadsBuffer {
    start_frame: i64,
    vocab: usize,
    inter1: Option<Vec<f64>>,
    snr: Option<Vec<f64>>,
    aux: [Option<Vec<f64>>; 7],
    frames: i64,
}

impl Default for HeadsBuffer {
    fn default() -> Self {
        HeadsBuffer { start_frame: -1, vocab: 0, inter1: None, snr: None, aux: Default::default(), frames: 0 }
    }
}

fn splice(v: &mut Vec<f64>, n: usize) -> Vec<f64> {
    let n = n.min(v.len());
    v.drain(..n).collect()
}

impl HeadsBuffer {
    pub fn len(&self) -> i64 {
        self.frames
    }

    pub fn add(&mut self, h: MultiHead) {
        if self.start_frame < 0 {
            self.start_frame = h.start_frame;
        }
        self.vocab = h.vocab;
        if let Some(v) = h.inter1 {
            self.inter1.get_or_insert_with(Vec::new).extend(v);
        }
        if let Some(v) = h.snr {
            self.snr.get_or_insert_with(Vec::new).extend(v);
        }
        if let Some(a) = h.aux {
            for k in AUX_KEYS {
                if let Some(v) = aux_get(&a, k) {
                    self.aux[k.idx()].get_or_insert_with(Vec::new).extend_from_slice(v);
                }
            }
        }
        self.frames += h.n_frames;
    }

    /// The first `n` 40 ms frames (fewer if not held), removed from the buffer; None when nothing is held.
    pub fn take(&mut self, n: i64) -> Option<MultiHead> {
        if self.start_frame < 0 || self.frames == 0 {
            return None;
        }
        let n = n.clamp(0, self.frames);
        let vocab = self.vocab;
        let mut out = MultiHead { start_frame: self.start_frame, n_frames: n, vocab, ..Default::default() };
        if let Some(v) = self.inter1.as_mut() {
            out.inter1 = Some(splice(v, n as usize * vocab));
        }
        if let Some(v) = self.snr.as_mut() {
            out.snr = Some(splice(v, n as usize));
        }
        if self.aux.iter().any(|a| a.is_some()) {
            let mut aux = Aux { start_frame: 2 * self.start_frame, n_frames: 2 * n, ..Default::default() };
            for k in AUX_KEYS {
                if let Some(v) = self.aux[k.idx()].as_mut() {
                    let w = k.width(vocab);
                    let rows = splice(v, 2 * n as usize * w);
                    aux.n_frames = aux.n_frames.min((rows.len() / w) as i64);
                    aux_set(&mut aux, k, rows);
                }
            }
            out.aux = Some(aux);
        }
        self.start_frame += n;
        self.frames -= n;
        Some(out)
    }
}
