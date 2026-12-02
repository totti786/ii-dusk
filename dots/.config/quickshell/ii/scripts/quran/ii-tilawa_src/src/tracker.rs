//! Position tracker: global search until the first lock, then local tracking phoneme by phoneme with global search
//! alongside when the fit degrades. Port of tilawa-core's `engine/tracker.ts` (without its debug `trace` option and the
//! `prior`/`priorRange` bonuses, which the session never sets).

use crate::align::Op;
use crate::ctc::PosteriorFrames;
use crate::events::*;
use crate::evidence::{Phoneme as DecodedPhoneme, PhonemeEvidence};
use crate::fuzzy::*;
use crate::hypotheses::{Hypotheses, HypothesisCandidate};
use crate::local::{LocalSearch, LocalState, LocalTables};
use crate::reference::*;
use crate::slots::*;
use std::collections::HashSet;
use std::rc::Rc;

pub struct TrackerOptions {
    pub memorization: bool,
    /// Streaming: before the first lock, run global search once per this much audio on a fixed grid of evidence time.
    pub acquire_ms: Option<i64>,
    pub phrases: Vec<Phrase>,
}

#[derive(Clone, Debug)]
pub struct Match {
    pub offset: usize,
    pub length: usize,
    /// Weighted cost in `UNIT`s.
    pub cost: f64,
    pub per: f64,
    pub votes: usize,
    pub path: Vec<Op>,
    pub basmala: bool,
    /// The decoded alignment cost, kept when posteriors replace `cost` for ranking.
    pub decoded_cost: Option<f64>,
    pub prefix_end: usize,
    pub prefix_cost: f64,
}

impl Match {
    fn plain(offset: usize, length: usize, cost: f64, per: f64, votes: usize, path: Vec<Op>) -> Self {
        Match { offset, length, cost, per, votes, path, basmala: false, decoded_cost: None, prefix_end: 0, prefix_cost: 0.0 }
    }
}

const MAX_BASMALA_PER: f64 = 0.25;
/// The largest prior bonus, in `UNIT`s.
const MAX_PRIOR_BONUS: f64 = UNIT / 2.0;
/// Nats of CTC likelihood, relative to the decoded sequence, that cost as much as one plain edit.
const NATS_PER_EDIT: f64 = 3.0;
/// Posteriors are rejected when fewer decoded phonemes than this appear in the top-k over their frames.
const MIN_LISTED: f64 = 0.5;
const MAX_HISTORY: usize = 96;
const WEAK_COST: f64 = 0.3;
const LOOKBACK: usize = 6;
const WINDOW: usize = 48;
const LOST_AFTER: usize = 24;
const NEAR_AYAHS: i64 = 2;
const WEAK_LAG: usize = 8;
const CONFIRM: usize = 3;
const CONFIRM_COST: f64 = 0.34;
const FATIHA_BONUS: f64 = 2.0 * UNIT;
const PHRASE_MAX_COST: f64 = 0.3;
const PHRASE_LOCAL_COST: f64 = 0.25;
const HEARD: usize = 64;
const PHRASE_PREFIX: usize = 12;
const RESTART_PREFIX: usize = 6;
const MIN_REPEAT: usize = 8;
const MAX_REPEAT: usize = 40;
const REPEAT_MAX_COST: f64 = 0.15;

const MAX_GRAM_OCCURRENCES: usize = 5000;
const MAX_CANDIDATES: usize = 64;
const MAX_PER: f64 = 0.35;
const MIN_PHONEMES: usize = 10;
const MIN_WORDS: usize = 2;
const MIN_LOCK_CONFIDENCE: f64 = 0.08;
const JUMP_PHONEMES: usize = 8;

/// Local recent cost above this, in plain edits per phoneme, is the misfit that starts a hold.
pub const MISFIT_MAX_COST: f64 = 0.35;
/// Commit separation, in plain edits: `max(COMMIT_MIN_SEPARATION, COMMIT_SEPARATION_SCALE / n)`.
pub const COMMIT_MIN_SEPARATION: f64 = 1.0;
pub const COMMIT_SEPARATION_SCALE: f64 = 30.0;
/// The live session and lab replay first search on the same one-second grid.
pub const TRACKER_ACQUIRE_MS: i64 = 1000;

/// The lock's commit margin for `n` observed phonemes, in plain edits.
pub fn commit_margin(n: f64) -> f64 {
    COMMIT_MIN_SEPARATION.max(COMMIT_SEPARATION_SCALE / n.max(1.0))
}

#[derive(Clone, Debug)]
pub struct IssueDropFit {
    pub n: usize,
    /// Weighted cost per observed phoneme, in plain edits.
    pub unedited: f64,
    pub edited: f64,
    /// Plain edits by which the edited anchor beats the written one.
    pub gain: f64,
    pub margin: f64,
    pub explains: bool,
}

/// Cost of aligning every heard phoneme to a substring of `reference`, starting at its first phoneme, in `UNIT`s.
pub fn anchor_fit_cost(reference: &[char], heard: &[char]) -> Option<f64> {
    if reference.is_empty() || heard.is_empty() {
        return None;
    }
    let fit = align_substring(reference, 0, reference.len(), heard, &|o| o == 0, &AlignOptions { conf: None, strict_start: true })?;
    Some(fit.cost)
}

/// Whether applying an issue's edit to the anchor text explains a misfit.
pub fn issue_drop_fit(written: &[char], edited: &[char], heard: &[char]) -> Option<IssueDropFit> {
    let unedited_cost = anchor_fit_cost(written, heard)?;
    let edited_cost = anchor_fit_cost(edited, heard)?;
    let n = heard.len();
    let gain = (unedited_cost - edited_cost) / UNIT;
    let margin = commit_margin(n as f64);
    let unedited = unedited_cost / UNIT / n as f64;
    let edited_per = edited_cost / UNIT / n as f64;
    Some(IssueDropFit { n, unedited, edited: edited_per, gain, margin, explains: gain >= margin && edited_per < MISFIT_MAX_COST })
}

/// An added word's heard phones deleted, the phones after them kept.
pub fn insertion_drop_fit(reference: &[char], heard: &[char], kept: &[char]) -> Option<IssueDropFit> {
    if reference.is_empty() || heard.is_empty() || kept.is_empty() {
        return None;
    }
    let unedited_cost = anchor_fit_cost(reference, heard)?;
    let edited_cost = anchor_fit_cost(reference, kept)?;
    let n = heard.len();
    let gain = (unedited_cost - edited_cost) / UNIT;
    let margin = commit_margin(n as f64);
    let unedited = unedited_cost / UNIT / n as f64;
    let edited_per = edited_cost / UNIT / n as f64;
    Some(IssueDropFit { n, unedited, edited: edited_per, gain, margin, explains: gain >= margin && edited_per < MISFIT_MAX_COST })
}

pub struct DestinationWord {
    /// Phonemes of the destination word this span aligned to.
    pub destination: Ph,
    /// Heard phonemes the destination alignment gave that word.
    pub heard: Ph,
}

/// Heard words that fit a relocation's destination better than the anchor continuation with exactly one inserted
/// heard word, by the commit margin. Returns (count, total).
pub fn relocation_support(anchor_words: &[Ph], heard: &[DestinationWord]) -> Option<(usize, f64)> {
    let words: Vec<&DestinationWord> = heard.iter().filter(|h| !h.heard.is_empty() && !h.destination.is_empty()).collect();
    if words.is_empty() || anchor_words.is_empty() {
        return None;
    }
    let mut best: Option<(usize, f64)> = None;
    for ins in 0..words.len() {
        let mut ai = 0;
        let (mut total, mut count) = (0.0, 0usize);
        let mut placed = true;
        for (i, h) in words.iter().enumerate() {
            let dest = anchor_fit_cost(&h.destination, &h.heard);
            let hyp: Option<f64>;
            if i == ins {
                let mut c = 0.0;
                for &ch in &h.heard {
                    c += insertion_cost(&[], 0, ch, 0);
                }
                hyp = Some(c);
            } else if ai < anchor_words.len() {
                hyp = anchor_fit_cost(&anchor_words[ai], &h.heard);
                ai += 1;
            } else {
                hyp = None;
            }
            let (Some(dest), Some(hyp)) = (dest, hyp) else {
                placed = false;
                break;
            };
            let gain = (hyp - dest) / UNIT;
            let margin = commit_margin(h.heard.len() as f64);
            if gain >= margin || (dest == 0.0 && gain >= COMMIT_MIN_SEPARATION) {
                count += 1;
            }
            total += hyp;
        }
        if placed && best.map_or(true, |b| total < b.1) {
            best = Some((count, total));
        }
    }
    best
}

/// What the tracker is fed from one chunk of listener evidence: phonemes only.
pub fn tracker_input(e: &PhonemeEvidence) -> PhonemeEvidence {
    PhonemeEvidence { posteriors: None, ..e.clone() }
}

struct Scored {
    m: Match,
    score: f64,
}

struct Decision {
    event: PositionEvent,
    lock: Option<Match>,
    top: Option<Match>,
    state: TrackerState,
}

struct Assessed {
    event: PositionEvent,
    lock: Option<Match>,
    top: Option<Match>,
}

struct Twin {
    span: SlotSpan,
    member_start: usize,
    end_phone: usize,
    buf: Ph,
}

struct Excursion {
    home: usize,
    dest: usize,
    length: usize,
    entry: usize,
    phones: Ph,
    trimmed: bool,
}

pub struct Tracker<'a> {
    index: &'a ReferenceIndex,
    tables: Rc<LocalTables>,
    memorization: bool,
    acquire_ms: Option<i64>,
    word_start: Vec<bool>,
    phrase_list: Vec<(String, Ph)>,
    basmala: Ph,
    fatiha_ayah2: usize,
    fatiha_rabbi: usize,
    all_spans: Vec<SlotSpan>,
    hyps: Option<Hypotheses>,
    boundary_cost: f64,

    observed: Ph,
    observed_conf: Vec<f64>,
    observed_frames: Vec<(i64, i64)>,
    boundary_frames: Vec<i64>,
    frame_ms: Option<i64>,
    last_frame: i64,
    last: Option<PositionEvent>,
    local: Option<LocalSearch<'a>>,
    locked_on: Option<Match>,
    lock_event: Option<PositionEvent>,
    emitted_since_lock: bool,
    weak: bool,
    pending: Option<(Match, usize)>,
    reacquiring: bool,
    holding: Option<PositionEvent>,
    ever_locked: bool,
    twin: Option<Twin>,
    excursion: Option<Excursion>,
    arm: bool,
    twin_settled: HashSet<String>,
    raw: Ph,
    raw_conf: Vec<f64>,
    onset_cut: usize,
    frozen: Option<WordRef>,
    steady: Option<WordRef>,
    expected_history: Vec<Option<WordRef>>,
    step_costs: Vec<f64>,
    heard: Ph,
    heard_cost: Vec<f64>,
    heard_state: Vec<Option<LocalState>>,
    phrase_cut: usize,
    surah_start: bool,
    basmala_heard: bool,
    fatiha_next: bool,
    after_basmala: Option<(WordRef, usize)>,
    takbir_heard: bool,
    after_phrase: bool,
    pushes: usize,
    cell: Vec<DecodedPhoneme>,
    cell_at: i64,
}

fn cmp_f(a: f64, b: f64) -> std::cmp::Ordering {
    a.partial_cmp(&b).unwrap_or(std::cmp::Ordering::Equal)
}

impl<'a> Tracker<'a> {
    pub fn new(index: &'a ReferenceIndex, opts: TrackerOptions) -> Self {
        let mut word_start = vec![false; index.phonemes.len() + 2];
        for w in &index.words {
            word_start[w.start] = true;
        }
        let fatiha: Vec<&Word> = index.words.iter().filter(|w| w.surah == 1 && w.ayah == 1).collect();
        let basmala: Ph = index.phonemes[fatiha[0].start..fatiha.last().unwrap().end].to_vec();
        let fatiha_ayah2 = index.words.iter().find(|w| w.surah == 1 && w.ayah == 2).unwrap().start;
        let fatiha_rabbi = index.words.iter().position(|w| w.surah == 1 && w.ayah == 2 && w.word == 3).unwrap();
        let mut phrase_list: Vec<(String, Ph)> = opts
            .phrases
            .iter()
            .map(|p| (p.name.clone(), normalize_phonemes_for_reference(&p.p, index)))
            .collect();
        if !opts.phrases.is_empty() {
            phrase_list.push(("basmala".to_string(), basmala.clone()));
        }
        Tracker {
            index,
            tables: LocalTables::new(index),
            memorization: opts.memorization,
            acquire_ms: opts.acquire_ms,
            word_start,
            phrase_list,
            basmala,
            fatiha_ayah2,
            fatiha_rabbi,
            all_spans: slot_spans(index),
            hyps: index.boundary.map(|_| Hypotheses::default()),
            boundary_cost: UNIT / 4.0,
            observed: vec![],
            observed_conf: vec![],
            observed_frames: vec![],
            boundary_frames: vec![],
            frame_ms: None,
            last_frame: 0,
            last: None,
            local: None,
            locked_on: None,
            lock_event: None,
            emitted_since_lock: false,
            weak: false,
            pending: None,
            reacquiring: false,
            holding: None,
            ever_locked: false,
            twin: None,
            excursion: None,
            arm: false,
            twin_settled: HashSet::new(),
            raw: vec![],
            raw_conf: vec![],
            onset_cut: 0,
            frozen: None,
            steady: None,
            expected_history: vec![],
            step_costs: vec![],
            heard: vec![],
            heard_cost: vec![],
            heard_state: vec![],
            phrase_cut: 0,
            surah_start: false,
            basmala_heard: false,
            fatiha_next: false,
            after_basmala: None,
            takbir_heard: false,
            after_phrase: false,
            pushes: 0,
            cell: vec![],
            cell_at: 0,
        }
    }

    fn is_word_start(&self, offset: usize) -> bool {
        self.word_start.get(offset).copied().unwrap_or(false)
    }
    fn wref(&self, i: usize) -> WordRef {
        self.index.word_ref(i)
    }
    fn time_ms(&self) -> i64 {
        self.last_frame * self.frame_ms.unwrap_or(0)
    }
    fn first_word(&self, m: &Match) -> usize {
        self.index.word_at(m.offset)
    }
    fn last_word(&self, m: &Match) -> usize {
        self.index.word_at(m.offset + m.length.saturating_sub(1))
    }
    fn norm_cost(&self, m: &Match) -> f64 {
        m.cost / UNIT / self.observed.len() as f64
    }
    /// Fit takes the better of the two costs.
    fn fit_cost(&self, m: &Match) -> f64 {
        m.cost.min(m.decoded_cost.unwrap_or(m.cost)) / UNIT / self.observed.len() as f64
    }
    fn to_candidate(&self, m: &Match, confidence: f64) -> PositionCandidate {
        let end = self.wref(self.last_word(m));
        PositionCandidate {
            word: end,
            span: WordSpan { start: self.wref(self.first_word(m)), end },
            confidence,
            cost: self.norm_cost(m),
            per: m.per,
            prefix: m.basmala.then_some("basmala"),
        }
    }

    fn exact_scan(&self, query: &[char]) -> Vec<Match> {
        let mut found = Vec::new();
        let p = &self.index.phonemes;
        if query.is_empty() || query.len() > p.len() {
            return found;
        }
        let mut at = 0;
        while at + query.len() <= p.len() && found.len() < MAX_CANDIDATES {
            if &p[at..at + query.len()] == query {
                let path = query.iter().enumerate().map(|(k, &c)| Op::Match { r: c, ref_at: k as i64, obs_at: k }).collect();
                found.push(Match::plain(at, query.len(), 0.0, 0.0, 0, path));
            }
            at += 1;
        }
        found
    }

    fn fuzzy_matches(&self, query: &[char], query_conf: &[f64]) -> Vec<Match> {
        let gram = GRAM_SIZE;
        if query.len() < gram {
            return self.exact_scan(query);
        }
        let mut votes: std::collections::HashMap<i64, usize> = std::collections::HashMap::new();
        for q in 0..=query.len() - gram {
            let key: [char; GRAM_SIZE] = query[q..q + gram].try_into().unwrap();
            let Some(hits) = self.index.grams.get(&key) else { continue };
            if hits.len() > MAX_GRAM_OCCURRENCES {
                continue;
            }
            for &pos in hits {
                let diagonal = (pos as i64 - q as i64).max(0);
                *votes.entry(diagonal).or_insert(0) += 1;
            }
        }
        // Every gram was too common to vote; fall back to a direct scan.
        if votes.is_empty() {
            return self.exact_scan(query);
        }
        // Learner insertions and deletions shift the diagonal, so nearby diagonals vote for one location.
        let slack = 4i64.max((query.len() as f64 * 0.25).ceil() as i64);
        let mut diagonals: Vec<i64> = votes.keys().copied().collect();
        diagonals.sort_unstable();
        let mut prefix = vec![0usize];
        for d in &diagonals {
            prefix.push(prefix.last().unwrap() + votes[d]);
        }
        let first_at_least = |x: i64| diagonals.partition_point(|&d| d < x);
        struct Win {
            k: usize,
            lo: i64,
            hi: i64,
            votes: usize,
        }
        let mut windowed: Vec<Win> = diagonals
            .iter()
            .enumerate()
            .map(|(k, &d)| {
                let a = first_at_least(d - slack);
                let b = first_at_least(d + slack + 1);
                Win { k, lo: diagonals[a], hi: diagonals[b - 1], votes: prefix[b] - prefix[a] }
            })
            .collect();
        windowed.sort_by(|x, y| y.votes.cmp(&x.votes).then(diagonals[x.k].cmp(&diagonals[y.k])));
        struct Bin {
            lo: i64,
            hi: i64,
            votes: usize,
            centre: i64,
        }
        let mut bins: Vec<Bin> = Vec::new();
        for c in &windowed {
            if bins.len() >= MAX_CANDIDATES {
                break;
            }
            let centre = diagonals[c.k];
            if bins.iter().any(|b| (b.centre - centre).abs() <= slack) {
                continue;
            }
            bins.push(Bin { lo: c.lo, hi: c.hi, votes: c.votes, centre });
        }
        let mut by_start: std::collections::HashMap<usize, Match> = std::collections::HashMap::new();
        let is_start = |o: usize| self.is_word_start(o);
        for bin in &bins {
            let lo = (bin.lo - slack).max(0) as usize;
            let hi = ((bin.hi + query.len() as i64 + slack) as usize).min(self.index.phonemes.len());
            let Some(a) = align_substring(&self.index.phonemes, lo, hi, query, &is_start, &AlignOptions { conf: Some(query_conf), strict_start: false }) else { continue };
            if a.per > MAX_PER {
                continue;
            }
            if let Some(prev) = by_start.get(&a.start) {
                if prev.cost <= a.cost {
                    continue;
                }
            }
            by_start.insert(a.start, Match::plain(a.start, a.end - a.start, a.cost, a.per, bin.votes, a.path));
        }
        let mut out: Vec<Match> = by_start.into_values().collect();
        out.sort_by(|a, b| cmp_f(a.cost, b.cost).then(a.offset.cmp(&b.offset)));
        out
    }

    /// Matches for the evidence, plus matches for what follows a leading basmala, which the index only holds as 1:1.
    fn locate(&self) -> Vec<Match> {
        let plain = self.fuzzy_matches(&self.observed, &self.observed_conf);
        let prefix = align_substring(&self.observed, 0, self.observed.len(), &self.basmala, &|o| o == 0, &AlignOptions { conf: None, strict_start: true });
        let Some(prefix) = prefix else { return plain };
        if prefix.per > MAX_BASMALA_PER || self.observed.len() - prefix.end < GRAM_SIZE {
            return plain;
        }
        let k = prefix.end;
        let after: Vec<Match> = self
            .fuzzy_matches(&self.observed[k..], &self.observed_conf[k..])
            .into_iter()
            // Basmala then 1:2 is just 1:1–1:2, which the plain search already found.
            .filter(|m| m.offset != self.fatiha_ayah2)
            .map(|m| {
                let path = m
                    .path
                    .iter()
                    .map(|o| match o {
                        Op::Del { .. } => o.clone(),
                        Op::Match { r, ref_at, obs_at } => Op::Match { r: *r, ref_at: *ref_at, obs_at: obs_at + k },
                        Op::Sub { r, obs, ref_at, obs_at } => Op::Sub { r: *r, obs: *obs, ref_at: *ref_at, obs_at: obs_at + k },
                        Op::Ins { obs, obs_at } => Op::Ins { obs: *obs, obs_at: obs_at + k },
                    })
                    .collect();
                Match { cost: m.cost + prefix.cost, basmala: true, prefix_end: k, prefix_cost: prefix.cost, path, ..m }
            })
            .collect();
        let mut by_start: std::collections::HashMap<usize, Match> = std::collections::HashMap::new();
        for m in plain.into_iter().chain(after) {
            let replace = by_start.get(&m.offset).map_or(true, |p| p.cost > m.cost);
            if replace {
                by_start.insert(m.offset, m);
            }
        }
        let mut out: Vec<Match> = by_start.into_values().collect();
        out.sort_by(|a, b| cmp_f(a.cost, b.cost).then(a.offset.cmp(&b.offset)));
        out
    }

    fn prior_bonus(&self, m: &Match) -> f64 {
        let first = &self.index.words[self.first_word(m)];
        let opening = first.word == 1 && (first.ayah == 1 || (first.surah == 1 && first.ayah == 2));
        let next_surah = match &self.after_basmala {
            Some((from, _)) if opening && first.ayah == 1 && first.surah == from.surah + 1 => MAX_PRIOR_BONUS,
            _ => 0.0,
        };
        let opening_bonus = (if self.surah_start && opening { MAX_PRIOR_BONUS } else { 0.0 }) + next_surah;
        // Only once the span reaches "rabbi": "al-hamdu lillahi" alone is also how 6:1, 18:1, 34:1 and 35:1 open.
        if self.fatiha_next && first.surah == 1 && first.word == 1 && first.ayah <= 2 && self.last_word(m) >= self.fatiha_rabbi {
            return FATIHA_BONUS;
        }
        opening_bonus
    }

    /// Observed indices with a heard `|` between them and the phoneme before.
    fn boundary_obs(&self) -> HashSet<usize> {
        let mut out = HashSet::new();
        let mut j = 0;
        for k in 1..self.observed_frames.len() {
            let (a, b) = (self.observed_frames[k - 1].1, self.observed_frames[k].0);
            while j < self.boundary_frames.len() && self.boundary_frames[j] <= a {
                j += 1;
            }
            if j < self.boundary_frames.len() && self.boundary_frames[j] <= b {
                out.insert(k);
            }
        }
        out
    }

    /// `boundary_cost` per heard boundary the candidate aligns inside a word.
    fn boundary_penalty(&self, m: &Match, heard: &HashSet<usize>) -> f64 {
        let mut n = 0usize;
        for op in &m.path {
            let (obs_at, ref_at) = match op {
                Op::Match { obs_at, ref_at, .. } | Op::Sub { obs_at, ref_at, .. } => (*obs_at, *ref_at),
                _ => continue,
            };
            if heard.contains(&obs_at) && !self.is_word_start((m.offset as i64 + ref_at) as usize) {
                n += 1;
            }
        }
        n as f64 * self.boundary_cost
    }

    /// Independent exact runs on either side of an edit can identify a passage even when a word is mangled.
    fn has_acquisition_flanks(&self, m: &Match, boundaries: &HashSet<usize>) -> bool {
        if !self.is_word_start(m.offset) {
            return false;
        }
        let (mut left, mut right, mut right_boundary) = (0usize, 0usize, false);
        for op in &m.path {
            if !op.is_match() {
                break;
            }
            left += 1;
        }
        if left < GRAM_SIZE {
            return false;
        }
        for i in left + 1..m.path.len() {
            let Op::Match { ref_at, obs_at, .. } = &m.path[i] else {
                right = 0;
                right_boundary = false;
                continue;
            };
            right += 1;
            right_boundary = right_boundary || (self.is_word_start((m.offset as i64 + ref_at) as usize) && boundaries.contains(obs_at));
            if right_boundary && right >= GRAM_SIZE && left + right >= MIN_PHONEMES {
                return true;
            }
        }
        false
    }

    fn same_location(a: &Match, b: &Match) -> bool {
        a.offset <= b.offset + b.length && b.offset <= a.offset + a.length
    }

    /// Phoneme offset where the ayah containing `offset` starts.
    fn ayah_origin(&self, offset: usize) -> usize {
        let mut i = self.index.word_at(offset.min(self.index.phonemes.len() - 1));
        let w = &self.index.words[i];
        while i > 0 {
            let prev = &self.index.words[i - 1];
            if prev.surah != w.surah || prev.ayah != w.ayah {
                break;
            }
            i -= 1;
        }
        self.index.words[i].start
    }

    /// Ayah start immediately before an ayah start, or None at the beginning of the mushaf.
    fn previous_ayah_origin(&self, origin: usize) -> Option<usize> {
        let i = self.index.word_at(origin);
        if i == 0 {
            return None;
        }
        Some(self.ayah_origin(self.index.words[i - 1].start))
    }

    /// Heard phonemes from the first Quran onset, with leading phrases stripped.
    fn onset_speech(&self) -> (Ph, Vec<f64>) {
        let mut text: Ph = self.raw[self.onset_cut.min(self.raw.len())..].to_vec();
        let mut conf: Vec<f64> = self.raw_conf[self.onset_cut.min(self.raw_conf.len())..].to_vec();
        if self.phrase_list.is_empty() {
            return (text, conf);
        }
        let mut guard = 0;
        while guard < 6 && !text.is_empty() {
            let mut cut = 0usize;
            for (_, p) in &self.phrase_list {
                let n = p.len();
                if n < 2 || text.len() < 2 {
                    continue;
                }
                let hi = text.len().min((n as f64 * 1.6).ceil() as usize + 4);
                // Same alignment as `hear`: the phrase is the query, any reference offset may start it.
                let Some(a) = align_substring(&text, 0, hi, p, &|_| true, &AlignOptions::default()) else { continue };
                if a.start != 0 || a.end <= cut || a.cost / UNIT / n as f64 > PHRASE_MAX_COST {
                    continue;
                }
                let heard_end = a.path.iter().filter(|o| matches!(o, Op::Match { obs_at, .. } if *obs_at + 2 >= n)).count();
                if heard_end < 2 {
                    continue;
                }
                cut = a.end;
            }
            if cut == 0 {
                break;
            }
            text = text[cut.min(text.len())..].to_vec();
            conf = conf[cut.min(conf.len())..].to_vec();
            guard += 1;
        }
        (text, conf)
    }

    /// Alignment of every onset phone against the contiguous ayahs ending at this candidate.
    fn contiguous_run_cost(&self, m: &Match, speech: &[char], conf: &[f64]) -> f64 {
        let ref_end = self.index.phonemes.len().min(m.offset + m.length);
        if ref_end == 0 || speech.is_empty() {
            return f64::INFINITY;
        }
        let mut lo = self.ayah_origin(m.offset.min(ref_end - 1));
        let mut guard = 0;
        while ref_end - lo < speech.len() && guard < 30 {
            match self.previous_ayah_origin(lo) {
                Some(prev) if prev < lo => lo = prev,
                _ => break,
            }
            guard += 1;
        }
        let opts = AlignOptions { conf: (conf.len() == speech.len()).then_some(conf), strict_start: true };
        let is_start = |o: usize| self.is_word_start(o);
        align_substring(&self.index.phonemes, lo, ref_end, speech, &is_start, &opts).map_or(f64::INFINITY, |a| a.cost)
    }

    fn decide(&self, pool: &[&Scored], resolved: bool, n: usize, required: f64, hb: &Option<HashSet<usize>>) -> Decision {
        let lead = |ci: usize| -> f64 {
            let mut m = f64::INFINITY;
            for (oi, o) in pool.iter().enumerate() {
                if oi != ci {
                    m = m.min(o.score - pool[ci].score);
                }
            }
            m
        };
        let top_i = if pool.is_empty() { None } else { Some(0usize) };
        let separated = top_i.is_some() && (resolved || lead(0) >= required);
        let terms = |ci: usize| -> (f64, f64) {
            let c = pool[ci];
            let per_fit = (1.0 - c.m.per / MAX_PER).max(0.0);
            let flank = !self.ever_locked && hb.as_ref().map_or(false, |b| self.has_acquisition_flanks(&c.m, b));
            let fit = per_fit * if flank { 1.0 } else { (1.0 - self.fit_cost(&c.m) / MISFIT_MAX_COST).max(0.0) };
            let separation = (0.5 + lead(ci) / (2.0 * required)).max(0.0).min(1.0);
            (fit, separation)
        };
        let confidence = |ci: usize| {
            let t = terms(ci);
            t.0 * t.1
        };
        let enough = n >= MIN_PHONEMES
            && top_i.is_some()
            && self.last_word(&pool[0].m) - self.first_word(&pool[0].m) + 1 >= MIN_WORDS
            && confidence(0) >= MIN_LOCK_CONFIDENCE;
        let state = if top_i.is_none() {
            TrackerState::Lost
        } else if !separated {
            TrackerState::Ambiguous
        } else if !enough {
            TrackerState::Acquiring
        } else {
            TrackerState::Locked
        };
        // Ambiguous lists every candidate within the margin of the best; otherwise only the best.
        let shown: Vec<usize> = match top_i {
            None => vec![],
            Some(_) if separated => vec![0],
            Some(_) => (0..pool.len()).filter(|&i| pool[i].score - pool[0].score < required).collect(),
        };
        let candidates: Vec<PositionCandidate> = shown.iter().map(|&i| self.to_candidate(&pool[i].m, confidence(i))).collect();
        let event = PositionEvent::new(
            self.time_ms(),
            &self.index.version,
            (state == TrackerState::Locked).then(|| candidates[0].word),
            candidates,
            state,
        );
        Decision {
            event,
            lock: (state == TrackerState::Locked).then(|| pool[0].m.clone()),
            top: (top_i.is_some() && n >= MIN_PHONEMES && confidence(0) > 0.0).then(|| pool[0].m.clone()),
            state,
        }
    }

    /// Global search over the observed phonemes: the event it supports, the lock if any.
    fn assess(&mut self) -> Assessed {
        let matches = self.locate();
        let heard_boundaries = if self.boundary_frames.is_empty() { None } else { Some(self.boundary_obs()) };
        let mut scored: Vec<Scored> = matches
            .into_iter()
            .map(|m| {
                let score = m.cost - self.prior_bonus(&m) + heard_boundaries.as_ref().map_or(0.0, |h| self.boundary_penalty(&m, h));
                Scored { m, score }
            })
            .collect();
        scored.sort_by(|a, b| cmp_f(a.score, b.score).then(a.m.offset.cmp(&b.m.offset)));
        let mut distinct: Vec<Scored> = Vec::new();
        for c in scored {
            if !distinct.iter().any(|k| Self::same_location(&k.m, &c.m)) {
                distinct.push(c);
            }
        }
        let fitting: Vec<Scored> = distinct.into_iter().filter(|c| c.m.per <= MAX_PER && self.fit_cost(&c.m) <= MISFIT_MAX_COST).collect();
        let fit_refs: Vec<&Scored> = fitting.iter().collect();

        let n = self.observed.len();
        let required = UNIT * COMMIT_MIN_SEPARATION.max(COMMIT_SEPARATION_SCALE / n as f64);
        let mut decision = self.decide(&fit_refs, false, n, required, &heard_boundaries);
        if self.hyps.is_some() {
            let pool: Vec<HypothesisCandidate> = fitting
                .iter()
                .map(|c| HypothesisCandidate { first_word: self.first_word(&c.m), last_word: self.last_word(&c.m), score: c.score })
                .collect();
            let hyps = self.hyps.as_mut().unwrap();
            let resolved = hyps.update(&pool, required);
            let retained = hyps.retained().len();
            if decision.state == TrackerState::Ambiguous && resolved {
                decision = self.decide(&fit_refs, true, n, required, &heard_boundaries);
            }
            if decision.state == TrackerState::Ambiguous {
                let shown = fitting.iter().take(if retained == 0 { 1 } else { retained });
                decision.event.hypotheses = Some(shown.map(|c| self.to_candidate(&c.m, 0.0)).collect());
            }
            if decision.state == TrackerState::Locked {
                self.hyps.as_mut().unwrap().reset();
            }
        }
        // First lock only. A suffix window can prefer a look-alike whose own ayah matches the tail.
        let ayah_start = decision.state == TrackerState::Locked && self.index.words[self.first_word(&fitting[0].m)].word == 1;
        if decision.state == TrackerState::Locked && !self.ever_locked && fitting.len() > 1 && !ayah_start {
            let (text, conf) = self.onset_speech();
            if text.len() >= MIN_PHONEMES {
                let costs: Vec<f64> = fitting.iter().map(|c| self.contiguous_run_cost(&c.m, &text, &conf)).collect();
                let best = costs.iter().cloned().fold(f64::INFINITY, f64::min);
                if costs[0] - best >= required {
                    let kept: Vec<&Scored> = fitting.iter().enumerate().filter(|(i, _)| costs[*i] - best < required).map(|(_, c)| c).collect();
                    if !kept.is_empty() {
                        decision = self.decide(&kept, false, n, required, &heard_boundaries);
                    }
                }
            }
        }
        Assessed { event: decision.event, lock: decision.lock, top: decision.top }
    }
}

impl<'a> Tracker<'a> {
    fn marked(&self, mut event: PositionEvent) -> PositionEvent {
        if self.arm {
            event.span_hold = Some(true);
        }
        event
    }

    fn emit(&mut self, event: PositionEvent) -> PositionEvent {
        let out = self.marked(event);
        self.last = Some(out.clone());
        out
    }

    fn unchanged(&self, event: &PositionEvent) -> bool {
        self.last.as_ref().map_or(false, |l| l.bare() == event.bare())
    }

    fn evaluate(&mut self, final_: bool) -> Vec<PositionEvent> {
        if self.observed.is_empty() {
            return vec![];
        }
        let a = self.assess_outside_phrases();
        if a.lock.is_some() && !self.ever_locked && longest_span_at(&self.all_spans, self.last_word(a.lock.as_ref().unwrap())).is_some() {
            self.arm = true;
        }
        if self.unchanged(&a.event) && !final_ {
            return vec![];
        }
        if a.lock.is_some() && !final_ {
            self.locked_on = a.lock.clone();
        }
        vec![self.emit(a.event)]
    }

    fn observe(&mut self, ph: &DecodedPhoneme) {
        self.observed_frames.push((ph.start, ph.end));
        let chars: Vec<char> = ph.p.chars().collect();
        self.observed.extend(&chars);
        self.observed_conf.push(ph.conf);
        if !self.ever_locked {
            self.raw.extend(&chars);
            for _ in 0..chars.len() {
                self.raw_conf.push(ph.conf);
            }
        }
        self.last_frame = self.last_frame.max(ph.end + 1);
        if let Some(ex) = self.excursion.as_mut() {
            ex.phones.extend(&chars);
            if ex.phones.len() > 480 {
                let cut = ex.phones.len() - 480;
                ex.phones.drain(..cut);
                ex.trimmed = true;
            }
        }
    }

    /// Keep only the latest `n` observed phonemes.
    fn keep_last(&mut self, n: usize) {
        if self.observed.len() <= n {
            return;
        }
        let drop = self.observed.len() - n;
        self.observed.drain(..drop);
        self.observed_conf.drain(..drop);
        self.observed_frames.drain(..drop);
    }

    /// Record one phoneme for phrase detection; returns (name, length) of a whole phrase that ends here.
    fn hear(&mut self, p: char, state: Option<LocalState>, cost: f64) -> Option<(String, usize)> {
        if self.phrase_list.is_empty() {
            return None;
        }
        self.heard.push(p);
        self.heard_cost.push(cost);
        self.heard_state.push(state);
        if self.heard.len() > HEARD {
            self.heard.remove(0);
            self.heard_cost.remove(0);
            self.heard_state.remove(0);
        }
        for (name, ph) in &self.phrase_list {
            let n = ph.len();
            let lo = self.heard.len().saturating_sub((n as f64 * 1.6).ceil() as usize + 4);
            let Some(a) = align_substring(&self.heard, lo, self.heard.len(), ph, &|_| true, &AlignOptions::default()) else { continue };
            if a.end + 1 < self.heard.len() || a.cost / UNIT / n as f64 > PHRASE_MAX_COST {
                continue;
            }
            // The phrase must be finished: its last two phonemes heard, not just cheap to leave out.
            let heard_end = a.path.iter().filter(|o| matches!(o, Op::Match { obs_at, .. } if *obs_at + 2 >= n)).count();
            if heard_end < 2 {
                continue;
            }
            return Some((name.clone(), self.heard.len() - a.start));
        }
        None
    }

    /// The latest phonemes are a phrase still being said: hold off locking.
    fn phrase_in_progress(&self) -> bool {
        for (_, ph) in &self.phrase_list {
            let n = ph.len();
            let mut k = (n as i64 - 2).min(self.heard.len() as i64);
            while k >= PHRASE_PREFIX as i64 {
                let ku = k as usize;
                let tail = &self.heard[self.heard.len() - ku..];
                let a = align_substring(ph, 0, n - 2, tail, &|o| o == 0, &AlignOptions { conf: None, strict_start: true });
                if let Some(a) = a {
                    if a.cost / UNIT / ku as f64 <= PHRASE_MAX_COST / 2.0 {
                        return true;
                    }
                }
                k -= 1;
            }
        }
        false
    }

    /// The window's latest phonemes restate its start: a restart still being said.
    fn repeat_in_progress(&self) -> bool {
        let mut k = MAX_REPEAT.min(self.observed.len() >> 1);
        while k >= RESTART_PREFIX {
            let tail = &self.observed[self.observed.len() - k..];
            let a = align_substring(&self.observed, 0, self.observed.len() - k, tail, &|o| o == 0, &AlignOptions { conf: None, strict_start: true });
            if let Some(a) = a {
                if a.cost / UNIT / k as f64 <= REPEAT_MAX_COST {
                    return true;
                }
            }
            k -= 1;
        }
        false
    }

    /// Assess, but never lock while a phrase or a repeat is in progress, or right after a phrase ended.
    fn assess_outside_phrases(&mut self) -> Assessed {
        let mut a = self.assess();
        let phrase_just_ended = self.phrase_cut > 0 && self.observed.len() - self.phrase_cut < MIN_PHONEMES;
        if a.lock.is_none() || self.phrase_list.is_empty() || (!phrase_just_ended && !self.phrase_in_progress() && !self.repeat_in_progress()) {
            return a;
        }
        a.event.state = TrackerState::Acquiring;
        a.event.expected = None;
        Assessed { event: a.event, lock: None, top: None }
    }

    /// An immediately repeated block at the end of the window is a repetition, not two ayahs: keep one copy.
    fn collapse_repeat(&mut self) {
        let mut n = MAX_REPEAT.min(self.observed.len() >> 1);
        while n >= MIN_REPEAT {
            let len = self.observed.len();
            let tail: Ph = self.observed[len - n..].to_vec();
            let before: Ph = self.observed[len - 2 * n..len - n].to_vec();
            let a = align_substring(&before, 0, n, &tail, &|o| o == 0, &AlignOptions { conf: None, strict_start: true });
            if let Some(a) = a {
                if a.end + 1 >= n && a.cost / UNIT / n as f64 <= REPEAT_MAX_COST {
                    let at = len - 2 * n;
                    let mut collapsed: Ph = self.observed[..at].to_vec();
                    collapsed.extend(&tail);
                    let mut conf: Vec<f64> = self.observed_conf[..at].to_vec();
                    conf.extend(&self.observed_conf[len - n..]);
                    // Quran text can itself contain a near-repeat. Keep the whole phrase whenever it fits at least as well.
                    let cost = |t: &Tracker, text: &[char], c: &[f64]| t.fuzzy_matches(text, c).iter().map(|m| m.cost).fold(f64::INFINITY, f64::min);
                    if cost(self, &self.observed, &self.observed_conf) <= cost(self, &collapsed, &conf) {
                        n -= 1;
                        continue;
                    }
                    self.observed = collapsed;
                    self.observed_conf = conf;
                    self.observed_frames.drain(at..at + n);
                    return;
                }
            }
            n -= 1;
        }
    }

    fn forget(&mut self) {
        self.heard.clear();
        self.heard_cost.clear();
        self.heard_state.clear();
    }

    /// Drop the latest `n` observed phonemes.
    fn drop_last(&mut self, n: usize) {
        let keep = self.observed.len().saturating_sub(n);
        self.observed.truncate(keep);
        self.observed_conf.truncate(keep);
        self.observed_frames.truncate(keep);
    }

    fn start_local(&mut self, m: &Match) {
        self.local = Some(LocalSearch::new(self.index, self.tables.clone(), m.offset + m.length, m.offset as i32, (m.per * m.length as f64).round() as i32));
        self.weak = false;
        self.pending = None;
        self.reacquiring = false;
        self.holding = None;
        if self.ever_locked {
            self.arm = false;
        }
        self.ever_locked = true;
        self.raw.clear();
        self.raw_conf.clear();
        self.onset_cut = 0;
        self.surah_start = false;
        self.basmala_heard = false;
        self.fatiha_next = false;
        self.takbir_heard = false;
        self.after_basmala = None;
        self.after_phrase = false;
        self.twin = None;
        self.keep_last(0);
    }

    /// Memorization holds the expected bookmark where a jump left it; free mode follows the reciter.
    fn expected_for(&self, word: WordRef) -> WordRef {
        self.frozen.unwrap_or(word)
    }
    fn expected_while_lost(&self) -> Option<WordRef> {
        self.frozen.or(self.steady)
    }

    fn near(&self, m: &Match, offset: usize) -> bool {
        let a = &self.index.words[self.last_word(m)];
        let b = &self.index.words[self.index.word_at(offset.saturating_sub(1))];
        a.surah == b.surah && (a.ayah as i64 - b.ayah as i64).abs() <= NEAR_AYAHS
    }
    fn near_word(a: &WordRef, b: &WordRef) -> bool {
        a.surah == b.surah && (a.ayah as i64 - b.ayah as i64).abs() <= NEAR_AYAHS
    }

    fn spoken_step(&self, wi: i64, dir: i64) -> i64 {
        if wi < 0 {
            return -1;
        }
        let mut k = wi + dir;
        while k >= 0 && (k as usize) < self.index.words.len() {
            let w = &self.index.words[k as usize];
            if w.end > w.start {
                return k;
            }
            k += dir;
        }
        -1
    }

    /// Heard words of a destination match: reference word, and the phonemes the alignment heard for it.
    fn destination_words(&self, m: &Match) -> Vec<DestinationWord> {
        struct G {
            wi: usize,
            heard: Ph,
        }
        let mut groups: Vec<G> = Vec::new();
        let mut cur: Option<usize> = None;
        let mut lead: Ph = Vec::new();
        for op in &m.path {
            let ref_at = match op {
                Op::Ins { obs, .. } => {
                    match cur {
                        Some(i) => groups[i].heard.push(*obs),
                        None => lead.push(*obs),
                    }
                    continue;
                }
                Op::Match { ref_at, .. } | Op::Sub { ref_at, .. } | Op::Del { ref_at, .. } => *ref_at,
            };
            let at = (m.offset as i64 + ref_at).clamp(0, self.index.phonemes.len() as i64 - 1) as usize;
            let wi = self.index.word_at(at);
            if cur.map_or(true, |i| groups[i].wi != wi) {
                groups.push(G { wi, heard: std::mem::take(&mut lead) });
                cur = Some(groups.len() - 1);
            }
            let g = &mut groups[cur.unwrap()];
            match op {
                Op::Match { r, .. } => g.heard.push(*r),
                Op::Sub { obs, .. } => g.heard.push(*obs),
                _ => {}
            }
        }
        let mut with_wi: Vec<(Option<usize>, Ph)> = groups.into_iter().map(|g| (Some(g.wi), g.heard)).collect();
        if !lead.is_empty() {
            if let Some(first) = with_wi.first_mut() {
                let mut h = lead;
                h.extend(&first.1);
                first.1 = h;
            } else {
                with_wi.push((None, lead));
            }
        }
        with_wi
            .into_iter()
            .filter(|(wi, h)| !h.is_empty() && wi.is_some())
            .map(|(wi, h)| {
                let w = &self.index.words[wi.unwrap()];
                DestinationWord { destination: self.index.phonemes[w.start..w.end].to_vec(), heard: h }
            })
            .collect()
    }

    fn anchor_words_from(&self, wi: usize, n: usize) -> Vec<Ph> {
        let mut out = Vec::new();
        let mut k = wi;
        while k < self.index.words.len() && out.len() < n {
            let w = &self.index.words[k];
            if w.end > w.start {
                out.push(self.index.phonemes[w.start..w.end].to_vec());
            }
            k += 1;
        }
        out
    }

    /// A distant lock relocates only when enough heard words fit it better than the anchor plus one inserted word.
    fn relocation_commits(&self, m: &Match, anchor_wi: usize) -> bool {
        let heard = self.destination_words(m);
        if heard.len() < MIN_WORDS {
            return false;
        }
        let a = anchor_wi as i64;
        let s1 = self.spoken_step(a, 1);
        let seeds: Vec<i64> = [a, self.spoken_step(a, -1), s1, self.spoken_step(s1, 1)].into_iter().filter(|&i| i >= 0).collect();
        let mut best: Option<(usize, f64)> = None;
        for seed in seeds {
            let fit = relocation_support(&self.anchor_words_from(seed as usize, heard.len() + 1), &heard);
            if let Some(f) = fit {
                if best.map_or(true, |b| f.1 < b.1) {
                    best = Some(f);
                }
            }
        }
        best.map_or(false, |b| b.0 >= MIN_WORDS)
    }

    /// The anchor stays locked and relocation search continues. One event tells the checker to downgrade open issues.
    fn begin_hold(&mut self) -> PositionEvent {
        if let Some(t) = self.twin.take() {
            self.twin_settled.insert(span_id(&t.span));
        }
        if self.memorization && self.frozen.is_none() {
            self.frozen = self.steady;
        }
        let anchor = self.last.clone().unwrap();
        self.holding = Some(anchor.clone());
        self.local = None;
        self.weak = false;
        self.pending = None;
        self.reacquiring = true;
        let mut event = anchor;
        event.time_ms = self.time_ms();
        event.hold = Some("start");
        event
    }

    fn lost_event(&mut self, time_ms: i64) -> PositionEvent {
        let expected = self.expected_while_lost();
        let e = PositionEvent::new(time_ms, &self.index.version, expected, vec![], TrackerState::Lost);
        self.emit(e)
    }

    /// Next word that has its own phonemes. Assimilated words are skipped.
    fn spoken(&self, wi: usize) -> usize {
        let mut k = wi;
        while k < self.index.words.len() && self.index.words[k].end == self.index.words[k].start {
            k += 1;
        }
        k
    }

    fn ayah_start_of(&self, wi: usize) -> usize {
        let mut k = wi;
        let w = &self.index.words[wi];
        while k > 0 && self.index.words[k - 1].surah == w.surah && self.index.words[k - 1].ayah == w.ayah {
            k -= 1;
        }
        k
    }
    fn ayah_end_of(&self, wi: usize) -> usize {
        let mut k = wi + 1;
        let w = &self.index.words[wi];
        while k < self.index.words.len() && self.index.words[k].surah == w.surah && self.index.words[k].ayah == w.ayah {
            k += 1;
        }
        k
    }
    fn phones_between(&self, from: i64, to: i64) -> Ph {
        if from < 0 || to <= from || to as usize > self.index.words.len() {
            return vec![];
        }
        self.index.phonemes[self.index.words[from as usize].start..self.index.words[to as usize - 1].end].to_vec()
    }
    fn skeleton(&self, from: usize, to: usize) -> String {
        let mut s = String::new();
        for i in from..to {
            s.push_str(&letter_skeleton(self.index.word_text.get(i).map_or("", |x| x.as_str())));
            s.push('\0');
        }
        s
    }

    /// A jump off the in-order ayah onto a parallel copy.
    fn begin_excursion(&mut self, from_wi: i64, m: &Match) {
        let dest_wi = self.first_word(m);
        if from_wi < 0 {
            return;
        }
        let from_wi = from_wi as usize;
        if let Some(ex) = &self.excursion {
            if dest_wi >= ex.dest && dest_wi < ex.dest + ex.length {
                return;
            }
        }
        let at = self.last_word(m);
        if let Some(span) = longest_span_at(&self.all_spans, dest_wi) {
            let dest = span.starts.iter().find(|&&st| dest_wi >= st && dest_wi < st + span.length).copied();
            let home = span.starts.iter().find(|&&st| from_wi >= st && from_wi < st + span.length).copied();
            if let (Some(dest), Some(home)) = (dest, home) {
                if dest != home {
                    let entry = (at as i64 - dest as i64).clamp(0, span.length as i64 - 1) as usize;
                    self.excursion = Some(Excursion { home, dest, length: span.length, entry, phones: vec![], trimmed: false });
                    return;
                }
            }
        }
        let n = self.index.words.len();
        let home_lo = if from_wi < n { self.ayah_end_of(from_wi) as i64 } else { -1 };
        let dest_lo = if dest_wi < n { self.ayah_start_of(dest_wi) as i64 } else { -1 };
        if home_lo >= 0 && (home_lo as usize) < n && dest_lo >= 0 && dest_lo != home_lo {
            let (home_lo, dest_lo) = (home_lo as usize, dest_lo as usize);
            let home_hi = self.ayah_end_of(home_lo);
            let dest_hi = self.ayah_end_of(dest_lo);
            let length = home_hi - home_lo;
            if length > 0 && dest_hi - dest_lo == length && self.skeleton(home_lo, home_hi) == self.skeleton(dest_lo, dest_hi) {
                let entry = (at as i64 - dest_lo as i64).clamp(0, length as i64 - 1) as usize;
                self.excursion = Some(Excursion { home: home_lo, dest: dest_lo, length, entry, phones: vec![], trimmed: false });
                return;
            }
        }
        self.excursion = None;
    }

    /// Retro locked event, or None when this lock does not close the excursion.
    fn finish_excursion(&mut self, dest_wi: usize) -> Option<PositionEvent> {
        let ex = self.excursion.as_ref()?;
        if ex.trimmed {
            return None;
        }
        if dest_wi >= ex.dest && dest_wi < ex.dest + ex.length {
            return None;
        }
        let cont = self.spoken(ex.home + ex.length);
        // Landing here is the commit: the search already preferred this continuation by the commit margin.
        if dest_wi < cont || dest_wi >= cont + 4 {
            return None;
        }
        let from = ex.entry as i64;
        let home_text = self.phones_between(ex.home as i64 + from, (ex.home + ex.length) as i64);
        let dest_text = self.phones_between(ex.dest as i64 + from, (ex.dest + ex.length) as i64);
        let home_cost = anchor_fit_cost(&home_text, &ex.phones);
        let dest_cost = anchor_fit_cost(&dest_text, &ex.phones);
        // Exact copies tie. A one-word variant pays that word, so the copy that was heard stays cheaper.
        let (home_cost, dest_cost) = (home_cost?, dest_cost?);
        if home_cost > dest_cost {
            return None;
        }
        let (home, dest, length) = (ex.home, ex.dest, ex.length);
        let end = home + length - 1;
        let mut event = PositionEvent::new(
            self.time_ms(),
            &self.index.version,
            Some(self.expected_for(self.wref(home))),
            vec![PositionCandidate {
                word: self.wref(end),
                span: WordSpan { start: self.wref(home), end: self.wref(end) },
                confidence: 1.0,
                cost: 0.0,
                per: 0.0,
                prefix: None,
            }],
            TrackerState::Locked,
        );
        event.relocated = Some(Relocated { from: self.wref(dest), to: self.wref(home) });
        Some(self.emit(event))
    }

    fn take_jump(&mut self, from_wi: i64, m: &Match) -> Option<PositionEvent> {
        let first = self.first_word(m);
        if let Some(closing) = self.finish_excursion(first) {
            self.excursion = None;
            return Some(closing);
        }
        self.begin_excursion(from_wi, m);
        None
    }
}

impl<'a> Tracker<'a> {
    /// While the lock sits in a slot-differing span, score heard phones against each member's next word.
    fn consider_twin(&mut self, p: char, pos: &crate::local::LocalPosition) -> Option<PositionEvent> {
        let wi = self.index.word_at(pos.offset.saturating_sub(1));
        let outside = longest_span_at(&self.all_spans, wi).is_none();
        if self.twin.is_none() && !self.arm {
            return None;
        }
        if self.twin.is_none() {
            if outside {
                self.arm = false;
                return None;
            }
            let span = longest_span_at(&self.all_spans, wi)?.clone();
            if self.twin_settled.contains(&span_id(&span)) {
                return None;
            }
            let member_start = span.starts.iter().find(|&&st| wi >= st && wi < st + span.length).copied()?;
            let end_wi = member_start + span.length;
            if end_wi >= self.index.words.len() {
                return None;
            }
            self.twin = Some(Twin { span, member_start, end_phone: self.index.words[end_wi].start, buf: vec![] });
        }
        // A clean phone still inside the span belongs to the shared text, not to the continuation.
        {
            let t = self.twin.as_mut().unwrap();
            if pos.offset <= t.end_phone && pos.step_cost < 1.0 {
                t.buf.clear();
            } else {
                t.buf.push(p);
                if t.buf.len() > 96 {
                    let cut = t.buf.len() - 96;
                    t.buf.drain(..cut);
                }
            }
        }
        let (span, member_start, buf) = {
            let t = self.twin.as_ref().unwrap();
            (t.span.clone(), t.member_start, t.buf.clone())
        };
        let candidates: Vec<(usize, Ph)> = span
            .starts
            .iter()
            .map(|&st| {
                let w = self.spoken(st + span.length);
                let ph = self.index.words.get(w).map_or(vec![], |word| self.index.phonemes[word.start..word.end].to_vec());
                (st, ph)
            })
            .collect();
        let pick = continuation_decision(&buf, &candidates, member_start, &|n| commit_margin(n), MISFIT_MAX_COST);
        // The continuation settled the copy. A later global return must not rebind it again.
        if pick.is_some() {
            self.excursion = None;
        }
        // Past the first continuation word with no unique other copy: keep the locked one and let the window move on.
        if pick.is_none() && wi < member_start + span.length + 4 {
            return None;
        }
        if pick.is_none() {
            let from_wi = member_start;
            self.twin_settled.insert(span_id(&span));
            self.twin = None;
            if outside {
                self.arm = false;
            }
            let word = self.wref(wi);
            self.emitted_since_lock = true;
            let mut e = PositionEvent::new(
                self.time_ms(),
                &self.index.version,
                Some(self.expected_for(word)),
                vec![PositionCandidate {
                    word,
                    span: WordSpan { start: self.wref(self.index.word_at(pos.origin as usize)), end: word },
                    confidence: 1.0,
                    cost: pos.recent_cost,
                    per: 0.0,
                    prefix: None,
                }],
                TrackerState::Locked,
            );
            e.relocated = Some(Relocated { from: self.wref(from_wi), to: self.wref(from_wi) });
            return Some(self.emit(e));
        }
        let pick = pick.unwrap();
        let from_wi = member_start;
        let to_wi = pick.id;
        self.twin_settled.insert(span_id(&span));
        self.twin = None;
        if outside {
            self.arm = false;
        }
        let at = if to_wi == from_wi { wi } else { self.spoken(to_wi + span.length) };
        let origin = if to_wi == from_wi { self.index.word_at(pos.origin as usize) } else { to_wi };
        if at >= self.index.words.len() {
            return None;
        }
        let word = self.wref(at);
        let mut event = PositionEvent::new(
            self.time_ms(),
            &self.index.version,
            Some(self.expected_for(word)),
            vec![PositionCandidate {
                word,
                span: WordSpan { start: self.wref(origin), end: word },
                confidence: 1.0,
                cost: pos.recent_cost,
                per: 0.0,
                prefix: None,
            }],
            TrackerState::Locked,
        );
        event.relocated = Some(Relocated { from: self.wref(from_wi), to: self.wref(to_wi) });
        self.emitted_since_lock = true;
        if to_wi != from_wi {
            let dest_end = self.index.words[at].end;
            self.step_costs.clear();
            self.start_local(&Match::plain(dest_end, 0, 0.0, 0.0, 0, vec![]));
        }
        Some(self.emit(event))
    }

    /// The local search's position as an event, or None when its word and run start haven't changed.
    fn local_event(&mut self) -> Option<PositionEvent> {
        let pos = self.local.as_ref().unwrap().position();
        let word = self.wref(self.index.word_at(pos.offset - 1));
        let length = pos.offset as i64 - pos.origin as i64;
        let per = if length != 0 { pos.edits as f64 / length as f64 } else { 0.0 };
        let confidence = (1.0 - per / MAX_PER).max(0.0) * (1.0 - pos.recent_cost / MISFIT_MAX_COST).max(0.0);
        let span_start = self.wref(self.index.word_at(pos.origin as usize));
        let candidate = PositionCandidate { word, span: WordSpan { start: span_start, end: word }, confidence, cost: pos.recent_cost, per, prefix: None };
        let last = self.last.as_ref().unwrap();
        let prev = &last.observed[0];
        if last.state == TrackerState::Locked && prev.word == word && prev.span.start == candidate.span.start {
            return None;
        }
        let new_run = prev.span.start != candidate.span.start;
        // A weak local search jumps around chasing evidence that may belong elsewhere; only its current run may advance.
        if self.weak && new_run {
            return None;
        }
        // A skip or restart shows once its landing fits: at a jump's onset, local skips chase audio that belongs elsewhere.
        if new_run && self.step_costs.len() >= CONFIRM {
            let tail = &self.step_costs[self.step_costs.len() - CONFIRM..];
            if tail.iter().sum::<f64>() / CONFIRM as f64 > CONFIRM_COST {
                return None;
            }
        }
        let event = PositionEvent::new(self.time_ms(), &self.index.version, Some(self.expected_for(word)), vec![candidate], TrackerState::Locked);
        self.emitted_since_lock = true;
        Some(self.emit(event))
    }

    /// Global search over the latest phonemes, until it locks somewhere.
    fn reacquire(&mut self) -> Vec<PositionEvent> {
        self.keep_last(WINDOW);
        if !self.phrase_list.is_empty() {
            self.collapse_repeat();
        }
        let mut a = self.assess_outside_phrases();
        // After a basmala ends a surah, the next surah is the expected continuation: its opening on top is enough.
        // Al-Fatiha excepted: in prayer any surah follows it.
        if a.lock.is_none() {
            if let (Some((from, _)), Some(top)) = (self.after_basmala, a.top.clone()) {
                if from.surah != 1 {
                    let first = &self.index.words[self.first_word(&top)];
                    if first.surah == from.surah + 1 && first.ayah == 1 {
                        let conf = a.event.observed.first().map_or(0.0, |c| c.confidence);
                        let c = self.to_candidate(&top, conf);
                        a.lock = Some(top);
                        a.event.state = TrackerState::Locked;
                        a.event.expected = Some(c.word);
                        a.event.observed = vec![c];
                    }
                }
            }
        }
        if let Some(lock) = a.lock.clone() {
            let anchor_word = self.holding.as_ref().and_then(|h| h.observed.first()).map(|c| c.word);
            let dest = a.event.observed.first().map(|c| c.word);
            let release = matches!((&self.holding, anchor_word, dest), (Some(_), Some(aw), Some(d)) if !Self::near_word(&aw, &d));
            let anchor_wi: i64 = anchor_word
                .and_then(|aw| self.index.words.iter().position(|w| w.surah == aw.surah && w.ayah == aw.ayah && w.word == aw.word))
                .map_or(-1, |i| i as i64);
            // A lookalike of the anchor plus one inserted word has not earned the move. Keep searching.
            if !(release && anchor_wi >= 0 && !self.relocation_commits(&lock, anchor_wi as usize)) {
                if self.memorization && self.after_basmala.is_some() {
                    let first = &self.index.words[self.first_word(&lock)];
                    let from = self.after_basmala.unwrap().0;
                    if !(first.surah == from.surah + 1 && first.ayah == 1) && self.frozen.is_none() {
                        self.frozen = self.steady;
                    }
                }
                self.after_basmala = None;
                let mut out = Vec::new();
                if release {
                    out.push(self.lost_event(a.event.time_ms));
                }
                let from_wi = if anchor_wi >= 0 { anchor_wi } else { -1 };
                let rebind = if from_wi >= 0 { self.take_jump(from_wi, &lock) } else { None };
                self.start_local(&lock);
                if let Some(r) = rebind {
                    out.push(r);
                }
                let mut ev = a.event;
                ev.expected = Some(self.expected_for(ev.observed[0].word));
                out.push(self.emit(ev));
                return out;
            }
        }
        // Between surahs the last position stays on screen, unless nothing locks for a while.
        if let Some(ab) = self.after_basmala.as_mut() {
            ab.1 += 1;
            if ab.1 < WINDOW {
                return vec![];
            }
        }
        // Junk that fits nowhere would otherwise favour passages with text before the recited phrase to absorb it.
        if a.event.state == TrackerState::Lost {
            self.keep_last(LOOKBACK);
        }
        if let Some(h) = self.holding.clone() {
            let mut event = h;
            event.time_ms = self.time_ms();
            return if self.unchanged(&event) { vec![] } else { vec![self.emit(event)] };
        }
        let mut event = a.event;
        event.expected = self.expected_while_lost();
        if self.unchanged(&event) { vec![] } else { vec![self.emit(event)] }
    }

    /// Phoneme by phoneme after the first lock.
    fn follow(&mut self, phonemes: &[DecodedPhoneme]) -> Vec<PositionEvent> {
        let mut events = Vec::new();
        for ph in phonemes {
            self.observe(ph);
            let p = ph.p.chars().next().unwrap_or('\0');
            if self.local.is_none() {
                if let Some((name, length)) = self.hear(p, None, f64::NAN) {
                    self.forget();
                    self.drop_last(length);
                    if name == "basmala" {
                        self.surah_start = true;
                    }
                    if name == "takbir" {
                        self.fatiha_next = true;
                    }
                    continue;
                }
                events.extend(self.reacquire());
                continue;
            }
            let before = self.local.as_ref().unwrap().save();
            self.local.as_mut().unwrap().step(p);
            let step_cost = self.local.as_ref().unwrap().position().step_cost;
            self.step_costs.push(step_cost);
            if self.step_costs.len() > CONFIRM {
                self.step_costs.remove(0);
            }
            if let Some((name, length)) = self.hear(p, Some(before), step_cost) {
                let from = self.heard_cost.len() - length;
                let cost = self.heard_cost[from..].iter().sum::<f64>() / length as f64;
                if cost >= PHRASE_LOCAL_COST {
                    // Not Quran text where we are: rewind the local search to before the phrase, as if it was never heard.
                    if name == "basmala" {
                        // A surah starts, not necessarily the next one: hand over to global search, favouring openings.
                        let last = self.last.as_ref().unwrap();
                        self.after_basmala = Some((last.observed[0].word, 0));
                        if self.memorization {
                            self.steady = last.expected;
                        }
                        self.local = None;
                        self.reacquiring = true;
                        self.surah_start = true;
                        self.forget();
                        self.keep_last(0);
                        continue;
                    }
                    if let Some(Some(state)) = self.heard_state.get(from).cloned() {
                        self.local.as_mut().unwrap().restore(&state);
                    }
                    if name == "takbir" {
                        self.fatiha_next = true;
                    }
                    self.after_phrase = true;
                    self.forget();
                    // The phrase is a boundary: global search restarts after it.
                    self.keep_last(0);
                    if let Some(e) = self.local_event() {
                        events.push(e);
                    }
                    continue;
                }
            }
            let pos = self.local.as_ref().unwrap().position();
            if let Some(relocated) = self.consider_twin(p, &pos) {
                events.push(relocated);
                continue;
            }
            if !self.weak && pos.recent_cost > WEAK_COST {
                self.weak = true;
                self.steady = self.expected_history.first().copied().flatten().or(self.last.as_ref().unwrap().expected);
            } else if self.weak && pos.recent_cost <= WEAK_COST {
                self.weak = false;
                self.pending = None;
                self.after_phrase = false;
            }
            if !self.weak {
                self.keep_last(LOOKBACK);
            } else {
                self.keep_last(WINDOW);
                let a = self.assess_outside_phrases();
                match &a.lock {
                    Some(l) if !self.near(l, pos.offset) => {
                        let held = match &self.pending {
                            Some((pm, h)) if Self::same_location(pm, l) => h + 1,
                            _ => 1,
                        };
                        self.pending = Some((l.clone(), held));
                    }
                    _ => self.pending = None,
                }
                let commit = match &self.pending {
                    Some((pm, held)) if *held >= (if self.after_phrase { 1 } else { JUMP_PHONEMES }) => {
                        self.relocation_commits(pm, self.index.word_at(pos.offset.saturating_sub(1)))
                    }
                    _ => false,
                };
                if commit {
                    let pm = self.pending.as_ref().unwrap().0.clone();
                    if self.memorization && self.frozen.is_none() {
                        self.frozen = self.steady;
                    }
                    let from_wi = self.index.word_at(pos.offset.saturating_sub(1)) as i64;
                    if let Some(rebind) = self.take_jump(from_wi, &pm) {
                        events.push(rebind);
                    }
                    self.start_local(&pm);
                } else if self.pending.is_none() && a.event.state == TrackerState::Lost && pos.recent_cost > MISFIT_MAX_COST && self.observed.len() >= LOST_AFTER {
                    // Nothing has committed elsewhere. Keep this anchor until the search locks off it, or the session ends.
                    events.push(self.begin_hold());
                    continue;
                }
            }
            if let Some(e) = self.local_event() {
                events.push(e);
            }
            let exp = self.last.as_ref().unwrap().expected;
            self.expected_history.push(exp);
            if self.expected_history.len() > WEAK_LAG {
                self.expected_history.remove(0);
            }
        }
        events
    }

    /// Trim older phonemes before evaluation.
    fn trim_history(&mut self) {
        if self.phrase_cut > 0 {
            if !self.ever_locked {
                self.onset_cut += self.phrase_cut;
            }
            let keep = self.observed.len() - self.phrase_cut;
            self.keep_last(keep);
            self.phrase_cut = 0;
        }
        if self.basmala_heard {
            self.surah_start = true;
        }
        if self.takbir_heard {
            self.fatiha_next = true;
        }
        let keep = if self.last.as_ref().map_or(false, |l| l.state == TrackerState::Lost) && (self.index.boundary.is_none() || self.ever_locked) {
            LOOKBACK
        } else {
            MAX_HISTORY
        };
        if self.observed.len() <= keep {
            return;
        }
        self.keep_last(keep);
    }

    /// Leading junk costs every candidate the same insertions, so when the history doesn't lock, try its latest phonemes.
    fn evaluate_suffix(&mut self, fresh: usize) -> Vec<PositionEvent> {
        let keep = WINDOW.max(fresh);
        if self.observed.len() <= keep {
            return vec![];
        }
        let saved = (self.observed.clone(), self.observed_conf.clone(), self.observed_frames.clone());
        self.keep_last(keep);
        let a = self.assess_outside_phrases();
        if a.lock.is_some() {
            let lock = a.lock.unwrap();
            if !self.ever_locked && longest_span_at(&self.all_spans, self.last_word(&lock)).is_some() {
                self.arm = true;
            }
            self.locked_on = Some(lock);
            return vec![self.emit(a.event)];
        }
        self.observed = saved.0;
        self.observed_conf = saved.1;
        self.observed_frames = saved.2;
        vec![]
    }

    /// One acquisition step: a push's phonemes, or one `acquire_ms` cell's, searched globally.
    fn acquire(&mut self, phonemes: &[DecodedPhoneme]) -> Vec<PositionEvent> {
        self.trim_history();
        for ph in phonemes {
            self.observe(ph);
            let p = ph.p.chars().next().unwrap_or('\0');
            if let Some((name, _)) = self.hear(p, None, f64::NAN) {
                self.forget();
                self.phrase_cut = self.observed.len();
                self.basmala_heard = self.basmala_heard || name == "basmala";
                self.takbir_heard = self.takbir_heard || name == "takbir";
            }
        }
        let first = self.pushes == 0;
        self.pushes += 1;
        if !first && !self.phrase_list.is_empty() {
            self.collapse_repeat();
        }
        let mut events = self.evaluate(false);
        if self.locked_on.is_none() {
            events.extend(self.evaluate_suffix(phonemes.len()));
        }
        if let Some(lock) = self.locked_on.clone() {
            self.lock_event = events.last().cloned();
            self.start_local(&lock);
        }
        events
    }

    fn end_local(&mut self) -> Vec<PositionEvent> {
        let time_ms = self.time_ms();
        // The search never committed. The anchor was held; give it up now.
        if self.holding.is_some() {
            self.holding = None;
            return vec![self.lost_event(time_ms)];
        }
        // Nothing followed the lock: its event is still the answer.
        if self.local.is_some() && !self.emitted_since_lock {
            let mut e = self.lock_event.clone().unwrap();
            e.time_ms = time_ms;
            return vec![e];
        }
        let mut f = self.last.clone().unwrap();
        f.time_ms = time_ms;
        vec![f]
    }

    fn validate(&self, e: &PhonemeEvidence) -> Result<(), String> {
        if e.inventory != self.index.inventory_id {
            return Err(format!("Evidence inventory \"{}\" does not match index inventory \"{}\"", e.inventory, self.index.inventory_id));
        }
        if let Some(f) = self.frame_ms {
            if e.frame_ms as i64 != f {
                return Err(format!("Frame stride changed from {f} ms to {} ms within a session", e.frame_ms));
            }
        }
        for ph in &e.phonemes {
            let mut cs = ph.p.chars();
            match (cs.next(), cs.next()) {
                (Some(c), None) if self.index.has_token(c) => {}
                _ => return Err(format!("Phoneme \"{}\" is not in inventory \"{}\"", ph.p, self.index.inventory_id)),
            }
        }
        Ok(())
    }

    pub fn push(&mut self, evidence: &PhonemeEvidence) -> Result<Vec<PositionEvent>, String> {
        let mut evidence = evidence.clone();
        if let Some(b) = self.index.boundary {
            let had = evidence.phonemes.iter().any(|p| p.p.chars().next() == Some(b));
            if had {
                let (keep, bounds): (Vec<_>, Vec<_>) = evidence.phonemes.into_iter().partition(|p| p.p.chars().next() != Some(b));
                evidence.phonemes = keep;
                self.boundary_frames.extend(bounds.iter().map(|p| p.start));
                let n = self.boundary_frames.len();
                if n > 512 {
                    self.boundary_frames.drain(..n - 512);
                }
            }
        }
        self.validate(&evidence)?;
        self.frame_ms = Some(evidence.frame_ms as i64);
        if self.local.is_some() || self.reacquiring {
            return Ok(self.follow(&evidence.phonemes));
        }
        let Some(acquire_ms) = self.acquire_ms.filter(|&m| m > 0) else {
            return Ok(self.acquire(&evidence.phonemes));
        };
        let frame_ms = evidence.frame_ms as i64;
        let mut events = Vec::new();
        let phs = &evidence.phonemes;
        for i in 0..phs.len() {
            let at = (phs[i].start * frame_ms).div_euclid(acquire_ms);
            while at > self.cell_at && self.local.is_none() {
                let cell = std::mem::take(&mut self.cell);
                events.extend(self.acquire(&cell));
                self.cell_at += 1;
            }
            if self.local.is_some() {
                events.extend(self.follow(&phs[i..]));
                return Ok(events);
            }
            self.cell.push(phs[i].clone());
        }
        let complete = evidence.decoded_to.map_or(0, |d| (d * frame_ms).div_euclid(acquire_ms));
        while complete > self.cell_at && self.local.is_none() {
            let cell = std::mem::take(&mut self.cell);
            events.extend(self.acquire(&cell));
            self.cell_at += 1;
        }
        Ok(events)
    }

    pub fn end(&mut self) -> Vec<PositionEvent> {
        if self.local.is_none() && !self.reacquiring {
            let cell = std::mem::take(&mut self.cell);
            let mut events = if cell.is_empty() { vec![] } else { self.acquire(&cell) };
            if self.local.is_some() {
                events.extend(self.end_local());
            } else {
                events.extend(self.evaluate(true));
            }
            return events;
        }
        self.end_local()
    }
}
