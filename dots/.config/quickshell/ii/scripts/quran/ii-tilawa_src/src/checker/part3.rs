//! checker.ts:1363-1790 — resplit, word/span fits, and `judge` (segmentation, repairs, omissions and wrong words).

use super::types::*;
use super::Checker;
use crate::events::ErrClass;
use crate::fuzzy::{collapse_held, deletion_cost, insertion_cost, sub_cost, UNIT};
use crate::noisy_channel::span_log_p;
use crate::parallel_phrases::min_gap_frames;
use crate::reference::Ph;
use indexmap::IndexMap;
use std::collections::HashSet;

pub struct Judged {
    pub issues: IndexMap<i64, Issue>,
    pub lexical: Vec<Issue>,
    pub head: i64,
    pub furthest: i64,
    pub steps: Vec<Step>,
    pub right: HashSet<i64>,
    pub bound: HashSet<i64>,
    pub visits: Vec<Visit>,
}

pub(super) struct StepEdit {
    pub lo: usize,
    pub hi: usize,
    pub path: Vec<Step>,
}

/// State shared by the phases of `judge` (the locals of the original closure).
pub(super) struct JudgeCx {
    pub visits: Vec<Visit>,
    pub added: Vec<Issue>,
    pub head: i64,
    pub last: IndexMap<i64, Visit>,
    pub right: HashSet<i64>,
    pub issues: IndexMap<i64, Issue>,
    pub step_edits: Vec<StepEdit>,
    pub gap: Option<Issue>,
    pub first: i64,
}

pub(super) struct Repair {
    pub from: usize,
    pub to: usize,
    pub path: Vec<Step>,
}

fn step_obs(s: &Step) -> Option<i64> {
    match *s {
        Step::Diag { obs, .. } | Step::Ins { obs, .. } | Step::Lead { obs } => Some(obs),
        _ => None,
    }
}

#[derive(Clone, Copy)]
pub(super) enum Slide {
    SkeletonEq,
    Alike,
}

impl<'a> Checker<'a> {
    pub(super) fn length(&self, wi: i64) -> i64 {
        self.we(wi) - self.ws(wi)
    }

    /// An added word found inside a word can take the word's edge with it. Unless the word fits worse on its own,
    /// split the visit's heard phonemes again where it fits best, the added word keeping the rest on its side.
    pub(super) fn resplit(&self, issue: &mut Issue, v: &Visit, after: bool) {
        if v.obs_from < 0 {
            return;
        }
        let mut at: Vec<i64> = (v.obs_from..v.obs_to).filter(|&k| !self.obs[k as usize].junk).collect();
        if !after {
            at.reverse();
        }
        let heard: Ph = at.iter().map(|&k| self.obs[k as usize].p).collect();
        let keep: Ph = at.iter().filter(|&&k| k < issue.obs_from || k >= issue.obs_to).map(|&k| self.obs[k as usize].p).collect();
        let now = self.edge_fit(v.word, &keep, after, false)[keep.len()];
        let fit = self.edge_fit(v.word, &heard, after, false);
        let mut best: i64 = -1;
        let mut s = 0usize;
        while s + (MIN_ADDED as usize) + 1 <= heard.len() {
            if heard[s..].iter().filter(|&&p| is_consonant(p)).count() < 2 {
                s += 1;
                continue;
            }
            if best < 0 || fit[s] < fit[best as usize] {
                best = s as i64;
            }
            s += 1;
        }
        if best < 0 || fit[best as usize] > now {
            return;
        }
        let mut rest: Vec<i64> = at[best as usize..].to_vec();
        rest.sort();
        issue.obs_from = rest[0];
        issue.obs_to = *rest.last().unwrap() + 1;
        issue.observed = Some(rest.iter().map(|&k| self.obs[k as usize].p).collect());
    }

    /// Rebuild a whole-word fit after choosing an insertion between two intact neighboring words.
    pub(super) fn word_steps(&self, wi: i64, from: i64, to: i64) -> Vec<Step> {
        const OP_INS: u8 = 1;
        const OP_DIAG: u8 = 2;
        const OP_DEL: u8 = 3;
        let (start, end) = (self.ws(wi), self.we(wi));
        let n = (end - start) as usize;
        let m = (to - from) as usize;
        let width = m + 1;
        let mut d = vec![0.0f64; (n + 1) * width];
        let mut op = vec![0u8; d.len()];
        let refp = &self.index.phonemes;
        let ins = |at: i64, j: usize| {
            let p = self.obs[(from + j as i64 - 1) as usize].p;
            insertion_cost(refp, at as usize, p, end as usize).min(if self.obs_p(from + j as i64 - 2) == Some(p) { HELD } else { UNIT })
        };
        let del = |at: i64| {
            let c = self.ref_at(at);
            if c == self.ref_at(at - 1) || c == self.ref_at(at + 1) { HELD } else { deletion_cost(refp, at as usize) }
        };
        for j in 1..=m {
            d[j] = d[j - 1] + ins(start, j);
            op[j] = OP_INS;
        }
        for i in 1..=n {
            let row = i * width;
            let prev = row - width;
            let at = start + i as i64 - 1;
            d[row] = d[prev] + del(at);
            op[row] = OP_DEL;
            for j in 1..=m {
                let p = self.obs[(from + j as i64 - 1) as usize].p;
                d[row + j] = d[prev + j - 1] + sub_cost(self.ref_at(at).unwrap(), p);
                op[row + j] = OP_DIAG;
                let deletion = d[prev + j] + del(at);
                if deletion < d[row + j] {
                    d[row + j] = deletion;
                    op[row + j] = OP_DEL;
                }
                let insertion = d[row + j - 1] + ins(at + 1, j);
                if insertion < d[row + j] {
                    d[row + j] = insertion;
                    op[row + j] = OP_INS;
                }
            }
        }
        let mut path = Vec::new();
        let (mut i, mut j) = (n, m);
        while i > 0 || j > 0 {
            let o = op[i * width + j];
            if o == OP_DIAG {
                i -= 1;
                j -= 1;
                path.push(Step::Diag { r: start + i as i64, obs: from + j as i64 });
            } else if o == OP_DEL {
                i -= 1;
                path.push(Step::Del { r: start + i as i64 });
            } else {
                j -= 1;
                path.push(Step::Ins { at: start + i as i64, obs: from + j as i64 });
            }
        }
        path.reverse();
        path
    }

    /// One insertion/deletion alignment of `reference` against `obs[from, to)`, the same DP as `word_steps`.
    pub(super) fn fit_span(&self, reference: &[char], from: i64, to: i64) -> Option<(f64, Vec<(i64, i64)>)> {
        const OP_INS: u8 = 1;
        const OP_DIAG: u8 = 2;
        const OP_DEL: u8 = 3;
        let n = reference.len();
        let m = to - from;
        if n == 0 || m < 0 || from < 0 || to > self.obs.len() as i64 {
            return None;
        }
        let m = m as usize;
        let width = m + 1;
        let mut d = vec![0.0f64; (n + 1) * width];
        let mut op = vec![0u8; d.len()];
        let ins = |at: usize, j: usize| {
            let p = self.obs[(from + j as i64 - 1) as usize].p;
            insertion_cost(reference, at, p, n).min(if self.obs_p(from + j as i64 - 2) == Some(p) { HELD } else { UNIT })
        };
        let del = |at: usize| {
            let c = reference[at];
            if (at > 0 && c == reference[at - 1]) || (at + 1 < n && c == reference[at + 1]) { HELD } else { deletion_cost(reference, at) }
        };
        for j in 1..=m {
            d[j] = d[j - 1] + ins(0, j);
            op[j] = OP_INS;
        }
        for i in 1..=n {
            let row = i * width;
            let prev = row - width;
            let at = i - 1;
            d[row] = d[prev] + del(at);
            op[row] = OP_DEL;
            for j in 1..=m {
                let p = self.obs[(from + j as i64 - 1) as usize].p;
                d[row + j] = d[prev + j - 1] + sub_cost(reference[at], p);
                op[row + j] = OP_DIAG;
                let deletion = d[prev + j] + del(at);
                if deletion < d[row + j] {
                    d[row + j] = deletion;
                    op[row + j] = OP_DEL;
                }
                let insertion = d[row + j - 1] + ins(at + 1, j);
                if insertion < d[row + j] {
                    d[row + j] = insertion;
                    op[row + j] = OP_INS;
                }
            }
        }
        let mut matches = Vec::new();
        let (mut i, mut j) = (n, m);
        while i > 0 || j > 0 {
            let o = op[i * width + j];
            if o == OP_DIAG {
                i -= 1;
                j -= 1;
                matches.push((i as i64, from + j as i64));
            } else if o == OP_DEL {
                i -= 1;
            } else if j > 0 {
                j -= 1;
            } else {
                break;
            }
        }
        Some((d[n * width + m], matches))
    }

    /// The hole between the remaining word's last confident phone and the next word's confident onset cannot hold the
    /// dropped consonant and a long vowel.
    pub(super) fn suffix_unspoken(&self, form_length: usize, matches: &[(i64, i64)]) -> bool {
        if self.frame_ms <= 0.0 {
            return false;
        }
        let mut stem_end: i64 = -1;
        let mut onset_start = i64::MAX;
        for &(ref_at, o) in matches {
            let ph = &self.obs[o as usize];
            if ph.conf < self.min_confidence {
                continue;
            }
            if (ref_at as usize) < form_length {
                stem_end = stem_end.max(ph.end);
            } else {
                onset_start = onset_start.min(ph.start);
            }
        }
        stem_end >= 0 && onset_start < i64::MAX && ((onset_start - stem_end - 1) as f64) * self.frame_ms < SUFFIX_HOLD_MS as f64
    }

    pub(super) fn counts(&self, v: &Visit) -> bool {
        let len = self.length(v.word);
        v.consumed > 0
            && v.covered / len as f64 >= MIN_COVERAGE
            && (if self.has_consonant(v.word) { v.kept > 0 && v.consumed >= 2.min(len) } else { true })
    }

    pub(super) fn heard_of(&self, v: &Visit) -> Ph {
        js_slice(&self.obs, v.obs_from, v.obs_to).iter().map(|p| p.p).collect()
    }

    fn is_intact(&self, v: &Visit) -> bool {
        self.counts(v) && !self.wrong(v, v.word)
    }

    /// The errors the current alignment shows, by word; and where it stands.
    pub(super) fn judge(&mut self, mut steps: Vec<Step>, recover_additions: bool) -> Option<Judged> {
        let mut visits: Vec<Visit> = Vec::new();
        let mut added: Vec<Issue> = Vec::new();
        let mut cur: Option<Visit> = None;
        let mut block: Vec<i64> = Vec::new();
        let mut inner: Vec<(i64, i64)> = Vec::new();
        let mut head: i64 = -1;
        // Added words found inside a visit, re-split once the visit is complete: (index in `added`, visit index, after).
        let mut within: Vec<(usize, usize, bool)> = Vec::new();

        // A long run inside a word is another word said there, before it or after it by which half it sits in.
        macro_rules! flush_inner {
            () => {{
                if let Some(v) = cur.as_mut() {
                    if !inner.is_empty() {
                        if inner.len() >= (MIN_ADDED as usize) + 1 && inner.iter().filter(|k| is_consonant(self.obs[k.1 as usize].p)).count() >= 2 {
                            let (ws, we) = (self.ws(v.word), self.we(v.word));
                            let after = (inner[0].0 - ws) * 2 >= (we - ws);
                            let word = if after { self.next_word(v.word) } else { v.word };
                            let text: Ph = inner.iter().map(|k| self.obs[k.1 as usize].p).collect();
                            let mut issue = Issue::new(ErrClass::AddedWord, word, word, inner[0].1, inner.last().unwrap().1 + 1);
                            issue.observed = Some(text);
                            added.push(issue);
                            within.push((added.len() - 1, visits.len(), after));
                        } else {
                            for k in &inner {
                                let c = self.ins_charge(k.0, self.obs[k.1 as usize].p, self.obs_p(k.1 - 1));
                                Self::charge(v, c);
                            }
                        }
                    }
                }
                inner.clear();
            }};
        }
        macro_rules! close {
            () => {{
                flush_inner!();
                if let Some(v) = cur.take() {
                    visits.push(v);
                }
            }};
        }
        for (step_at, s) in steps.iter().enumerate() {
            let step_at = step_at as i64;
            match *s {
                Step::Jump => {
                    close!();
                    block.clear();
                    continue;
                }
                Step::Lead { .. } => continue,
                Step::Ins { at, obs } => {
                    let inside = cur.as_ref().is_some_and(|c| !self.word_starts.contains(&(at as usize)) && at > self.ws(c.word) && at < self.we(c.word));
                    if self.obs[obs as usize].junk {
                        continue;
                    }
                    if inside {
                        inner.push((at, obs));
                        let c = cur.as_mut().unwrap();
                        c.obs_to = obs + 1;
                        c.step_to = Some(step_at + 1);
                    } else if cur.is_some() || !visits.is_empty() {
                        block.push(obs);
                    }
                    continue;
                }
                _ => {}
            }
            let (r, diag_obs) = match *s {
                Step::Diag { r, obs } => (r, Some(obs)),
                Step::Del { r } => (r, None),
                _ => unreachable!(),
            };
            let wi = self.index.word_at(r as usize) as i64;
            if cur.as_ref().map_or(true, |c| c.word != wi) {
                let prev_word = cur.as_ref().map(|c| c.word);
                close!();
                // Only between two consecutive words of one run: elsewhere an insertion is junk around a jump or the lock edge.
                if block.len() >= MIN_ADDED as usize
                    && block.iter().filter(|&&k| is_consonant(self.obs[k as usize].p)).count() >= 2
                    && prev_word.is_some_and(|pw| self.next_word(pw) == wi)
                {
                    let text: Ph = block.iter().map(|&k| self.obs[k as usize].p).collect();
                    let mut issue = Issue::new(ErrClass::AddedWord, wi, wi, block[0], *block.last().unwrap() + 1);
                    issue.observed = Some(text);
                    added.push(issue);
                }
                block.clear();
                cur = Some(Visit {
                    word: wi,
                    covered: 0.0,
                    consumed: 0,
                    cost: 0.0,
                    hard: 0.0,
                    kept: 0,
                    obs_from: diag_obs.unwrap_or(-1),
                    obs_to: -1,
                    step_from: Some(step_at),
                    step_to: None,
                });
            }
            flush_inner!();
            let v = cur.as_mut().unwrap();
            v.step_to = Some(step_at + 1);
            v.covered += 1.0;
            if let Some(obs) = diag_obs {
                if v.obs_from < 0 {
                    v.obs_from = obs;
                }
                v.obs_to = obs + 1;
                v.consumed += 1;
                let rp = self.ref_at(r).unwrap();
                let op = self.obs[obs as usize].p;
                Self::charge(v, Self::sub_charge(rp, op));
                if rp == op && is_consonant(rp) {
                    v.kept += 1;
                }
                head = wi;
            } else {
                let c = self.del_charge(r);
                Self::charge(v, c);
            }
        }
        close!();
        for &(ai, vi, after) in &within {
            let v = visits[vi].clone();
            let mut issue = added[ai].clone();
            self.resplit(&mut issue, &v, after);
            added[ai] = issue;
        }

        let anchor = self.anchor.unwrap();
        // Each word's last counting visit, and whether any counting visit got it right.
        let mut last: IndexMap<i64, Visit> = IndexMap::new();
        let mut right: HashSet<i64> = HashSet::new();
        for v in &visits {
            if !self.counts(v) || v.word < anchor {
                continue;
            }
            last.insert(v.word, v.clone());
            if !self.wrong(v, v.word) {
                right.insert(v.word);
            }
        }
        for v in &visits {
            if !self.counts(v) || self.wrong(v, v.word) || v.word < anchor || v.obs_from < 0 || v.obs_to <= v.obs_from {
                continue;
            }
            let (a, f, t) = (self.ayah_of[v.word as usize] as i64, self.obs[v.obs_from as usize].start, self.obs[v.obs_to as usize - 1].end + 1);
            Self::grow_span(&mut self.read_ayah, a, v.word, f, t);
        }
        let mut cx = JudgeCx { visits, added, head, last, right, issues: IndexMap::new(), step_edits: Vec::new(), gap: None, first: 0 };
        if recover_additions {
            if let Some(res) = self.recover_repairs(&cx, &steps) {
                return res;
            }
        }
        let seen: Vec<i64> = cx.last.keys().copied().collect();
        if seen.is_empty() {
            return None;
        }
        // The lock span's first word can be a cut-off tail or leading junk: span edges are only good to a word.
        cx.first = seen.iter().min().unwrap() + if self.from_lock { 1 } else { 0 };
        let reached = seen.iter().copied().filter(|wi| cx.right.contains(wi)).chain(std::iter::once(cx.first)).max().unwrap();
        let top = *seen.iter().max().unwrap();
        let mut wi = cx.first;
        while wi <= top {
            if self.length(wi) == 0 {
                wi += 1;
                continue;
            }
            let Some(v) = cx.last.get(&wi).cloned() else {
                // The phonemes either side of the gap: the last one before it in the evidence is where the skip happened.
                let before = cx.last.values().filter(|x| x.word < wi).fold(0, |a, x| a.max(x.obs_to));
                match cx.gap.as_mut() {
                    Some(g) => g.last = wi,
                    None => cx.gap = Some(Issue::new(ErrClass::OmittedWord, wi, wi, before, before)),
                }
                wi += 1;
                continue;
            };
            self.flush_gap(&mut cx, &steps, Some(&v));
            // The word being recited is judged only once it reaches the word's end: before that it may still come right.
            if wi == cx.head && v.covered < self.length(wi) as f64 {
                wi += 1;
                continue;
            }
            // Once recited right, a later wrong visit is a repeat that went astray; a wrong one then a right one is a correction.
            if !cx.right.contains(&wi) {
                let mut issue = Issue::new(ErrClass::WrongWord, wi, wi, v.obs_from, v.obs_to);
                issue.observed = Some(js_slice(&self.obs, v.obs_from, v.obs_to).iter().map(|p| p.p).collect());
                issue.string_path = true;
                cx.issues.insert(wi, issue);
            }
            wi += 1;
        }
        self.flush_gap(&mut cx, &steps, None);
        for a in cx.added.clone() {
            if a.word >= cx.first && !cx.issues.contains_key(&a.word) {
                cx.issues.insert(a.word, a);
            }
        }
        self.judge_candidates(&mut cx, &mut steps, reached)
    }

    /// The recovered-additions pass: re-judge with an insertion spliced between two intact words.
    /// Returns Some(result) when the original `return judge(repaired, false)` fires.
    fn recover_repairs(&mut self, cx: &JudgeCx, steps: &[Step]) -> Option<Option<Judged>> {
        let visits = &cx.visits;
        let original: Vec<usize> = (0..visits.len()).filter(|&i| self.counts(&visits[i]) && !self.wrong(&visits[i], visits[i].word)).collect();
        let intact: Vec<usize> = original
            .iter()
            .copied()
            .filter(|&i| {
                let v = &visits[i];
                self.lexical.matches(v.word as usize, &self.heard_of(v))
            })
            .collect();
        let mut repairs: Vec<Repair> = Vec::new();
        let weight = |wi: i64| self.words_ph(wi, wi).iter().fold(0.0, |n, &p| n + if is_consonant(p) { UNIT } else { SOFT });
        // Preserve the existing repairs first; stricter extra candidates cannot replace their evidence.
        let mut pairs: Vec<(usize, usize, bool)> = (1..original.len()).map(|i| (original[i - 1], original[i], false)).collect();
        for i in 1..intact.len() {
            pairs.push((intact[i - 1], intact[i], true));
            // An isolated forward detour cannot be a repeat of earlier speech.
            if i >= 2 {
                let (left, detour, right) = (&visits[intact[i - 2]], &visits[intact[i - 1]], &visits[intact[i]]);
                if self.next_word(left.word) == right.word
                    && detour.word > self.next_word(right.word)
                    && !visits.iter().any(|v| {
                        v.word == detour.word && v.obs_to <= left.obs_from && v.obs_from >= 0 && self.lexical.matches(v.word as usize, &self.heard_of(v))
                    })
                {
                    pairs.push((intact[i - 2], intact[i], true));
                }
            }
        }
        for (li, ri, strict) in pairs {
            let (left, right) = (&visits[li], &visits[ri]);
            if self.next_word(left.word) != right.word || left.obs_to > right.obs_from || left.step_from.is_none() || right.step_to.is_none() {
                continue;
            }
            let (lsf, rst) = (left.step_from.unwrap(), right.step_to.unwrap());
            if repairs.iter().any(|r| lsf < r.to as i64 && rst > r.from as i64) {
                continue;
            }
            // New segmentation candidates must establish an addition while its following word is still current or just completed.
            if strict
                && self.open.get(&right.word).map(|o| o.issue.cls) != Some(ErrClass::AddedWord)
                && intact.iter().filter(|&&i| visits[i].obs_from >= right.obs_to).count() > 1
            {
                continue;
            }
            // A tolerated repeat of the preceding word stays a repeat even if its pronunciation is not an exact lexical form.
            if strict
                && visits.iter().any(|v| v.word == left.word && v.obs_from >= left.obs_to && v.obs_to <= right.obs_from && self.counts(v) && !self.wrong(v, v.word))
            {
                continue;
            }
            // A wrong attempt at the following word, then that word read correctly, is a self-correction.
            if self.open.get(&right.word).map(|o| o.issue.cls) == Some(ErrClass::WrongWord)
                || visits.iter().any(|v| v.word == right.word && v.obs_from >= left.obs_to && v.obs_from < right.obs_from)
            {
                continue;
            }
            if cx.added.iter().any(|a| a.word == right.word && a.obs_from >= left.obs_from && a.obs_to <= right.obs_to) {
                continue;
            }
            let (from, to) = (left.obs_from, right.obs_to);
            // Only replace a path whose observed indices are covered exactly.
            let represented: Vec<i64> = js_slice(steps, lsf, rst).iter().filter_map(step_obs).collect();
            // `obs` in the original: diag, ins and lead carry it.
            if represented.len() as i64 != to - from || represented.iter().enumerate().any(|(j, &oi)| oi != from + j as i64) {
                continue;
            }
            let heard = js_slice(&self.obs, from, to);
            if heard.iter().any(|p| p.junk) {
                continue;
            }
            let phones: Ph = heard.iter().map(|p| p.p).collect();
            let n = phones.len() as i64;
            let (left_length, right_length) = (self.length(left.word), self.length(right.word));
            if n < left_length + right_length + MIN_ADDED {
                continue;
            }
            let left_now: Ph = phones[..(left.obs_to - from) as usize].to_vec();
            let right_now: Ph = phones[(right.obs_from - from) as usize..].iter().rev().copied().collect();
            let left_limit = (WRONG * weight(left.word)).min(self.edge_fit(left.word, &left_now, true, true)[left_now.len()]);
            let right_limit = (WRONG * weight(right.word)).min(self.edge_fit(right.word, &right_now, false, true)[right_now.len()]);
            let l = self.edge_fit(left.word, &phones, true, true);
            let rev: Ph = phones.iter().rev().copied().collect();
            let r = self.edge_fit(right.word, &rev, false, true);
            let nn = n as usize;
            let mut joined = f64::INFINITY;
            for a in 0..=nn {
                joined = joined.min(l[a] + r[nn - a]);
            }
            let mut consonants = vec![0i64];
            for &p in &phones {
                let last = *consonants.last().unwrap();
                consonants.push(last + is_consonant(p) as i64);
            }
            let mut best: Option<(usize, usize, f64)> = None;
            let mut a = 1usize;
            while a + (MIN_ADDED as usize) < nn {
                if l[a] > left_limit {
                    a += 1;
                    continue;
                }
                for b in a + MIN_ADDED as usize..nn {
                    if consonants[b] - consonants[a] < 2 || r[nn - b] > right_limit {
                        continue;
                    }
                    let cost = l[a] + r[nn - b];
                    if joined - cost < MIN_HARD as f64 * UNIT {
                        continue;
                    }
                    if best.map_or(true, |bst| cost < bst.2 || (cost == bst.2 && b - a < bst.1 - bst.0)) {
                        best = Some((a, b, cost));
                    }
                }
                a += 1;
            }
            let Some((ba, bb, _)) = best else { continue };
            let distinct: HashSet<char> = phones[ba..bb].iter().copied().filter(|&p| is_consonant(p)).collect();
            if distinct.len() < 2 {
                continue;
            }
            let (a, b) = (from + ba as i64, from + bb as i64);
            let insertion: Vec<Step> = (0..(b - a)).map(|j| Step::Ins { at: self.ws(right.word), obs: a + j }).collect();
            let mut path = self.word_steps(left.word, from, a);
            path.extend(insertion);
            path.extend(self.word_steps(right.word, b, to));
            repairs.push(Repair { from: lsf as usize, to: rst as usize, path });
        }
        if !repairs.is_empty() {
            let mut repaired: Vec<Step> = steps.to_vec();
            repairs.sort_by(|a, b| b.from.cmp(&a.from));
            for r in repairs {
                repaired.splice(r.from..r.to, r.path);
            }
            return Some(self.judge(repaired, false));
        }
        None
    }

    /// `flush` of the omission/gap bookkeeping (checker.ts:1650-1765).
    fn flush_gap(&mut self, cx: &mut JudgeCx, steps: &[Step], after: Option<&Visit>) {
        let Some(gap) = cx.gap.clone() else { return };
        // Evidence inside the gap means the words were said, differently: a wrong word, not an omission.
        let said: Vec<Heard> = match after {
            Some(a) => js_slice(&self.obs, gap.obs_from, a.obs_from).to_vec(),
            None => vec![],
        };
        let expected = (self.we(gap.last) - self.ws(gap.word)) as f64;
        if said.len() as f64 >= (MIN_ADDED as f64).max(expected / 2.0) && said.iter().any(|p| is_consonant(p.p)) {
            if self.wrong(&self.score_gap(gap.word, gap.last, &said), gap.last) {
                let mut g = gap.clone();
                g.cls = ErrClass::WrongWord;
                g.obs_to = after.unwrap().obs_from;
                g.observed = Some(said.iter().map(|p| p.p).collect());
                g.string_path = true;
                cx.issues.insert(gap.word, g);
            }
            cx.gap = None;
            return;
        }
        // Words past the head may still be coming: a gap is an omission once the reciter is past it, or already suspected.
        let was = self.open.get(&gap.word).map(|o| o.issue.cls);
        if !(gap.last < cx.head || was == Some(ErrClass::OmittedWord) || was == Some(ErrClass::SkippedPassage)) {
            cx.gap = None;
            return;
        }
        // One heard stretch, two adjacent words, the outer neighbour already accepted: rank the two survivors by the
        // listener channel instead, and move the omission onto the other word when that survivor explains the stretch.
        if self.rank_omission && gap.word == gap.last && after.is_some() && said.is_empty() && !cx.issues.contains_key(&self.prev_word(gap.word)) {
            let after = after.unwrap();
            let y = gap.word;
            let x = self.prev_word(y);
            let left = self.prev_word(x);
            if x >= 0 && left >= 0 {
                let seg = cx.last.get(&x).cloned();
                let left_v = cx.last.get(&left).cloned();
                if let (Some(seg), Some(left_v)) = (seg, left_v) {
                    if self.ayah_of[x as usize] == self.ayah_of[y as usize]
                        && cx.right.contains(&x)
                        && seg.obs_to == gap.obs_from
                        && seg.obs_from >= 0
                        && seg.step_from.is_some()
                        && seg.step_to.is_some()
                        && cx.right.contains(&left)
                        && left_v.obs_to >= 0
                        && after.word == self.next_word(y)
                    {
                        let (from, to) = (left_v.obs_to, seg.obs_to);
                        // More phones than the two words is other speech, not one segment shared by them.
                        let budget = self.length(x) + self.length(y);
                        let heard: Ph = if to > from && to - from <= budget {
                            collapse_held(&js_slice(&self.obs, from, to).iter().filter(|p| !p.junk).map(|p| p.p).collect::<Vec<_>>())
                        } else {
                            vec![]
                        };
                        let written = |this: &Self, wi: i64| collapse_held(&this.words_ph(wi, wi));
                        if !heard.is_empty() && span_log_p(&heard, &written(self, y), &self.omission_channel) > span_log_p(&heard, &written(self, x), &self.omission_channel) {
                            let mut dels: Vec<Step> = (self.ws(x)..self.we(x)).map(|k| Step::Del { r: k }).collect();
                            let mut lo = seg.step_from.unwrap();
                            let mut hi = seg.step_to.unwrap();
                            for (k, s) in steps.iter().enumerate() {
                                let o = step_obs(s).unwrap_or(-1);
                                let at = match *s {
                                    Step::Diag { r, .. } | Step::Del { r } => r,
                                    Step::Ins { at, .. } => at,
                                    _ => -1,
                                };
                                let w = if at >= 0 { self.index.word_at(at as usize) as i64 } else { -1 };
                                if (o >= from && o < to) || w == x || w == y {
                                    lo = lo.min(k as i64);
                                    hi = hi.max(k as i64 + 1);
                                }
                            }
                            if (hi as usize) < steps.len() && steps[hi as usize] == Step::Jump {
                                let mut k = hi as usize + 1;
                                while k < steps.len() && matches!(steps[k], Step::Jump | Step::Lead { .. }) {
                                    k += 1;
                                }
                                let at = match steps.get(k) {
                                    Some(Step::Diag { r, .. }) | Some(Step::Del { r }) => *r,
                                    Some(Step::Ins { at, .. }) => *at,
                                    _ => -1,
                                };
                                if at >= 0 && self.index.word_at(at as usize) as i64 == after.word {
                                    hi += 1;
                                }
                            }
                            dels.extend(self.charge_align(y, from, to));
                            cx.step_edits.push(StepEdit { lo: lo as usize, hi: hi as usize, path: dels });
                            cx.right.remove(&x);
                            cx.issues.insert(x, Issue::new(ErrClass::OmittedWord, x, x, from, from));
                            cx.gap = None;
                            return;
                        }
                    }
                }
            }
        }
        // A word either side of a skip can recur on the other side, so the alignment can place the gap a word off.
        // Of the equal placements, take the one on an ayah's start: reciters skip ayahs.
        let mut gap = gap;
        if !self.on_start(&gap) {
            let today = self.slide(cx, &gap, after, Slide::SkeletonEq).into_iter().find(|i| self.on_start(i)).unwrap_or_else(|| gap.clone());
            let pause_seam = if self.on_start(&today) {
                None
            } else {
                let cands = self.slide(cx, &gap, after, Slide::Alike);
                let mut found = None;
                for i in cands {
                    if self.on_start(&i) && self.anchored(cx, &i) {
                        found = Some(i);
                        break;
                    }
                }
                found
            };
            gap = pause_seam.unwrap_or(today);
        }
        let n = self.index.words[gap.word as usize..=gap.last as usize].iter().filter(|x| x.end > x.start).count();
        let mut issue = gap.clone();
        issue.cls = if n >= 3 { ErrClass::SkippedPassage } else { ErrClass::OmittedWord };
        cx.issues.insert(gap.word, issue);
        cx.gap = None;
    }

    fn on_start(&self, i: &Issue) -> bool {
        self.ayah_first[self.ayah_of[i.word as usize]] as i64 == i.word
    }

    fn alike(&self, a: i64, b: i64) -> bool {
        let (x, y) = (self.skeleton(a), self.skeleton(b));
        if x.is_empty() || y.is_empty() || x == y {
            return false;
        }
        let (longer, shorter) = if x.len() >= y.len() { (&x, &y) } else { (&y, &x) };
        longer.len() == shorter.len() + 1 && longer.ends_with(shorter)
    }

    fn slide(&self, cx: &JudgeCx, gap: &Issue, after: Option<&Visit>, m: Slide) -> Vec<Issue> {
        let matches = |a: i64, b: i64| match m {
            Slide::SkeletonEq => self.skeleton(a) == self.skeleton(b),
            Slide::Alike => self.alike(a, b),
        };
        let mut out = Vec::new();
        let mut r = gap.clone();
        let mut v = after.cloned();
        while let Some(vv) = v.clone() {
            if !(self.next_word(r.last) == vv.word && matches(r.word, vv.word)) {
                break;
            }
            let mut n = r.clone();
            n.word = self.next_word(r.word);
            n.last = vv.word;
            n.obs_from = vv.obs_to;
            n.obs_to = vv.obs_to;
            r = n;
            out.push(r.clone());
            v = cx.last.get(&self.next_word(vv.word)).cloned();
        }
        let mut l = gap.clone();
        let mut v = cx.last.get(&self.prev_word(l.word)).cloned();
        while let Some(vv) = v.clone() {
            if !matches(vv.word, l.last) {
                break;
            }
            let mut n = l.clone();
            n.word = vv.word;
            n.last = self.prev_word(l.last);
            n.obs_from = vv.obs_from;
            n.obs_to = vv.obs_from;
            l = n;
            out.push(l.clone());
            v = cx.last.get(&self.prev_word(vv.word)).cloned();
        }
        out
    }

    /// Frames between two phonemes that the blank already owns. Missing posteriors leave the greedy blank run.
    pub(super) fn blank_owned(&mut self, from: i64, to: i64) -> bool {
        let Some(frames) = self.frames.as_mut() else { return true };
        if frames.start_frame() < 0 || from < frames.start_frame() || to > frames.end_frame() {
            return true;
        }
        let owns = 0.5f64.ln();
        for f in from..to {
            if frames.row(f)[0] < owns {
                return false;
            }
        }
        true
    }

    fn anchored(&mut self, cx: &JudgeCx, i: &Issue) -> bool {
        let at = i.obs_from;
        if at > 0 && at < self.obs.len() as i64 && self.frame_ms > 0.0 {
            let a = self.obs[at as usize - 1].end + 1;
            let b = self.obs[at as usize].start;
            if b - a >= min_gap_frames(self.frame_ms) && self.blank_owned(a, b) {
                return true;
            }
        }
        cx.visits.iter().any(|v| v.consumed > 0 && v.obs_from >= 0 && v.covered / (self.length(v.word) as f64) < MIN_COVERAGE && v.obs_from <= at && at <= v.obs_to)
    }
}
