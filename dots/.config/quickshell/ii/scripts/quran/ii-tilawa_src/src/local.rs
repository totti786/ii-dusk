//! Streaming alignment around a bookmark: one DP column over a window of nearby ayahs, advanced one observed phoneme at
//! a time, with jump arcs from the best state to any word start in the window. Port of `engine/local.ts`.

use crate::fuzzy::{deletion_cost, insertion_cost, sub_cost, UNIT};
use crate::reference::ReferenceIndex;
use std::collections::HashSet;
use std::rc::Rc;

const JUMP_COST: f64 = 2.0 * UNIT;
const JUMP_DISTANCE: f64 = 1e-3;
const BACK_AYAHS: i64 = 2;
const AHEAD_AYAHS: i64 = 2;
const SURAH_ENTRY: f64 = 3.0 * UNIT;
const RECENT: usize = 16;

#[derive(Clone, Copy, Debug)]
pub struct LocalPosition {
    /// Reference phonemes consumed up to here (exclusive end of the last matched phoneme).
    pub offset: usize,
    /// Where the current contiguous run began; resets on a jump.
    pub origin: i32,
    /// Unweighted edits along the run, for its PER.
    pub edits: i32,
    /// Weighted cost per observed phoneme over the last `RECENT` phonemes, in plain edits.
    pub recent_cost: f64,
    /// Weighted cost of the last observed phoneme, in plain edits.
    pub step_cost: f64,
}

#[derive(Clone)]
pub struct LocalState {
    lo: usize,
    cost: Vec<f64>,
    origin: Vec<i32>,
    edits: Vec<i32>,
    best: usize,
    ayah: i64,
    recent: Vec<f64>,
}

/// What the search needs from the index, computed once and shared by every search.
pub struct LocalTables {
    ayah_of_word: Vec<usize>,
    ayah_start: Vec<usize>,
    ayah_end: Vec<usize>,
    word_starts: Vec<bool>,
    surah_first: HashSet<usize>,
}

impl LocalTables {
    pub fn new(index: &ReferenceIndex) -> Rc<Self> {
        let (mut ayah_of_word, mut ayah_start, mut ayah_end) = (Vec::new(), Vec::<usize>::new(), Vec::<usize>::new());
        for (i, w) in index.words.iter().enumerate() {
            let new_ayah = i == 0 || index.words[i - 1].surah != w.surah || index.words[i - 1].ayah != w.ayah;
            if new_ayah {
                ayah_start.push(w.start);
                ayah_end.push(0);
            }
            ayah_of_word.push(ayah_start.len() - 1);
            *ayah_end.last_mut().unwrap() = w.end;
        }
        let mut word_starts = vec![false; index.phonemes.len() + 2];
        for w in &index.words {
            word_starts[w.start] = true;
        }
        // At-Tawba is the one surah entered without a basmala.
        let surah_first = index
            .words
            .iter()
            .enumerate()
            .filter(|(i, w)| *i > 0 && w.surah != index.words[i - 1].surah && w.surah != 9)
            .map(|(_, w)| w.start)
            .collect();
        Rc::new(LocalTables { ayah_of_word, ayah_start, ayah_end, word_starts, surah_first })
    }
}

pub struct LocalSearch<'a> {
    index: &'a ReferenceIndex,
    t: Rc<LocalTables>,
    lo: usize,
    cost: Vec<f64>,
    origin: Vec<i32>,
    edits: Vec<i32>,
    best: usize,
    ayah: i64,
    recent: Vec<f64>,
}

impl<'a> LocalSearch<'a> {
    pub fn new(index: &'a ReferenceIndex, t: Rc<LocalTables>, offset: usize, origin: i32, edits: i32) -> Self {
        let mut s = LocalSearch {
            index,
            t,
            lo: 0,
            cost: vec![],
            origin: vec![],
            edits: vec![],
            best: offset,
            ayah: -1,
            recent: vec![],
        };
        s.recentre(offset);
        let k = offset - s.lo;
        s.cost[k] = 0.0;
        s.origin[k] = origin;
        s.edits[k] = edits;
        s
    }

    fn surah_of(&self, offset: usize) -> u32 {
        self.index.words[self.index.word_at(offset)].surah
    }
    fn entry(&self, offset: usize) -> f64 {
        if self.t.surah_first.contains(&offset) { SURAH_ENTRY } else { 0.0 }
    }
    fn crossing(&self, offset: usize) -> f64 {
        if self.surah_of(offset) == self.surah_of(self.best.saturating_sub(1)) { 0.0 } else { SURAH_ENTRY }
    }
    fn ayah_of(&self, offset: usize) -> i64 {
        self.t.ayah_of_word[self.index.word_at(offset.saturating_sub(1))] as i64
    }

    fn recentre(&mut self, offset: usize) {
        let a = self.ayah_of(offset);
        if a == self.ayah {
            return;
        }
        self.ayah = a;
        let new_lo = self.t.ayah_start[(a - BACK_AYAHS).max(0) as usize];
        let new_hi = self.t.ayah_end[((a + AHEAD_AYAHS) as usize).min(self.t.ayah_end.len() - 1)];
        let len = new_hi - new_lo + 1;
        let mut c = vec![f64::INFINITY; len];
        let mut o = vec![0i32; len];
        let mut e = vec![0i32; len];
        for i in 0..len {
            let old = (new_lo + i) as i64 - self.lo as i64;
            if old >= 0 && (old as usize) < self.cost.len() {
                let old = old as usize;
                c[i] = self.cost[old];
                o[i] = self.origin[old];
                e[i] = self.edits[old];
            }
        }
        self.lo = new_lo;
        self.cost = c;
        self.origin = o;
        self.edits = e;
    }

    /// Consume one observed phoneme.
    pub fn step(&mut self, p: char) {
        let r = &self.index.phonemes;
        let n = self.cost.len();
        let base = self.cost[self.best - self.lo];
        let mut c = vec![0.0f64; n];
        let mut o = vec![0i32; n];
        let mut e = vec![0i32; n];
        for i in 0..n {
            let at = self.lo + i;
            let mut bc = self.cost[i] + insertion_cost(r, at, p, r.len());
            let mut bo = self.origin[i];
            let mut be = self.edits[i] + 1;
            if i > 0 {
                let s = sub_cost(r[at - 1], p) + self.entry(at - 1);
                let edit = if r[at - 1] == p { 0 } else { 1 };
                // On a tie, consuming the reference beats an insertion, so a correct recitation keeps advancing.
                if self.cost[i - 1] + s <= bc {
                    bc = self.cost[i - 1] + s;
                    bo = self.origin[i - 1];
                    be = self.edits[i - 1] + edit;
                }
                let from = at - 1;
                if from != self.best && self.t.word_starts[from] {
                    let cross = if self.entry(at - 1) != 0.0 { 0.0 } else { self.crossing(from) };
                    let j = base + JUMP_COST + (from as f64 - self.best as f64).abs() * JUMP_DISTANCE + s + cross;
                    if j < bc {
                        bc = j;
                        bo = from as i32;
                        be = edit;
                    }
                }
                let d = c[i - 1] + deletion_cost(r, at - 1) + self.entry(at - 1);
                if d < bc {
                    bc = d;
                    bo = o[i - 1];
                    be = e[i - 1] + 1;
                }
            }
            c[i] = bc;
            o[i] = bo;
            e[i] = be;
        }
        // Lowest cost wins; ties go to the state nearest plain forward progress.
        let mut k: Option<usize> = None;
        for i in 0..n {
            let better = match k {
                None => true,
                Some(k) => {
                    c[i] < c[k]
                        || (c[i] == c[k]
                            && ((self.lo + i) as f64 - self.best as f64 - 1.0).abs()
                                < ((self.lo + k) as f64 - self.best as f64 - 1.0).abs())
                }
            };
            if better {
                k = Some(i);
            }
        }
        let k = k.unwrap();
        let min = c[k];
        for v in c.iter_mut() {
            *v -= min;
        }
        self.recent.push(min - base);
        if self.recent.len() > RECENT {
            self.recent.remove(0);
        }
        self.cost = c;
        self.origin = o;
        self.edits = e;
        self.best = self.lo + k;
        let b = self.best;
        self.recentre(b);
    }

    pub fn position(&self) -> LocalPosition {
        let i = self.best - self.lo;
        let recent_cost = if self.recent.is_empty() { 0.0 } else { self.recent.iter().sum::<f64>() / UNIT / self.recent.len() as f64 };
        LocalPosition {
            offset: self.best,
            origin: self.origin[i],
            edits: self.edits[i],
            recent_cost,
            step_cost: self.recent.last().copied().unwrap_or(0.0) / UNIT,
        }
    }

    pub fn save(&self) -> LocalState {
        LocalState {
            lo: self.lo,
            cost: self.cost.clone(),
            origin: self.origin.clone(),
            edits: self.edits.clone(),
            best: self.best,
            ayah: self.ayah,
            recent: self.recent.clone(),
        }
    }

    pub fn restore(&mut self, s: &LocalState) {
        self.lo = s.lo;
        self.cost = s.cost.clone();
        self.origin = s.origin.clone();
        self.edits = s.edits.clone();
        self.best = s.best;
        self.ayah = s.ayah;
        self.recent = s.recent.clone();
    }
}
