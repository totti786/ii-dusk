//! Types and constants of the checker. Port of the top of `engine/checker.ts` (checker.ts:115-280).

use crate::events::ErrClass;
use crate::fuzzy::UNIT;
use crate::reference::Ph;

pub const JUMP: f64 = 2.0 * UNIT;
pub const LEAD: f64 = 1.0;
pub const PHRASE: f64 = 1.0 / 64.0;
pub const WRONG: f64 = 0.3;
pub const SOFT: f64 = 3.0;
pub const HELD: f64 = 2.0;
pub const MIN_HARD: i64 = 2;
pub const MIN_ADDED: i64 = 3;
pub const MIN_COVERAGE: f64 = 0.5;
pub const ONSET: i64 = 3;
pub const HISTORY: i64 = 160;
pub const AFTER_DROP: i64 = 24;
pub const MAX_WINDOW: i64 = 240;
pub const KEEP: i64 = 120;
pub const AHEAD_AYAHS: i64 = 2;
pub const PHRASE_MAX_COST: f64 = 0.3;
pub const JUMP_WORDS: i64 = 4;
pub const FITS_PASSAGE: f64 = 0.35;
pub const SUPPORT: f64 = 10.0;
pub const UNSURE: f64 = 0.8;
pub const SUFFIX_HOLD_MS: i64 = (1 + 2) * 2 * 40;
pub const CONSONANTS: &str = "ءبتثجحخدذرزسشصضطظعغفقكلمنهوي";

pub fn is_consonant(c: char) -> bool {
    CONSONANTS.contains(c)
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Manner {
    Nasal,
    Liquid,
    Obstruent,
    Glide,
}

pub fn manner(c: char) -> Option<Manner> {
    use Manner::*;
    Some(match c {
        'ن' | 'م' | 'ں' | '۾' => Nasal,
        'ر' | 'ل' => Liquid,
        'و' | 'ي' => Glide,
        'ء' | 'ب' | 'ت' | 'ث' | 'ج' | 'ح' | 'خ' | 'د' | 'ذ' | 'ز' | 'س' | 'ش' | 'ص' | 'ض' | 'ط' | 'ظ' | 'ع' | 'غ' | 'ف' | 'ق' | 'ك' | 'ه' => Obstruent,
        _ => return None,
    })
}

/// Saktah and waqf tokens the listener can emit.
pub fn is_pause_token(c: char) -> bool {
    matches!(c, 'ؙ' | 'ۜ')
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Step {
    Diag { r: i64, obs: i64 },
    Del { r: i64 },
    Ins { at: i64, obs: i64 },
    Lead { obs: i64 },
    Jump,
}

/// An evidence phoneme; `junk` once it is known to be part of a non-Quran phrase.
#[derive(Clone, Debug)]
pub struct Heard {
    pub p: char,
    pub start: i64,
    pub end: i64,
    pub conf: f64,
    pub junk: bool,
}

#[derive(Clone, Debug)]
pub struct Visit {
    pub word: i64,
    pub covered: f64,
    pub consumed: i64,
    pub cost: f64,
    pub hard: f64,
    pub kept: i64,
    pub obs_from: i64,
    pub obs_to: i64,
    pub step_from: Option<i64>,
    pub step_to: Option<i64>,
}

#[derive(Clone, Debug)]
pub struct HeardUnion {
    pub obs_from: i64,
    pub obs_to: i64,
    pub observed: Ph,
}

#[derive(Clone, Debug)]
pub struct PhrasePath {
    pub written: Ph,
    pub alt: Ph,
    pub need: f64,
}

#[derive(Clone, Debug)]
pub struct Issue {
    pub cls: ErrClass,
    pub word: i64,
    pub last: i64,
    pub obs_from: i64,
    pub obs_to: i64,
    pub observed: Option<Ph>,
    pub heard_union: Option<HeardUnion>,
    pub support_range: Option<(i64, i64)>,
    pub word_local: bool,
    pub pair: Option<Ph>,
    pub pair_onset: bool,
    pub phrase: Option<PhrasePath>,
    pub lexicon: bool,
    pub madd: bool,
    pub string_path: bool,
    pub manner: bool,
}

impl Issue {
    pub fn new(cls: ErrClass, word: i64, last: i64, obs_from: i64, obs_to: i64) -> Self {
        Issue {
            cls,
            word,
            last,
            obs_from,
            obs_to,
            observed: None,
            heard_union: None,
            support_range: None,
            word_local: false,
            pair: None,
            pair_onset: false,
            phrase: None,
            lexicon: false,
            madd: false,
            string_path: false,
            manner: false,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Open {
    pub id: String,
    pub issue: Issue,
    pub since_ms: i64,
    pub occurrence: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct AyahSpan {
    pub word_from: i64,
    pub word_to: i64,
    pub frame_from: i64,
    pub frame_to: i64,
}

#[derive(Clone, Debug)]
pub struct MaddHit {
    pub word: i64,
    pub frame: i64,
    pub span: i64,
    pub cons_obs: i64,
    pub hamza_obs: i64,
    pub pause: bool,
    pub matched: bool,
}

pub struct Frozen {
    pub o: Open,
    pub sure: bool,
}

/// `Array.prototype.slice` semantics, including negative indices.
pub fn js_slice<T>(v: &[T], a: i64, b: i64) -> &[T] {
    let n = v.len() as i64;
    let f = |x: i64| if x < 0 { (n + x).max(0) } else { x.min(n) };
    let (a, b) = (f(a), f(b));
    if a >= b { &v[0..0] } else { &v[a as usize..b as usize] }
}
