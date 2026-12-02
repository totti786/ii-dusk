//! The reference index: every ayah's phonemes in mushaf order, words, grams and per-word forms. Port of the `ref-v3` path
//! of tilawa-core's `engine/reference.ts`. Phoneme strings are `Vec<char>`; every token is one BMP character, so a char
//! index equals the original's UTF-16 index.

use serde::Deserialize;
use std::collections::HashMap;

pub type Ph = Vec<char>;

pub fn chars(s: &str) -> Ph {
    s.chars().collect()
}
pub fn string(p: &[char]) -> String {
    p.iter().collect()
}

#[derive(Deserialize)]
struct AssetAux {
    gem: String,
    madd: String,
    tafkheem: String,
    ghunna: String,
    qalqalah: String,
}

#[derive(Deserialize)]
struct AssetAyah {
    s: u32,
    a: u32,
    w: Vec<String>,
    p: String,
    o: Vec<usize>,
    iso: Vec<Vec<String>>,
    waqf: Vec<Vec<String>>,
    we: String,
    aux: AssetAux,
}

#[derive(Deserialize)]
struct AssetInventory {
    id: String,
    compact_tokens: String,
}

#[derive(Deserialize)]
struct Asset {
    version: String,
    inventory: AssetInventory,
    ayahs: Vec<AssetAyah>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct WordRef {
    pub surah: u32,
    pub ayah: u32,
    pub word: u32,
}

#[derive(Clone, Debug)]
pub struct Word {
    pub surah: u32,
    pub ayah: u32,
    pub word: u32,
    pub start: usize,
    pub end: usize,
}

impl Word {
    pub fn wref(&self) -> WordRef {
        WordRef { surah: self.surah, ayah: self.ayah, word: self.word }
    }
}

#[derive(Default)]
pub struct Aux {
    pub gem: Ph,
    pub madd: Ph,
    pub tafkheem: Ph,
    pub ghunna: Ph,
    pub qalqalah: Ph,
}

pub const GRAM_SIZE: usize = 4;
pub const WORD_BOUNDARY: char = '|';

pub struct ReferenceIndex {
    pub version: String,
    pub inventory_id: String,
    /// Inventory tokens in the order CTC ids follow (id = position + 1).
    pub tokens: Vec<char>,
    pub phonemes: Ph,
    pub words: Vec<Word>,
    pub word_forms: Vec<Vec<Ph>>,
    pub isolated_word_forms: Vec<Ph>,
    pub word_text: Vec<String>,
    pub grams: HashMap<[char; GRAM_SIZE], Vec<usize>>,
    pub boundary: Option<char>,
    pub waqf_forms: Vec<Vec<Ph>>,
    pub wasl_forms: Vec<Option<Ph>>,
    pub aux: Aux,
    starts: Vec<usize>,
}

fn dedup(v: Vec<Ph>) -> Vec<Ph> {
    let mut out: Vec<Ph> = Vec::new();
    for x in v {
        if !x.is_empty() && !out.contains(&x) {
            out.push(x);
        }
    }
    out
}

impl ReferenceIndex {
    pub fn load(json: &[u8]) -> Result<Self, String> {
        let asset: Asset = serde_json::from_slice(json).map_err(|e| format!("reference: {e}"))?;
        let mut words = Vec::new();
        let (mut word_forms, mut isolated, mut waqf_forms, mut wasl_forms, mut word_text) =
            (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new());
        let mut aux = Aux::default();
        let mut phonemes: Ph = Vec::new();
        for ayah in &asset.ayahs {
            let p = chars(&ayah.p);
            let (gem, madd, taf, ghn, qal) = (
                chars(&ayah.aux.gem),
                chars(&ayah.aux.madd),
                chars(&ayah.aux.tafkheem),
                chars(&ayah.aux.ghunna),
                chars(&ayah.aux.qalqalah),
            );
            for (i, text) in ayah.w.iter().enumerate() {
                // `p` puts `|` between words; the word is everything up to it.
                let end = if i + 1 < ayah.o.len() { ayah.o[i + 1] - 1 } else { p.len() };
                let o = ayah.o[i];
                let connected: Ph = p[o..end].to_vec();
                let start = phonemes.len();
                phonemes.extend_from_slice(&connected);
                aux.gem.extend_from_slice(&gem[o..end]);
                aux.madd.extend_from_slice(&madd[o..end]);
                aux.tafkheem.extend_from_slice(&taf[o..end]);
                aux.ghunna.extend_from_slice(&ghn[o..end]);
                aux.qalqalah.extend_from_slice(&qal[o..end]);
                words.push(Word { surah: ayah.s, ayah: ayah.a, word: i as u32 + 1, start, end: phonemes.len() });
                let last = i == ayah.w.len() - 1;
                let we = chars(&ayah.we);
                let wasl = (last && !ayah.we.is_empty() && we != connected).then_some(we);
                let waqf: Vec<Ph> = ayah.waqf.get(i).map(|v| v.iter().map(|s| chars(s)).collect()).unwrap_or_default();
                let iso: Vec<Ph> = ayah.iso.get(i).map(|v| v.iter().map(|s| chars(s)).collect()).unwrap_or_default();
                let mut forms = vec![connected.clone()];
                forms.extend(waqf.iter().cloned());
                forms.extend(iso.iter().cloned());
                if let Some(w) = &wasl {
                    forms.push(w.clone());
                }
                word_forms.push(dedup(forms));
                isolated.push(iso.first().cloned().unwrap_or(connected));
                waqf_forms.push(waqf);
                wasl_forms.push(wasl);
                word_text.push(text.clone());
            }
        }
        let mut tokens: Vec<char> = Vec::new();
        for c in asset.inventory.compact_tokens.chars() {
            if !tokens.contains(&c) {
                tokens.push(c);
            }
        }
        let mut grams: HashMap<[char; GRAM_SIZE], Vec<usize>> = HashMap::new();
        for i in 0..phonemes.len().saturating_sub(GRAM_SIZE - 1) {
            let g: [char; GRAM_SIZE] = phonemes[i..i + GRAM_SIZE].try_into().unwrap();
            grams.entry(g).or_default().push(i);
        }
        let starts = words.iter().map(|w| w.start).collect();
        Ok(ReferenceIndex {
            version: asset.version,
            inventory_id: asset.inventory.id,
            tokens,
            phonemes,
            words,
            word_forms,
            isolated_word_forms: isolated,
            word_text,
            grams,
            boundary: Some(WORD_BOUNDARY),
            waqf_forms,
            wasl_forms,
            aux,
            starts,
        })
    }

    pub fn has_token(&self, c: char) -> bool {
        self.tokens.contains(&c)
    }

    /// CTC id of a token (1-based; 0 is blank).
    pub fn token_id(&self, c: char) -> Option<usize> {
        self.tokens.iter().position(|t| *t == c).map(|i| i + 1)
    }

    /// Index into `words` of the word covering a phoneme offset.
    pub fn word_at(&self, offset: usize) -> usize {
        let (mut lo, mut hi) = (0usize, self.starts.len() - 1);
        while lo < hi {
            let mid = (lo + hi + 1) >> 1;
            if self.starts[mid] <= offset {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        lo
    }

    pub fn word_ref(&self, i: usize) -> WordRef {
        self.words[i].wref()
    }
}

#[derive(Deserialize)]
struct PhraseAssetRaw {
    phrases: Vec<PhraseRaw>,
}
#[derive(Deserialize)]
struct PhraseRaw {
    name: String,
    p: String,
}

pub struct Phrase {
    pub name: String,
    pub p: Ph,
}

pub fn load_phrases(json: &[u8]) -> Result<Vec<Phrase>, String> {
    let a: PhraseAssetRaw = serde_json::from_slice(json).map_err(|e| format!("phrases: {e}"))?;
    Ok(a.phrases.into_iter().map(|p| Phrase { name: p.name, p: chars(&p.p) }).collect())
}

fn legacy_to_atomic(c: char) -> char {
    match c {
        '\u{064E}' => 'a',
        '\u{0650}' => 'i',
        '\u{064F}' => 'u',
        'ا' => 'A',
        'ۦ' => 'I',
        'ۥ' => 'U',
        'ٲ' => 'ء',
        '۾' => 'م',
        '\u{06EA}' => 'A',
        'ـ' => 'A',
        c => c,
    }
}

fn short_for_long(c: char) -> Option<char> {
    match c {
        'A' => Some('a'),
        'I' => Some('i'),
        'U' => Some('u'),
        _ => None,
    }
}

/// Convert legacy labels to the reference inventory. Atomic labels already in that inventory are preserved.
pub fn normalize_phonemes_for_reference(phonemes: &[char], index: &ReferenceIndex) -> Ph {
    if index.inventory_id != "tilawa-atomic-v3" || phonemes.iter().all(|p| index.has_token(*p)) {
        return phonemes.to_vec();
    }
    let mut out: Ph = Vec::new();
    for &raw in phonemes {
        let p = legacy_to_atomic(raw);
        if !index.has_token(p) || Some(p) == index.boundary {
            continue;
        }
        if let Some(s) = short_for_long(p) {
            if out.last() == Some(&s) {
                out.pop();
            }
        }
        if out.last() != Some(&p) {
            out.push(p);
        }
    }
    if out.is_empty() { phonemes.to_vec() } else { out }
}
