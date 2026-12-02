//! checker.ts:1785-2230 — the rest of `judge`: lexical candidates, ayah-start and waqf additions, formula slots, madd
//! drops and the closing-slot manner test. (The seam-insertion path needs auxiliary listener certificates that a
//! session never produces here, so `inspectSeams` is always false and that block is omitted.)

use super::part3::{JudgeCx, Judged};
use super::types::*;
use super::Checker;
use crate::events::ErrClass;
use crate::fuzzy::{align_substring, collapse_held, AlignOptions, UNIT};
use crate::noisy_channel::span_log_p;
use crate::parallel_phrases::min_gap_frames;
use crate::reference::Ph;
use std::collections::HashSet;

struct SuffixBest {
    form: Ph,
    cost: f64,
    matches: Vec<(i64, i64)>,
}

impl<'a> Checker<'a> {
    pub(super) fn complete(&self, v: &Visit) -> bool {
        v.covered == self.length(v.word) as f64
            && v.obs_from >= 0
            && v.step_from.is_some()
            && v.step_to.is_some()
            && self.lexical.matches(v.word as usize, &self.heard_of(v))
    }

    fn phrase_span(&self, s: &[char]) -> bool {
        self.phrases.iter().any(|p| {
            if (p.len() as i64 - s.len() as i64).abs() > (p.len() as f64 * 0.6).ceil() as i64 + 4 {
                return false;
            }
            let Some(hit) = align_substring(s, 0, s.len(), p, &|_| true, &AlignOptions::default()) else { return false };
            hit.start == 0 && hit.end as i64 >= s.len() as i64 - 1 && hit.cost / UNIT / p.len() as f64 <= PHRASE_MAX_COST
        })
    }

    fn argmax(&mut self, frame: i64) -> usize {
        let row = self.frames.as_mut().unwrap().row(frame);
        let mut best = 0;
        for i in 1..row.len() {
            if row[i] > row[best] {
                best = i;
            }
        }
        best
    }

    /// The silence after `prev`, starting once that token's class is no longer the argmax.
    pub(super) fn run_end_pause(&mut self, prev: i64) -> bool {
        if self.frame_ms <= 0.0 || prev < 0 || prev + 1 >= self.obs.len() as i64 {
            return false;
        }
        let mut a = self.obs[prev as usize].end + 1;
        let b = self.obs[prev as usize + 1].start;
        let in_range = self.frames.as_ref().is_some_and(|f| f.start_frame() >= 0 && a >= f.start_frame() && b <= f.end_frame());
        if in_range {
            if let Some(&id) = self.token_id.get(&self.obs[prev as usize].p) {
                while a < b && self.argmax(a) == id {
                    a += 1;
                }
            }
        }
        b - a >= min_gap_frames(self.frame_ms) && self.blank_owned(a, b)
    }

    fn formed(s: &[char]) -> Ph {
        collapse_held(s)
    }

    fn pausal_visit(&self, v: &Visit) -> bool {
        let Some(iso) = self.index.isolated_word_forms.get(v.word as usize).filter(|p| !p.is_empty()) else { return false };
        if v.obs_from < 0 || v.obs_to <= v.obs_from || v.step_from.is_none() || v.step_to.is_none() {
            return false;
        }
        let h = self.heard_of(v);
        Self::formed(&h) == Self::formed(iso) || Self::formed(&Self::strip_edge(&h)) == Self::formed(&Self::strip_edge(iso))
    }

    fn residue_clear(&mut self, at: i64) -> bool {
        let (a, b) = (self.obs[at as usize].start, self.obs[at as usize].end + 1);
        match &self.frames {
            Some(f) if f.start_frame() >= 0 && a >= f.start_frame() && b <= f.end_frame() => {}
            _ => return true,
        }
        for f in a..b {
            let id = self.argmax(f);
            if id != 0 {
                if let Some(&c) = self.index.tokens.get(id - 1) {
                    if is_consonant(c) || c == 'ڇ' || c == 'ں' || c == '۾' {
                        return false;
                    }
                }
            }
        }
        true
    }

    /// Obs index where the stem (and its proclitic vowel, if heard) begins. None when the visit is not this word
    /// minus its proclitic.
    fn proclitic_cut(&mut self, v: &Visit) -> Option<i64> {
        if !self.marks.proclitic_onset(v.word) || v.obs_from < 0 || v.obs_to <= v.obs_from || v.step_from.is_none() || v.step_to.is_none() {
            return None;
        }
        let vowel = |c: char| matches!(c, 'َ' | 'ُ' | 'ِ' | 'ا' | 'ۦ' | 'ۥ' | '۪');
        let heard_raw = self.heard_of(v);
        let mut tails: Vec<Ph> = Vec::new();
        let iso = self.index.isolated_word_forms.get(v.word as usize).cloned().unwrap_or_default();
        for full in [self.words_ph(v.word, v.word), iso] {
            if !full.is_empty() && "وفبكل".contains(full[0]) && Self::formed(&heard_raw) != Self::formed(&full) {
                tails.push(full[1..].to_vec());
            }
        }
        for tail in tails {
            let stem: Ph = if tail.first().is_some_and(|&c| vowel(c)) { tail[1..].to_vec() } else { tail.clone() };
            let (want_tail, want_stem) = (Self::formed(&tail), Self::formed(&stem));
            if want_stem.is_empty() {
                continue;
            }
            for i in 0..heard_raw.len() {
                let suf = Self::formed(&heard_raw[i..]);
                if suf != want_tail && suf != want_stem {
                    continue;
                }
                let keeps_vowel = suf == want_tail && tail.first().is_some_and(|&c| vowel(c));
                if keeps_vowel && !self.residue_clear(v.obs_from + i as i64) {
                    return None;
                }
                return Some(v.obs_from + i as i64);
            }
        }
        None
    }

    fn best_pair<'v>(&self, lefts: &[&'v Visit], rights: &[&'v Visit]) -> Option<(&'v Visit, &'v Visit)> {
        let mut best: Option<(&Visit, &Visit)> = None;
        for &right in rights {
            for &left in lefts {
                if left.obs_to > right.obs_from {
                    continue;
                }
                if let (Some(lt), Some(rf)) = (left.step_to, right.step_from) {
                    if rf < lt {
                        continue;
                    }
                }
                if best.map_or(true, |b| right.obs_from < b.1.obs_from || (right.obs_from == b.1.obs_from && left.obs_to > b.0.obs_to)) {
                    best = Some((left, right));
                }
            }
        }
        best
    }

    /// Candidates, ayah-start and waqf additions, formula slots, madd drops, closing-slot manner. Ends `judge`.
    pub(super) fn judge_candidates(&mut self, cx: &mut JudgeCx, steps: &mut Vec<Step>, reached: i64) -> Option<Judged> {
        let first = cx.first;
        let visits = cx.visits.clone();
        let nv = visits.len();
        let mut candidates: Vec<Issue> = Vec::new();
        let _ = nv;
        let intact: Vec<usize> = (0..visits.len()).filter(|&i| self.counts(&visits[i]) && !self.wrong(&visits[i], visits[i].word) && self.complete(&visits[i])).collect();
        for i in 1..intact.len() {
            let (left, right) = (&visits[intact[i - 1]], &visits[intact[i]]);
            let wi = self.next_word(left.word);
            if wi < first || self.next_word(wi) != right.word || left.obs_to >= right.obs_from || cx.issues.contains_key(&wi) {
                continue;
            }
            // Equal sounds straddling a boundary admit another split, especially madd and ghunna.
            if [left.obs_to, right.obs_from].iter().any(|&at| self.obs_p(at - 1) == self.obs_p(at)) {
                continue;
            }
            // A genuinely correct visit elsewhere protects repeats and self-corrections.
            if visits.iter().any(|v| v.word == wi && self.complete(v)) {
                continue;
            }
            if cx.added.iter().any(|a| a.obs_from < right.obs_to && a.obs_to > left.obs_from) {
                continue;
            }
            let path = js_slice(steps, left.step_from.unwrap(), right.step_to.unwrap());
            if path.iter().any(|s| match *s {
                Step::Jump | Step::Lead { .. } => true,
                Step::Diag { r, .. } | Step::Del { r } => {
                    let w = self.index.word_at(r as usize) as i64;
                    w < left.word || w > right.word
                }
                _ => false,
            }) {
                continue;
            }
            let represented: Vec<i64> = path
                .iter()
                .filter_map(|s| match *s {
                    Step::Diag { obs, .. } | Step::Ins { obs, .. } | Step::Lead { obs } => Some(obs),
                    _ => None,
                })
                .collect();
            if represented.len() as i64 != right.obs_to - left.obs_from || represented.iter().enumerate().any(|(j, &oi)| oi != left.obs_from + j as i64) {
                continue;
            }
            if js_slice(&self.obs, left.obs_from, right.obs_to).iter().any(|p| p.junk) {
                continue;
            }
            let observed: Ph = js_slice(&self.obs, left.obs_to, right.obs_from).iter().map(|p| p.p).collect();
            let hl = self.heard_of(left);
            let hr = self.heard_of(right);
            let before = if self.ayah_of[left.word as usize] == self.ayah_of[wi as usize] { Some(hl.as_slice()) } else { None };
            let after = if self.ayah_of[right.word as usize] == self.ayah_of[wi as usize] { Some(hr.as_slice()) } else { None };
            if self.lexical.alternative(wi as usize, &observed, before, after, true) {
                let mut c = Issue::new(ErrClass::WrongWord, wi, wi, left.obs_to, right.obs_from);
                c.observed = Some(observed);
                c.support_range = Some((left.obs_from, right.obs_to));
                candidates.push(c);
            }
        }
        // A pronoun or dual ending rides in the tail, where a pause or a held vowel is cheap and no consonant was
        // substituted. The insertion gap before the next visited word supplies the complete heard form.
        let settled: Vec<usize> = (0..visits.len())
            .filter(|&i| {
                let v = &visits[i];
                self.counts(v) && !self.wrong(v, v.word) && v.word >= first && v.obs_from >= 0 && v.step_from.is_some() && v.step_to.is_some()
            })
            .collect();
        let settled_matches = |this: &Self, li: usize| settled.iter().any(|&vi| vi != li && visits[vi].word == visits[li].word && this.lexical.matches(visits[vi].word as usize, &this.heard_of(&visits[vi])));
        for k in 0..settled.len().saturating_sub(1) {
            let (li, ri) = (settled[k], settled[k + 1]);
            let (left, right) = (&visits[li], &visits[ri]);
            if self.next_word(left.word) != right.word || left.obs_to > right.obs_from || right.step_from.unwrap() < left.step_to.unwrap() {
                continue;
            }
            if cx.issues.contains_key(&left.word) {
                continue;
            }
            // Another visit that is this word keeps a repeat or a self-correction.
            if settled_matches(self, li) {
                continue;
            }
            let between = js_slice(steps, left.step_to.unwrap(), right.step_from.unwrap());
            if between.iter().any(|s| !matches!(s, Step::Ins { .. })) {
                continue;
            }
            let gap: Vec<i64> = between.iter().filter_map(|s| if let Step::Ins { obs, .. } = s { Some(*obs) } else { None }).collect();
            if gap.len() as i64 != right.obs_from - left.obs_to || gap.iter().enumerate().any(|(j, &oi)| oi != left.obs_to + j as i64) {
                continue;
            }
            if js_slice(&self.obs, left.obs_from, right.obs_from).iter().any(|p| p.junk) {
                continue;
            }
            if cx.added.iter().any(|a| a.obs_from < right.obs_from && a.obs_to > left.obs_from) {
                continue;
            }
            let observed: Ph = js_slice(&self.obs, left.obs_from, right.obs_from).iter().map(|p| p.p).collect();
            let ending = self.lexical.ending(left.word as usize, &observed);
            // An observed suffix has decoded consonant frames whose confidence and posteriors can corroborate it.
            if ending != Some(true) {
                continue;
            }
            let mut c = Issue::new(ErrClass::WrongWord, left.word, left.word, left.obs_from, right.obs_from);
            c.observed = Some(observed);
            c.word_local = true;
            candidates.push(c);
        }
        // The other direction: the ending consonant was not said.
        for k in 0..settled.len().saturating_sub(1) {
            let (li, ri) = (settled[k], settled[k + 1]);
            let (left, right) = (&visits[li], &visits[ri]);
            if self.next_word(left.word) != right.word || left.obs_to > right.obs_from || right.step_from.unwrap() < left.step_to.unwrap() {
                continue;
            }
            if cx.issues.contains_key(&left.word) || candidates.iter().any(|c| c.word == left.word) {
                continue;
            }
            if settled_matches(self, li) {
                continue;
            }
            let alts = self.lexical.dropped_suffixes(left.word as usize);
            if alts.is_empty() {
                continue;
            }
            let (from, to) = (left.obs_from, right.obs_to);
            if to <= from || js_slice(&self.obs, from, to).iter().any(|p| p.junk) {
                continue;
            }
            if visits.iter().enumerate().any(|(vi, v)| vi != li && vi != ri && v.obs_from < to && v.obs_to > from) {
                continue;
            }
            if cx.added.iter().any(|a| a.obs_from < to && a.obs_to > from) {
                continue;
            }
            let next = self.words_ph(right.word, right.word);
            let written = self.fit_span(&[self.words_ph(left.word, left.word), next.clone()].concat(), from, to);
            let Some(written) = written else { continue };
            let mut best: Option<SuffixBest> = None;
            for form in &alts {
                if let Some((cost, matches)) = self.fit_span(&[form.clone(), next.clone()].concat(), from, to) {
                    if best.as_ref().map_or(true, |b| cost < b.cost) {
                        best = Some(SuffixBest { form: form.clone(), cost, matches });
                    }
                }
            }
            // The same margin as an added ending: the shorter pair beats the written pair by a consonant.
            let Some(best) = best else { continue };
            if written.0 - best.cost < UNIT {
                continue;
            }
            if !self.suffix_unspoken(best.form.len(), &best.matches) {
                continue;
            }
            let mut c = Issue::new(ErrClass::WrongWord, left.word, left.word, from, if right.obs_from > from { right.obs_from } else { left.obs_to });
            c.observed = Some(best.form.clone());
            c.support_range = Some((from, to));
            c.pair = Some([best.form, next].concat());
            candidates.push(c);
        }
        // No visit of the next word: its phones were matched as the ending.
        for &li in &settled {
            let left = &visits[li];
            if left.covered != self.length(left.word) as f64 {
                continue;
            }
            if cx.issues.contains_key(&left.word) || candidates.iter().any(|c| c.word == left.word) {
                continue;
            }
            if settled_matches(self, li) {
                continue;
            }
            let partner = self.next_word(left.word);
            if partner >= self.n_words() || settled.iter().any(|&vi| visits[vi].word == partner) {
                continue;
            }
            let alts = self.lexical.dropped_suffixes(left.word as usize);
            if alts.is_empty() {
                continue;
            }
            let later = settled.iter().map(|&vi| &visits[vi]).find(|v| v.obs_from >= left.obs_to && v.word > left.word);
            let (from, to) = (left.obs_from, later.map_or(left.obs_to, |l| l.obs_from));
            if to <= from || js_slice(&self.obs, from, to).iter().any(|p| p.junk) {
                continue;
            }
            if visits.iter().enumerate().any(|(vi, v)| vi != li && v.word != partner && v.obs_from < to && v.obs_to > from && self.counts(v)) {
                continue;
            }
            if cx.added.iter().any(|a| a.obs_from < to && a.obs_to > from) {
                continue;
            }
            let next = self.words_ph(partner, partner);
            if next.is_empty() {
                continue;
            }
            let written = self.fit_span(&[self.words_ph(left.word, left.word), next.clone()].concat(), from, to);
            let Some(written) = written else { continue };
            let mut best: Option<SuffixBest> = None;
            for form in &alts {
                if let Some((cost, matches)) = self.fit_span(&[form.clone(), next.clone()].concat(), from, to) {
                    if best.as_ref().map_or(true, |b| cost < b.cost) {
                        best = Some(SuffixBest { form: form.clone(), cost, matches });
                    }
                }
            }
            let Some(best) = best else { continue };
            if written.0 - best.cost < UNIT {
                continue;
            }
            let seq: Ph = [best.form.clone(), next.clone()].concat();
            let (mut need, mut got) = (0, 0);
            for k in 0..next.len() {
                if is_consonant(next[k]) {
                    need += 1;
                    let at = best.form.len() + k;
                    if best.matches.iter().any(|m| m.0 == at as i64 && self.obs[m.1 as usize].p == seq[at]) {
                        got += 1;
                    }
                }
            }
            if need == 0 || got < need {
                continue;
            }
            if !self.suffix_unspoken(best.form.len(), &best.matches) {
                continue;
            }
            let mut onset_obs = to;
            for m in &best.matches {
                if m.0 >= best.form.len() as i64 {
                    onset_obs = onset_obs.min(m.1);
                }
            }
            let mut c = Issue::new(ErrClass::WrongWord, left.word, left.word, from, if onset_obs > from { onset_obs } else { left.obs_to });
            c.observed = Some(best.form.clone());
            c.support_range = Some((from, to));
            c.pair = Some(seq);
            c.pair_onset = true;
            candidates.push(c);
        }
        // An added word at an ayah start sits in the greedy phones before word 1, after both seam words already have a
        // complete in-order visit. Pauses and waqf tails are not part of that word.
        let mut seen_words: Vec<i64> = Vec::new();
        for v in &visits {
            if !seen_words.contains(&v.word) {
                seen_words.push(v.word);
            }
        }
        for &w1 in &seen_words {
            if w1 < first || self.we(w1) == self.ws(w1) || self.ayah_first[self.ayah_of[w1 as usize]] as i64 != w1 {
                continue;
            }
            let prev = self.prev_word(w1);
            if prev < 0 || self.ayah_of[prev as usize] == self.ayah_of[w1 as usize] {
                continue;
            }
            let lefts: Vec<&Visit> = visits.iter().filter(|v| v.word == prev && self.complete(v)).collect();
            let rights: Vec<&Visit> = visits.iter().filter(|v| v.word == w1 && self.complete(v)).collect();
            let Some((bl, br)) = self.best_pair(&lefts, &rights) else { continue };
            if br.obs_from <= bl.obs_to {
                continue;
            }
            let raw: Ph = js_slice(&self.obs, bl.obs_to, br.obs_from).iter().filter(|p| !p.junk).map(|p| p.p).collect();
            let said = Self::strip_edge(&raw);
            if said.is_empty() || self.phrase_span(&said) {
                continue;
            }
            if self.lexical.surplus_word(w1 as usize, &said).is_none() {
                continue;
            }
            if cx.issues.get(&w1).is_some_and(|e| e.cls != ErrClass::AddedWord) {
                continue;
            }
            let mut i = Issue::new(ErrClass::AddedWord, w1, w1, bl.obs_to, br.obs_from);
            i.observed = Some(said);
            i.lexicon = true;
            cx.issues.insert(w1, i);
        }
        // A mushaf waqf sign inside an ayah, where the reciter actually stops.
        for &right_word in &seen_words {
            if right_word < first || self.we(right_word) == self.ws(right_word) || self.ayah_first[self.ayah_of[right_word as usize]] as i64 == right_word {
                continue;
            }
            let prev = self.prev_word(right_word);
            if prev < 0 || self.ayah_of[prev as usize] != self.ayah_of[right_word as usize] || !self.marks.waqf_marked(prev) {
                continue;
            }
            let lefts: Vec<&Visit> = visits.iter().filter(|v| v.word == prev && (self.complete(v) || self.pausal_visit(v))).collect();
            let mut rights: Vec<&Visit> = Vec::new();
            for v in visits.iter().filter(|v| v.word == right_word) {
                if self.complete(v) || self.proclitic_cut(v).is_some() {
                    rights.push(v);
                }
            }
            let Some((bl, br)) = self.best_pair(&lefts, &rights) else { continue };
            // A waqf-tail phone can sit just outside the pausal visit. The silence is after that phone.
            let cut = if self.complete(br) { br.obs_from } else { self.proclitic_cut(br).unwrap() };
            let mut pause_at = bl.obs_to - 1;
            while pause_at + 1 < cut && matches!(self.obs[(pause_at + 1) as usize].p, 'ۦ' | 'ۥ' | 'ں' | '۾' | 'ڇ' | 'ؙ' | 'ۜ') {
                pause_at += 1;
            }
            if cut <= bl.obs_to || !self.run_end_pause(pause_at) {
                continue;
            }
            let raw: Ph = js_slice(&self.obs, bl.obs_to, cut).iter().filter(|p| !p.junk).map(|p| p.p).collect();
            let said = Self::strip_edge(&raw);
            if said.is_empty() || self.phrase_span(&said) {
                continue;
            }
            if self.lexical.surplus_word(right_word as usize, &said).is_none() {
                continue;
            }
            if cx.issues.get(&right_word).is_some_and(|e| e.cls != ErrClass::AddedWord) {
                continue;
            }
            let mut i = Issue::new(ErrClass::AddedWord, right_word, right_word, bl.obs_to, cut);
            i.observed = Some(said);
            i.lexicon = true;
            cx.issues.insert(right_word, i);
        }
        // (Seam excision omitted: it needs auxiliary listener certificates, see the file header.)
        let mut edits = std::mem::take(&mut cx.step_edits);
        edits.sort_by(|a, b| b.lo.cmp(&a.lo));
        for e in edits {
            steps.splice(e.lo..e.hi, e.path);
        }
        // The identical two-word lead plus a locked ayah end closes this choice.
        if self.rank_omission && self.tracker_locked {
            for k in 0..visits.len() {
                let slot = &visits[k];
                let wi = slot.word;
                let Some(fillers) = self.formulas.get(&(wi as usize)).cloned() else { continue };
                if slot.obs_from < 0 || slot.obs_to <= slot.obs_from || slot.step_from.is_none() {
                    continue;
                }
                if wi < first || self.decided.contains(&wi) {
                    continue;
                }
                if self.cursor != wi && self.locked_ayah.get(&(self.ayah_of[wi as usize] as i64)).map_or(-1, |a| a.word_to) < wi {
                    continue;
                }
                let left = visits.iter().find(|v| v.word == wi - 1 && v.obs_to <= slot.obs_from && self.counts(v) && !self.wrong(v, v.word));
                let lead = left.and_then(|l| visits.iter().find(|v| v.word == wi - 2 && v.obs_to <= l.obs_from && self.counts(v) && !self.wrong(v, v.word)));
                if left.is_none() || lead.is_none() {
                    continue;
                }
                let from = slot.obs_from;
                let next = visits.iter().find(|v| v.obs_from >= slot.obs_to && v.word > wi);
                let limit = next.map_or(self.obs.len() as i64, |n| n.obs_from);
                let mut to = slot.obs_to;
                while to < limit && !self.labelled_pause(to - 1) {
                    to += 1;
                }
                if !self.labelled_pause(to - 1) {
                    continue;
                }
                if js_slice(&self.obs, from, to).iter().any(|p| p.junk) {
                    continue;
                }
                let path: Vec<&Step> = js_slice(steps, slot.step_from.unwrap(), steps.len() as i64)
                    .iter()
                    .filter(|s| match **s {
                        Step::Diag { obs, .. } | Step::Ins { obs, .. } | Step::Lead { obs } => obs >= from && obs < to,
                        _ => false,
                    })
                    .collect();
                if path.len() as i64 != to - from
                    || path.iter().any(|s| match **s {
                        Step::Diag { r, .. } => self.index.word_at(r as usize) as i64 != wi,
                        Step::Ins { at, .. } => self.index.word_at(at as usize) as i64 != wi,
                        _ => true,
                    })
                {
                    continue;
                }
                let raw: Ph = js_slice(&self.obs, from, to).iter().map(|p| p.p).collect();
                let said = Self::strip_edge(&raw);
                let phones = |s: &[char]| collapse_held(&Self::strip_edge(s));
                if said.is_empty() {
                    continue;
                }
                let written = self.words_ph(wi, wi);
                let mut best = span_log_p(&phones(&said), &phones(&written), &self.omission_channel);
                let mut alternative = false;
                for filler in &fillers {
                    let score = span_log_p(&phones(&said), &phones(filler), &self.omission_channel);
                    if score > best {
                        best = score;
                        alternative = true;
                    }
                }
                if !alternative {
                    continue;
                }
                let mut c = Issue::new(ErrClass::WrongWord, wi, wi, from, to);
                c.observed = Some(said);
                candidates.push(c);
            }
        }
        // A twin that only drops the madd before a hamza. Waqf still removes that vowel, so a labelled pause stays
        // quiet. Everywhere else the span has to be shorter than this reciter's own matched madd munfasil.
        let (flags, _) = self.madd_now(steps);
        for m in flags {
            if cx.issues.contains_key(&m.word) || self.decided.contains(&m.word) {
                continue;
            }
            let alt = self.madd.drops.get(&(m.word as usize)).unwrap().alt.clone();
            let visit = visits.iter().find(|v| v.word == m.word && v.obs_from >= 0 && v.obs_from <= m.cons_obs && v.obs_to > m.cons_obs);
            let mut i = Issue::new(ErrClass::WrongWord, m.word, m.word, visit.map_or(m.cons_obs, |v| v.obs_from), m.hamza_obs);
            i.observed = Some(alt);
            i.madd = true;
            cx.issues.insert(m.word, i);
            cx.right.remove(&m.word);
        }
        let snapshot: Vec<(i64, Issue)> = cx.issues.iter().map(|(a, b)| (*a, b.clone())).collect();
        for (wi, issue) in snapshot {
            if issue.phrase.is_some() || issue.word != wi {
                continue;
            }
            if issue.cls != ErrClass::WrongWord && issue.cls != ErrClass::OmittedWord {
                continue;
            }
            let Some((sf, st)) = self.closing_slot(&visits, wi, issue.obs_from) else { continue };
            let phones: Ph = js_slice(&self.obs, sf, st).iter().filter(|p| !p.junk && !is_pause_token(p.p)).map(|p| p.p).collect();
            // mannerContradicts
            let heard = Self::last_manner(&phones);
            let written = self.pausal_manner(wi);
            if !(heard.is_some() && written.is_some() && heard != written) {
                continue;
            }
            if issue.cls == ErrClass::WrongWord && issue.last == wi {
                cx.issues.get_mut(&wi).unwrap().manner = true;
                continue;
            }
            // An omission already raised on this word. Speech in the slot that contradicts the pausal final becomes
            // that same accusation as a wrong word.
            if issue.cls != ErrClass::OmittedWord || issue.word != wi {
                continue;
            }
            let consonant = phones.iter().any(|&p| is_consonant(p) || manner(p) == Some(Manner::Nasal));
            if phones.len() < 2 || !consonant {
                continue;
            }
            let mut i = Issue::new(ErrClass::WrongWord, wi, wi, sf, st);
            i.observed = Some(phones);
            i.string_path = true;
            i.manner = true;
            cx.issues.insert(wi, i);
        }
        let bound: HashSet<i64> = cx.last.keys().copied().collect();
        let counted: Vec<Visit> = visits.iter().filter(|v| self.counts(v)).cloned().collect();
        Some(Judged {
            issues: std::mem::take(&mut cx.issues),
            lexical: candidates,
            head: cx.head,
            furthest: reached,
            steps: std::mem::take(steps),
            right: std::mem::take(&mut cx.right),
            bound,
            visits: counted,
        })
    }

    /// Phones from the previous word's last in-order visit up to the first labelled pause.
    fn closing_slot(&mut self, visits: &[Visit], wi: i64, fallback_from: i64) -> Option<(i64, i64)> {
        if self.ayah_last[self.ayah_of[wi as usize]] as i64 != wi {
            return None;
        }
        let ayah = self.ayah_of[wi as usize];
        let prev = self.prev_word(wi);
        let mut anchored = -1i64;
        for v in visits {
            if v.word != prev || v.obs_from < 0 || v.obs_to <= anchored {
                continue;
            }
            // A repeat after a later word is not the in-order visit.
            if visits.iter().any(|u| u.obs_from >= 0 && u.word > prev && u.obs_to > 0 && u.obs_to <= v.obs_from) {
                continue;
            }
            anchored = v.obs_to;
        }
        let start = if anchored >= 0 { anchored } else { fallback_from };
        if start < 0 || start > self.obs.len() as i64 {
            return None;
        }
        let mut limit = self.obs.len() as i64;
        for v in visits {
            if v.obs_from < start || self.ayah_of[v.word as usize] == ayah {
                continue;
            }
            if v.obs_from < limit {
                limit = v.obs_from;
            }
        }
        if limit <= start {
            return None;
        }
        let mut to = -1;
        let mut i = start;
        while i < limit {
            if is_pause_token(self.obs[i as usize].p) {
                to = i;
                break;
            }
            if i + 1 < self.obs.len() as i64 && self.run_end_pause(i) {
                to = i + 1;
                break;
            }
            i += 1;
        }
        if to > start { Some((start, to)) } else { None }
    }
}
