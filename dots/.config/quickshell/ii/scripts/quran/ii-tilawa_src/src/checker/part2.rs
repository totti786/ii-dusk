//! checker.ts:956-1375 — ayah ledger, window, alignment, phrase marking, charges, scoring helpers.

use super::types::*;
use super::Checker;
use crate::checker_support::absence_margin;
use crate::events::{CheckerEvent, CheckerState, ErrClass};
use crate::fuzzy::{align_substring, deletion_cost, insertion_cost, sub_cost, AlignOptions, UNIT};
use crate::parallel_phrases::PHRASE_SWITCH;
use crate::reference::Ph;
use crate::slots::letter_skeleton;
use indexmap::IndexMap;

impl<'a> Checker<'a> {
    pub(super) fn obs_p(&self, i: i64) -> Option<char> {
        if i < 0 { None } else { self.obs.get(i as usize).map(|o| o.p) }
    }

    /// Letter identity of an ayah. A refrain copy occurs among its neighbours; a skipped unique ayah does not.
    pub(super) fn ayah_text(&self, ayah: i64) -> Ph {
        let mut s: Ph = vec![];
        let (a, b) = (self.ayah_first[ayah as usize], self.ayah_last[ayah as usize]);
        for i in a..=b {
            s.extend(letter_skeleton(self.index.word_text.get(i).map(|t| t.as_str()).unwrap_or("")).chars());
            s.push('\0');
        }
        if !s.is_empty() { s } else { self.words_ph(a as i64, b as i64) }
    }

    pub(super) fn word_phones(&self, from: i64, to: i64) -> Vec<Ph> {
        (from..=to).map(|i| self.words_ph(i, i)).collect()
    }

    pub(super) fn span_frames(&self, ayah: i64) -> Option<AyahSpan> {
        self.read_ayah.get(&ayah).or_else(|| self.locked_ayah.get(&ayah)).cloned()
    }

    /// Frames still needed for an open gap: the left neighbour's speech, until the skip-versus-read sum runs.
    pub(super) fn ledger_floor(&self) -> Option<i64> {
        let gap = self.pending_gap?;
        self.frames.as_ref()?;
        self.span_frames(gap.0).map(|s| s.frame_from)
    }

    /// The tracker locked on `right` having come from `left`. Score once the right ayah is in, or the passage moves on.
    pub(super) fn close_gap(&mut self, out: &mut Vec<CheckerEvent>, issues: &mut IndexMap<i64, Issue>, left: i64, right: i64, force: bool) {
        let (fs, fe) = match &self.frames {
            Some(f) if f.start_frame() >= 0 => (f.start_frame(), f.end_frame()),
            _ => return,
        };
        let surah = |this: &Self, a: i64| this.index.words[this.ayah_first[a as usize]].surah;
        if surah(self, left) != surah(self, right) {
            return;
        }
        let right_lock = self.locked_ayah.get(&right).cloned();
        let right_read = self.read_ayah.get(&right).cloned();
        let word_to = right_lock.as_ref().map_or(-1, |a| a.word_to).max(right_read.as_ref().map_or(-1, |a| a.word_to));
        if !force && word_to < self.ayah_last[right as usize] as i64 && self.settled <= right {
            return;
        }
        if self.pending_gap == Some((left, right)) {
            self.pending_gap = None;
        }
        let left_span = self.span_frames(left);
        let right_to = right_lock.as_ref().map_or(0, |a| a.frame_to).max(right_read.as_ref().map_or(0, |a| a.frame_to));
        let Some(left_span) = left_span else { return };
        if word_to < self.ayah_first[right as usize] as i64 || right_to <= left_span.frame_from {
            return;
        }
        if left_span.frame_from < fs || right_to > fe {
            return;
        }
        let left_to = left_span.word_to.max(self.locked_ayah.get(&left).map_or(-1, |a| a.word_to));
        let left_words = self.word_phones((self.ayah_first[left as usize] as i64).max(left_span.word_from), (self.ayah_last[left as usize] as i64).min(left_to));
        let right_words = self.word_phones(self.ayah_first[right as usize] as i64, (self.ayah_last[right as usize] as i64).min(word_to));
        let mut at = 0i64;
        let boundary = right_lock.as_ref().map(|a| a.frame_from).or(right_read.as_ref().map(|a| a.frame_from)).unwrap_or(right_to);
        for i in 0..self.obs.len() {
            if self.obs[i].start < boundary {
                at = i as i64;
            }
        }
        for a in left + 1..right {
            if self.ayah_finished(a) || self.ledger_done.contains(&a) {
                continue;
            }
            if self.ayah_text(a) == self.ayah_text(left) || self.ayah_text(a) == self.ayah_text(right) {
                continue;
            }
            let n = self.index.words[self.ayah_first[a as usize]..=self.ayah_last[a as usize]].iter().filter(|w| w.end > w.start).count();
            if n < 3 {
                continue;
            }
            let ayahs = vec![left_words.clone(), self.word_phones(self.ayah_first[a as usize] as i64, self.ayah_last[a as usize] as i64), right_words.clone()];
            let tok = &self.token_id;
            let id_of = |p: char| tok.get(&p).copied().unwrap_or(0);
            let margin = absence_margin(self.frames.as_mut().unwrap(), &id_of, &ayahs, 1, left_span.frame_from, right_to);
            self.ledger_done.insert(a);
            let Some(margin) = margin else { continue };
            if margin < PHRASE_SWITCH {
                continue;
            }
            let wi = self.ayah_first[a as usize] as i64;
            if self.decided.contains(&wi) || self.held_slot(wi) || self.overlaps_confirmed_skip(wi, self.ayah_last[a as usize] as i64) {
                continue;
            }
            let open_issue = self.open.get(&wi).cloned();
            if let Some(oi) = &open_issue {
                if oi.issue.cls != ErrClass::WrongWord && oi.issue.cls != ErrClass::OmittedWord {
                    // The seam already keyed this ayah. Remember the ayah so a later seam on the same run can be dropped.
                    if oi.issue.cls == ErrClass::SkippedPassage {
                        self.ledger_spans.insert(wi, self.ayah_last[a as usize] as i64);
                    }
                    continue;
                }
            }
            if let Some(ex) = issues.get(&wi) {
                if ex.cls != ErrClass::WrongWord && ex.cls != ErrClass::OmittedWord {
                    if ex.cls == ErrClass::SkippedPassage {
                        self.ledger_spans.insert(wi, self.ayah_last[a as usize] as i64);
                    }
                    continue;
                }
            }
            if let Some(oi) = open_issue {
                self.open.shift_remove(&wi);
                let e = self.event(&oi, CheckerState::Resolved);
                out.push(e);
            }
            let issue = Issue::new(ErrClass::SkippedPassage, wi, self.ayah_last[a as usize] as i64, at, at);
            self.ledger_issues.insert(wi, issue.clone());
            self.ledger_spans.insert(wi, issue.last);
            issues.insert(wi, issue);
        }
    }

    pub(super) fn overlaps_confirmed_skip(&self, word: i64, last: i64) -> bool {
        self.confirmed_skips.iter().any(|s| word <= s.1 && s.0 <= last)
    }

    pub(super) fn keep_ledger(&mut self, issues: &mut IndexMap<i64, Issue>) {
        let snap: Vec<(i64, Issue)> = self.ledger_issues.iter().map(|(a, b)| (*a, b.clone())).collect();
        for (wi, issue) in snap {
            if self.decided.contains(&wi) || self.ayah_finished(self.ayah_of[wi as usize] as i64) {
                self.ledger_issues.shift_remove(&wi);
                // Confirmed skips stay. A finished ayah was read, so the skip did not stand.
                if !self.decided.contains(&wi) {
                    self.ledger_spans.shift_remove(&wi);
                }
                continue;
            }
            // A wrong or omitted word on this ayah start is the skip misfiled. The fit already chose.
            let now = issues.get(&wi);
            if now.map_or(true, |n| n.cls == ErrClass::WrongWord || n.cls == ErrClass::OmittedWord) {
                issues.insert(wi, issue);
            }
        }
    }

    pub(super) fn ayah_finished(&self, ayah: i64) -> bool {
        let last = self.ayah_last[ayah as usize] as i64;
        self.locked_ayah.get(&ayah).map_or(-1, |a| a.word_to) >= last || self.read_ayah.get(&ayah).map_or(-1, |a| a.word_to) >= last
    }

    pub(super) fn note_lock(&mut self) {
        if self.cursor < 0 || self.obs.is_empty() {
            return;
        }
        let ayah = self.ayah_of[self.cursor as usize] as i64;
        let surah = self.index.words[self.ayah_first[ayah as usize]].surah as i64;
        let from = self.obs[(self.chunk_from.min(self.obs.len() as i64 - 1)) as usize].start;
        let to = self.obs.last().unwrap().end;
        Self::grow_span(&mut self.locked_ayah, ayah, self.cursor, from, to + 1);
        if surah != self.lock_surah {
            self.settled = -1;
            self.lock_surah = surah;
            self.pending_gap = None;
        }
        if self.settled < 0 {
            if self.ayah_finished(ayah) {
                self.settled = ayah;
            }
            return;
        }
        if ayah > self.settled + 1
            && self.pending_gap.map(|g| g.1) != Some(ayah)
            && self.index.words[self.ayah_first[self.settled as usize]].surah as i64 == surah
            && ayah - self.settled <= AHEAD_AYAHS + 1
        {
            self.pending_gap = Some((self.settled, ayah));
        }
        if self.ayah_finished(ayah) && ayah > self.settled {
            self.settled = ayah;
        }
    }

    pub(super) fn set_window(&mut self) {
        let anchor = self.anchor.unwrap();
        let a = self.ayah_of[anchor as usize] as i64;
        self.lo = self.ws(self.ayah_first[0.max(a - 1) as usize] as i64);
        let f = self.ayah_of[anchor.max(self.furthest) as usize] as i64;
        self.hi = self.we(self.ayah_last[((self.ayah_last.len() as i64 - 1).min(f + AHEAD_AYAHS)) as usize] as i64);
    }

    fn costs_for(&mut self, p: char) -> usize {
        // Returns the cache slot; callers read `self.row_costs[&p]`.
        if !self.row_costs.contains_key(&p) {
            let n = (self.hi - self.lo) as usize;
            let mut sub = vec![0.0; n];
            let mut ins = vec![0.0; n + 1];
            let lo = self.lo as usize;
            for i in 0..n {
                sub[i] = sub_cost(self.index.phonemes[lo + i], p);
            }
            for i in 0..=n {
                ins[i] = insertion_cost(&self.index.phonemes, lo + i, p, self.hi as usize);
            }
            self.row_costs.insert(p, (sub, ins));
        }
        0
    }

    /// Weighted alignment of the window's phonemes from the anchor, with jump arcs to every word start in the window.
    pub(super) fn align_window(&mut self) -> Vec<Step> {
        const INF: f64 = f64::INFINITY;
        const OP_START: u8 = 0;
        const OP_INS: u8 = 1;
        const OP_DIAG: u8 = 2;
        const OP_DEL: u8 = 3;
        const OP_JUMP: u8 = 4;
        const OP_LEAD: u8 = 5;
        if self.lo != self.cost_lo || self.hi != self.cost_hi {
            self.cost_lo = self.lo;
            self.cost_hi = self.hi;
            self.row_costs.clear();
            self.del_cost = vec![0.0; (self.hi - self.lo) as usize];
            for i in 0..(self.hi - self.lo) {
                let at = self.lo + i;
                // The listener can shorten any doubled sound, including a shadda, without dropping the word.
                let c = self.ref_at(at);
                self.del_cost[i as usize] =
                    if c == self.ref_at(at - 1) || c == self.ref_at(at + 1) { HELD } else { deletion_cost(&self.index.phonemes, at as usize) };
            }
        }
        let anchor = self.anchor.unwrap();
        let a0 = (self.ws(anchor) - self.lo) as usize;
        let n = (self.hi - self.lo) as usize;
        let m = self.obs.len();
        let w = n + 1;
        let mut d = vec![INF; (m + 1) * w];
        let mut op = vec![0u8; (m + 1) * w];
        let mut jump_from = vec![0usize; m + 1];
        let starts: Vec<usize> = (0..=n).filter(|&i| self.word_starts.contains(&(self.lo as usize + i))).collect();
        let jumps = |d: &mut Vec<f64>, op: &mut Vec<u8>, jump_from: &mut Vec<usize>, j: usize| {
            let row = j * w;
            let mut k = 0;
            for i in 1..=n {
                if d[row + i] < d[row + k] {
                    k = i;
                }
            }
            jump_from[j] = k;
            for &s in &starts {
                if d[row + k] + JUMP < d[row + s] {
                    d[row + s] = d[row + k] + JUMP;
                    op[row + s] = OP_JUMP;
                }
            }
        };
        d[a0] = 0.0;
        op[a0] = OP_START;
        for i in a0 + 1..=n {
            d[i] = d[i - 1] + self.del_cost[i - 1];
            op[i] = OP_DEL;
        }
        jumps(&mut d, &mut op, &mut jump_from, 0);
        let lead = self.lead;
        for j in 1..=m {
            let p = self.obs[j - 1].p;
            self.costs_for(p);
            let (sub, ins_cost) = &self.row_costs[&p];
            // A repeated decoded sound can be lengthening even at a word edge, where the reference has no matching run.
            let noise = if j >= 2 && p == self.obs[j - 2].p { HELD } else { UNIT };
            let row = j * w;
            let prev = row - w;
            for i in 0..=n {
                let mut best = INF;
                let mut o = OP_INS;
                if i > 0 {
                    best = d[prev + i - 1] + sub[i - 1];
                    o = OP_DIAG;
                }
                let leading = (j as i64) <= lead && i == a0;
                let ins = d[prev + i]
                    + if self.obs[j - 1].junk {
                        PHRASE
                    } else if leading {
                        LEAD
                    } else {
                        ins_cost[i].min(noise)
                    };
                if ins < best {
                    best = ins;
                    o = if leading { OP_LEAD } else { OP_INS };
                }
                if i > 0 {
                    let del = d[row + i - 1] + self.del_cost[i - 1];
                    if del < best {
                        best = del;
                        o = OP_DEL;
                    }
                }
                d[row + i] = best;
                op[row + i] = o;
            }
            jumps(&mut d, &mut op, &mut jump_from, j);
        }
        let mut i = 0usize;
        for k in 1..=n {
            if d[m * w + k] < d[m * w + i] {
                i = k;
            }
        }
        let lo = self.lo;
        let mut steps: Vec<Step> = Vec::new();
        let mut j = m;
        loop {
            let o = op[j * w + i];
            if o == OP_START {
                break;
            }
            if o == OP_INS {
                j -= 1;
                steps.push(Step::Ins { at: lo + i as i64, obs: j as i64 });
            } else if o == OP_LEAD {
                j -= 1;
                steps.push(Step::Lead { obs: j as i64 });
            } else if o == OP_DIAG {
                i -= 1;
                j -= 1;
                steps.push(Step::Diag { r: lo + i as i64, obs: j as i64 });
            } else if o == OP_DEL {
                i -= 1;
                steps.push(Step::Del { r: lo + i as i64 });
            } else {
                steps.push(Step::Jump);
                i = jump_from[j];
            }
        }
        steps.reverse();
        steps
    }

    /// Mark phrases that end at each phoneme from `from` on: the alignment consumes them for `PHRASE`.
    pub(super) fn mark_phrases(&mut self, from: i64) {
        let n = self.obs.len() as i64;
        let mut end = from + 1;
        while end <= n {
            for pi in 0..self.phrases.len() {
                let p = self.phrases[pi].clone();
                let start = 0.max(end - (p.len() as f64 * 1.6).ceil() as i64 - 4);
                let tail: Ph = js_slice(&self.obs, start, end).iter().map(|x| x.p).collect();
                let Some(a) = align_substring(&tail, 0, tail.len(), &p, &|_| true, &AlignOptions::default()) else { continue };
                if (a.end as i64) < tail.len() as i64 - 1 || a.cost / UNIT / p.len() as f64 > PHRASE_MAX_COST {
                    continue;
                }
                if self.anchor.is_some() {
                    let text = align_substring(&self.index.phonemes, self.lo as usize, self.hi as usize, &tail[a.start..], &|_| true, &AlignOptions::default());
                    if text.is_some_and(|t| t.cost <= a.cost) {
                        continue;
                    }
                }
                for k in start + a.start as i64..end {
                    self.obs[k as usize].junk = true;
                }
            }
            end += 1;
        }
    }

    pub(super) fn charge(v: &mut Visit, cost: f64) {
        v.cost += cost;
        if cost >= UNIT {
            v.hard += 1.0;
        }
    }
    pub(super) fn sub_charge(r: char, p: char) -> f64 {
        if r == p {
            0.0
        } else if is_consonant(r) && is_consonant(p) {
            sub_cost(r, p)
        } else {
            SOFT
        }
    }
    pub(super) fn del_charge(&self, at: i64) -> f64 {
        let c = self.ref_at(at);
        if c == self.ref_at(at - 1) || c == self.ref_at(at + 1) {
            HELD
        } else if is_consonant(c.unwrap()) {
            UNIT
        } else {
            SOFT
        }
    }
    /// Inserting `p` before `ref[at]`, after the heard `prev`.
    pub(super) fn ins_charge(&self, at: i64, p: char, prev: Option<char>) -> f64 {
        if Some(p) == self.ref_at(at - 1) || Some(p) == self.ref_at(at) || Some(p) == prev {
            HELD
        } else if is_consonant(p) {
            UNIT
        } else {
            SOFT
        }
    }

    /// Min-charge alignment of `obs[from, to)` onto word `wi`. The path is that alignment.
    pub(super) fn charge_align(&self, wi: i64, from: i64, to: i64) -> Vec<Step> {
        const OP_INS: u8 = 1;
        const OP_DIAG: u8 = 2;
        const OP_DEL: u8 = 3;
        let start = self.ws(wi);
        let n = (self.we(wi) - start) as usize;
        let m = 0.max(to - from) as usize;
        let w = m + 1;
        let mut cost = vec![0.0f64; (n + 1) * w];
        let mut back = vec![0usize; (n + 1) * w];
        let mut kind = vec![0u8; (n + 1) * w];
        for j in 1..=m {
            cost[j] = cost[j - 1] + self.ins_charge(start, self.obs[(from + j as i64 - 1) as usize].p, self.obs_p(from + j as i64 - 2));
            back[j] = j - 1;
            kind[j] = OP_INS;
        }
        for i in 1..=n {
            let at = start + i as i64 - 1;
            let del = self.del_charge(at);
            let row = i * w;
            let above = row - w;
            cost[row] = cost[above] + del;
            back[row] = above;
            kind[row] = OP_DEL;
            for j in 1..=m {
                let p = self.obs[(from + j as i64 - 1) as usize].p;
                let sub = Self::sub_charge(self.ref_at(at).unwrap(), p);
                let mut best = cost[above + j - 1] + sub;
                let mut b = above + j - 1;
                let mut k = OP_DIAG;
                let dcost = cost[above + j] + del;
                if dcost < best {
                    best = dcost;
                    b = above + j;
                    k = OP_DEL;
                }
                let icost = cost[row + j - 1] + self.ins_charge(at + 1, p, self.obs_p(from + j as i64 - 2));
                if icost < best {
                    best = icost;
                    b = row + j - 1;
                    k = OP_INS;
                }
                cost[row + j] = best;
                back[row + j] = b;
                kind[row + j] = k;
            }
        }
        let mut path: Vec<Step> = Vec::new();
        let mut cell = n * w + m;
        while cell > 0 {
            let i = (cell / w) as i64;
            let j = (cell % w) as i64;
            match kind[cell] {
                OP_DIAG => path.push(Step::Diag { r: start + i - 1, obs: from + j - 1 }),
                OP_DEL => path.push(Step::Del { r: start + i - 1 }),
                _ => path.push(Step::Ins { at: start + i, obs: from + j - 1 }),
            }
            cell = back[cell];
        }
        path.reverse();
        path
    }

    /// Whether a visit's cost makes the words `[v.word, last]` it covers a wrong word rather than a mispronounced one.
    pub(super) fn wrong(&self, v: &Visit, last: i64) -> bool {
        let mut weight = 0.0;
        let mut consonants = 0i64;
        for k in self.ws(v.word)..self.we(last) {
            let hard = is_consonant(self.ref_at(k).unwrap());
            weight += if hard { UNIT } else { SOFT };
            if hard {
                consonants += 1;
            }
        }
        let length = (self.we(last) - self.ws(v.word)) as f64;
        v.cost / ((weight * v.covered) / length) > WRONG && v.hard >= (1.0f64).max((MIN_HARD.min(consonants)) as f64)
    }

    pub(super) fn skeleton(&self, wi: i64) -> Ph {
        self.words_ph(wi, wi).into_iter().filter(|&p| is_consonant(p)).collect()
    }
    pub(super) fn has_consonant(&self, wi: i64) -> bool {
        self.words_ph(wi, wi).iter().any(|&p| is_consonant(p))
    }

    /// Score phonemes heard where the alignment skipped words `[from, to]`, as one visit over them.
    pub(super) fn score_gap(&self, from: i64, to: i64, said: &[Heard]) -> Visit {
        let start = self.ws(from);
        let end = self.we(to);
        let mut v = Visit { word: from, covered: (end - start) as f64, consumed: said.len() as i64, cost: 0.0, hard: 0.0, kept: 0, obs_from: 0, obs_to: 0, step_from: None, step_to: None };
        let said_p: Ph = said.iter().map(|p| p.p).collect();
        let a = align_substring(&self.index.phonemes, start as usize, end as usize, &said_p, &|o| o as i64 == start, &AlignOptions { conf: None, strict_start: true });
        let Some(a) = a else {
            v.cost = f64::INFINITY;
            v.hard = f64::INFINITY;
            return v;
        };
        let mut at = start;
        for o in &a.path {
            use crate::align::Op;
            match o {
                Op::Ins { obs, obs_at } => {
                    let prev = if *obs_at >= 1 { said.get(*obs_at - 1).map(|h| h.p) } else { None };
                    Self::charge(&mut v, self.ins_charge(at, *obs, prev));
                }
                Op::Del { ref_at, .. } => {
                    at = a.start as i64 + ref_at + 1;
                    Self::charge(&mut v, self.del_charge(at - 1));
                }
                Op::Match { r, ref_at, .. } => {
                    at = a.start as i64 + ref_at + 1;
                    Self::charge(&mut v, Self::sub_charge(*r, *r));
                }
                Op::Sub { r, obs, ref_at, .. } => {
                    at = a.start as i64 + ref_at + 1;
                    Self::charge(&mut v, Self::sub_charge(*r, *obs));
                }
            }
        }
        for k in a.end as i64..end {
            Self::charge(&mut v, self.del_charge(k));
        }
        v
    }

    /// Costs of word `wi` read from its far edge (its start when `after`, else its end) against the first `j` of
    /// `heard`, read the same way, for every `j`.
    pub(super) fn edge_fit(&self, wi: i64, heard: &[char], after: bool, noise: bool) -> Vec<f64> {
        let (ws, we) = (self.ws(wi), self.we(wi));
        let n = (we - ws) as usize;
        let r = |i: i64| if after { ws + i } else { we - 1 - i };
        let pos = |i: i64| if after { ws + i } else { we - i };
        let ins = |i: i64, j: usize| {
            let cost = insertion_cost(&self.index.phonemes, pos(i) as usize, heard[j - 1], we as usize);
            if noise { cost.min(if j >= 2 && heard[j - 1] == heard[j - 2] { HELD } else { UNIT }) } else { cost }
        };
        let del = |i: i64| {
            let c = self.ref_at(r(i));
            if noise && (c == self.ref_at(r(i) - 1) || c == self.ref_at(r(i) + 1)) { HELD } else { deletion_cost(&self.index.phonemes, r(i) as usize) }
        };
        let mut row = vec![0.0f64; heard.len() + 1];
        for j in 1..=heard.len() {
            row[j] = row[j - 1] + ins(0, j);
        }
        for i in 1..=n as i64 {
            let mut next = vec![0.0f64; heard.len() + 1];
            next[0] = row[0] + del(i - 1);
            for j in 1..=heard.len() {
                let a = row[j - 1] + sub_cost(self.ref_at(r(i - 1)).unwrap(), heard[j - 1]);
                let b = row[j] + del(i - 1);
                let c = next[j - 1] + ins(i, j);
                next[j] = a.min(b).min(c);
            }
            row = next;
        }
        row
    }
}
