//! Attested parallel phrases. Port of `engine/parallel-phrases.ts` (`parallelPaths`, constants).

use crate::reference::{Ph, ReferenceIndex};
use crate::slots::letter_skeleton;
use indexmap::IndexMap;
use std::collections::{HashMap, HashSet};

/// Nats by which an attested parallel phrase must beat the written phrase on the CTC forward sum.
pub const PHRASE_SWITCH: f64 = 4.0;
/// Mean probability of the best non-blank token, on frames the blank does not own, below which the window is not a
/// heard phrase.
pub const PHRASE_PEAK: f64 = 0.1;
const PHRASE: usize = 4;

fn is_mark(c: char) -> bool {
    "َُِ۪ۦۥاـؙۜ".contains(c)
}
fn consonants(p: &[char]) -> Ph {
    p.iter().copied().filter(|&c| !is_mark(c)).collect()
}

pub struct ParallelPath {
    pub start: usize,
    pub word: usize,
    pub written: Ph,
    pub alt: Ph,
    pub alt_word: Ph,
}

/// Every 4-word mushaf phrase whose interior word has another attested completion, keyed by that word.
pub fn parallel_paths(index: &ReferenceIndex) -> HashMap<usize, Vec<ParallelPath>> {
    let mut map: HashMap<usize, Vec<ParallelPath>> = HashMap::new();
    let text = &index.word_text;
    if text.is_empty() || text.len() != index.words.len() {
        return map;
    }
    let skel: Vec<String> = text.iter().map(|t| letter_skeleton(t)).collect();
    let phone: Vec<Ph> = index.words.iter().map(|w| index.phonemes[w.start..w.end].to_vec()).collect();
    // Key order of the JS Map is insertion order, and it decides the order of each word's path list.
    let mut groups: IndexMap<(usize, Vec<&String>, Vec<&String>), Vec<usize>> = IndexMap::new();
    let n = index.words.len();
    let mut i = 0;
    while i + PHRASE <= n {
        if index.words[i].surah == index.words[i + PHRASE - 1].surah && !phone[i..i + PHRASE].iter().any(|p| p.is_empty()) {
            for j in 1..PHRASE - 1 {
                let key = (j, skel[i..i + j].iter().collect::<Vec<_>>(), skel[i + j + 1..i + PHRASE].iter().collect::<Vec<_>>());
                groups.entry(key).or_default().push(i);
            }
        }
        i += 1;
    }
    let mut seen: HashSet<(usize, usize, Ph)> = HashSet::new();
    for ((j, _, _), starts) in &groups {
        let j = *j;
        let mut by: IndexMap<&String, Vec<&Ph>> = IndexMap::new();
        for &s in starts {
            let set = by.entry(&skel[s + j]).or_default();
            if !set.contains(&&phone[s + j]) {
                set.push(&phone[s + j]);
            }
        }
        if by.len() < 2 {
            continue;
        }
        for &s in starts {
            let mine = consonants(&phone[s + j]);
            let written: Ph = phone[s..s + PHRASE].concat();
            for (k, forms) in &by {
                if **k == skel[s + j] {
                    continue;
                }
                for alt_word in forms {
                    if consonants(alt_word) == mine || **alt_word == phone[s + j] {
                        continue;
                    }
                    if !seen.insert((s, j, (*alt_word).clone())) {
                        continue;
                    }
                    let mut alt: Ph = phone[s..s + j].concat();
                    alt.extend_from_slice(alt_word);
                    alt.extend(phone[s + j + 1..s + PHRASE].concat());
                    map.entry(s + j).or_default().push(ParallelPath {
                        start: s,
                        word: s + j,
                        written: written.clone(),
                        alt,
                        alt_word: (*alt_word).clone(),
                    });
                }
            }
        }
    }
    map
}

pub fn min_gap_frames(frame_ms: f64) -> i64 {
    1i64.max(((0.3 * 1000.0) / frame_ms).round() as i64)
}
