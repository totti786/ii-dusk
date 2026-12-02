//! Slot-differing parallel spans (runs of ayahs copied elsewhere with at most one different word each) and the
//! continuation decision that picks which copy a reciter is in. Port of `engine/slot-spans.ts` and `letterSkeleton`.

use crate::fuzzy::{deletion_cost, insertion_cost, sub_cost, UNIT};
use crate::reference::ReferenceIndex;
use indexmap::IndexMap;
use std::collections::HashMap;

/// Letter skeleton of a mushaf word: diacritics off, alef and alif maqsura folded.
pub fn letter_skeleton(word: &str) -> String {
    word.chars()
        .filter(|&c| !(c == '\u{0640}' || ('\u{064B}'..='\u{065F}').contains(&c) || c == '\u{0670}' || ('\u{06D6}'..='\u{06ED}').contains(&c)))
        .map(|c| match c {
            'ٱ' | 'أ' | 'إ' | 'آ' => 'ا',
            'ى' => 'ي',
            c => c,
        })
        .collect()
}

/// A run of ayahs, four words or longer, copied elsewhere in the mushaf with at most one different word in each ayah
/// and at least one such slot.
#[derive(Clone, Debug)]
pub struct SlotSpan {
    /// Word index of each member's first word.
    pub starts: Vec<usize>,
    /// Words in the run. The same for every member.
    pub length: usize,
    /// Word offsets that differ between members.
    pub slots: Vec<usize>,
}

struct AyahSk {
    surah: u32,
    ayah: u32,
    lo: usize,
    n: usize,
    sk: Vec<String>,
}

fn compat(ayahs: &[AyahSk], i: usize, j: usize) -> Option<Vec<usize>> {
    let (a, b) = (ayahs.get(i)?, ayahs.get(j)?);
    if a.n != b.n || a.n == 0 {
        return None;
    }
    let diffs: Vec<usize> = (0..a.n).filter(|&k| a.sk[k] != b.sk[k]).collect();
    (diffs.len() <= 1).then_some(diffs)
}

fn consecutive(ayahs: &[AyahSk], prev: usize, next: usize) -> bool {
    match (ayahs.get(prev), ayahs.get(next)) {
        (Some(a), Some(b)) => a.surah == b.surah && b.ayah == a.ayah + 1,
        _ => false,
    }
}

pub fn span_id(span: &SlotSpan) -> String {
    format!("{}:{}", span.starts.iter().map(|s| s.to_string()).collect::<Vec<_>>().join(","), span.length)
}

/// The longest span that contains `word`, if several copies of a refrain cover it.
pub fn longest_span_at(spans: &[SlotSpan], word: usize) -> Option<&SlotSpan> {
    let mut best: Option<&SlotSpan> = None;
    for span in spans {
        if !span.starts.iter().any(|&st| word >= st && word < st + span.length) {
            continue;
        }
        if best.map_or(true, |b| span.length > b.length) {
            best = Some(span);
        }
    }
    best
}

pub fn slot_spans(index: &ReferenceIndex) -> Vec<SlotSpan> {
    let text = &index.word_text;
    if text.len() != index.words.len() {
        return vec![];
    }
    let mut ayahs: Vec<AyahSk> = Vec::new();
    let mut lo = 0;
    let mut i = 0;
    while i < index.words.len() {
        let w = &index.words[i];
        let mut j = i + 1;
        while j < index.words.len() && index.words[j].surah == w.surah && index.words[j].ayah == w.ayah {
            j += 1;
        }
        let sk = (i..j).map(|k| letter_skeleton(&text[k])).collect();
        ayahs.push(AyahSk { surah: w.surah, ayah: w.ayah, lo, n: j - i, sk });
        lo = j;
        i = j;
    }

    let mut groups: IndexMap<String, Vec<usize>> = IndexMap::new();
    for (i, a) in ayahs.iter().enumerate() {
        for k in 0..a.n {
            let key = format!("{}\0{}\0{}\0{}", a.n, k, a.sk[..k].join("\0"), a.sk[k + 1..].join("\0"));
            groups.entry(key).or_default().push(i);
        }
    }

    let mut runs: IndexMap<String, SlotSpan> = IndexMap::new();
    for idxs in groups.values() {
        let mut uniq = idxs.clone();
        uniq.sort_unstable();
        uniq.dedup();
        for a in 0..uniq.len() {
            for b in a + 1..uniq.len() {
                let Some(diff) = compat(&ayahs, uniq[a], uniq[b]) else { continue };
                if diff.len() != 1 {
                    continue;
                }
                let (mut i, mut j) = (uniq[a], uniq[b]);
                while i > 0 && j > 0 && consecutive(&ayahs, i - 1, i) && consecutive(&ayahs, j - 1, j) && compat(&ayahs, i - 1, j - 1).is_some() {
                    i -= 1;
                    j -= 1;
                }
                let mut slots = Vec::new();
                let (mut words, mut ii, mut jj, mut ayahs_n) = (0usize, i, j, 0usize);
                while ii < ayahs.len() && jj < ayahs.len() {
                    if ayahs_n > 0 && (!consecutive(&ayahs, ii - 1, ii) || !consecutive(&ayahs, jj - 1, jj)) {
                        break;
                    }
                    let Some(d) = compat(&ayahs, ii, jj) else { break };
                    for k in d {
                        slots.push(words + k);
                    }
                    words += ayahs[ii].n;
                    ayahs_n += 1;
                    ii += 1;
                    jj += 1;
                }
                if words < 4 || slots.is_empty() {
                    continue;
                }
                let mut starts = vec![ayahs[i].lo, ayahs[j].lo];
                starts.sort_unstable();
                let span = SlotSpan { starts, length: words, slots };
                runs.insert(span_id(&span), span);
            }
        }
    }
    runs.into_values().collect()
}

pub struct WordFit {
    pub edits: f64,
    pub phones: usize,
    pub end: usize,
}

/// Min plain-edit cost of aligning the whole of `word` to any substring of `heard`, using the tracker's word costs.
pub fn word_substring_cost(word: &[char], heard: &[char], tail: bool) -> Option<WordFit> {
    if word.is_empty() || heard.is_empty() {
        return None;
    }
    let (n, m) = (word.len(), heard.len());
    let mut best = f64::INFINITY;
    let (mut phones, mut end) = (0usize, 0usize);
    for s in 0..m {
        let len = m - s;
        let mut prev = vec![f64::INFINITY; len + 1];
        prev[0] = 0.0;
        for i in 1..=n {
            let mut cur = vec![f64::INFINITY; len + 1];
            cur[0] = prev[0] + deletion_cost(word, i - 1);
            for j in 1..=len {
                let h = heard[s + j - 1];
                let sub = prev[j - 1] + sub_cost(word[i - 1], h);
                let del = prev[j] + deletion_cost(word, i - 1);
                let ins = cur[j - 1] + insertion_cost(word, i, h, n);
                cur[j] = sub.min(del).min(ins);
            }
            prev = cur;
        }
        for j in 1..=len {
            if (!tail || s + j + 2 >= m) && prev[j] < best {
                best = prev[j];
                phones = j;
                end = s + j;
            }
        }
    }
    if !best.is_finite() {
        return None;
    }
    Some(WordFit { edits: best / UNIT, phones, end })
}

pub struct ContinuationPick {
    pub id: usize,
    pub edits: f64,
    pub phones: usize,
}

struct Scored {
    id: usize,
    edits: f64,
    phones: usize,
    per: f64,
}

/// Which member's next word the heard phones are. The current member wins when it fits and nobody beats it by
/// `margin`. Another member wins only when the current word does not fit and that one member does, ahead by the
/// margin. Otherwise wait.
pub fn continuation_decision(
    heard: &[char],
    candidates: &[(usize, Vec<char>)],
    current: usize,
    margin: &dyn Fn(f64) -> f64,
    max_cost: f64,
) -> Option<ContinuationPick> {
    if heard.len() < 4 || candidates.len() < 2 {
        return None;
    }
    let mut scored: Vec<Scored> = Vec::new();
    for (id, phonemes) in candidates {
        if phonemes.is_empty() {
            return None;
        }
        let fit = word_substring_cost(phonemes, heard, true)?;
        scored.push(Scored { id: *id, edits: fit.edits, phones: fit.phones, per: fit.edits / phonemes.len() as f64 });
    }
    let cur = scored.iter().find(|s| s.id == current)?;
    let beats = |a: &Scored, b: &Scored| a.edits + margin((a.phones.max(1)) as f64) <= b.edits;
    if cur.per <= max_cost && scored.iter().all(|s| s.id == current || !beats(s, cur)) {
        return Some(ContinuationPick { id: current, edits: cur.edits, phones: cur.phones });
    }
    let winners: Vec<&Scored> = scored
        .iter()
        .filter(|s| s.id != current && s.per <= max_cost && beats(s, cur) && scored.iter().all(|o| o.id == s.id || beats(s, o)))
        .collect();
    if cur.per > max_cost && winners.len() == 1 {
        return Some(ContinuationPick { id: winners[0].id, edits: winners[0].edits, phones: winners[0].phones });
    }
    None
}

#[allow(dead_code)]
fn _unused(_: HashMap<u8, u8>) {}
