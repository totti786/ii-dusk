//! Top-k posterior rows accumulated across a session, and the CTC negative log-likelihood over them.
//! Port of `engine/ctc.ts`.

use crate::evidence::Posteriors;
use std::collections::HashMap;

/// Floor for any token's probability, so log-scores stay finite.
const MIN_P: f64 = 1e-6;

pub struct PosteriorFrames {
    size: usize,
    boundary_id: Option<usize>,
    ids: Vec<usize>,
    probs: Vec<f64>,
    k: usize,
    start: i64,
    cache: HashMap<i64, Vec<f64>>,
}

impl PosteriorFrames {
    pub fn new(size: usize, boundary_id: Option<usize>) -> Self {
        PosteriorFrames { size, boundary_id, ids: vec![], probs: vec![], k: 0, start: -1, cache: HashMap::new() }
    }

    pub fn start_frame(&self) -> i64 {
        self.start
    }

    pub fn end_frame(&self) -> i64 {
        self.start + (self.ids.len() / self.k.max(1)) as i64
    }

    pub fn append(&mut self, p: &Posteriors) -> Result<(), String> {
        let want = p.n_frames as usize * p.k;
        if p.ids.len() != want || p.probs.len() != want {
            return Err(format!("Posterior rows hold {} ids and {} probs, expected nFrames x k = {want}", p.ids.len(), p.probs.len()));
        }
        if self.k != 0 && p.k != self.k {
            return Err(format!("Posterior k changed from {} to {} within a session", self.k, p.k));
        }
        if self.start != -1 && p.start_frame != self.end_frame() {
            return Err(format!("Posterior rows start at frame {}, expected {} to continue the session", p.start_frame, self.end_frame()));
        }
        if let Some(bad) = p.ids.iter().find(|&&i| i > self.size) {
            return Err(format!("Posterior token id {bad} is outside the inventory's 0..{}", self.size));
        }
        if self.start == -1 {
            self.start = p.start_frame;
        }
        self.k = p.k;
        self.ids.extend_from_slice(&p.ids);
        self.probs.extend_from_slice(&p.probs);
        Ok(())
    }

    /// Forget rows before `frame`.
    pub fn drop_before(&mut self, frame: i64) {
        let have = (self.ids.len() / self.k.max(1)) as i64;
        let drop = have.min(frame - self.start);
        if drop <= 0 {
            return;
        }
        let n = drop as usize * self.k;
        self.ids.drain(..n);
        self.probs.drain(..n);
        self.start += drop;
        let s = self.start;
        self.cache.retain(|f, _| *f >= s);
    }

    /// Whether token `id` is among the listed top-k at `frame`.
    pub fn lists(&self, frame: i64, id: usize) -> bool {
        let r = (frame - self.start) as usize * self.k;
        (0..self.k).any(|c| self.ids.get(r + c) == Some(&id))
    }

    /// Log-probabilities of blank and every token at `frame`; omitted mass is spread over the unlisted tokens.
    pub fn row(&mut self, frame: i64) -> &Vec<f64> {
        if !self.cache.contains_key(&frame) {
            let row = self.build_row(frame);
            self.cache.insert(frame, row);
        }
        &self.cache[&frame]
    }

    fn build_row(&self, frame: i64) -> Vec<f64> {
        let r = (frame - self.start) as usize * self.k;
        let mut p = vec![0.0f64; self.size + 1];
        let mut listed = 0.0;
        let mut unlisted = self.size + 1;
        for c in 0..self.k {
            let id = self.ids[r + c];
            if p[id] == 0.0 {
                unlisted -= 1;
            }
            p[id] += self.probs[r + c];
            listed += self.probs[r + c];
        }
        let rest = if unlisted > 0 { (1.0 - listed).max(0.0) / unlisted as f64 } else { 0.0 };
        let mut total = 0.0;
        for v in p.iter_mut() {
            if *v == 0.0 {
                *v = rest;
            }
            total += *v;
        }
        if let Some(b) = self.boundary_id {
            if b > 0 && b <= self.size {
                p[0] += p[b];
                p[b] = 0.0;
            }
        }
        p.iter().map(|v| (v / total).max(MIN_P).ln()).collect()
    }

    /// CTC negative log-likelihood, in nats, of `labels` over frames `[from, to)`. See `ctc_nll`.
    pub fn nll(&mut self, labels: &[usize], from: i64, to: i64, repeats: &[(i64, i64)], cut: Option<(i64, i64)>) -> f64 {
        for f in from..to {
            if !self.cache.contains_key(&f) {
                let row = self.build_row(f);
                self.cache.insert(f, row);
            }
        }
        let cache = &self.cache;
        ctc_nll(&|f| cache.get(&f).map(|v| v.as_slice()).unwrap_or(&[]), labels, from, to, repeats, cut)
    }
}

pub fn log_add(a: f64, b: f64) -> f64 {
    if a == f64::NEG_INFINITY {
        return b;
    }
    if b == f64::NEG_INFINITY {
        return a;
    }
    if a > b { a + (b - a).exp().ln_1p() } else { b + (a - b).exp().ln_1p() }
}

/// States that may re-enter each label, for contiguous repeat arcs. None when there are none.
fn repeat_back(repeats: &[(i64, i64)], l: usize) -> Option<Vec<Vec<usize>>> {
    if repeats.is_empty() || l == 0 {
        return None;
    }
    let s_len = 2 * l + 1;
    let mut lists: Vec<Vec<usize>> = vec![vec![]; l];
    let mut any = false;
    for &(start, end) in repeats {
        if start < 0 || end < start || end >= l as i64 {
            continue;
        }
        let (start, end) = (start as usize, end as usize);
        for state in [2 * end + 1, 2 * end + 2] {
            if state >= s_len || state == 2 * start + 1 || lists[start].contains(&state) {
                continue;
            }
            lists[start].push(state);
            any = true;
        }
    }
    any.then_some(lists)
}

/// CTC negative log-likelihood of `labels` over frames `[from, to)` of any log-probability rows (blank at 0).
pub fn ctc_nll<'a>(
    row_at: &dyn Fn(i64) -> &'a [f64],
    labels: &[usize],
    mut from: i64,
    to: i64,
    repeats: &[(i64, i64)],
    cut: Option<(i64, i64)>,
) -> f64 {
    let l = labels.len();
    // Excise frames, rather than forcing them to blank.
    if let Some(c) = cut {
        if from >= c.0 && from < c.1 {
            from = c.1;
        }
    }
    if to <= from {
        return if l > 0 { f64::INFINITY } else { 0.0 };
    }
    let s_len = 2 * l + 1;
    let label = |s: usize| if s % 2 == 0 { 0 } else { labels[(s - 1) >> 1] };
    let back = repeat_back(repeats, l);
    let mut prev = vec![f64::NEG_INFINITY; s_len];
    let mut next = vec![0.0f64; s_len];
    let r0 = row_at(from);
    prev[0] = r0[0];
    if l > 0 {
        prev[1] = r0[label(1)];
    }
    for f in from + 1..to {
        if let Some(c) = cut {
            if f >= c.0 && f < c.1 {
                continue;
            }
        }
        let row = row_at(f);
        for s in 0..s_len {
            let mut a = prev[s];
            if s > 0 {
                a = log_add(a, prev[s - 1]);
            }
            if s > 1 && s % 2 == 1 && label(s) != label(s - 2) {
                a = log_add(a, prev[s - 2]);
            }
            if let Some(b) = &back {
                if s % 2 == 1 {
                    for &x in &b[(s - 1) >> 1] {
                        a = log_add(a, prev[x]);
                    }
                }
            }
            next[s] = a + row[label(s)];
        }
        std::mem::swap(&mut prev, &mut next);
    }
    let end = if l > 0 { log_add(prev[s_len - 1], prev[s_len - 2]) } else { prev[0] };
    -end
}
