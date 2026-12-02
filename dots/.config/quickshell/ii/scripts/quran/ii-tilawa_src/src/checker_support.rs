//! Small helpers the checker uses. Ports of `mushaf-marks`, `ayah-ledger`, `seam-excision`, `madd-drops`,
//! `formula-slots` and `boundary-windows`.

use crate::ctc::PosteriorFrames;
use crate::reference::{Ph, ReferenceIndex};
use crate::slots::letter_skeleton;
use std::collections::{HashMap, HashSet};

// ---- mushaf-marks ----

fn decode_b64(b64: &str) -> Vec<u8> {
    const ALPHA: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = Vec::with_capacity(b64.len() * 3 / 4);
    let (mut buf, mut bits) = (0u32, 0u32);
    for c in b64.bytes() {
        let Some(v) = ALPHA.iter().position(|&a| a == c) else { continue };
        buf = (buf << 6) | v as u32;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 255) as u8);
        }
    }
    out
}

fn bit(table: &[u8], i: i64) -> bool {
    if i < 0 {
        return false;
    }
    let byte = (i >> 3) as usize;
    byte < table.len() && (table[byte] >> (i & 7)) & 1 == 1
}

pub struct MushafMarks {
    waqf: Vec<u8>,
    proclitic: Vec<u8>,
}

impl MushafMarks {
    pub fn load() -> Self {
        MushafMarks {
            waqf: decode_b64(include_str!("../data/waqf.b64")),
            proclitic: decode_b64(include_str!("../data/proclitic.b64")),
        }
    }
    /// The word a pause sign follows.
    pub fn waqf_marked(&self, word: i64) -> bool {
        bit(&self.waqf, word)
    }
    /// A word whose first morph segment is a one-letter prefix and whose phonemes start with that consonant.
    pub fn proclitic_onset(&self, word: i64) -> bool {
        bit(&self.proclitic, word)
    }
}

// ---- ayah-ledger ----

/// One closed hypothesis over stored posteriors: ayahs in mushaf order, each word a contiguous repeat arc and each
/// ayah one too.
pub fn hypothesis(ayahs: &[Vec<Ph>], id_of: &dyn Fn(char) -> usize) -> (Vec<usize>, Vec<(i64, i64)>) {
    let mut ids: Vec<usize> = Vec::new();
    let mut repeats: Vec<(i64, i64)> = Vec::new();
    fn span(ids: &[usize], repeats: &mut Vec<(i64, i64)>, start: usize) {
        if ids.len() as i64 - 1 >= start as i64 {
            repeats.push((start as i64, ids.len() as i64 - 1));
        }
    }
    for words in ayahs {
        let ayah_start = ids.len();
        for word in words {
            if word.is_empty() {
                continue;
            }
            let start = ids.len();
            for &p in word {
                ids.push(id_of(p));
            }
            if ids.len() > start {
                span(&ids, &mut repeats, start);
            }
        }
        if ids.len() > ayah_start {
            span(&ids, &mut repeats, ayah_start);
        }
    }
    (ids, repeats)
}

/// How many nats the in-order text with `ayahs[drop]` removed beats the text that keeps it, on frames `[from, to)`.
/// Positive means the ayah is absent. None when either sum is impossible.
pub fn absence_margin(
    frames: &mut PosteriorFrames,
    id_of: &dyn Fn(char) -> usize,
    ayahs: &[Vec<Ph>],
    drop: i64,
    from: i64,
    to: i64,
) -> Option<f64> {
    if drop < 0 || drop as usize >= ayahs.len() || to <= from {
        return None;
    }
    let (read_ids, read_rep) = hypothesis(ayahs, id_of);
    let kept: Vec<Vec<Ph>> = ayahs.iter().enumerate().filter(|(i, _)| *i != drop as usize).map(|(_, a)| a.clone()).collect();
    let (skip_ids, skip_rep) = hypothesis(&kept, id_of);
    if read_ids.is_empty() || skip_ids.is_empty() {
        return None;
    }
    let read_nll = frames.nll(&read_ids, from, to, &read_rep, None);
    let skip_nll = frames.nll(&skip_ids, from, to, &skip_rep, None);
    if !skip_nll.is_finite() {
        return if read_nll.is_finite() { Some(f64::NEG_INFINITY) } else { None };
    }
    if !read_nll.is_finite() {
        return Some(f64::INFINITY);
    }
    Some(read_nll - skip_nll)
}

// ---- seam-excision ----

/// A held nasal after phones tentatively excised as surplus is a stopped nun, not the previous word's tail.
pub fn surplus_nasal(raw: &[char]) -> Ph {
    let excluded = |c: char| matches!(c, 'ۦ' | 'ۥ' | 'ں' | '۾' | 'ڇ' | 'ؙ' | 'ۜ');
    let mut out = Vec::with_capacity(raw.len());
    let mut i = 0;
    while i < raw.len() {
        if !excluded(raw[i]) && i + 1 < raw.len() && raw[i + 1] == 'ں' {
            out.push(raw[i]);
            out.push('ن');
            i += 1;
            while i < raw.len() && raw[i] == 'ں' {
                i += 1;
            }
        } else {
            out.push(raw[i]);
            i += 1;
        }
    }
    out
}

/// Closed read versus each neighbour omitted, on the same remaining frames. Each word may use its canonical or pausal
/// form. The third word is right context, not another neighbour being certified.
pub fn excised_neighbour_margins(
    frames: &mut PosteriorFrames,
    id_of: &dyn Fn(char) -> usize,
    forms: &[Vec<Ph>],
    from: i64,
    to: i64,
    cut: (i64, i64),
) -> Option<[f64; 2]> {
    if forms.len() != 3
        || forms.iter().any(|f| f.is_empty())
        || from < frames.start_frame()
        || to > frames.end_frame()
        || cut.0 < from
        || cut.1 > to
        || cut.1 <= cut.0
    {
        return None;
    }
    let mut best = |drop: i64, frames: &mut PosteriorFrames| -> f64 {
        let mut nll = f64::INFINITY;
        let mut paths: Vec<Vec<Ph>> = vec![vec![]];
        for i in 0..forms.len() {
            if i as i64 == drop {
                continue;
            }
            let prev = std::mem::take(&mut paths);
            for path in &prev {
                for form in &forms[i] {
                    let mut p = path.clone();
                    p.push(form.clone());
                    paths.push(p);
                }
            }
        }
        let _ = &mut nll;
        for path in &paths {
            // Singleton groups give exactly the ledger's word-repeat arcs.
            let groups: Vec<Vec<Ph>> = path.iter().map(|p| vec![p.clone()]).collect();
            let (ids, repeats) = hypothesis(&groups, id_of);
            nll = nll.min(frames.nll(&ids, from, to, &repeats, Some(cut)));
        }
        nll
    };
    let read = best(-1, frames);
    if !read.is_finite() {
        return None;
    }
    Some([best(0, frames) - read, best(1, frames) - read])
}

// ---- madd-drops ----

pub fn is_madd_letter(p: char) -> bool {
    matches!(p, 'ا' | 'ۦ' | 'ۥ' | 'A' | 'I' | 'U')
}
fn is_consonant(c: char) -> bool {
    "ءبتثجحخدذرزسشصضطظعغفقكلمنهوي".contains(c)
}

fn trail(ph: &[char]) -> usize {
    let mut n = 0;
    while n < ph.len() && is_madd_letter(ph[ph.len() - 1 - n]) {
        n += 1;
    }
    n
}

/// Last consonant of the word once its final madd run is set aside. Returns the index (possibly start - 1).
pub fn stem_consonant(phonemes: &[char], start: usize, end: usize) -> i64 {
    let mut i = end as i64 - 1;
    while i >= start as i64 && is_madd_letter(phonemes[i as usize]) {
        i -= 1;
    }
    while i >= start as i64 && !is_consonant(phonemes[i as usize]) {
        i -= 1;
    }
    i
}

pub struct MaddDrop {
    /// The hamza-initial word that follows.
    pub next: usize,
    /// Phonemes of the shorter word at the parallel ayah.
    pub alt: Ph,
}

pub struct MaddSites {
    /// Word index to the hamza word after it. Connected madd munfasil, from the written phonemes.
    pub munfasil: HashMap<usize, usize>,
    pub drops: HashMap<usize, MaddDrop>,
}

pub fn madd_sites(index: &ReferenceIndex) -> MaddSites {
    let mut sites = MaddSites { munfasil: HashMap::new(), drops: HashMap::new() };
    let text = &index.word_text;
    if text.is_empty() || text.len() != index.words.len() {
        return sites;
    }
    let skel: Vec<Ph> = text.iter().map(|t| letter_skeleton(t).chars().collect()).collect();
    let phone: Vec<&[char]> = index.words.iter().map(|w| &index.phonemes[w.start..w.end]).collect();
    let attested: HashSet<&Ph> = skel.iter().collect();
    let mut grams: HashMap<Vec<&Ph>, Vec<usize>> = HashMap::new();
    for i in 0..index.words.len().saturating_sub(3) {
        if index.words[i].surah != index.words[i + 3].surah {
            continue;
        }
        grams.entry(skel[i..i + 4].iter().collect()).or_default().push(i);
    }
    for i in 0..index.words.len().saturating_sub(1) {
        let ph = phone[i];
        if trail(ph) == 0 {
            continue;
        }
        let (w, n) = (&index.words[i], &index.words[i + 1]);
        if n.surah != w.surah || n.ayah != w.ayah || phone[i + 1].first() != Some(&'ء') {
            continue;
        }
        sites.munfasil.insert(i, i + 1);
        let sk = &skel[i];
        let Some(&last) = sk.last() else { continue };
        if !"اوي".contains(last) {
            continue;
        }
        let short: Ph = sk[..sk.len() - 1].to_vec();
        if short.is_empty() || !attested.contains(&short) {
            continue;
        }
        if i + 3 >= index.words.len() || index.words[i + 3].surah != w.surah {
            continue;
        }
        let mut key: Vec<&Ph> = vec![&short];
        key.extend(skel[i + 1..i + 4].iter());
        let mut alt: Ph = vec![];
        for &j in grams.get(&key).into_iter().flatten() {
            let there = &index.words[j];
            if there.surah == w.surah && there.ayah == w.ayah {
                continue;
            }
            let alt_ph = phone[j];
            if alt_ph.is_empty() || trail(alt_ph) > 0 {
                continue;
            }
            alt = alt_ph.to_vec();
            break;
        }
        if !alt.is_empty() {
            sites.drops.insert(i, MaddDrop { next: i + 1, alt });
        }
    }
    sites
}

// ---- formula-slots ----

/// Pausal fillers of an ayah's final word after the identical two-word lead.
pub fn formula_slots(index: &ReferenceIndex) -> HashMap<usize, Vec<Ph>> {
    let mut slots: HashMap<usize, Vec<Ph>> = HashMap::new();
    let text = &index.word_text;
    if text.is_empty() || text.len() != index.words.len() {
        return slots;
    }
    let skel: Vec<String> = text.iter().map(|t| letter_skeleton(t)).collect();
    let mut groups: HashMap<(String, String), Vec<usize>> = HashMap::new();
    for i in 2..index.words.len() {
        let word = &index.words[i];
        let lead = &index.words[i - 2];
        if let Some(next) = index.words.get(i + 1) {
            if next.surah == word.surah && next.ayah == word.ayah {
                continue;
            }
        }
        if lead.surah != word.surah || lead.ayah != word.ayah {
            continue;
        }
        if index.words[i - 2..=i].iter().any(|w| w.start == w.end) {
            continue;
        }
        groups.entry((skel[i - 2].clone(), skel[i - 1].clone())).or_default().push(i);
    }
    for group in groups.values() {
        for &i in group {
            let mut forms: Vec<Ph> = Vec::new();
            for &j in group {
                if skel[i] == skel[j] {
                    continue;
                }
                let w = &index.words[j];
                let f = index.phonemes[w.start..w.end].to_vec();
                if !forms.contains(&f) {
                    forms.push(f);
                }
            }
            if !forms.is_empty() {
                slots.insert(i, forms);
            }
        }
    }
    slots
}

// ---- boundary-windows ----

/// Legal pronunciations of one word: connected, then (`ref-v3`) pausal, wasl into the next ayah, and isolated.
pub fn legal_forms(index: &ReferenceIndex, wi: usize) -> Vec<Ph> {
    let w = &index.words[wi];
    let own = index.phonemes[w.start..w.end].to_vec();
    if index.boundary.is_none() {
        return vec![own];
    }
    let mut all = vec![own];
    all.extend(index.waqf_forms.get(wi).cloned().unwrap_or_default());
    if let Some(Some(wasl)) = index.wasl_forms.get(wi) {
        if !wasl.is_empty() {
            all.push(wasl.clone());
        }
    }
    all.extend(index.word_forms.get(wi).cloned().unwrap_or_default());
    let mut out: Vec<Ph> = Vec::new();
    for f in all {
        if !out.contains(&f) {
            out.push(f);
        }
    }
    out
}

/// Readings of the words `ws` in order: the canonical one, each word in `vary` swapped to each of its legal forms, and
/// the first and last swapped together. At most `cap`, canonical first.
pub fn legal_readings(index: &ReferenceIndex, ws: &[usize], vary: &HashSet<usize>, cap: usize) -> Vec<Ph> {
    let base: Vec<Ph> = ws.iter().map(|&wi| index.phonemes[index.words[wi].start..index.words[wi].end].to_vec()).collect();
    let mut out: Vec<Ph> = Vec::new();
    let mut add = |p: Ph, out: &mut Vec<Ph>| {
        if !out.contains(&p) {
            out.push(p);
        }
    };
    add(base.concat(), &mut out);
    for (i, &wi) in ws.iter().enumerate() {
        if vary.contains(&wi) {
            for f in legal_forms(index, wi) {
                let r: Ph = base.iter().enumerate().flat_map(|(j, b)| if j == i { f.clone() } else { b.clone() }).collect();
                add(r, &mut out);
            }
        }
    }
    if ws.len() > 1 && vary.contains(&ws[0]) && vary.contains(&ws[ws.len() - 1]) {
        for f in legal_forms(index, ws[0]) {
            for g in legal_forms(index, ws[ws.len() - 1]) {
                let r: Ph = base
                    .iter()
                    .enumerate()
                    .flat_map(|(j, b)| if j == 0 { f.clone() } else if j == ws.len() - 1 { g.clone() } else { b.clone() })
                    .collect();
                add(r, &mut out);
            }
        }
    }
    out.truncate(cap);
    out
}

/// Flank windows to score an error over: the decoded `[f0, f1)`, the same with each edge snapped to the nearest heard
/// `|` boundary within `snap` frames, and their intersection. Distinct, at least 2 frames, inside `[lo, hi)`.
pub fn boundary_windows(f0: i64, f1: i64, boundaries: &[i64], snap: i64, max: usize, lo: i64, hi: i64) -> Vec<(i64, i64)> {
    let to = |f: i64| {
        let (mut best, mut gap) = (f, snap + 1);
        for &b in boundaries {
            if (b - f).abs() < gap {
                gap = (b - f).abs();
                best = b;
            }
        }
        best
    };
    let (s0, s1) = (to(f0), to(f1));
    let mut out = vec![(f0, f1)];
    for w in [(s0, s1), (f0.max(s0), f1.min(s1))] {
        if out.len() >= max {
            break;
        }
        if w.1 - w.0 < 2 || w.0 < lo || w.1 > hi {
            continue;
        }
        if !out.iter().any(|&(a, b)| a == w.0 && b == w.1) {
            out.push(w);
        }
    }
    out
}
