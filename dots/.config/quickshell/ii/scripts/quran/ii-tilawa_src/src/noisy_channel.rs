//! P(heard token | written phone) of the shipped listener, as a noisy channel. Port of `engine/noisy-channel.ts`
//! (`channelFromCounts`, `spanLogP`; `accumulateChannel` is training-time only).

use serde::Deserialize;
use std::collections::HashMap;

#[derive(Deserialize)]
pub struct ChannelCounts {
    pub phones: Vec<String>,
    pub sub: Vec<Vec<f64>>,
    pub del: Vec<f64>,
    pub ins: Vec<f64>,
    #[serde(rename = "nWritten")]
    pub n_written: f64,
    pub cut: f64,
}

/// Laplace mass on each unseen edit. Part of the estimator, not a placement margin.
const ALPHA: f64 = 0.5;
const NEG: f64 = -1e9;

pub struct Channel {
    pub n_phones: usize,
    pub index: HashMap<char, usize>,
    /// log P(heard | written), including the match.
    pub log_sub: Vec<Vec<f64>>,
    pub log_del: Vec<f64>,
    pub log_ins: Vec<f64>,
    pub cut: f64,
}

/// The shipped listener's measured channel; an empty phone list would leave the ranker off.
pub fn listener_channel() -> Channel {
    let counts: ChannelCounts = serde_json::from_str(include_str!("../data/listener_channel.json")).expect("channel data");
    channel_from_counts(&counts)
}

pub fn channel_from_counts(c: &ChannelCounts) -> Channel {
    let n = c.phones.len();
    let index: HashMap<char, usize> = c.phones.iter().enumerate().map(|(i, p)| (p.chars().next().unwrap(), i)).collect();
    let mut log_sub = Vec::with_capacity(n);
    let mut log_del = vec![0.0; n];
    for w in 0..n {
        let mut total = c.del.get(w).copied().unwrap_or(0.0);
        let empty = vec![];
        let row_counts = c.sub.get(w).unwrap_or(&empty);
        for h in 0..n {
            total += row_counts.get(h).copied().unwrap_or(0.0);
        }
        let z = total + ALPHA * (n as f64 + 1.0);
        let row: Vec<f64> = (0..n).map(|h| ((row_counts.get(h).copied().unwrap_or(0.0) + ALPHA) / z).ln()).collect();
        log_del[w] = ((c.del.get(w).copied().unwrap_or(0.0) + ALPHA) / z).ln();
        log_sub.push(row);
    }
    let z_ins = c.n_written.max(1.0) + ALPHA * n as f64;
    let log_ins = (0..n).map(|h| ((c.ins.get(h).copied().unwrap_or(0.0) + ALPHA) / z_ins).ln()).collect();
    Channel { n_phones: n, index, log_sub, log_del, log_ins, cut: c.cut }
}

/// Viterbi log P(heard | written) under the channel.
pub fn span_log_p(heard: &[char], written: &[char], ch: &Channel) -> f64 {
    let (n, m) = (heard.len(), written.len());
    let hi: Vec<i64> = heard.iter().map(|p| ch.index.get(p).map_or(-1, |&i| i as i64)).collect();
    let wi: Vec<i64> = written.iter().map(|p| ch.index.get(p).map_or(-1, |&i| i as i64)).collect();
    let w = m + 1;
    let mut dp = vec![NEG; (n + 1) * w];
    let at = |i: usize, j: usize| i * w + j;
    dp[0] = 0.0;
    let np = ch.n_phones as f64;
    for i in 0..=n {
        for j in 0..=m {
            let cur = dp[at(i, j)];
            if cur <= NEG / 2.0 {
                continue;
            }
            if i < n {
                let h = hi[i];
                let add = if h < 0 { (ALPHA / (ALPHA * np)).ln() } else { ch.log_ins[h as usize] };
                let to = at(i + 1, j);
                if cur + add > dp[to] {
                    dp[to] = cur + add;
                }
            }
            if j < m {
                let wr = wi[j];
                let add = if wr < 0 { (ALPHA / (ALPHA * (np + 1.0))).ln() } else { ch.log_del[wr as usize] };
                let to = at(i, j + 1);
                if cur + add > dp[to] {
                    dp[to] = cur + add;
                }
            }
            if i < n && j < m {
                let (h, wr) = (hi[i], wi[j]);
                let add = if h < 0 || wr < 0 { (ALPHA / (ALPHA * (np + 1.0))).ln() } else { ch.log_sub[wr as usize][h as usize] };
                let to = at(i + 1, j + 1);
                if cur + add > dp[to] {
                    dp[to] = cur + add;
                }
            }
        }
    }
    dp[at(n, m)]
}
