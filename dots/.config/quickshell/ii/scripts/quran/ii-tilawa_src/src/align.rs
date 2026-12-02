//! Unit-cost Levenshtein alignment. Port of `engine/align.ts`.

#[derive(Clone, Debug, PartialEq)]
pub enum Op {
    Match { r: char, ref_at: i64, obs_at: usize },
    Sub { r: char, obs: char, ref_at: i64, obs_at: usize },
    Del { r: char, ref_at: i64 },
    Ins { obs: char, obs_at: usize },
}

impl Op {
    pub fn is_match(&self) -> bool {
        matches!(self, Op::Match { .. })
    }
}

/// Unit-cost Levenshtein alignment of observed phonemes against a reference span.
pub fn align(r: &[char], obs: &[char]) -> Vec<Op> {
    let (n, m) = (r.len(), obs.len());
    let w = m + 1;
    let mut d = vec![0u32; (n + 1) * w];
    let at = |i: usize, j: usize| i * w + j;
    for i in 0..=n {
        d[at(i, 0)] = i as u32;
    }
    for j in 0..=m {
        d[at(0, j)] = j as u32;
    }
    for i in 1..=n {
        for j in 1..=m {
            let diag = d[at(i - 1, j - 1)] + u32::from(r[i - 1] != obs[j - 1]);
            d[at(i, j)] = diag.min(d[at(i - 1, j)] + 1).min(d[at(i, j - 1)] + 1);
        }
    }
    let mut ops = Vec::new();
    let (mut i, mut j) = (n, m);
    while i > 0 || j > 0 {
        if i > 0 && j > 0 && d[at(i, j)] == d[at(i - 1, j - 1)] + u32::from(r[i - 1] != obs[j - 1]) {
            ops.push(if r[i - 1] == obs[j - 1] {
                Op::Match { r: r[i - 1], ref_at: i as i64 - 1, obs_at: j - 1 }
            } else {
                Op::Sub { r: r[i - 1], obs: obs[j - 1], ref_at: i as i64 - 1, obs_at: j - 1 }
            });
            i -= 1;
            j -= 1;
        } else if i > 0 && d[at(i, j)] == d[at(i - 1, j)] + 1 {
            ops.push(Op::Del { r: r[i - 1], ref_at: i as i64 - 1 });
            i -= 1;
        } else {
            ops.push(Op::Ins { obs: obs[j - 1], obs_at: j - 1 });
            j -= 1;
        }
    }
    ops.reverse();
    ops
}
