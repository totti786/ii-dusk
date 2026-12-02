//! What the listener hands the tracker and checker: decoded phonemes plus the posteriors and head rows behind them.
//! Field names match tilawa-core's `PhonemeEvidence` JSON, so a Node dump can be diffed against ours.

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Phoneme {
    pub p: String,
    pub start: i64,
    pub end: i64,
    pub conf: f64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Posteriors {
    pub k: usize,
    pub start_frame: i64,
    pub n_frames: i64,
    pub ids: Vec<usize>,
    pub probs: Vec<f64>,
}

/// The 20 ms heads: two rows per 40 ms frame.
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct Aux {
    pub start_frame: i64,
    pub n_frames: i64,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub timing: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub gem: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub boundary: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub conf: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub tafkheem: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub ghunna: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub qalqalah: Option<Vec<f64>>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct MultiHead {
    pub start_frame: i64,
    pub n_frames: i64,
    pub vocab: usize,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub inter1: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub snr: Option<Vec<f64>>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub aux: Option<Aux>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PhonemeEvidence {
    pub inventory: String,
    pub frame_ms: u32,
    pub phonemes: Vec<Phoneme>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub posteriors: Option<Posteriors>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub heads: Option<MultiHead>,
    /// Frames before this one are final: no later evidence has a phoneme starting earlier.
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub decoded_to: Option<i64>,
}
