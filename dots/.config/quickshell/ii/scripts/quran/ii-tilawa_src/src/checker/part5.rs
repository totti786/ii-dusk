//! checker.ts:2233-2695 — `onset`, parallel phrases, `evaluate`, `commit`, `track`, anchoring and the public entry points.

use super::types::*;
use super::{Checker, Confirm};
use crate::checker_support::boundary_windows as _bw;
use crate::events::{CheckerEvent, CheckerState, ErrClass, PositionEvent, TrackerState};
use crate::evidence::PhonemeEvidence;
use crate::fuzzy::{collapse_held, UNIT};
use crate::multihead::split_boundaries;
use crate::parallel_phrases::{PHRASE_PEAK, PHRASE_SWITCH};
use crate::reference::Ph;
use indexmap::IndexMap;
use std::collections::HashSet;

impl<'a> Checker<'a> {
    /// Matched phonemes on the word after an error, heard after it: the next word has begun.
    pub(super) fn onset(&self, steps: &[Step], issue: &Issue) -> bool {
        // A parallel phrase is only raised once its shared exit word has matched.
        if issue.phrase.is_some() {
            return true;
        }
        let next = self.next_word(issue.last);
        // After the Quran's last word there is no next word to begin: decide at the passage end instead.
        if next >= self.n_words() {
            return false;
        }
        let mut n = 0;
        for s in steps {
            if let Step::Diag { r, obs } = *s {
                if obs >= issue.obs_to && self.index.word_at(r as usize) as i64 == next && self.ref_at(r) == self.obs_p(obs) {
                    n += 1;
                }
            }
        }
        n >= ONSET.min(self.we(next) - self.ws(next))
    }

    /// Parallel phrases the alignment has entered and left: the written phonemes against each attested substitute.
    pub(super) fn parallel_candidates(&mut self, aligned: &[Step]) -> Vec<Issue> {
        match &self.frames {
            Some(f) if f.start_frame() >= 0 && !self.parallels.is_empty() => {}
            _ => return vec![],
        }
        let (fs, fe) = {
            let f = self.frames.as_ref().unwrap();
            (f.start_frame(), f.end_frame())
        };
        let (mut lo_w, mut hi_w) = (i64::MAX, -1i64);
        for s in aligned {
            if let Step::Diag { r, .. } = *s {
                let wi = self.index.word_at(r as usize) as i64;
                lo_w = lo_w.min(wi);
                hi_w = hi_w.max(wi);
            }
        }
        if hi_w < lo_w {
            return vec![];
        }
        let covered = |this: &Self, start: i64, length: i64| -> Option<(i64, i64)> {
            let w0 = this.ws(start);
            let w1 = this.we(start + length - 1);
            let (entry, exit) = (start, start + length - 1);
            let (mut from, mut to) = (-1i64, -1i64);
            let (mut entry_diag, mut exit_diag, mut run) = (false, false, false);
            for s in aligned {
                if matches!(s, Step::Jump | Step::Lead { .. }) {
                    if exit_diag {
                        break;
                    }
                    from = -1;
                    to = -1;
                    entry_diag = false;
                    exit_diag = false;
                    run = false;
                    continue;
                }
                let ref_at = match *s {
                    Step::Ins { at, .. } => at,
                    Step::Diag { r, .. } | Step::Del { r } => r,
                    _ => unreachable!(),
                };
                if ref_at < w0 || ref_at >= w1 {
                    if exit_diag {
                        break;
                    }
                    if run {
                        from = -1;
                        to = -1;
                        entry_diag = false;
                        exit_diag = false;
                        run = false;
                    }
                    continue;
                }
                run = true;
                let wi = this.index.word_at(ref_at.min(w1 - 1) as usize) as i64;
                if matches!(s, Step::Diag { .. }) && wi == entry {
                    entry_diag = true;
                }
                if matches!(s, Step::Diag { .. }) && wi == exit {
                    exit_diag = true;
                }
                let obs = match *s {
                    Step::Diag { obs, .. } | Step::Ins { obs, .. } => Some(obs),
                    _ => None,
                };
                if let (Some(obs), true) = (obs, entry_diag) {
                    if from < 0 {
                        from = obs;
                    }
                    to = obs + 1;
                }
            }
            if entry_diag && exit_diag && to > from { Some((from, to)) } else { None }
        };
        // Mean decoder confidence over the heard phones that miss the written phrase and match the parallel.
        let switched_clarity = |this: &Self, written: &[char], alt: &[char], span: (i64, i64)| -> f64 {
            let heard = js_slice(&this.obs, span.0, span.1);
            let said: Ph = heard.iter().map(|p| p.p).collect();
            let (w_col, a_col, s_col) = (collapse_held(written), collapse_held(alt), collapse_held(&said));
            use crate::align::{align, Op};
            let off: HashSet<usize> = align(written, &said)
                .iter()
                .filter_map(|o| match o {
                    Op::Sub { obs_at, .. } | Op::Ins { obs_at, .. } => Some(*obs_at),
                    _ => None,
                })
                .collect();
            let on: Vec<f64> = align(alt, &said)
                .iter()
                .filter_map(|o| match o {
                    Op::Match { obs_at, .. } if off.contains(obs_at) => Some(heard[*obs_at].conf),
                    _ => None,
                })
                .collect();
            if !on.is_empty() {
                return on.iter().fold(0.0, |a, c| a + c) / on.len() as f64;
            }
            // Pure-deletion parallel has no substituted phones; require the decode to prefer alt.
            let edits = |a: &[char], b: &[char]| align(a, b).iter().filter(|o| !o.is_match()).count();
            if edits(&a_col, &s_col) < edits(&w_col, &s_col) { 1.0 } else { 0.0 }
        };
        let mut out: Vec<Issue> = Vec::new();
        let mut taken: HashSet<i64> = HashSet::new();
        for w in lo_w..=hi_w {
            if taken.contains(&w) || self.decided.contains(&w) {
                continue;
            }
            let Some(paths) = self.parallels.get(&(w as usize)) else { continue };
            let paths: Vec<(Ph, Ph, Ph, usize)> = paths.iter().map(|p| (p.written.clone(), p.alt.clone(), p.alt_word.clone(), p.start)).collect();
            let mut best: Option<(usize, (i64, i64), f64, f64)> = None;
            for (pi, (written, alt, _alt_word, pstart)) in paths.iter().enumerate() {
                let Some(span) = covered(self, *pstart as i64, 4) else { continue };
                let f0 = self.obs[span.0 as usize].start;
                let f1 = self.obs[span.1 as usize - 1].end + 1;
                if f1 - f0 < 4 || f0 < fs || f1 > fe {
                    continue;
                }
                let alt_ids = self.ids(&collapse_held(alt));
                let alt_nll = self.frames.as_mut().unwrap().nll(&alt_ids, f0, f1, &[], None);
                if !alt_nll.is_finite() {
                    continue;
                }
                // Blank-owned frames say nothing about which phrase was said.
                let (mut speech, mut heard) = (0.0, 0u32);
                let blank_owns = 0.5f64.ln();
                for f in f0..f1 {
                    let row = self.frames.as_mut().unwrap().row(f);
                    if row[0] >= blank_owns {
                        continue;
                    }
                    let mut top = row[1];
                    for i in 2..row.len() {
                        if row[i] > top {
                            top = row[i];
                        }
                    }
                    speech += top.exp();
                    heard += 1;
                }
                if heard < 4 || speech / (heard as f64) < PHRASE_PEAK {
                    continue;
                }
                let w_ids = self.ids(&collapse_held(written));
                let margin = self.frames.as_mut().unwrap().nll(&w_ids, f0, f1, &[], None) - alt_nll;
                // The attested-parallel discount is for a substitute heard surely.
                let need = if switched_clarity(self, written, alt, span) < UNSURE { 2.0 * self.support } else { PHRASE_SWITCH };
                if !(margin >= need) || best.as_ref().is_some_and(|b| margin <= b.2) {
                    continue;
                }
                best = Some((pi, span, margin, need));
            }
            let Some((pi, span, _margin, need)) = best else { continue };
            taken.insert(w);
            let (written, alt, alt_word, _) = paths[pi].clone();
            let mut i = Issue::new(ErrClass::WrongWord, w, w, span.0, span.1);
            i.observed = Some(alt_word);
            i.support_range = Some(span);
            i.phrase = Some(PhrasePath { written, alt, need });
            out.push(i);
        }
        out
    }

    /// The swap-tail union of a wrong word and the added word that follows it (checker-swap-tail.ts).
    fn swap_tail_union(&mut self, wrong: &Issue, added: &Issue, visits: &[Visit]) -> Option<HeardUnion> {
        if wrong.cls != ErrClass::WrongWord
            || added.cls != ErrClass::AddedWord
            || added.lexicon
            || self.next_word(wrong.last) != added.word
            || wrong.obs_from < 0
            || wrong.obs_to <= wrong.obs_from
            || added.obs_to <= added.obs_from
            || wrong.obs_to > added.obs_from
        {
            return None;
        }
        if visits.iter().any(|v| v.obs_from < added.obs_from && v.obs_to > wrong.obs_to) {
            return None;
        }
        let mut k = wrong.obs_to - 1;
        while k < added.obs_from {
            if self.labelled_pause(k) {
                return None;
            }
            k += 1;
        }
        let mut probe = wrong.clone();
        probe.obs_from = wrong.obs_from;
        probe.obs_to = added.obs_to;
        let observed = self.heard_span(&probe);
        if self.lexical.surplus_word(wrong.word as usize, &observed).is_none() {
            return None;
        }
        Some(HeardUnion { obs_from: wrong.obs_from, obs_to: added.obs_to, observed })
    }

    pub(super) fn evaluate(&mut self, out: &mut Vec<CheckerEvent>, final_: bool) {
        // The session ended, or the cursor left the span, before a unique continuation arrived.
        if !self.watching.is_empty() && (final_ || (self.cursor >= 0 && !self.span_still_open(self.cursor))) {
            self.resolve_watching();
            self.release_frozen(out, false, -1, i64::MAX);
        }
        if self.anchor.is_none() || self.obs.is_empty() {
            return;
        }
        self.set_window();
        let aligned = self.align_window();
        self.steps = aligned.clone();
        let judged = self.judge(aligned, true);
        let before_gap = self.pending_gap;
        self.note_lock();
        let mut issues: IndexMap<i64, Issue> = judged.as_ref().map(|j| j.issues.clone()).unwrap_or_default();
        if let Some(bg) = before_gap {
            if self.pending_gap != Some(bg) {
                self.close_gap(out, &mut issues, bg.0, bg.1, true);
            }
        }
        if let Some(pg) = self.pending_gap {
            self.close_gap(out, &mut issues, pg.0, pg.1, final_);
        }
        self.keep_ledger(&mut issues);
        // One unread run, two emitters: the ledger key is the earlier one, so the seam is dropped.
        let bound: HashSet<i64> = judged.as_ref().map(|j| j.bound.clone()).unwrap_or_default();
        if !self.ledger_spans.is_empty() {
            let snapshot: Vec<(i64, Issue)> = issues.iter().map(|(a, b)| (*a, b.clone())).collect();
            for (wi, issue) in snapshot {
                if issue.cls != ErrClass::SkippedPassage || self.ledger_spans.contains_key(&wi) {
                    continue;
                }
                let spans: Vec<i64> = self.ledger_spans.values().copied().collect();
                for last in spans {
                    if issue.word <= last {
                        continue;
                    }
                    let mut same = true;
                    for w in last + 1..issue.word {
                        if self.we(w) == self.ws(w) {
                            continue;
                        }
                        if !bound.contains(&w) || !self.copy_text.contains(&w) {
                            same = false;
                            break;
                        }
                    }
                    if same {
                        issues.shift_remove(&wi);
                        break;
                    }
                }
            }
        }
        if judged.is_none() && issues.is_empty() {
            return;
        }
        if let Some(j) = &judged {
            self.steps = j.steps.clone();
        }
        let head = judged.as_ref().map_or(self.cursor, |j| j.head);
        let reached = judged.as_ref().map_or(self.cursor, |j| j.furthest);
        let mut right: HashSet<i64> = judged.as_ref().map(|j| j.right.clone()).unwrap_or_default();
        // A lexical candidate needs affirmative support; absent or indeterminate posteriors mean abstain.
        if let Some(j) = &judged {
            for candidate in &j.lexical {
                if self.supported(candidate, true) == Some(true) {
                    issues.insert(candidate.word, candidate.clone());
                    right.remove(&candidate.word);
                }
            }
        }
        let steps_now = self.steps.clone();
        for candidate in self.parallel_candidates(&steps_now) {
            let existing = issues.values().find(|i| i.word <= candidate.word && candidate.word <= i.last);
            if let Some(e) = existing {
                if !(e.cls == ErrClass::OmittedWord && e.word == candidate.word && e.last == candidate.word) {
                    continue;
                }
            }
            if self.supported(&candidate, true) != Some(true) {
                continue;
            }
            issues.insert(candidate.word, candidate.clone());
            right.remove(&candidate.word);
        }
        // Only the support-path addition is removed. Keep the wrong word's decision evidence and report the combined heard span.
        if let Some(j) = &judged {
            let snapshot: Vec<(i64, Issue)> = issues.iter().map(|(a, b)| (*a, b.clone())).collect();
            for (wi, added) in snapshot {
                if added.cls != ErrClass::AddedWord || added.lexicon || self.decided.contains(&wi) {
                    continue;
                }
                let Some(wrong) = issues.get(&self.prev_word(wi)).cloned() else { continue };
                if wrong.cls != ErrClass::WrongWord {
                    continue;
                }
                let location = self.to_ref(wrong.word);
                let confirmed = if self.decided.contains(&wrong.word) {
                    self.emitted.iter().position(|e| e.state == CheckerState::Confirmed && e.error_class == ErrClass::WrongWord && e.location == location)
                } else {
                    None
                };
                // An uncertain decision is not an accusation that can own another word's speech.
                if self.decided.contains(&wrong.word) && confirmed.is_none() {
                    continue;
                }
                let Some(union) = self.swap_tail_union(&wrong, &added, &j.visits) else { continue };
                let mut merged = wrong.clone();
                merged.heard_union = Some(union.clone());
                issues.insert(wrong.word, merged);
                issues.shift_remove(&wi);
                if let Some(ci) = confirmed {
                    self.emitted[ci].observed = Some(crate::reference::string(&union.observed));
                }
            }
        }
        // An addition after the Quran's last word has no following word to sit before, so it cannot be located.
        let n = self.n_words();
        let bad: Vec<i64> = issues.keys().copied().filter(|&wi| wi >= n).collect();
        for wi in bad {
            issues.shift_remove(&wi);
        }
        self.furthest = self.furthest.max(reached);
        let snapshot: Vec<(i64, Open)> = self.open.iter().map(|(a, b)| (*a, b.clone())).collect();
        for (wi, o) in snapshot {
            match issues.get(&wi) {
                None => {
                    // Commit moved the anchor past a held slot. The accusation was made on the locked-step window;
                    // keep it until the continuation.
                    if self.held_slot(wi) && wi < self.anchor.unwrap() {
                        self.freeze_slot(wi, &o);
                        continue;
                    }
                    self.open.shift_remove(&wi);
                    let e = self.event(&o, CheckerState::Resolved);
                    out.push(e);
                    self.ledger_spans.shift_remove(&wi);
                }
                Some(now) => {
                    let changed = now.cls != o.issue.cls;
                    let mut o2 = o.clone();
                    o2.issue = now.clone();
                    self.open.insert(wi, o2.clone());
                    if changed {
                        let e = self.event(&o2, CheckerState::Suspected);
                        out.push(e);
                    }
                }
            }
        }
        for (wi, issue) in &issues {
            if self.open.contains_key(wi) || self.decided.contains(wi) {
                continue;
            }
            if issue.cls == ErrClass::SkippedPassage && self.overlaps_confirmed_skip(issue.word, issue.last) {
                continue;
            }
            self.seq += 1;
            let w = &self.index.words[*wi as usize];
            let o = Open {
                id: format!("{}:{}:{}#{}", w.surah, w.ayah, w.word, self.seq),
                issue: issue.clone(),
                since_ms: self.now_ms,
                occurrence: if self.occurrences_on { Some(self.occurrence) } else { None },
            };
            self.open.insert(*wi, o.clone());
            let e = self.event(&o, CheckerState::Suspected);
            out.push(e);
        }
        let all: Vec<Open> = self.open.values().cloned().collect();
        for o in all {
            let issue = &o.issue;
            let omission = matches!(issue.cls, ErrClass::OmittedWord | ErrClass::SkippedPassage);
            // The swallowed next word never advances `head`. The joint fit already heard it; wait until a later word
            // or the passage end so earlier audio can still resolve the suspicion.
            let steps_ref = self.steps.clone();
            let followed = issue.pair_onset || self.onset(&steps_ref, issue);
            let past = head != issue.word || (issue.pair_onset && final_);
            let due = if omission {
                final_ || (reached >= 0 && (self.ayah_of[reached as usize] as i64) >= self.ayah_of[issue.last as usize] as i64 + 2)
            } else {
                past && followed
                    && (matches!(self.confirm, Confirm::NextWord)
                        || matches!(self.confirm, Confirm::Delay(ms) if self.now_ms - o.since_ms >= ms)
                        || (final_ && self.declared && (!self.latched || self.finalise_free) && right.iter().any(|&wi| wi > issue.last)))
            };
            // A slot the two copies disagree on stays open until the continuation picks a copy.
            if self.held_slot(issue.word) {
                continue;
            }
            if due {
                self.decide(&o, out, None);
            } else if final_ {
                // The session ended first.
                self.decide(&o, out, Some(CheckerState::Uncertain));
            }
        }
        if self.latched {
            if let Some(p) = self.passage.as_mut() {
                let anchor = self.anchor.unwrap();
                p.0 = p.0.max(self.ayah_first[0.max(self.ayah_of[anchor as usize] as i64 - 1) as usize] as i64);
                p.1 = p.1.max(self.furthest).max(anchor);
            }
        }
        // Same commit a locked step uses, including while a span is held.
        if !final_ && self.obs.len() as i64 > MAX_WINDOW {
            let steps_now = self.steps.clone();
            self.commit(&steps_now, out);
        }
    }

    /// Freeze the window's older part at a word boundary, deciding errors left behind it.
    pub(super) fn commit(&mut self, steps: &[Step], out: &mut Vec<CheckerEvent>) {
        let limit = self.obs.len() as i64 - KEEP;
        let mut cut: i64 = -1;
        let mut at: i64 = -1;
        for k in 0..steps.len() {
            let Step::Diag { r, obs } = steps[k] else { continue };
            if obs >= limit {
                continue;
            }
            if let Some(Step::Diag { r: nr, .. }) = steps.get(k + 1) {
                if self.word_starts.contains(&((r + 1) as usize)) && *nr == r + 1 {
                    cut = obs + 1;
                    at = r + 1;
                }
            }
        }
        if cut < 0 {
            return;
        }
        let floor = self.obs[cut as usize].start;
        let (_, baseline) = self.madd_now(steps);
        for b in baseline {
            if b.0 < floor && !self.past_madd.iter().any(|p| p.0 == b.0) {
                self.past_madd.push(b);
            }
        }
        let word = self.index.word_at(at as usize) as i64;
        let held: Vec<Open> = self.open.values().cloned().collect();
        for o in &held {
            if o.issue.word < word && self.held_slot(o.issue.word) {
                self.freeze_slot(o.issue.word, o);
            }
        }
        let rest: Vec<Open> = self.open.values().cloned().collect();
        for o in &rest {
            if o.issue.word < word && !self.held_slot(o.issue.word) {
                self.decide(o, out, None);
            }
        }
        for o in self.open.values_mut() {
            o.issue.obs_from = 0.max(o.issue.obs_from - cut);
            o.issue.obs_to = 0.max(o.issue.obs_to - cut);
            if let Some(u) = o.issue.heard_union.as_mut() {
                u.obs_from = 0.max(u.obs_from - cut);
                u.obs_to = 0.max(u.obs_to - cut);
            }
            if let Some(r) = o.issue.support_range.as_mut() {
                *r = (0.max(r.0 - cut), 0.max(r.1 - cut));
            }
        }
        self.obs = self.obs[cut as usize..].to_vec();
        self.anchor = Some(word);
        self.lead = 0;
        self.from_lock = false;
    }

    pub(super) fn track(&mut self, events: &[PositionEvent], out: &mut Vec<CheckerEvent>) -> Option<i64> {
        let mut next: Option<i64> = None;
        for p in events {
            // The continuation picked a copy. Held slots are judged against that member, not sealed here.
            if let Some(rel) = &p.relocated {
                self.tracker_locked = true;
                let from = self.word_index(&rel.from);
                let to = self.word_index(&rel.to);
                self.resolve_watching();
                if from >= 0 && to >= 0 && from != to {
                    self.rebase(from, to, out);
                } else {
                    self.release_frozen(out, false, -1, i64::MAX);
                }
                continue;
            }
            if p.state == TrackerState::Locked && !p.observed.is_empty() {
                self.cursor = self.word_index(&p.observed[0].word);
                // Only the first lock, before it has heard a location-unique word, holds differing slots.
                if p.span_hold == Some(true) {
                    self.note_span(self.cursor);
                    let s = self.word_index(&p.observed[0].span.start);
                    self.note_span(s);
                }
            }
            // A misfit hold keeps this lock and keeps delivering tokens.
            if p.hold == Some("start") {
                let skip = self.slot_words();
                self.resolve_watching();
                self.release_frozen(out, false, -1, i64::MAX);
                self.seal_open(out, Some(&skip));
            }
            if p.state != TrackerState::Locked {
                self.tracker_locked = false;
                // Lost, it latches again on the next lock.
                if self.latched && self.passage.is_some() {
                    self.passage = None;
                    self.declared = false;
                }
                if self.declared {
                    continue;
                }
                if self.anchor.is_some() {
                    self.drop_anchor(out);
                }
                next = None;
                continue;
            }
            self.tracker_locked = true;
            let start = self.word_index(&p.observed[0].span.start);
            let end = self.word_index(&p.observed[0].word);
            if self.latched && self.passage.is_none() {
                self.passage = Some((start, end));
                self.declared = true;
                next = Some(start);
                continue;
            }
            if self.declared {
                if end - start + 1 < JUMP_WORDS || !self.off_passage(start) || !self.off_passage(end) || self.fits_passage(start, end) {
                    continue;
                }
                if self.latched {
                    self.passage = Some((start, end));
                } else {
                    self.declared = false;
                }
                if self.anchor.is_some() {
                    self.drop_anchor(out);
                }
                next = Some(start);
                continue;
            }
            if self.passage.is_some() && !self.off_passage(end) {
                // Back on the declared passage after a jump.
                self.declared = true;
                if self.anchor.is_some() {
                    self.drop_anchor(out);
                }
                next = Some(start);
                continue;
            }
            if self.anchor.is_none() {
                if next.is_none() {
                    next = Some(start);
                }
            } else if self.ws(end) < self.lo || self.ws(end) >= self.hi {
                // A jump the window can't follow: start over where the tracker went.
                self.drop_anchor(out);
                next = Some(start);
            }
        }
        next
    }

    /// Occurrence-aware: an anchor at or before words already decided starts a new recitation of them.
    fn new_pass(&mut self, from: i64) {
        let mut again = false;
        let snapshot: Vec<i64> = self.decided.iter().copied().collect();
        for wi in snapshot {
            if wi >= from {
                self.decided.remove(&wi);
                again = true;
            }
        }
        if !again {
            return;
        }
        self.occurrence += 1;
        self.confirmed_skips.retain(|s| s.1 < from);
        let a0 = self.ayah_of[from as usize] as i64;
        self.ledger_done.retain(|&a| a < a0);
    }

    /// Start aligning: from the declared passage, or where the tracker locked.
    fn anchor_on(&mut self, next: Option<i64>, events: &[PositionEvent]) {
        if self.anchor.is_none() && next.is_none() && self.declared && !self.obs.is_empty() {
            self.anchor = Some(self.passage.unwrap().0);
            self.lead = self.obs.len() as i64;
            self.from_lock = false;
            self.furthest = -1;
        } else if self.anchor.is_none() && next.is_some() {
            let next = next.unwrap();
            if self.occurrences_on {
                self.new_pass(next);
            }
            self.anchor = Some(next);
            let last = events.iter().rev().find(|e| e.kind == "position").unwrap();
            let end_word = self.word_index(&last.observed[0].word);
            let span = self.we(end_word) - self.ws(next);
            self.lead = 0.max(self.obs.len() as i64 - span - 4);
            self.from_lock = true;
            self.furthest = if self.v3 { next.max(end_word) } else { -1 };
        }
    }

    /// One evidence chunk and the events the tracker returned for it.
    pub fn push(&mut self, evidence: &PhonemeEvidence, events: &[PositionEvent]) -> Result<Vec<CheckerEvent>, String> {
        let mut evidence = evidence.clone();
        if self.boundary_token.is_some() {
            if let Some((e, boundaries)) = split_boundaries(&evidence, self.boundary_token) {
                evidence = e;
                if !boundaries.is_empty() {
                    self.boundary_frames.extend(boundaries);
                    let n = self.boundary_frames.len();
                    if n > 512 {
                        self.boundary_frames.drain(..n - 512);
                    }
                }
            }
        }
        if let Some(h) = &evidence.heads {
            self.heads.append(h)?;
        }
        let mut out: Vec<CheckerEvent> = Vec::new();
        self.frame_ms = evidence.frame_ms as f64;
        if let (Some(frames), Some(p)) = (self.frames.as_mut(), &evidence.posteriors) {
            frames.append(p)?;
        }
        let next = self.track(events, &mut out);
        let before = self.obs.len() as i64;
        for p in &evidence.phonemes {
            self.obs.push(Heard { p: p.p.chars().next().unwrap_or('\0'), start: p.start, end: p.end, conf: p.conf, junk: false });
        }
        self.chunk_from = before;
        self.mark_phrases(before);
        if let Some(l) = self.obs.last() {
            self.now_ms = self.now_ms.max(((l.end + 1) as f64 * self.frame_ms) as i64);
        }
        self.anchor_on(next, events);
        if self.anchor.is_none() {
            if self.obs.len() as i64 > HISTORY {
                let n = self.obs.len() as i64;
                self.obs = js_slice(&self.obs, -HISTORY, n).to_vec();
            }
        } else {
            self.evaluate(&mut out, false);
        }
        if self.frames.is_some() && !self.obs.is_empty() {
            let floor = self.ledger_floor();
            let o0 = self.obs[0].start;
            let to = floor.map_or(o0, |f| o0.min(f));
            self.frames.as_mut().unwrap().drop_before(to);
            if self.heads.has_any() {
                self.heads.drop_before(to);
            }
        }
        Ok(out)
    }

    /// Decides every open error: the session is over, so pending skips are not coming back.
    pub fn end(&mut self, events: &[PositionEvent]) -> Vec<CheckerEvent> {
        let mut out: Vec<CheckerEvent> = Vec::new();
        let next = self.track(events, &mut out);
        self.anchor_on(next, events);
        self.evaluate(&mut out, true);
        out
    }

    /// Confirmed errors, plus resolved ones when the policy counts them.
    pub fn mistakes(&self) -> Vec<CheckerEvent> {
        self.emitted.iter().filter(|e| e.state == CheckerState::Confirmed || (self.count_resolved && e.state == CheckerState::Resolved)).cloned().collect()
    }
}
