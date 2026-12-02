//! Weighted phoneme costs and the semi-global substring alignment the tracker searches with.
//! Port of `engine/fuzzy.ts`; the arithmetic is kept identical (f64, same operation order) so ties break the same way.

use crate::align::Op;

/// Integer cost units; one plain edit costs `UNIT`.
pub const UNIT: f64 = 10.0;
const LENGTH_CHANGE: f64 = 2.0;
const CONFUSABLE: f64 = 5.0;
const SHORT_VOWEL: f64 = 5.0;
const WORD_BOUNDARY: char = '|';
/// Each plain edit adds this to the DP key, so equal weighted costs resolve to the path with fewer edits.
const EDIT: f64 = 1.0 / 1048576.0;
/// Starting inside a word: the clip was cut mid-word.
pub const MID_WORD_START: f64 = 10.0;

fn is_madd_letter(p: char) -> bool {
    matches!(p, 'ا' | 'ۦ' | 'ۥ' | 'A' | 'I' | 'U')
}
fn is_short_vowel(p: char) -> bool {
    matches!(p, '\u{064E}' | '\u{064F}' | '\u{0650}' | 'a' | 'i' | 'u')
}
fn is_ghunna_run(p: char) -> bool {
    matches!(p, 'ں' | '۾')
}
fn is_ghunna_doubled(p: char) -> bool {
    matches!(p, 'ن' | 'م')
}
fn confusable(a: char, b: char) -> bool {
    const PAIRS: [(char, char); 8] = [('ه', 'ح'), ('ع', 'ء'), ('ص', 'س'), ('ض', 'د'), ('ط', 'ت'), ('ق', 'ك'), ('ذ', 'ز'), ('ث', 'س')];
    PAIRS.iter().any(|&(x, y)| (a == x && b == y) || (a == y && b == x))
}

pub fn sub_cost(r: char, obs: char) -> f64 {
    if r == obs {
        return 0.0;
    }
    if confusable(r, obs) {
        return CONFUSABLE;
    }
    if is_short_vowel(r) && is_short_vowel(obs) {
        return SHORT_VOWEL;
    }
    UNIT
}

/// Whether a run of `p` that is `run` long before an edit and `run ± 1` after it is still the same sound.
fn is_lengthening(p: char, run: usize) -> bool {
    if is_madd_letter(p) || is_ghunna_run(p) {
        return run >= 2;
    }
    if is_ghunna_doubled(p) {
        return run >= 3;
    }
    false
}

/// Sounds whose held length varies between reciters.
pub fn is_held(p: char) -> bool {
    is_madd_letter(p) || is_ghunna_run(p)
}

/// Collapse held-sound runs so CTC scoring doesn't charge length.
pub fn collapse_held(tokens: &[char]) -> Vec<char> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        let mut j = i;
        while j < tokens.len() && tokens[j] == tokens[i] {
            j += 1;
        }
        let run = j - i;
        let keep = if is_held(tokens[i]) {
            1
        } else if is_ghunna_doubled(tokens[i]) && run >= 3 {
            2
        } else {
            run
        };
        for _ in 0..keep {
            out.push(tokens[i]);
        }
        i = j;
    }
    out
}

fn indel_cost(p: char, lengthening: bool) -> f64 {
    if lengthening || p == WORD_BOUNDARY {
        return LENGTH_CHANGE;
    }
    if is_short_vowel(p) {
        return SHORT_VOWEL;
    }
    UNIT
}

/// Length of the run of `s[k]` that contains `k`.
fn run_at(s: &[char], k: usize) -> usize {
    let (mut a, mut b) = (k, k);
    while a > 0 && s[a - 1] == s[k] {
        a -= 1;
    }
    while b + 1 < s.len() && s[b + 1] == s[k] {
        b += 1;
    }
    b - a + 1
}

/// Inserting `p` before `r[at]`: lengthening when it sits beside a reference run of `p`. Only `r` before `end` counts.
pub fn insertion_cost(r: &[char], at: usize, p: char, end: usize) -> f64 {
    let before = if at > 0 && r.get(at - 1) == Some(&p) { run_at(r, at - 1) } else { 0 };
    let after = if at < end && r.get(at) == Some(&p) { run_at(r, at) } else { 0 };
    indel_cost(p, is_lengthening(p, before.max(after) + 1))
}

/// Dropping `r[at]`: shortening when it's part of a held run.
pub fn deletion_cost(r: &[char], at: usize) -> f64 {
    indel_cost(r[at], is_lengthening(r[at], run_at(r, at)))
}

#[derive(Clone, Debug)]
pub struct SpanAlignment {
    /// Half-open phoneme range in the searched reference.
    pub start: usize,
    pub end: usize,
    /// Weighted cost in `UNIT`s, for ranking only.
    pub cost: f64,
    /// Unweighted phoneme edits along `path` divided by the matched reference length.
    pub per: f64,
    /// `ref_at` is relative to `start`.
    pub path: Vec<Op>,
}

#[derive(Default)]
pub struct AlignOptions<'a> {
    /// Per-phoneme decoder confidence. Leading observed phonemes can be dropped at `UNIT * conf` each.
    pub conf: Option<&'a [f64]>,
    /// Only allow starts where this holds. Other starts cost `MID_WORD_START`.
    pub strict_start: bool,
}

/// Semi-global weighted alignment of all of `obs` against a substring of `r[lo, hi)`.
/// Word starts (`is_start`) are free; its end is free so an in-progress word can match.
pub fn align_substring(
    r: &[char],
    lo: usize,
    hi: usize,
    obs: &[char],
    is_start: &dyn Fn(usize) -> bool,
    options: &AlignOptions,
) -> Option<SpanAlignment> {
    let inf = f64::INFINITY;
    let n = hi - lo;
    let m = obs.len();
    let w = m + 1;
    let mut d = vec![0.0f64; (n + 1) * w];
    let at = |i: usize, j: usize| i * w + j;
    let rr = |i: usize| r[lo + i - 1];
    let ins_cost = |i: usize, j: usize| insertion_cost(r, lo + i, obs[j - 1], hi) + EDIT;
    let del_cost = |i: usize| deletion_cost(r, lo + i - 1) + EDIT;
    let sub = |i: usize, j: usize| if rr(i) == obs[j - 1] { 0.0 } else { sub_cost(rr(i), obs[j - 1]) + EDIT };
    let start_cost = |i: usize| if is_start(lo + i) { 0.0 } else if options.strict_start { inf } else { MID_WORD_START };
    let mut skip = vec![inf; m + 1];
    skip[0] = 0.0;
    if let Some(conf) = options.conf {
        for j in 1..=m {
            skip[j] = skip[j - 1] + (UNIT * conf[j - 1]).round() + EDIT;
        }
    }
    let ins_base: Vec<f64> = (0..=m).map(|j| if j == 0 { 0.0 } else { indel_cost(obs[j - 1], false) + EDIT }).collect();
    for i in 0..=n {
        let start = start_cost(i);
        let row = i * w;
        d[row] = start;
        // Insertion before r[lo + i] only differs from its base cost beside a reference run of the same sound.
        let prev_c = if lo + i > 0 { Some(r[lo + i - 1]) } else { None };
        let next_c = if lo + i < hi { Some(r[lo + i]) } else { None };
        let del = if i > 0 { del_cost(i) } else { inf };
        for j in 1..=m {
            let c = obs[j - 1];
            let ins = if Some(c) == prev_c || Some(c) == next_c { ins_cost(i, j) } else { ins_base[j] };
            let mut best = (d[row + j - 1] + ins).min(start + skip[j]);
            if i > 0 {
                let s = if rr(i) == c { 0.0 } else { sub_cost(rr(i), c) + EDIT };
                best = best.min(d[row - w + j - 1] + s).min(d[row - w + j] + del);
            }
            d[row + j] = best;
        }
    }
    let mut end_i: Option<usize> = None;
    for i in 0..=n {
        if end_i.is_none() || d[at(i, m)] < d[at(end_i.unwrap(), m)] {
            end_i = Some(i);
        }
    }
    let end_i = end_i?;
    if d[at(end_i, m)] >= inf {
        return None;
    }
    let mut ops: Vec<Op> = Vec::new();
    let (mut i, mut j) = (end_i, m);
    while j > 0 {
        let here = d[at(i, j)];
        if here == start_cost(i) + skip[j] {
            // Dropped leading phonemes stay in the path as insertions so the PER still counts them.
            for k in (1..=j).rev() {
                ops.push(Op::Ins { obs: obs[k - 1], obs_at: k - 1 });
            }
            break;
        }
        if i > 0 && j > 0 && here == d[at(i - 1, j - 1)] + sub(i, j) {
            ops.push(if rr(i) == obs[j - 1] {
                Op::Match { r: rr(i), ref_at: i as i64 - 1, obs_at: j - 1 }
            } else {
                Op::Sub { r: rr(i), obs: obs[j - 1], ref_at: i as i64 - 1, obs_at: j - 1 }
            });
            i -= 1;
            j -= 1;
        } else if i > 0 && here == d[at(i - 1, j)] + del_cost(i) {
            ops.push(Op::Del { r: rr(i), ref_at: i as i64 - 1 });
            i -= 1;
        } else {
            ops.push(Op::Ins { obs: obs[j - 1], obs_at: j - 1 });
            j -= 1;
        }
    }
    ops.reverse();
    for o in ops.iter_mut() {
        match o {
            Op::Match { ref_at, .. } | Op::Sub { ref_at, .. } | Op::Del { ref_at, .. } => *ref_at -= i as i64,
            Op::Ins { .. } => {}
        }
    }
    let length = end_i - i;
    let edits = ops.iter().filter(|o| !o.is_match()).count();
    let per = if length > 0 { edits as f64 / length as f64 } else if edits > 0 { inf } else { 0.0 };
    Some(SpanAlignment { start: lo + i, end: lo + end_i, cost: d[at(end_i, m)].floor(), per, path: ops })
}
