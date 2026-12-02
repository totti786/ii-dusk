//! The rule engine of HisnLabs/tajweed-v2 (imam.py, Apache-2.0), Hafs only: what the model heard (Quran phonetic
//! script) against what a correct recitation of the same words sounds like, as per-word remarks. The expected script
//! comes precomputed per word (tools/gen_tajweed_ref.py). All positions count characters.

use super::lev::{self, Tag};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

const ONSET: usize = 3;
const TIME_SIX: f64 = 8.3;
const TIME_FIVE: f64 = 7.0;

fn is_long(c: char) -> bool {
    matches!(c, 'ا' | 'ۥ' | 'ۦ')
}
fn is_haraka(c: char) -> bool {
    matches!(c, '\u{64e}' | '\u{64f}' | '\u{650}')
}

/// A tagged madd or qalqalah of one word: offset, length, rule, golden counts, the repeated character.
#[derive(Deserialize, Clone)]
pub struct Tagged(i64, usize, String, i64, String);

#[derive(Deserialize, Clone)]
pub struct Form(String, Vec<Tagged>, u8);

/// A word inside a breath, opening one, closing one, alone; the last three only where they differ.
#[derive(Deserialize)]
pub struct Word(Form, Option<Form>, Option<Form>, Option<Form>);

#[derive(Deserialize)]
pub struct Table {
    pub ayahs: HashMap<String, Vec<Word>>,
}

#[derive(Clone, PartialEq, Debug)]
enum Kind {
    Madd,
    Qalqalah,
    Ikhfa,
    Iqlab,
    Ghunnah,
    IdghamGhunnah,
    Idgham,
    Shadda,
}

#[derive(Clone)]
struct Unit {
    s: usize,
    e: usize,
    kind: Kind,
    word: usize,
    golden: i64,
    rule: String,
    ch: char,
}

#[derive(Clone)]
pub struct Ref {
    pub phonemes: Vec<char>,
    spans: Vec<(usize, usize)>,
    units: Vec<Unit>,
    /// Per word: its index in the passage (a word repeated after a stop appears twice)
    pub index: Vec<usize>,
    /// Positions in the word list where a breath ends
    ends: Vec<usize>,
}

/// (allowed counts, Arabic name, English name)
fn madd(rule: &str) -> (&'static [i64], &'static str, &'static str) {
    match rule {
        "MonfaselMaddRule" => (&[2, 4, 5], "المد المنفصل", "separated madd (munfasil)"),
        "MottaselMaddRule" => (&[4, 5, 6], "المد المتصل", "joined madd (muttasil)"),
        "MottaselMaddPauseRule" => (&[4, 5, 6], "المد المتصل وقفا", "joined madd at a stop"),
        "LazemMaddRule" => (&[6], "المد اللازم", "necessary madd (lazim)"),
        "AaredMaddRule" => (&[2, 4, 6], "المد العارض للسكون", "madd before a stop (ʿarid)"),
        "LeenMaddRule" => (&[2, 4, 6], "مد اللين", "soft madd (lin)"),
        "BadalMadd" => (&[2], "مد البدل", "madd after a hamza (badal)"),
        "LeenHamzaMadd" => (&[4, 6], "مد اللين المهموز", "soft madd before a hamza (lin)"),
        _ => (&[2], "المد الطبيعي", "natural madd"),
    }
}

fn counts_ar(n: i64) -> String {
    match n {
        0 => "بلا مد".into(),
        2 => "حركتان".into(),
        3 => "ثلاث حركات".into(),
        4 => "أربع حركات".into(),
        5 => "خمس حركات".into(),
        6 => "ست حركات".into(),
        _ => format!("{n} حركات"),
    }
}

/// The expected recitation of `words[a..b]` read in one breath.
pub fn expected(words: &[Word], a: usize, b: usize) -> Ref {
    let mut ph: Vec<char> = Vec::new();
    let mut spans = Vec::with_capacity(b - a);
    let mut vanishing = Vec::with_capacity(b - a);
    let mut units: Vec<Unit> = Vec::new();
    let mut tagged: Vec<(usize, usize, &Tagged)> = Vec::new();
    for i in a..b {
        let w = &words[i];
        let form = if b - a == 1 {
            w.3.as_ref()
        } else if i == a {
            w.1.as_ref()
        } else if i == b - 1 {
            w.2.as_ref()
        } else {
            None
        }
        .unwrap_or(&w.0);
        let start = ph.len();
        ph.extend(form.0.chars());
        spans.push((start, ph.len()));
        vanishing.push(form.2 != 0);
        for t in &form.1 {
            tagged.push((i - a, start, t));
        }
    }
    let n = ph.len();
    let word_at = |i: usize| spans.iter().position(|&(x, y)| x <= i && i < y).unwrap_or(spans.len() - 1);
    let mut ruled = vec![false; n];
    for (word, start, t) in tagged {
        let s = (start as i64 + t.0).max(0) as usize;
        let e = (s + t.1).min(n);
        let kind = if t.2 == "Qalqalah" { Kind::Qalqalah } else { Kind::Madd };
        ruled[s.min(e)..e].iter_mut().for_each(|r| *r = true);
        units.push(Unit { s, e, kind, word, golden: t.3, rule: t.2.clone(), ch: t.4.chars().next().unwrap_or('ا') });
    }
    let mut i = 0;
    while i < n {
        let mut j = i;
        while j < n && ph[j] == ph[i] {
            j += 1;
        }
        let (c, len, w) = (ph[i], j - i, word_at(i));
        if !ruled[i] {
            let prev = if i > 0 { word_at(i - 1) } else { w };
            let mut add = |kind: Kind, word: usize, golden: i64| units.push(Unit { s: i, e: j, kind, word, golden, rule: String::new(), ch: c });
            if c == 'ں' {
                add(Kind::Ikhfa, w, len as i64);
            } else if c == '۾' {
                add(Kind::Iqlab, w, len as i64);
            } else if matches!(c, 'ن' | 'م') && len >= 3 {
                if prev != w && vanishing[prev] {
                    add(Kind::IdghamGhunnah, prev, len as i64);
                } else {
                    add(Kind::Ghunnah, w, len as i64);
                }
            } else if matches!(c, 'ي' | 'و') && len >= 3 {
                add(Kind::IdghamGhunnah, w, len as i64);
            } else if !is_long(c) && !is_haraka(c) && len == 2 {
                if i == spans[w].0 && prev != w && vanishing[prev] {
                    add(Kind::Idgham, prev, 2);
                } else {
                    add(Kind::Shadda, w, 2);
                }
            }
        }
        i = j;
    }
    units.sort_by_key(|u| u.s);
    let count = spans.len();
    Ref { phonemes: ph, spans, units, index: (0..count).collect(), ends: vec![count - 1] }
}

fn join(parts: &[(Ref, usize)]) -> Ref {
    let mut out = Ref { phonemes: Vec::new(), spans: Vec::new(), units: Vec::new(), index: Vec::new(), ends: Vec::new() };
    for (r, a) in parts {
        let (o, w0) = (out.phonemes.len(), out.index.len());
        out.index.extend((0..r.index.len()).map(|k| a + k));
        out.spans.extend(r.spans.iter().map(|&(x, y)| (x + o, y + o)));
        out.units.extend(r.units.iter().map(|u| Unit { s: u.s + o, e: u.e + o, word: u.word + w0, ..u.clone() }));
        out.phonemes.extend_from_slice(&r.phonemes);
        out.ends.push(out.index.len() - 1);
    }
    out
}

/// The passage `words[from..to]` as the reciter delivered it: split into breaths wherever a stop, possibly with a
/// restart a few words back, explains what was heard clearly better. `index` counts from `from`.
pub fn recited(words: &[Word], from: usize, to: usize, heard: &[char]) -> Ref {
    const BACK: usize = 4;
    const MARGIN: usize = 3;
    let words = &words[from..to];
    let mut cache: HashMap<(usize, usize), Ref> = HashMap::new();
    let mut cost = |phr: &[(usize, usize)]| {
        let mut ph = Vec::new();
        for &(a, b) in phr {
            ph.extend_from_slice(&cache.entry((a, b)).or_insert_with(|| expected(words, a, b)).phonemes);
        }
        lev::distance(&ph, heard)
    };
    let mut phr = vec![(0, words.len())];
    let mut best = cost(&phr);
    loop {
        let mut next: Option<(usize, Vec<(usize, usize)>)> = None;
        for (i, &(a, b)) in phr.iter().enumerate() {
            for k in a + 1..b {
                for j in (a + 1).max(k.saturating_sub(BACK))..=k {
                    let mut cand = phr[..i].to_vec();
                    cand.push((a, k));
                    cand.push((j, b));
                    cand.extend_from_slice(&phr[i + 1..]);
                    let c = (cost(&cand), cand);
                    if next.as_ref().map_or(true, |n| c < *n) {
                        next = Some(c);
                    }
                }
            }
        }
        match next {
            Some((c, new)) if c + MARGIN <= best => {
                best = c;
                phr = new;
            }
            _ => break,
        }
    }
    let parts: Vec<(Ref, usize)> = phr.iter().map(|&(a, b)| (expected(words, a, b), a)).collect();
    join(&parts)
}

/// `b[i]`: the position in the heard script that corresponds to position `i` of the expected one
fn boundaries(ops: &[lev::Op], n: usize, m: usize) -> Vec<usize> {
    let mut b = vec![0usize; n + 1];
    for &(_, i1, i2, j1, j2) in ops {
        for k in i1..=i2 {
            b[k] = j1 + if i2 > i1 { (((k - i1) * (j2 - j1)) as f64 / (i2 - i1) as f64).round_ties_even() as usize } else { 0 };
        }
    }
    b[n] = m;
    b
}

/// The run of `c` found in `heard[a..b]`, grown over its neighbours: (length, start, end)
fn run_of(heard: &[char], a: usize, b: usize, c: char) -> (i64, usize, usize) {
    let b = b.min(heard.len());
    let Some(k) = (a..b).find(|&x| heard[x] == c) else { return (0, a, a) };
    let (mut s, mut e) = (k, k);
    while s > 0 && heard[s - 1] == c {
        s -= 1;
    }
    while e < heard.len() && heard[e] == c {
        e += 1;
    }
    ((e - s) as i64, s, e)
}

fn duration(heard: &[char], times: &[f64], s: usize, e: usize) -> f64 {
    let a = if s > 0 && is_haraka(heard[s - 1]) { times[s - 1] } else { times[s] };
    (times[e.min(times.len() - 1)] - a).max(0.0)
}

/// Seconds per count, from the natural madds of this phrase or of the session
fn pace(r: &Ref, heard: &[char], b: &[usize], times: &[f64], session: &mut Vec<f64>) -> Option<f64> {
    if times.len() != heard.len() + 1 {
        return None;
    }
    let mut nat = Vec::new();
    for u in &r.units {
        if u.kind == Kind::Madd && u.rule == "NormalMaddRule" && !r.ends.contains(&u.word) {
            let (n, s, e) = run_of(heard, b[u.s].saturating_sub(1), b[u.e] + 1, u.ch);
            if (1..=3).contains(&n) {
                nat.push(duration(heard, times, s, e));
            }
        }
    }
    nat.retain(|d| 0.08 < *d && *d < 2.0);
    session.extend_from_slice(&nat);
    let extra = session.len().saturating_sub(40);
    session.drain(..extra);
    let mut src = if nat.len() >= 2 {
        nat
    } else if session.len() >= 3 {
        session.clone()
    } else {
        return None;
    };
    src.sort_by(f64::total_cmp);
    Some(src[src.len() / 2] / 2.0)
}

/// A sound without its length: runs collapsed, the length marks of madd and ghunnah removed
fn strip_len(s: &[char]) -> Vec<char> {
    let mut out: Vec<char> = Vec::new();
    for &c in s {
        if out.last() != Some(&c) {
            out.push(c);
        }
    }
    out.retain(|&c| !is_long(c) && !matches!(c, 'ں' | 'ڇ' | '۾'));
    out
}

#[derive(Serialize, Clone, Debug)]
pub struct Note {
    pub rule: String,
    /// "jali": a clear mistake; "khafi": a fine point
    pub severity: &'static str,
    pub en: String,
    pub ar: String,
}

fn note(rule: &str, severity: &'static str, en: String, ar: String) -> Note {
    Note { rule: rule.into(), severity, en, ar }
}

fn vowel(c: char) -> (&'static str, &'static str) {
    match c {
        '\u{64e}' => ("فتحة", "a (fatha)"),
        '\u{64f}' => ("ضمة", "u (damma)"),
        _ => ("كسرة", "i (kasra)"),
    }
}

fn text(s: &[char]) -> String {
    s.iter().collect()
}

/// Per word of `r`: the remarks. `probs` is the model's confidence per heard symbol, `times` their times (plus the end
/// of the last), `session` the natural madds heard so far.
pub fn listen(r: &Ref, heard: &[char], probs: &[f64], times: &[f64], session: &mut Vec<f64>, min_prob: f64, min_jali: f64) -> Vec<Vec<Note>> {
    let words = r.spans.len();
    let ops = lev::opcodes(&r.phonemes, heard);
    let b = boundaries(&ops, r.phonemes.len(), heard.len());
    let mut notes: Vec<Vec<Note>> = vec![Vec::new(); words];
    let mut covered = vec![false; r.phonemes.len()];
    let unsure = |hs: usize, he: usize, thr: f64| {
        if probs.is_empty() {
            return false;
        }
        let a = hs.saturating_sub(1);
        let z = (he + 1).min(probs.len());
        a < z && probs[a..z].iter().copied().fold(f64::MAX, f64::min) < thr
    };
    let more_nun = |u: &Unit, hs: usize, he: usize| {
        heard[hs.saturating_sub(2)..he.max(hs.saturating_sub(2))].iter().filter(|&&c| c == 'ن').count()
            > r.phonemes[u.s.saturating_sub(2)..u.e].iter().filter(|&&c| c == 'ن').count()
    };
    let has = |a: usize, z: usize, c: char| {
        let z = z.min(heard.len());
        a < z && heard[a..z].contains(&c)
    };
    let mut seen: Vec<(String, Vec<(usize, i64)>)> = Vec::new();
    let unit = pace(r, heard, &b, times, session);
    for u in &r.units {
        covered[u.s..u.e].iter_mut().for_each(|c| *c = true);
        let (hs, he) = (b[u.s], b[u.e]);
        let quiet = unsure(hs, he, min_prob);
        let mut add = |n: Note| {
            if !quiet {
                notes[u.word].push(n);
            }
        };
        match u.kind {
            Kind::Madd => {
                let (mut n, rs, re) = run_of(heard, hs.saturating_sub(1), he + 1, u.ch);
                if u.rule.starts_with("Leen") && n > 0 {
                    n += 1;
                }
                let sym = n;
                let (allowed, name_ar, name_en) = madd(&u.rule);
                let shown = if n == 0 { 0 } else if n <= 3 { 2 } else if n <= 5 { 4 } else { 6 };
                if let Some(per) = unit.filter(|p| *p > 0.0) {
                    if n == 4 || n == 5 {
                        let tc = duration(heard, times, rs, re) / per;
                        n = if tc >= TIME_SIX { 6 } else if tc >= TIME_FIVE { 5 } else { 4 };
                    }
                }
                let near = allowed.iter().copied().min_by_key(|a| (a - n).abs()).unwrap_or(2);
                let _ = shown;
                match seen.iter_mut().find(|s| s.0 == u.rule) {
                    Some(s) => s.1.push((u.word, sym)),
                    None => seen.push((u.rule.clone(), vec![(u.word, sym)])),
                }
                if n == 0 && !u.rule.starts_with("Leen") {
                    add(note(&u.rule, "jali", format!("{name_en} dropped: the vowel must be lengthened"), format!("{name_ar}: المد محذوف")));
                } else if (n - near).abs() > 1 && !quiet {
                    let want = if allowed.contains(&u.golden) { u.golden } else { near };
                    let how = if n > near { "long" } else { "short" };
                    add(note(&u.rule, "khafi", format!("{name_en} too {how}: {n} counts instead of {want} counts"),
                        format!("{name_ar}: {} بدل {}", counts_ar(n), counts_ar(want))));
                }
            }
            Kind::Qalqalah => {
                if !has(hs.saturating_sub(1), he + 1, 'ڇ') {
                    let letter = if u.s > 0 { r.phonemes[u.s - 1].to_string() } else { String::new() };
                    add(note("qalqalah", "khafi", format!("qalqalah missing on {letter}: let it bounce"), format!("القلقلة غير ظاهرة على {letter}")));
                }
            }
            Kind::Ikhfa => {
                let (n, _, _) = run_of(heard, hs, he.max(hs + 1), 'ں');
                if n == 0 && has(hs, he + 1, 'ن') {
                    add(note("ikhfa", "khafi", "ikhfaʾ: the nun was pronounced clearly; hide it with ghunnah".into(), "إخفاء: أظهرتَ النون، والصواب إخفاؤها مع الغنة".into()));
                } else if n > 0 && n < u.golden - 1 {
                    add(note("ikhfa", "khafi", "ikhfaʾ: the ghunnah is too short".into(), "إخفاء: الغنة قصيرة".into()));
                }
            }
            Kind::Iqlab => {
                if !has(hs.saturating_sub(1), he + 1, '۾') {
                    add(note("iqlab", "khafi", "iqlab: the nun becomes a hidden mim with ghunnah before ب".into(), "إقلاب: تُقلب النون ميمًا مخفاة مع الغنة".into()));
                }
            }
            Kind::Ghunnah | Kind::IdghamGhunnah => {
                let (n, _, _) = run_of(heard, hs.saturating_sub(1), he + 1, u.ch);
                if u.kind == Kind::IdghamGhunnah && u.ch != 'ن' && more_nun(u, hs, he) {
                    add(note("idgham", "khafi", format!("idgham: the nun was pronounced; merge it into {}", u.ch), format!("إدغام: أظهرتَ النون، والصواب إدغامها في {}", u.ch)));
                } else if n < u.golden {
                    if u.kind == Kind::Ghunnah {
                        add(note("ghunnah", "khafi", "ghunnah too short: hold the nasal sound for 2 counts".into(), "الغنة ناقصة: أطِل الغنة حركتين".into()));
                    } else {
                        add(note("idgham_ghunnah", "khafi", "idgham with ghunnah: the ghunnah is missing".into(), "إدغام بغنة: الغنة ناقصة".into()));
                    }
                }
            }
            Kind::Shadda | Kind::Idgham => {
                let (n, _, _) = run_of(heard, hs.saturating_sub(1), he + 1, u.ch);
                if u.kind == Kind::Idgham && more_nun(u, hs, he) {
                    add(note("idgham", "khafi", format!("idgham: the nun was pronounced; merge it into {}", u.ch), format!("إدغام: أظهرتَ النون، والصواب إدغامها في {}", u.ch)));
                } else if n == 1 {
                    add(note("shadda", "jali", format!("the shadda on {} was not pronounced", u.ch), format!("الشدة على {} غير ظاهرة", u.ch)));
                }
            }
        }
    }

    // whatever the rules did not explain: other letters, other vowels, dropped or added sounds
    for &(tag, i1, i2, j1, j2) in &ops {
        if tag == Tag::Equal {
            continue;
        }
        let (exp, got) = (&r.phonemes[i1..i2], &heard[j1..j2]);
        if i2 > i1 && covered[i1..i2].iter().all(|&c| c) && (got.is_empty() || got.iter().all(|&c| exp.contains(&c) || is_long(c) || matches!(c, 'ڇ' | 'ں' | '۾' | 'ن' | 'م'))) {
            continue;
        }
        if tag == Tag::Insert && r.units.iter().any(|u| u.kind == Kind::Madd && u.s <= i1 && i1 <= u.e && got.iter().all(|&c| c == u.ch)) {
            continue;
        }
        let w = r.spans.iter().position(|&(a, z)| a <= i1 && i1 < z).unwrap_or(words - 1);
        if i1 < ONSET {
            continue;
        }
        let (e_core, g_core) = (strip_len(exp), strip_len(got));
        if e_core == g_core || unsure(j1, j2, min_jali) {
            continue;
        }
        if tag == Tag::Replace && e_core.len() == 1 && g_core.len() == 1 && is_haraka(e_core[0]) && is_haraka(g_core[0]) {
            let (want, heard_v) = (vowel(e_core[0]), vowel(g_core[0]));
            notes[w].push(note("vowel", "jali", format!("wrong vowel: {} instead of {}", heard_v.1, want.1), format!("الحركة: {} بدل {}", heard_v.0, want.0)));
        } else if tag == Tag::Replace {
            notes[w].push(note("letter", "jali", format!("pronounced {} instead of {}", text(got), text(exp)), format!("نطقتَ {} بدل {}", text(got), text(exp))));
        } else if tag == Tag::Delete {
            if exp.len() == 1 && (is_long(exp[0]) || is_haraka(exp[0])) {
                continue;
            }
            notes[w].push(note("dropped", "jali", format!("a sound was dropped: {}", text(exp)), format!("سقط حرف: {}", text(exp))));
        } else {
            if i1 == 0 || i1 == r.phonemes.len() {
                continue;
            }
            if got.iter().all(|&c| is_long(c)) {
                if got.len() >= 2 {
                    notes[w].push(note("madd_added", "khafi", "a vowel lengthened where there is no madd".into(), "مد زائد في غير موضعه".into()));
                }
                continue;
            }
            if got.len() == 1 && is_haraka(got[0]) {
                continue;
            }
            notes[w].push(note("added", "jali", format!("an extra sound: {}", text(got)), format!("زيادة: {}", text(got))));
        }
    }

    // a word whose sounds are (almost) all missing was skipped
    for (k, &(a, z)) in r.spans.iter().enumerate() {
        if z > a && b[z] as i64 - b[a] as i64 <= ((z - a) / 4) as i64 {
            notes[k] = vec![note("word", "jali", "this word was not heard".into(), "لم تُقرأ هذه الكلمة".into())];
        }
    }

    // the same kind of madd keeps the same length through the recitation
    for (rule, list) in &seen {
        if matches!(rule.as_str(), "MonfaselMaddRule" | "MottaselMaddRule" | "AaredMaddRule" | "BadalMadd") && list.len() >= 2 {
            let lens: Vec<i64> = list.iter().map(|x| x.1).filter(|&n| n != 0).collect();
            let (Some(&hi), Some(&lo)) = (lens.iter().max(), lens.iter().min()) else { continue };
            if hi - lo >= 2 {
                let mean = (lens.iter().sum::<i64>() as f64 / lens.len() as f64).round_ties_even() as i64;
                let mut worst = list[0];
                for &x in list {
                    if (x.1 - mean).abs() > (worst.1 - mean).abs() {
                        worst = x;
                    }
                }
                let (_, name_ar, name_en) = madd(rule);
                let all = lens.iter().map(i64::to_string).collect::<Vec<_>>().join(" / ");
                notes[worst.0].push(note(&format!("{rule}:uneven"), "khafi", format!("{name_en}: keep the same length every time ({all})"), format!("{name_ar}: سوِّ بين المدود ({all})")));
            }
        }
    }
    notes
}
