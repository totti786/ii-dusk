//! checker.ts:372-960 — word helpers, madd measurement, events, support/gating, sealing, span watching, rebase.

use super::types::*;
use super::Checker;
use crate::checker_support::{is_madd_letter, legal_readings, stem_consonant};
use crate::events::{CheckerEvent, CheckerState, ErrClass, EVENT_SCHEMA_VERSION};
use crate::fuzzy::{collapse_held, UNIT};
use crate::gating::{gate, GateInput};
use crate::multihead::{row_entropy, FrameStats};
use crate::parallel_phrases::min_gap_frames;
use crate::reference::{Ph, WordRef};
use crate::tracker::{insertion_drop_fit, issue_drop_fit, IssueDropFit};
use std::collections::HashSet;

impl<'a> Checker<'a> {
    // ---- checker.ts:372-396 ----
    pub(super) fn ws(&self, i: i64) -> i64 {
        self.index.words[i as usize].start as i64
    }
    pub(super) fn we(&self, i: i64) -> i64 {
        self.index.words[i as usize].end as i64
    }
    pub(super) fn n_words(&self) -> i64 {
        self.index.words.len() as i64
    }
    /// `ref.slice(a, b)`
    pub(super) fn ref_slice(&self, a: i64, b: i64) -> Ph {
        js_slice(&self.index.phonemes, a, b).to_vec()
    }
    /// `ref.slice(words[from].start, words[to].end)`
    pub(super) fn words_ph(&self, from: i64, to: i64) -> Ph {
        self.ref_slice(self.ws(from), self.we(to))
    }
    pub(super) fn ref_at(&self, i: i64) -> Option<char> {
        if i < 0 { None } else { self.index.phonemes.get(i as usize).copied() }
    }
    pub(super) fn next_word(&self, wi: i64) -> i64 {
        let mut k = wi + 1;
        while k < self.n_words() && self.we(k) == self.ws(k) {
            k += 1;
        }
        k
    }
    pub(super) fn prev_word(&self, wi: i64) -> i64 {
        let mut k = wi - 1;
        while k > 0 && self.we(k) == self.ws(k) {
            k -= 1;
        }
        k
    }
    pub(super) fn word_index(&self, r: &WordRef) -> i64 {
        self.index.words.iter().position(|w| w.surah == r.surah && w.ayah == r.ayah && w.word == r.word).map_or(-1, |i| i as i64)
    }
    pub(super) fn to_ref(&self, i: i64) -> WordRef {
        let w = &self.index.words[i as usize];
        WordRef { surah: w.surah, ayah: w.ayah, word: w.word }
    }
    /// Off the passage by more than an ayah either side.
    pub(super) fn off_passage(&self, wi: i64) -> bool {
        match self.passage {
            Some((from, to)) => {
                (self.ayah_of[wi as usize] as i64) < self.ayah_of[from as usize] as i64 - 1
                    || self.ayah_of[wi as usize] as i64 > self.ayah_of[to as usize] as i64 + 1
            }
            None => false,
        }
    }
    pub(super) fn fits_passage(&self, from: i64, to: i64) -> bool {
        let (pf, pt) = self.passage.unwrap();
        let text = self.words_ph(from, to);
        let a = crate::fuzzy::align_substring(
            &self.index.phonemes,
            self.ws(pf) as usize,
            self.we(pt) as usize,
            &text,
            &|o| self.word_starts.contains(&o),
            &Default::default(),
        );
        a.is_some_and(|a| a.cost / UNIT / (text.len() as f64) < FITS_PASSAGE)
    }

    /// The same silence the inner-waqf path labels: a blank of `GAP_PAD_S` between two phones.
    pub(super) fn labelled_pause(&mut self, prev: i64) -> bool {
        if self.frame_ms <= 0.0 || prev < 0 || prev + 1 >= self.obs.len() as i64 {
            return false;
        }
        let mut a = self.obs[prev as usize].end + 1;
        let b = self.obs[prev as usize + 1].start;
        if let Some(frames) = self.frames.as_mut() {
            if frames.start_frame() >= 0 && a >= frames.start_frame() && b <= frames.end_frame() {
                if let Some(&id) = self.token_id.get(&self.obs[prev as usize].p) {
                    while a < b {
                        let row = frames.row(a);
                        let mut best = 0usize;
                        for i in 1..row.len() {
                            if row[i] > row[best] {
                                best = i;
                            }
                        }
                        if best != id {
                            break;
                        }
                        a += 1;
                    }
                }
            }
        }
        if b - a < min_gap_frames(self.frame_ms) {
            return false;
        }
        match self.frames.as_mut() {
            Some(frames) if frames.start_frame() >= 0 && a >= frames.start_frame() && b <= frames.end_frame() => {
                let owns = 0.5f64.ln();
                for f in a..b {
                    if frames.row(f)[0] < owns {
                        return false;
                    }
                }
                true
            }
            _ => true,
        }
    }

    /// Connected madds the alignment has both edges for. A pause between the words is not one of them.
    pub(super) fn measure_madd(&mut self, aligned: &[Step]) -> Vec<MaddHit> {
        let mut exact: std::collections::HashMap<i64, i64> = Default::default();
        let mut seen: indexmap::IndexSet<i64> = Default::default();
        for s in aligned {
            if let Step::Diag { r, obs } = *s {
                if self.ref_at(r) == Some(self.obs[obs as usize].p) {
                    exact.insert(r, obs);
                    seen.insert(self.index.word_at(r as usize) as i64);
                }
            }
        }
        let mut out = Vec::new();
        for wi in seen {
            let Some(&next) = self.madd.munfasil.get(&(wi as usize)) else { continue };
            let next = next as i64;
            let cons = stem_consonant(&self.index.phonemes, self.ws(wi) as usize, self.we(wi) as usize);
            let hamza = self.ws(next);
            let cons_obs = exact.get(&cons).copied();
            let hamza_obs = exact.get(&hamza).copied();
            let (Some(cons_obs), Some(hamza_obs)) = (cons_obs, hamza_obs) else { continue };
            if cons < self.ws(wi) || hamza_obs <= cons_obs {
                continue;
            }
            let span = self.obs[hamza_obs as usize].start - self.obs[cons_obs as usize].start;
            if span <= 0 {
                continue;
            }
            let mut pause = false;
            let mut k = cons_obs;
            while k < hamza_obs && !pause {
                pause = self.labelled_pause(k);
                k += 1;
            }
            let mut matched = false;
            if !pause {
                for s in aligned {
                    let Step::Diag { r, obs } = *s else { continue };
                    if obs <= cons_obs || obs >= hamza_obs {
                        continue;
                    }
                    if r < self.ws(wi) || r >= self.we(wi) {
                        continue;
                    }
                    let rp = self.ref_at(r).unwrap();
                    if rp == self.obs[obs as usize].p && is_madd_letter(rp) {
                        matched = true;
                    }
                }
            }
            out.push(MaddHit { word: wi, frame: self.obs[cons_obs as usize].start, span, cons_obs, hamza_obs, pause, matched });
        }
        out
    }

    /// Vowel-drop candidates shorter than every earlier matched madd in this session.
    pub(super) fn madd_now(&mut self, aligned: &[Step]) -> (Vec<MaddHit>, Vec<(i64, i64)>) {
        let mut hits = self.measure_madd(aligned);
        hits.sort_by_key(|h| h.frame);
        let mut baseline: Vec<(i64, i64)> = self.past_madd.clone();
        let mut flags = Vec::new();
        for m in hits {
            let min = baseline.iter().filter(|b| b.0 < m.frame).map(|b| b.1).min();
            let has_earlier = baseline.iter().any(|b| b.0 < m.frame);
            if self.madd.drops.contains_key(&(m.word as usize)) && !m.pause && has_earlier && m.span < min.unwrap() {
                flags.push(m);
            } else if m.matched && !m.pause && !baseline.iter().any(|b| b.0 == m.frame) {
                baseline.push((m.frame, m.span));
            }
        }
        (flags, baseline)
    }

    // ---- checker.ts:505-542 ----
    pub(super) fn event(&mut self, o: &Open, state: CheckerState) -> CheckerEvent {
        let issue = &o.issue;
        let conf = self.clarity(issue);
        let observed = match (&issue.heard_union, &issue.observed) {
            (Some(u), _) => Some(crate::reference::string(&u.observed)),
            (None, Some(o)) => Some(crate::reference::string(o)),
            _ => None,
        };
        let e = CheckerEvent {
            kind: "checker",
            v: EVENT_SCHEMA_VERSION,
            id: o.id.clone(),
            time_ms: self.now_ms,
            state,
            error_class: issue.cls,
            location: self.to_ref(issue.word),
            expected: Some(crate::reference::string(&self.words_ph(issue.word, issue.last))),
            observed,
            confidence: conf,
            occurrence: if self.occurrences_on { Some(o.occurrence.unwrap_or(self.occurrence)) } else { None },
        };
        self.emitted.push(e.clone());
        e
    }

    /// Mean decoder confidence over an error's phonemes; for an omission, the phonemes either side of the gap.
    pub(super) fn clarity(&self, issue: &Issue) -> f64 {
        let len = self.obs.len() as i64;
        let from = 0.max(issue.obs_from.min(len - 1));
        let to = len.min(issue.obs_to.max(from + 1));
        let span = if matches!(issue.cls, ErrClass::OmittedWord | ErrClass::SkippedPassage) {
            js_slice(&self.obs, 0.max(from - 3), to + 3)
        } else {
            js_slice(&self.obs, from, to)
        };
        if span.is_empty() { 0.0 } else { span.iter().fold(0.0, |a, p| a + p.conf) / span.len() as f64 }
    }

    pub(super) fn decide(&mut self, o: &Open, out: &mut Vec<CheckerEvent>, state: Option<CheckerState>) {
        self.open.shift_remove(&o.issue.word);
        self.decided.insert(o.issue.word);
        let sure = self.sure_of(o);
        let final_state = state.unwrap_or(if sure { CheckerState::Confirmed } else { CheckerState::Uncertain });
        if o.issue.cls == ErrClass::SkippedPassage && final_state == CheckerState::Confirmed {
            self.confirmed_skips.push((o.issue.word, o.issue.last));
        }
        let e = self.event(o, final_state);
        out.push(e);
    }

    pub(super) fn word_range(a: i64, b: i64) -> Vec<i64> {
        (0..0.max(b - a)).map(|i| a + i).collect()
    }

    pub(super) fn ids(&self, s: &[char]) -> Vec<usize> {
        s.iter().map(|p| self.token_id.get(p).copied().unwrap_or(0)).collect()
    }

    /// Whether the posteriors over the error's word and a recited word either side favour what was decoded over the
    /// written words by `SUPPORT`; None when there's no telling.
    pub(super) fn supported(&mut self, issue: &Issue, require_finite: bool) -> Option<bool> {
        if issue.lexicon {
            return None;
        }
        if issue.madd {
            return None;
        }
        let verify = self.verify_skips();
        match &self.frames {
            None => return None,
            Some(f) if f.start_frame() < 0 || (issue.cls == ErrClass::SkippedPassage && !verify) => return None,
            _ => {}
        }
        let heard_at = |this: &Self, wi: i64| -> Vec<i64> {
            this.steps
                .iter()
                .filter_map(|s| match *s {
                    Step::Diag { r, obs } if this.index.word_at(r as usize) as i64 == wi => Some(obs),
                    _ => None,
                })
                .collect()
        };
        let before = self.prev_word(issue.word);
        let after = if issue.cls == ErrClass::AddedWord { issue.word } else { self.next_word(issue.last) };
        let left = if before < issue.word { heard_at(self, before) } else { vec![] };
        let right = if after < self.n_words() { heard_at(self, after) } else { vec![] };
        let from = if !left.is_empty() { before } else { issue.word };
        let to = if !right.is_empty() {
            after
        } else if issue.cls == ErrClass::AddedWord {
            issue.word
        } else {
            issue.last
        };
        let obs_len = self.obs.len() as i64;
        let at: Vec<i64> = match issue.support_range {
            Some(r) => vec![r.0, r.1 - 1],
            None => {
                let mut v: Vec<i64> = left.iter().chain(right.iter()).copied().collect();
                if issue.obs_to > issue.obs_from {
                    v.push(issue.obs_from);
                    v.push(issue.obs_to - 1);
                }
                v
            }
        }
        .into_iter()
        .filter(|&k| k >= 0 && k < obs_len)
        .collect();
        if at.is_empty() && !issue.word_local {
            return None;
        }
        let (fs, fe) = {
            let f = self.frames.as_ref().unwrap();
            (f.start_frame(), f.end_frame())
        };
        // The ending is a few phones. On the word's own frames the consonant has to be accounted for.
        if issue.word_local && issue.obs_to > issue.obs_from {
            let a0 = self.obs[issue.obs_from as usize].start;
            let b0 = self.obs[issue.obs_to as usize - 1].end + 1;
            if a0 < fs || b0 > fe {
                return None;
            }
            let word = self.words_ph(issue.word, issue.last);
            let need = self.support_need(issue);
            let (wi, oi) = (self.ids(&word), self.ids(issue.observed.as_deref().unwrap_or(&[])));
            let frames = self.frames.as_mut().unwrap();
            let expected_nll = frames.nll(&wi, a0, b0, &[], None);
            let observed_nll = frames.nll(&oi, a0, b0, &[], None);
            if require_finite && (!expected_nll.is_finite() || !observed_nll.is_finite()) {
                return None;
            }
            return Some(self.clears(issue, &[wi], &[oi], a0, b0, expected_nll - observed_nll, need));
        }
        // Same joint span as the edit comparison.
        if let (Some(pair), Some(sr)) = (&issue.pair, issue.support_range) {
            if sr.1 > sr.0 {
                let a0 = self.obs[sr.0 as usize].start;
                let b0 = self.obs[sr.1 as usize - 1].end + 1;
                if a0 < fs || b0 > fe {
                    return None;
                }
                let through = self.next_word(issue.last);
                let written_pair = self.words_ph(issue.word, through);
                let need = self.support_need(issue);
                let (wi, oi) = (self.ids(&written_pair), self.ids(pair));
                let frames = self.frames.as_mut().unwrap();
                let expected_nll = frames.nll(&wi, a0, b0, &[], None);
                let observed_nll = frames.nll(&oi, a0, b0, &[], None);
                if require_finite && (!expected_nll.is_finite() || !observed_nll.is_finite()) {
                    return None;
                }
                return Some(self.clears(issue, &[wi], &[oi], a0, b0, expected_nll - observed_nll, need));
            }
        }
        if at.is_empty() {
            return None;
        }
        let f0 = self.obs[*at.iter().min().unwrap() as usize].start;
        let f1 = self.obs[*at.iter().max().unwrap() as usize].end + 1;
        if f0 < fs || f1 > fe {
            return None;
        }
        if let (Some(ph), Some(_)) = (&issue.phrase, issue.support_range) {
            let alt_ids = self.ids(&collapse_held(&ph.alt));
            let alt_nll = self.frames.as_mut().unwrap().nll(&alt_ids, f0, f1, &[], None);
            if !alt_nll.is_finite() {
                return if require_finite { None } else { Some(false) };
            }
            let written_ids = self.ids(&collapse_held(&ph.written));
            let wn = self.frames.as_mut().unwrap().nll(&written_ids, f0, f1, &[], None);
            return Some(self.clears(issue, &[written_ids], &[alt_ids], f0, f1, wn - alt_nll, ph.need));
        }
        let span = |this: &Self, a: i64, b: i64| -> Ph { if a < b { this.words_ph(a, b - 1) } else { vec![] } };
        let written = self.words_ph(from, to);
        let observed: Ph = issue.observed.clone().unwrap_or_default();
        let decoded: Ph = if issue.cls == ErrClass::AddedWord {
            [span(self, from, issue.word), observed.clone(), span(self, issue.word, to + 1)].concat()
        } else {
            [
                span(self, from, issue.word),
                if issue.cls == ErrClass::WrongWord { observed.clone() } else { vec![] },
                span(self, issue.last + 1, to + 1),
            ]
            .concat()
        };
        let need = self.support_need(issue);
        let skipped = issue.cls == ErrClass::SkippedPassage;
        let nll = |frames: &mut crate::ctc::PosteriorFrames, labels: &[usize], a: i64, b: i64| -> f64 {
            if skipped && labels.len() as i64 > b - a { f64::INFINITY } else { frames.nll(labels, a, b, &[], None) }
        };
        let (wids, dids) = (self.ids(&written), self.ids(&decoded));
        let expected_nll = nll(self.frames.as_mut().unwrap(), &wids, f0, f1);
        let observed_nll = nll(self.frames.as_mut().unwrap(), &dids, f0, f1);
        if require_finite && (!expected_nll.is_finite() || !observed_nll.is_finite()) {
            return None;
        }
        if !self.windows_cfg {
            return Some(self.clears(issue, &[wids], &[dids], f0, f1, expected_nll - observed_nll, need));
        }
        // Boundary-robust: every plausible window, against the best legal reading of the flanks (and the word itself).
        let left_words = Self::word_range(from, issue.word);
        let right_words =
            if issue.cls == ErrClass::AddedWord { Self::word_range(issue.word, to + 1) } else { Self::word_range(issue.last + 1, to + 1) };
        let middle = if issue.cls == ErrClass::AddedWord { vec![] } else { Self::word_range(issue.word, issue.last + 1) };
        let all: Vec<usize> = left_words.iter().chain(middle.iter()).chain(right_words.iter()).map(|&w| w as usize).collect();
        let mut vary: HashSet<usize> = left_words.iter().chain(right_words.iter()).map(|&w| w as usize).collect();
        if middle.len() == 1 {
            vary.extend(middle.iter().map(|&w| w as usize));
        }
        let written_forms: Vec<Vec<usize>> = legal_readings(self.index, &all, &vary, 8).iter().map(|f| self.ids(f)).collect();
        let lw: Vec<usize> = left_words.iter().map(|&w| w as usize).collect();
        let rw: Vec<usize> = right_words.iter().map(|&w| w as usize).collect();
        let left_forms = legal_readings(self.index, &lw, &lw.iter().copied().collect(), 3);
        let right_forms = legal_readings(self.index, &rw, &rw.iter().copied().collect(), 3);
        let middle_said: Ph = if matches!(issue.cls, ErrClass::OmittedWord | ErrClass::SkippedPassage) { vec![] } else { observed.clone() };
        let mut decoded_raw: Vec<Ph> = Vec::new();
        for l in &left_forms {
            for r in &right_forms {
                let d: Ph = [l.clone(), middle_said.clone(), r.clone()].concat();
                if !decoded_raw.contains(&d) {
                    decoded_raw.push(d);
                }
            }
        }
        let decoded_forms: Vec<Vec<usize>> = decoded_raw.iter().map(|f| self.ids(f)).collect();
        let windows = crate::checker_support::boundary_windows(f0, f1, &self.boundary_frames, self.snap_frames, self.max_windows, fs, fe);
        for (a, b) in windows {
            let frames = self.frames.as_mut().unwrap();
            let e = written_forms.iter().map(|w| nll(frames, w, a, b)).fold(f64::INFINITY, f64::min);
            let o = decoded_forms.iter().map(|d| nll(frames, d, a, b)).fold(f64::INFINITY, f64::min);
            if !self.clears(issue, &written_forms, &decoded_forms, a, b, e - o, need) {
                return Some(false);
            }
        }
        Some(true)
    }

    /// Mean final-head entropy over `[f0, f1)`.
    pub(super) fn mean_entropy(&mut self, f0: i64, f1: i64) -> Option<f64> {
        let frames = self.frames.as_mut()?;
        if f1 <= f0 {
            return None;
        }
        let mut h = 0.0;
        for f in f0..f1 {
            h += row_entropy(frames.row(f));
        }
        Some(h / (f1 - f0) as f64)
    }

    /// Whether an LLR clears the margin: the static `llr >= need`, or with Tilawa-v2 evidence the dual-head fused LLR.
    pub(super) fn clears(&mut self, issue: &Issue, written: &[Vec<usize>], decoded: &[Vec<usize>], f0: i64, f1: i64, llr: f64, need: f64) -> bool {
        if !self.gating_on() {
            return llr >= need;
        }
        let best = |heads: &crate::multihead::HeadFrames, xs: &[Vec<usize>]| -> Option<f64> {
            let mut m: Option<f64> = None;
            for x in xs {
                let v = heads.inter1_nll(x, f0, f1)?;
                m = Some(m.map_or(v, |m| m.min(v)));
            }
            m
        };
        let w = best(&self.heads, written);
        let d = best(&self.heads, decoded);
        let llr_inter1 = match (w, d) {
            (Some(w), Some(d)) => Some(w - d),
            _ => None,
        };
        let mut stats: FrameStats = self.heads.stats(f0, f1);
        stats.entropy = self.mean_entropy(f0, f1);
        gate(&GateInput { cls: issue.cls, llr_final: llr, llr_inter1, need, stats }, &self.gating).pass
    }

    /// Declared-mode flank anchoring: with no tracker lock, every flank word the passage has must be heard locally.
    pub(super) fn flank_held(&self, issue: &Issue) -> bool {
        let Some((pf, pt)) = self.passage else { return true };
        if !self.flank_anchor || self.tracker_locked || !self.declared {
            return true;
        }
        let anchored = |wi: i64| -> bool {
            let need = ONSET.min(self.we(wi) - self.ws(wi));
            let mut n = 0;
            for s in &self.steps {
                if let Step::Diag { r, obs } = *s {
                    if self.index.word_at(r as usize) as i64 == wi && self.obs.get(obs as usize).map(|o| o.p) == self.ref_at(r) {
                        n += 1;
                    }
                }
            }
            n >= need
        };
        let before = self.prev_word(issue.word);
        let after = if issue.cls == ErrClass::AddedWord { issue.word } else { self.next_word(issue.last) };
        let inside = |wi: i64| wi >= pf && wi <= pt;
        let flanks: Vec<i64> = [if before < issue.word { before } else { -1 }, if after < self.n_words() { after } else { -1 }]
            .into_iter()
            .filter(|&wi| wi >= 0 && inside(wi))
            .collect();
        !flanks.is_empty() && flanks.iter().all(|&w| anchored(w))
    }

    // ---- checker.ts:684-756 ----
    pub(super) fn strip_edge(s: &[char]) -> Ph {
        let edge = |c: char| matches!(c, 'ۦ' | 'ۥ' | 'ں' | '۾' | 'ڇ' | 'ؙ' | 'ۜ');
        let (mut a, mut b) = (0, s.len());
        while a < b && edge(s[a]) {
            a += 1;
        }
        while b > a && edge(s[b - 1]) {
            b -= 1;
        }
        s[a..b].to_vec()
    }
    /// The heard word with phrase-labelled pauses removed and waqf tails stripped.
    pub(super) fn heard_span(&self, issue: &Issue) -> Ph {
        let from = 0.max(issue.obs_from);
        let to = (self.obs.len() as i64).min(issue.obs_to);
        let live: Ph = if from < to { js_slice(&self.obs, from, to).iter().filter(|p| !p.junk).map(|p| p.p).collect() } else { vec![] };
        Self::strip_edge(if !live.is_empty() { &live } else { issue.observed.as_deref().unwrap_or(&[]) })
    }
    pub(super) fn consonant_count(s: &[char]) -> usize {
        collapse_held(s).iter().filter(|&&p| is_consonant(p)).count()
    }
    /// Manner of the last consonant run after waqf tails are stripped.
    pub(super) fn last_manner(phones: &[char]) -> Option<Manner> {
        let bare = Self::strip_edge(phones);
        for i in (0..bare.len()).rev() {
            if let Some(m) = manner(bare[i]) {
                return Some(m);
            }
        }
        None
    }
    /// The isolated pausal form's final consonant.
    pub(super) fn pausal_manner(&self, wi: i64) -> Option<Manner> {
        let iso = self.index.isolated_word_forms.get(wi as usize).filter(|p| !p.is_empty());
        match iso {
            Some(p) => Self::last_manner(p),
            None => Self::last_manner(&self.words_ph(wi, wi)),
        }
    }
    pub(super) fn heard_sure(&self, issue: &Issue) -> bool {
        issue.manner || self.clarity(issue) >= self.min_confidence
    }
    /// Nats the decoded hypothesis must win by.
    pub(super) fn support_need(&self, issue: &Issue) -> f64 {
        let weak = issue.cls == ErrClass::WrongWord && self.changed_clarity(issue) < UNSURE;
        if issue.manner {
            return if weak { 2.0 * self.support } else { self.support };
        }
        if issue.string_path {
            let heard = self.heard_span(issue);
            let written = self.words_ph(issue.word, issue.last);
            if Self::consonant_count(&heard) <= Self::consonant_count(&written) && self.lexical.surplus_word(issue.word as usize, &heard).is_none() {
                return 2.0 * self.support;
            }
        }
        if weak { 2.0 * self.support } else { self.support }
    }
    /// Mean decoder confidence over a wrong word's decoded phonemes that differ from the written word.
    pub(super) fn changed_clarity(&self, issue: &Issue) -> f64 {
        let heard = js_slice(&self.obs, 0.max(issue.obs_from), issue.obs_to);
        let heard_p: Ph = heard.iter().map(|p| p.p).collect();
        let path = crate::align::align(&self.words_ph(issue.word, issue.last), &heard_p);
        let changed: Vec<f64> = path
            .iter()
            .filter_map(|o| match o {
                crate::align::Op::Sub { obs_at, .. } | crate::align::Op::Ins { obs_at, .. } => Some(heard[*obs_at].conf),
                _ => None,
            })
            .collect();
        if changed.is_empty() { 1.0 } else { changed.iter().fold(0.0, |a, c| a + c) / changed.len() as f64 }
    }

    /// Heard phonemes after the issue, up to `to`, against the anchor with the word at `cut_at` removed.
    pub(super) fn continuation_fit(&self, issue: &Issue, cut_at: i64, to: i64) -> Option<IssueDropFit> {
        if issue.word < 0 || issue.word >= self.n_words() {
            return None;
        }
        let from = self.ws(issue.word);
        if cut_at <= from || from >= self.hi || cut_at > self.hi {
            return None;
        }
        let heard: Ph = js_slice(&self.obs, issue.obs_to, to).iter().map(|p| p.p).collect();
        issue_drop_fit(&self.ref_slice(from, self.hi), &self.ref_slice(cut_at, self.hi), &heard)
    }

    /// An added word: delete its heard phones and align what follows to the anchor, which still contains that word.
    pub(super) fn insertion_fit(&self, issue: &Issue, to: i64) -> Option<IssueDropFit> {
        if issue.word < 0 || issue.word >= self.n_words() {
            return None;
        }
        let from = self.ws(issue.word);
        if issue.obs_to <= issue.obs_from || to <= issue.obs_to || from >= self.hi {
            return None;
        }
        let heard: Ph = js_slice(&self.obs, issue.obs_from, to).iter().map(|p| p.p).collect();
        let kept: Ph = js_slice(&self.obs, issue.obs_to, to).iter().map(|p| p.p).collect();
        insertion_drop_fit(&self.ref_slice(from, self.hi), &heard, &kept)
    }

    /// Every issue open now ends `uncertain` and is never reopened.
    pub(super) fn seal_all(&mut self, out: &mut Vec<CheckerEvent>) {
        let all: Vec<Open> = self.open.values().cloned().collect();
        for o in all {
            self.open.shift_remove(&o.issue.word);
            self.decided.insert(o.issue.word);
            let e = self.event(&o, CheckerState::Uncertain);
            out.push(e);
        }
    }

    /// A misfit hold: an issue stays open when its own edit makes the heard words up to the next open issue fit.
    pub(super) fn seal_open(&mut self, out: &mut Vec<CheckerEvent>, skip: Option<&HashSet<i64>>) {
        let mut ordered: Vec<Open> = self.open.values().cloned().collect();
        ordered.sort_by_key(|o| o.issue.obs_from);
        let mut keep: HashSet<i64> = HashSet::new();
        for o in &ordered {
            let next = ordered.iter().find(|x| x.issue.obs_from > o.issue.obs_to);
            let to = next.map_or(self.obs.len() as i64, |n| n.issue.obs_from);
            let fit = self.continuation_fit(&o.issue, self.we(o.issue.word), to);
            let inserted = if o.issue.cls == ErrClass::AddedWord { self.insertion_fit(&o.issue, to) } else { None };
            if fit.is_some_and(|f| f.explains) || inserted.is_some_and(|f| f.explains) {
                keep.insert(o.issue.word);
            }
        }
        let all: Vec<Open> = self.open.values().cloned().collect();
        for o in all {
            if keep.contains(&o.issue.word) || skip.is_some_and(|s| s.contains(&o.issue.word)) {
                continue;
            }
            self.open.shift_remove(&o.issue.word);
            self.decided.insert(o.issue.word);
            let e = self.event(&o, CheckerState::Uncertain);
            out.push(e);
        }
    }

    pub(super) fn note_span(&mut self, wi: i64) {
        if wi < 0 {
            return;
        }
        for (k, s) in self.all_spans.iter().enumerate() {
            let id = &self.span_ids[k];
            if self.resolved_spans.contains(id) || self.watching.contains(id) {
                continue;
            }
            if s.starts.iter().any(|&st| wi >= st as i64 && wi < (st + s.length) as i64) {
                self.watching.insert(id.clone());
            }
        }
    }

    /// A differing slot of a span the lock is still inside. Accusations there wait for the continuation.
    pub(super) fn held_slot(&self, wi: i64) -> bool {
        for id in &self.watching {
            if self.resolved_spans.contains(id) {
                continue;
            }
            let Some(&k) = self.span_by_id.get(id) else { continue };
            let s = &self.all_spans[k];
            for &st in &s.starts {
                for &off in &s.slots {
                    if (st + off) as i64 == wi {
                        return true;
                    }
                }
            }
        }
        false
    }

    pub(super) fn slot_words(&self) -> HashSet<i64> {
        let mut out = HashSet::new();
        for id in &self.watching {
            if self.resolved_spans.contains(id) {
                continue;
            }
            let Some(&k) = self.span_by_id.get(id) else { continue };
            let s = &self.all_spans[k];
            for &st in &s.starts {
                for &off in &s.slots {
                    out.insert((st + off) as i64);
                }
            }
        }
        out
    }

    pub(super) fn resolve_watching(&mut self) {
        for id in self.watching.drain(..) {
            self.resolved_spans.insert(id);
        }
    }

    pub(super) fn sure_of(&mut self, o: &Open) -> bool {
        ((self.declared && !self.latched) || self.tracker_locked)
            && self.heard_sure(&o.issue)
            && self.supported(&o.issue, false) != Some(false)
            && self.flank_held(&o.issue)
    }

    /// Confirm frozen slot accusations, or drop the ones that named the copy the continuation rejected.
    pub(super) fn release_frozen(&mut self, out: &mut Vec<CheckerEvent>, drop: bool, from: i64, end: i64) {
        let keys: Vec<i64> = self.frozen.keys().copied().collect();
        for wi in keys {
            if wi < from || wi >= end {
                continue;
            }
            let f = self.frozen.shift_remove(&wi).unwrap();
            self.decided.insert(f.o.issue.word);
            let state = if drop {
                CheckerState::Resolved
            } else if f.sure {
                CheckerState::Confirmed
            } else {
                CheckerState::Uncertain
            };
            let e = self.event(&f.o, state);
            out.push(e);
        }
    }

    pub(super) fn freeze_slot(&mut self, wi: i64, o: &Open) {
        if self.frozen.contains_key(&wi) {
            return;
        }
        let sure = self.sure_of(o);
        self.frozen.insert(wi, Frozen { o: o.clone(), sure });
        self.open.shift_remove(&wi);
    }

    /// True while the cursor is still inside a watched span or on its first few continuation words.
    pub(super) fn span_still_open(&self, wi: i64) -> bool {
        for id in &self.watching {
            if self.resolved_spans.contains(id) {
                continue;
            }
            let Some(&k) = self.span_by_id.get(id) else { continue };
            let s = &self.all_spans[k];
            if s.starts.iter().any(|&st| wi >= st as i64 && wi < (st + s.length + 4) as i64) {
                return true;
            }
        }
        false
    }

    /// The continuation picked the other member. Slot accusations named the old copy, so they drop.
    pub(super) fn rebase(&mut self, from: i64, to: i64, out: &mut Vec<CheckerEvent>) {
        let Some(k) = self.all_spans.iter().position(|s| s.starts.contains(&(from as usize)) && s.starts.contains(&(to as usize))) else { return };
        let Some(mut anchor) = self.anchor else { return };
        let span = self.all_spans[k].clone();
        let delta = to - from;
        let end = from + span.length as i64;
        let slot_at: HashSet<i64> = span.slots.iter().map(|&off| from + off as i64).collect();
        let keys: Vec<i64> = self.open.keys().copied().collect();
        for wi in keys {
            if wi < from || wi >= end {
                continue;
            }
            let o = self.open.shift_remove(&wi).unwrap();
            if slot_at.contains(&wi) {
                let e = self.event(&o, CheckerState::Resolved);
                out.push(e);
            } else {
                let moved = o.issue.word + delta;
                // The in-order word was already accused (the real skip). Close the copy's duplicate instead of reopening it.
                if self.decided.contains(&moved) {
                    self.decided.insert(o.issue.word);
                    let e = self.event(&o, CheckerState::Resolved);
                    out.push(e);
                } else {
                    let mut issue = o.issue.clone();
                    issue.word = moved;
                    issue.last = o.issue.last + delta;
                    let mut n = o;
                    n.issue = issue;
                    self.open.insert(n.issue.word, n);
                }
            }
        }
        self.release_frozen(out, true, from, end);
        let snapshot: Vec<i64> = self.decided.iter().copied().collect();
        for w in snapshot {
            if w >= from && w < end && !slot_at.contains(&w) {
                self.decided.insert(w + delta);
            }
        }
        let spans: Vec<(i64, i64)> = self.ledger_spans.iter().map(|(a, b)| (*a, *b)).collect();
        for (w, last) in spans {
            if w < from || w >= end {
                continue;
            }
            self.ledger_spans.shift_remove(&w);
            // A whole ayah sits inside the span, so the end slides with the start. A slot was the other copy.
            if !slot_at.contains(&w) {
                self.ledger_spans.insert(w + delta, last + delta);
            }
        }
        let skips = self.confirmed_skips.clone();
        for sk in skips {
            if sk.0 >= from && sk.0 < end && !slot_at.contains(&sk.0) {
                self.confirmed_skips.push((sk.0 + delta, sk.1 + delta));
            }
        }
        if anchor >= from && anchor <= end {
            anchor += delta;
        } else if anchor < from {
            anchor = to;
        }
        self.anchor = Some(anchor);
        if self.furthest >= from && self.furthest < end {
            self.furthest += delta;
        }
        if self.furthest < anchor {
            self.furthest = anchor;
        }
        if let Some(p) = self.passage.as_mut() {
            p.0 += delta;
            p.1 = p.0.max(p.1 + delta);
        }
        self.clear_ledger();
        // The next lock in this same batch is the continuation. Score it against the slid window, not the copy's.
        let ayah = self.ayah_of[anchor as usize] as i64;
        self.lo = self.ws(self.ayah_first[0.max(ayah - 1) as usize] as i64);
        let far = self.ayah_of[anchor.max(self.furthest) as usize] as i64;
        self.hi = self.we(self.ayah_last[((self.ayah_last.len() as i64 - 1).min(far + AHEAD_AYAHS)) as usize] as i64);
    }

    pub(super) fn drop_anchor(&mut self, out: &mut Vec<CheckerEvent>) {
        // A fit that already accepted a skip has its evidence. The lock leaving is the same as the passage ending.
        let keys: Vec<i64> = self.ledger_issues.keys().copied().collect();
        for wi in keys {
            let o = self.open.get(&wi).cloned();
            self.ledger_issues.shift_remove(&wi);
            let Some(o) = o else { continue };
            self.open.shift_remove(&wi);
            self.decided.insert(wi);
            let final_state = if self.sure_of(&o) { CheckerState::Confirmed } else { CheckerState::Uncertain };
            if o.issue.cls == ErrClass::SkippedPassage && final_state == CheckerState::Confirmed {
                self.confirmed_skips.push((o.issue.word, o.issue.last));
            }
            let e = self.event(&o, final_state);
            out.push(e);
        }
        self.seal_all(out);
        self.anchor = None;
        self.furthest = -1;
        let n = self.obs.len() as i64;
        self.obs = js_slice(&self.obs, -AFTER_DROP, n).to_vec();
        // Ayahs already read stay read, so the next lock can still close a gap this jump opened.
    }

    pub(super) fn clear_ledger(&mut self) {
        self.read_ayah.clear();
        self.locked_ayah.clear();
        self.settled = -1;
        self.lock_surah = -1;
        self.pending_gap = None;
        self.ledger_issues.clear();
    }

    pub(super) fn grow_span(map: &mut indexmap::IndexMap<i64, AyahSpan>, ayah: i64, word: i64, frame_from: i64, frame_to: i64) {
        match map.get_mut(&ayah) {
            None => {
                map.insert(ayah, AyahSpan { word_from: word, word_to: word, frame_from, frame_to });
            }
            Some(h) => {
                h.word_from = h.word_from.min(word);
                h.word_to = h.word_to.max(word);
                h.frame_from = h.frame_from.min(frame_from);
                h.frame_to = h.frame_to.max(frame_to);
            }
        }
    }
}
