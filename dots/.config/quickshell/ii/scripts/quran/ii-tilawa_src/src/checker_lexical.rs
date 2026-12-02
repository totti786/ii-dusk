//! Whole-word vocabulary checks for the checker. Port of `engine/checker-lexical.ts`.

use crate::fuzzy::{collapse_held, deletion_cost, insertion_cost, sub_cost, UNIT};
use crate::reference::{Ph, ReferenceIndex};
use indexmap::IndexSet;
use std::collections::{HashMap, HashSet};

const CONSONANT_LIST: &str = "ءبتثجحخدذرزسشصضطظعغفقكلمنهوي";
fn is_consonant(c: char) -> bool {
    CONSONANT_LIST.contains(c)
}
pub fn form(s: &[char]) -> Ph {
    collapse_held(s)
}
/// A grammatical ending stays at the tail. Longer than this, the divergence is the stem.
const END: usize = 4;

struct Residual {
    stem: Ph,
    sa: Ph,
    sb: Ph,
}

fn residual(a: &[char], b: &[char]) -> Option<Residual> {
    let mut i = 0;
    while i < a.len() && i < b.len() && a[i] == b[i] {
        i += 1;
    }
    let (sa, sb) = (&a[i..], &b[i..]);
    if i == 0 || sa.len() > END || sb.len() > END || i <= sa.len() || i <= sb.len() {
        return None;
    }
    Some(Residual { stem: a[..i].to_vec(), sa: sa.to_vec(), sb: sb.to_vec() })
}

fn consonants_of(s: &[char]) -> Ph {
    s.iter().copied().filter(|&c| is_consonant(c)).collect()
}

fn end_segment(sa: &[char], sb: &[char]) -> Option<Ph> {
    let (ca, cb) = (consonants_of(sa), consonants_of(sb));
    if ca.is_empty() == cb.is_empty() {
        return None;
    }
    Some(if ca.is_empty() { cb } else { ca })
}

/// Cost of the tails only. The matched stem stays put.
fn ending_cost(stem: &[char], sa: &[char], sb: &[char]) -> f64 {
    let mut reference: Ph = stem.to_vec();
    reference.extend_from_slice(sa);
    let (base, n, m) = (stem.len(), sa.len(), sb.len());
    let end = reference.len();
    let mut row = vec![0.0; m + 1];
    for j in 1..=m {
        row[j] = row[j - 1] + insertion_cost(&reference, base, sb[j - 1], end);
    }
    for i in 1..=n {
        let mut next = vec![0.0; m + 1];
        next[0] = row[0] + deletion_cost(&reference, base + i - 1);
        for j in 1..=m {
            let a = row[j - 1] + sub_cost(sa[i - 1], sb[j - 1]);
            let b = row[j] + deletion_cost(&reference, base + i - 1);
            let c = next[j - 1] + insertion_cost(&reference, base + i, sb[j - 1], end);
            next[j] = a.min(b).min(c);
        }
        row = next;
    }
    row[m]
}

struct Cons {
    at: usize,
    run: i64,
}

fn consonant_runs(s: &[char]) -> Vec<Cons> {
    let mut out = Vec::new();
    let mut run = -1i64;
    for i in 0..s.len() {
        if is_consonant(s[i]) {
            if i == 0 || s[i - 1] != s[i] {
                run += 1;
            }
            out.push(Cons { at: i, run });
        }
    }
    out
}

/// Align individual consonants independently of vowels. Hard edits sharing an original contiguous run on either side
/// count as one independent change.
pub fn hard_consonant_edits(expected: &[char], observed: &[char]) -> f64 {
    let (a, b) = (form(expected), form(observed));
    let (r, o) = (consonant_runs(&a), consonant_runs(&b));
    let width = o.len() + 1;
    let cell = |i: usize, j: usize, state: usize| (i * width + j) * 5 + state;
    let mut cost = vec![f64::INFINITY; (r.len() + 1) * width * 5];
    let mut closed = vec![f64::INFINITY; cost.len()];
    cost[0] = 0.0;
    closed[0] = 0.0;
    for i in 0..=r.len() {
        for j in 0..=o.len() {
            for state in 0..5usize {
                let from = cell(i, j, state);
                if !cost[from].is_finite() {
                    continue;
                }
                let mut moves: Vec<(usize, usize, f64)> = Vec::with_capacity(3);
                if i < r.len() && j < o.len() {
                    moves.push((1, 1, sub_cost(a[r[i].at], b[o[j].at])));
                }
                if i < r.len() {
                    moves.push((1, 0, deletion_cost(&a, r[i].at)));
                }
                if j < o.len() {
                    let at = if i < r.len() { r[i].at } else { a.len() };
                    moves.push((0, 1, insertion_cost(&a, at, b[o[j].at], a.len())));
                }
                for (di, dj, charge) in moves {
                    let mut active_r = state == 1 || state >= 3;
                    let mut active_o = state == 2 || state >= 3;
                    let mut joined = state == 4;
                    if charge >= UNIT {
                        if di == 1 {
                            active_r = true;
                        }
                        if dj == 1 {
                            active_o = true;
                        }
                        if di == 1 && dj == 1 {
                            joined = true;
                        }
                    }
                    let (ni, nj) = (i + di, j + dj);
                    let keep_r = active_r && ni < r.len() && i < r.len() && r[ni].run == r[i].run;
                    let keep_o = active_o && nj < o.len() && j < o.len() && o[nj].run == o[j].run;
                    let finished = if joined {
                        (!keep_r && !keep_o) as u8 as f64
                    } else {
                        (active_r && !keep_r) as u8 as f64 + (active_o && !keep_o) as u8 as f64
                    };
                    let next = if keep_r && keep_o {
                        if joined { 4 } else { 3 }
                    } else if keep_r {
                        1
                    } else if keep_o {
                        2
                    } else {
                        0
                    };
                    let to = cell(ni, nj, next);
                    let c = cost[from] + charge;
                    let h = closed[from] + finished;
                    if c < cost[to] || (c == cost[to] && h < closed[to]) {
                        cost[to] = c;
                        closed[to] = h;
                    }
                }
            }
        }
    }
    closed[cell(r.len(), o.len(), 0)]
}

fn unique(list: impl IntoIterator<Item = Ph>) -> Vec<Ph> {
    let mut seen = HashSet::new();
    list.into_iter().filter(|p| seen.insert(p.clone())).collect()
}

fn concat(a: &[char], b: &[char]) -> Ph {
    let mut v = a.to_vec();
    v.extend_from_slice(b);
    v
}

type Ctx = (Option<char>, Option<char>);

fn is_mark(c: char) -> bool {
    matches!(c, 'ڇ' | 'ۜ' | 'ؙ')
}
/// Sukun and pause marks are not consonants; a spelled word stays the same word without them.
fn norm(s: &[char]) -> Ph {
    collapse_held(&s.iter().copied().filter(|&c| !is_mark(c)).collect::<Vec<_>>())
}
fn skel(s: &[char]) -> Ph {
    consonants_of(s)
}

/// Same consonants, and vowels only where the sounds differ. A shorter string is not that word.
fn same(a: &[char], b: &[char]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    for i in 0..a.len() {
        if a[i] == b[i] {
            continue;
        }
        if is_consonant(a[i]) || is_consonant(b[i]) || sub_cost(a[i], b[i]) >= UNIT {
            return false;
        }
    }
    true
}

pub struct Lexical<'a> {
    index: &'a ReferenceIndex,
    forms: Vec<Vec<Ph>>,
    isolated: HashSet<Ph>,
    connected: HashMap<Ph, HashSet<Ctx>>,
    by_stem: HashMap<Ph, Vec<Ph>>,
    raw_by_form: HashMap<Ph, Vec<Ph>>,
    word_norms: Vec<Vec<Ph>>,
    by_skel: HashMap<Ph, Vec<Ph>>,
}

fn stems_of(f: &[char]) -> Vec<Ph> {
    let mut stems: Vec<Ph> = Vec::new();
    let mut n = 0;
    while n <= END && n < f.len() {
        let stem = f[..f.len() - n].to_vec();
        if stem.len() > n && !stems.contains(&stem) {
            stems.push(stem);
        }
        n += 1;
    }
    stems
}

impl<'a> Lexical<'a> {
    pub fn new(index: &'a ReferenceIndex) -> Self {
        let words = &index.words;
        let forms: Vec<Vec<Ph>> = words
            .iter()
            .enumerate()
            .map(|(i, w)| {
                let mut all = vec![index.phonemes[w.start..w.end].to_vec()];
                all.extend(index.word_forms.get(i).cloned().unwrap_or_default());
                unique(all.into_iter().filter(|p| !p.is_empty()).map(|p| form(&p)))
            })
            .collect();
        let isolated: HashSet<Ph> = index.isolated_word_forms.iter().filter(|p| !p.is_empty()).map(|p| form(p)).collect();
        let same_ayah = |a: usize, b: i64| {
            b >= 0 && (b as usize) < words.len() && words[a].surah == words[b as usize].surah && words[a].ayah == words[b as usize].ayah
        };
        let neighbor = |wi: usize, direction: i64| -> i64 {
            let mut at = wi as i64 + direction;
            while same_ayah(wi, at) && words[at as usize].start == words[at as usize].end {
                at += direction;
            }
            if same_ayah(wi, at) { at } else { -1 }
        };
        let word = |wi: usize| index.phonemes[words[wi].start..words[wi].end].to_vec();
        let boundary = |text: &[char], before: bool| {
            let f = form(text);
            if before { f.last().copied() } else { f.first().copied() }
        };
        let mut connected: HashMap<Ph, HashSet<Ctx>> = HashMap::new();
        for (wi, w) in words.iter().enumerate() {
            if w.start == w.end {
                continue;
            }
            let (before, after) = (neighbor(wi, -1), neighbor(wi, 1));
            let key: Ctx = (
                if before < 0 { None } else { boundary(&word(before as usize), true) },
                if after < 0 { None } else { boundary(&word(after as usize), false) },
            );
            connected.entry(form(&word(wi))).or_default().insert(key);
        }
        let mut attested: IndexSet<Ph> = IndexSet::new();
        for list in &forms {
            for f in list {
                if !f.is_empty() {
                    attested.insert(f.clone());
                }
            }
        }
        let mut raw_by_form: HashMap<Ph, Vec<Ph>> = HashMap::new();
        for list in &index.word_forms {
            for raw in list {
                if raw.is_empty() {
                    continue;
                }
                let have = raw_by_form.entry(form(raw)).or_default();
                if !have.contains(raw) {
                    have.push(raw.clone());
                }
            }
        }
        let mut by_stem: HashMap<Ph, Vec<Ph>> = HashMap::new();
        for f in &attested {
            let mut n = 0;
            while n <= END && n < f.len() {
                let stem = f[..f.len() - n].to_vec();
                if stem.len() > n {
                    by_stem.entry(stem).or_default().push(f.clone());
                }
                n += 1;
            }
        }
        let word_norms: Vec<Vec<Ph>> =
            forms.iter().map(|list| unique(list.iter().map(|f| norm(f)).filter(|p| !p.is_empty()))).collect();
        let mut by_skel: HashMap<Ph, Vec<Ph>> = HashMap::new();
        for list in &word_norms {
            for n in list {
                let sk = skel(n);
                if sk.len() < 2 {
                    continue;
                }
                let have = by_skel.entry(sk).or_default();
                if !have.contains(n) {
                    have.push(n.clone());
                }
            }
        }
        Lexical { index, forms, isolated, connected, by_stem, raw_by_form, word_norms, by_skel }
    }

    pub fn matches(&self, wi: usize, heard: &[char]) -> bool {
        let h = form(heard);
        self.forms[wi].contains(&h)
    }

    /// Plain-nasal realizations of tajweed ikhfaa and iqlab are the same word.
    fn tajweed_variants(own: &[Ph]) -> Vec<Ph> {
        let mut out: Vec<Ph> = own.to_vec();
        let mut push = |p: Ph, out: &mut Vec<Ph>| {
            if !out.contains(&p) {
                out.push(p);
            }
        };
        for f in own {
            if f.contains(&'ں') || f.contains(&'۾') {
                push(f.iter().map(|&c| if c == 'ں' || c == '۾' { 'ن' } else { c }).collect(), &mut out);
                if f.contains(&'۾') {
                    push(f.iter().map(|&c| if c == 'ں' { 'ن' } else if c == '۾' { 'م' } else { c }).collect(), &mut out);
                }
            }
        }
        out
    }

    /// The heard word is another mushaf form that the written word reaches by adding or dropping a consonant-bearing
    /// ending. Returns whether the observed side carries the consonant.
    pub fn ending(&self, wi: usize, heard_raw: &[char]) -> Option<bool> {
        let heard = form(heard_raw);
        let own = &self.forms[wi];
        if heard.is_empty() || own.is_empty() {
            return None;
        }
        let own_all = Self::tajweed_variants(own);
        if own_all.contains(&heard) {
            return None;
        }
        if own_all.iter().any(|f| residual(f, &heard).is_some_and(|r| end_segment(&r.sa, &r.sb).is_none())) {
            return None;
        }
        let mut written: Option<(Ph, f64)> = None;
        for f in own {
            let Some(r) = residual(f, &heard) else { continue };
            if end_segment(&r.sa, &r.sb).is_none() {
                continue;
            }
            let cost = ending_cost(&r.stem, &r.sa, &r.sb);
            if written.as_ref().map_or(true, |w| cost < w.1) {
                written = Some((f.clone(), cost));
            }
        }
        let (wf, wcost) = written?;
        if wcost < UNIT {
            return None;
        }
        let mut best = f64::INFINITY;
        for stem in stems_of(&wf) {
            let Some(alts) = self.by_stem.get(&stem) else { continue };
            for alt in alts {
                if own.contains(alt) {
                    continue;
                }
                let Some(fw) = residual(&wf, alt) else { continue };
                if end_segment(&fw.sa, &fw.sb).is_none() {
                    continue;
                }
                let Some(fh) = residual(alt, &heard) else { continue };
                best = best.min(ending_cost(&fh.stem, &fh.sa, &fh.sb));
            }
        }
        if wcost - best < UNIT {
            return None;
        }
        residual(&wf, &heard).map(|d| !consonants_of(&d.sb).is_empty())
    }

    /// Attested pronunciations reached by dropping a consonant-bearing ending from this word.
    pub fn dropped_suffixes(&self, wi: usize) -> Vec<Ph> {
        let w = &self.index.words[wi];
        let written = form(&self.index.phonemes[w.start..w.end]);
        let own = &self.forms[wi];
        if written.is_empty() || own.is_empty() {
            return vec![];
        }
        let mut out: Vec<Ph> = Vec::new();
        let mut seen: HashSet<Ph> = HashSet::new();
        for stem in stems_of(&written) {
            let Some(alts) = self.by_stem.get(&stem) else { continue };
            for alt in alts {
                if own.contains(alt) || alt.len() >= written.len() {
                    continue;
                }
                let Some(r) = residual(&written, alt) else { continue };
                if consonants_of(&r.sa).is_empty() || !consonants_of(&r.sb).is_empty() {
                    continue;
                }
                for raw in self.raw_by_form.get(alt).into_iter().flatten() {
                    if seen.insert(raw.clone()) {
                        out.push(raw.clone());
                    }
                }
            }
        }
        out
    }

    fn near_ids(&self, wi: usize) -> Vec<usize> {
        let words = &self.index.words;
        let (mut before, mut after) = (Vec::new(), Vec::new());
        let mut i = wi as i64 - 1;
        while i >= 0 && before.len() < 3 {
            if words[i as usize].start != words[i as usize].end {
                before.push(i as usize);
            }
            i -= 1;
        }
        let mut i = wi + 1;
        while i < words.len() && after.len() < 3 {
            if words[i].start != words[i].end {
                after.push(i);
            }
            i += 1;
        }
        before.reverse();
        let mut ids = before;
        ids.push(wi);
        ids.extend(after);
        if words[wi].start == words[wi].end { ids.into_iter().filter(|&i| i != wi).collect() } else { ids }
    }

    /// The span is a word, a prefix, or a contiguous run of words within ±3 of `wi`.
    fn explains_seam(&self, wi: usize, heard: &[char], fragments: bool) -> bool {
        let n = norm(heard);
        if n.is_empty() {
            return true;
        }
        let ids = self.near_ids(wi);
        let lists: Vec<Vec<Ph>> = ids
            .iter()
            .map(|&i| {
                if fragments {
                    let mut all = self.word_norms[i].clone();
                    all.push(norm(self.index.isolated_word_forms.get(i).map(|p| p.as_slice()).unwrap_or(&[])));
                    unique(all.into_iter().filter(|p| !p.is_empty()))
                } else {
                    self.word_norms[i].clone()
                }
            })
            .collect();
        let matches = |f: &[char]| -> bool {
            if fragments {
                let mut a = 0;
                while a + n.len() <= f.len() {
                    if same(&n, &f[a..a + n.len()]) {
                        return true;
                    }
                    a += 1;
                }
                return false;
            }
            same(&n, f) || (n.len() < f.len() && same(&n, &f[..n.len()]))
        };
        for list in &lists {
            for f in list {
                if matches(f) {
                    return true;
                }
            }
        }
        for a in 0..ids.len() {
            let mut combos: Vec<Ph> = vec![vec![]];
            let mut b = a;
            while b < ids.len() && b < a + 4 {
                let mut next = Vec::new();
                for c in &combos {
                    for f in &lists[b] {
                        next.push(concat(c, f));
                    }
                }
                let uniq = unique(next);
                if b > a {
                    for acc in &uniq {
                        if matches(acc) {
                            return true;
                        }
                    }
                }
                combos = uniq.into_iter().take(8).collect();
                b += 1;
            }
        }
        false
    }

    /// A whole mushaf word of at least two consonants, equal under soft costs only. None when the span is a
    /// neighbour, a neighbour prefix, or a run within ±3.
    pub fn surplus_word(&self, wi: usize, heard: &[char]) -> Option<Ph> {
        let n = norm(heard);
        let sk = skel(&n);
        if sk.len() < 2 {
            return None;
        }
        for f in self.by_skel.get(&sk).into_iter().flatten() {
            if same(&n, f) {
                return if self.explains_seam(wi, heard, false) { None } else { Some(f.clone()) };
            }
        }
        None
    }

    /// A substring of the nearby text can leave enough of its word to beat total omission.
    pub fn fragment_of_seam(&self, wi: usize, heard: &[char]) -> bool {
        self.explains_seam(wi, heard, true)
    }

    pub fn alternative(&self, wi: usize, heard: &[char], before: Option<&[char]>, after: Option<&[char]>, has_context: bool) -> bool {
        let normalized = form(heard);
        let key: Option<Ctx> = if has_context {
            Some((
                before.and_then(|b| form(b).last().copied()),
                after.and_then(|a| form(a).first().copied()),
            ))
        } else {
            None
        };
        let known = self.isolated.contains(&normalized)
            || key.is_some_and(|k| self.connected.get(&normalized).is_some_and(|s| s.contains(&k)));
        known
            && !self.matches(wi, heard)
            && !self.forms[wi].is_empty()
            && self.forms[wi].iter().all(|e| hard_consonant_edits(e, &normalized) >= 2.0)
    }
}
