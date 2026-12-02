//! The memorization checker. A direct port of tilawa-core's `engine/checker.ts` (`createChecker`): the original is one
//! closure over a large block of mutable state, so here that state is `Checker`'s fields and each inner function a
//! method, in file order (parts 1-5 follow checker.ts line ranges). Parity first, no restructuring.

mod part1;
mod part2;
mod part3;
mod part4;
mod part5;
mod types;

use crate::checker_lexical::Lexical;
use crate::checker_support::{formula_slots, madd_sites, MaddSites, MushafMarks};
use crate::ctc::PosteriorFrames;
use crate::events::CheckerEvent;
use crate::gating::GatingConfig;
use crate::multihead::HeadFrames;
use crate::noisy_channel::{listener_channel, Channel};
use crate::parallel_phrases::{parallel_paths, ParallelPath};
use crate::reference::{normalize_phonemes_for_reference, Ph, Phrase, ReferenceIndex, WordRef};
use crate::slots::{slot_spans, span_id, SlotSpan};
use indexmap::{IndexMap, IndexSet};
use std::collections::{HashMap, HashSet};
use types::*;

#[derive(Clone, Copy, Debug)]
pub enum Confirm {
    /// After this many ms (the default is 2500).
    Delay(i64),
    /// Once the next word has begun.
    NextWord,
}

pub struct CheckerOptions<'p> {
    pub confirm: Option<Confirm>,
    pub count_resolved: bool,
    pub min_confidence: Option<f64>,
    pub finalise_free: Option<bool>,
    /// Non-Quran phrases: an inserted block that is one of these (or a basmala) is not an added word.
    pub phrases: &'p [Phrase],
    /// The passage the session declared (memorization).
    pub passage: Option<(WordRef, WordRef)>,
}

pub struct Checker<'a> {
    pub(crate) index: &'a ReferenceIndex,
    pub(crate) confirm: Confirm,
    pub(crate) min_confidence: f64,
    pub(crate) count_resolved: bool,
    pub(crate) finalise_free: bool,
    pub(crate) token_id: HashMap<char, usize>,
    pub(crate) boundary_token: Option<char>,
    pub(crate) frames: Option<PosteriorFrames>,
    pub(crate) support: f64,
    pub(crate) v3: bool,
    pub(crate) heads: HeadFrames,
    pub(crate) gating: GatingConfig,
    pub(crate) windows_cfg: bool,
    pub(crate) snap_frames: i64,
    pub(crate) max_windows: usize,
    pub(crate) flank_anchor: bool,
    pub(crate) occurrences_on: bool,
    pub(crate) boundary_frames: Vec<i64>,
    pub(crate) occurrence: u32,
    pub(crate) omission_channel: Channel,
    pub(crate) rank_omission: bool,
    pub(crate) lexical: Lexical<'a>,
    pub(crate) parallels: HashMap<usize, Vec<ParallelPath>>,
    pub(crate) madd: MaddSites,
    pub(crate) formulas: HashMap<usize, Vec<Ph>>,
    pub(crate) marks: MushafMarks,
    pub(crate) all_spans: Vec<SlotSpan>,
    pub(crate) span_ids: Vec<String>,
    pub(crate) span_by_id: HashMap<String, usize>,
    pub(crate) resolved_spans: HashSet<String>,
    pub(crate) watching: IndexSet<String>,
    pub(crate) cursor: i64,
    pub(crate) read_ayah: IndexMap<i64, AyahSpan>,
    pub(crate) locked_ayah: IndexMap<i64, AyahSpan>,
    pub(crate) settled: i64,
    pub(crate) lock_surah: i64,
    pub(crate) pending_gap: Option<(i64, i64)>,
    pub(crate) ledger_done: HashSet<i64>,
    pub(crate) ledger_issues: IndexMap<i64, Issue>,
    pub(crate) ledger_spans: IndexMap<i64, i64>,
    pub(crate) chunk_from: i64,
    pub(crate) frozen: IndexMap<i64, Frozen>,
    pub(crate) word_starts: HashSet<usize>,
    pub(crate) ayah_of: Vec<usize>,
    pub(crate) ayah_first: Vec<usize>,
    pub(crate) ayah_last: Vec<usize>,
    pub(crate) copy_text: HashSet<i64>,
    pub(crate) phrases: Vec<Ph>,
    pub(crate) latched: bool,
    pub(crate) passage: Option<(i64, i64)>,
    pub(crate) frame_ms: f64,
    pub(crate) now_ms: i64,
    pub(crate) tracker_locked: bool,
    pub(crate) declared: bool,
    pub(crate) obs: Vec<Heard>,
    pub(crate) past_madd: Vec<(i64, i64)>,
    pub(crate) anchor: Option<i64>,
    pub(crate) lead: i64,
    pub(crate) from_lock: bool,
    pub(crate) lo: i64,
    pub(crate) hi: i64,
    pub(crate) furthest: i64,
    pub(crate) open: IndexMap<i64, Open>,
    pub(crate) decided: HashSet<i64>,
    pub(crate) confirmed_skips: Vec<(i64, i64)>,
    pub(crate) emitted: Vec<CheckerEvent>,
    pub(crate) seq: u32,
    pub(crate) steps: Vec<Step>,
    pub(crate) cost_lo: i64,
    pub(crate) cost_hi: i64,
    pub(crate) del_cost: Vec<f64>,
    pub(crate) row_costs: HashMap<char, (Vec<f64>, Vec<f64>)>,
}

impl<'a> Checker<'a> {
    pub fn new(index: &'a ReferenceIndex, options: CheckerOptions) -> Self {
        let token_id: HashMap<char, usize> = index.tokens.iter().enumerate().map(|(i, &t)| (t, i + 1)).collect();
        let boundary_token = index.boundary;
        let boundary_id = boundary_token.and_then(|b| token_id.get(&b).copied());
        let v3 = boundary_token.is_some();
        let words = &index.words;
        let (mut ayah_of, mut ayah_first, mut ayah_last): (Vec<usize>, Vec<usize>, Vec<usize>) = (vec![], vec![], vec![]);
        for (i, w) in words.iter().enumerate() {
            let new_ayah = i == 0 || words[i - 1].surah != w.surah || words[i - 1].ayah != w.ayah;
            if new_ayah {
                ayah_first.push(i);
                ayah_last.push(i);
            }
            ayah_of.push(ayah_first.len() - 1);
            let k = ayah_first.len() - 1;
            ayah_last[k] = i;
        }
        let fatiha: Vec<&crate::reference::Word> = words.iter().filter(|w| w.surah == 1 && w.ayah == 1).collect();
        let mut phrases: Vec<Ph> = options.phrases.iter().map(|p| normalize_phonemes_for_reference(&p.p, index)).collect();
        phrases.push(index.phonemes[fatiha[0].start..fatiha.last().unwrap().end].to_vec());
        let all_spans = slot_spans(index);
        let span_ids: Vec<String> = all_spans.iter().map(span_id).collect();
        let span_by_id: HashMap<String, usize> = span_ids.iter().enumerate().map(|(i, s)| (s.clone(), i)).collect();
        let mut c = Checker {
            index,
            confirm: options.confirm.unwrap_or(Confirm::Delay(2500)),
            min_confidence: options.min_confidence.unwrap_or(0.6),
            count_resolved: options.count_resolved,
            finalise_free: options.finalise_free.unwrap_or(true),
            frames: Some(PosteriorFrames::new(index.tokens.len(), boundary_id)),
            support: SUPPORT,
            v3,
            heads: HeadFrames::new(boundary_id),
            gating: GatingConfig { absence_span_quality: v3, ..Default::default() },
            windows_cfg: v3,
            snap_frames: 3,
            max_windows: 3,
            flank_anchor: v3,
            occurrences_on: v3,
            boundary_frames: vec![],
            occurrence: 1,
            omission_channel: listener_channel(),
            rank_omission: true,
            lexical: Lexical::new(index),
            parallels: parallel_paths(index),
            madd: madd_sites(index),
            formulas: formula_slots(index),
            marks: MushafMarks::load(),
            all_spans,
            span_ids,
            span_by_id,
            resolved_spans: HashSet::new(),
            watching: IndexSet::new(),
            cursor: -1,
            read_ayah: IndexMap::new(),
            locked_ayah: IndexMap::new(),
            settled: -1,
            lock_surah: -1,
            pending_gap: None,
            ledger_done: HashSet::new(),
            ledger_issues: IndexMap::new(),
            ledger_spans: IndexMap::new(),
            chunk_from: 0,
            frozen: IndexMap::new(),
            word_starts: words.iter().map(|w| w.start).collect(),
            ayah_of,
            ayah_first,
            ayah_last,
            copy_text: HashSet::new(),
            phrases,
            latched: options.passage.is_none(),
            passage: None,
            frame_ms: 0.0,
            now_ms: 0,
            tracker_locked: false,
            declared: false,
            obs: vec![],
            past_madd: vec![],
            anchor: None,
            lead: 0,
            from_lock: false,
            lo: 0,
            hi: 0,
            furthest: -1,
            open: IndexMap::new(),
            decided: HashSet::new(),
            confirmed_skips: vec![],
            emitted: vec![],
            seq: 0,
            steps: vec![],
            cost_lo: -1,
            cost_hi: -1,
            del_cost: vec![],
            row_costs: HashMap::new(),
            boundary_token,
            token_id,
        };
        if let Some((from, to)) = options.passage {
            c.passage = Some((c.word_index(&from), c.word_index(&to)));
        }
        c.declared = c.passage.is_some();
        // Refrain words (an ayah whose letter text occurs again) and the shared words of a near-duplicate span.
        let mut skel: Vec<Ph> = vec![];
        let mut copies: HashMap<Ph, i64> = HashMap::new();
        for a in 0..c.ayah_first.len() {
            let t = c.ayah_text(a as i64);
            *copies.entry(t.clone()).or_insert(0) += 1;
            skel.push(t);
        }
        for a in 0..skel.len() {
            if copies.get(&skel[a]).copied().unwrap_or(0) > 1 {
                for w in c.ayah_first[a]..=c.ayah_last[a] {
                    c.copy_text.insert(w as i64);
                }
            }
        }
        for s in &c.all_spans {
            let slot: HashSet<usize> = s.slots.iter().copied().collect();
            for &st in &s.starts {
                for off in 0..s.length {
                    if !slot.contains(&off) {
                        c.copy_text.insert((st + off) as i64);
                    }
                }
            }
        }
        c
    }

    pub(super) fn verify_skips(&self) -> bool {
        self.v3 || self.heads.has_any()
    }

    pub(super) fn gating_on(&self) -> bool {
        self.gating.enabled == Some(true) || (self.gating.enabled.is_none() && self.heads.has_any())
    }
}
