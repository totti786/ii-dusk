//! Levenshtein distance and opcodes that break ties exactly as python-Levenshtein (rapidfuzz) does.

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tag {
    Equal,
    Replace,
    Insert,
    Delete,
}

pub type Op = (Tag, usize, usize, usize, usize);

pub fn distance(a: &[char], b: &[char]) -> usize {
    let mut row: Vec<usize> = (0..=b.len()).collect();
    for (i, ca) in a.iter().enumerate() {
        let mut diag = row[0];
        row[0] = i + 1;
        for (j, cb) in b.iter().enumerate() {
            let up = row[j + 1];
            row[j + 1] = if ca == cb { diag } else { 1 + diag.min(up).min(row[j]) };
            diag = up;
        }
    }
    row[b.len()]
}

pub fn opcodes(a: &[char], b: &[char]) -> Vec<Op> {
    let prefix = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let suffix = a[prefix..].iter().rev().zip(b[prefix..].iter().rev()).take_while(|(x, y)| x == y).count();
    let s = &a[prefix..a.len() - suffix];
    let t = &b[prefix..b.len() - suffix];
    let (n, m) = (s.len(), t.len());
    let w = m + 1;
    let mut d = vec![0u32; (n + 1) * w];
    for j in 0..=m {
        d[j] = j as u32;
    }
    for i in 1..=n {
        d[i * w] = i as u32;
        for j in 1..=m {
            let sub = d[(i - 1) * w + j - 1] + u32::from(s[i - 1] != t[j - 1]);
            d[i * w + j] = sub.min(d[(i - 1) * w + j] + 1).min(d[i * w + j - 1] + 1);
        }
    }
    // the edits, last first, as (tag, source position, destination position)
    let mut edits: Vec<(Tag, usize, usize)> = Vec::new();
    let (mut i, mut j) = (n, m);
    while i > 0 && j > 0 {
        if d[i * w + j] == d[(i - 1) * w + j] + 1 {
            i -= 1;
            edits.push((Tag::Delete, i, j));
        } else {
            j -= 1;
            if j > 0 && d[i * w + j] + 1 == d[(i - 1) * w + j] {
                edits.push((Tag::Insert, i, j));
            } else {
                i -= 1;
                if s[i] != t[j] {
                    edits.push((Tag::Replace, i, j));
                }
            }
        }
    }
    while i > 0 {
        i -= 1;
        edits.push((Tag::Delete, i, j));
    }
    while j > 0 {
        j -= 1;
        edits.push((Tag::Insert, i, j));
    }
    edits.reverse();
    let mut out: Vec<Op> = Vec::new();
    let (mut x, mut y) = (0, 0);
    let mut k = 0;
    while k < edits.len() {
        let (tag, p, q) = edits[k];
        let (p, q) = (p + prefix, q + prefix);
        if p > x || q > y {
            out.push((Tag::Equal, x, p, y, q));
            x = p;
            y = q;
        }
        let (mut p2, mut q2) = (x, y);
        while k < edits.len() && edits[k].0 == tag && edits[k].1 + prefix == p2 && edits[k].2 + prefix == q2 {
            p2 += usize::from(tag != Tag::Insert);
            q2 += usize::from(tag != Tag::Delete);
            k += 1;
        }
        out.push((tag, x, p2, y, q2));
        x = p2;
        y = q2;
    }
    if x < a.len() || y < b.len() {
        out.push((Tag::Equal, x, a.len(), y, b.len()));
    }
    out
}
