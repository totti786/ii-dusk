//! Events the engine emits. Names and shapes match tilawa-core's `engine/events.ts` JSON.

use crate::reference::WordRef;
use serde::Serialize;

pub const EVENT_SCHEMA_VERSION: u32 = 1;

#[derive(Serialize, Clone, Copy, Debug, PartialEq)]
pub struct WordSpan {
    pub start: WordRef,
    pub end: WordRef,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct PositionCandidate {
    /// The most recently recited word.
    pub word: WordRef,
    /// Words covered by the evidence so far; may cross ayahs.
    pub span: WordSpan,
    pub confidence: f64,
    /// Weighted alignment cost per observed phoneme, used only for ranking.
    pub cost: f64,
    /// Unweighted phoneme error rate against the matched span.
    pub per: f64,
    /// Set when a leading basmala was recited before the span.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prefix: Option<&'static str>,
}

#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum TrackerState {
    Acquiring,
    Locked,
    Ambiguous,
    Lost,
}

#[derive(Serialize, Clone, Copy, Debug, PartialEq)]
pub struct Relocated {
    pub from: WordRef,
    pub to: WordRef,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PositionEvent {
    #[serde(rename = "type")]
    pub kind: &'static str,
    pub v: u32,
    pub time_ms: i64,
    pub reference_version: String,
    pub expected: Option<WordRef>,
    /// Ranked best first; deduplicated so each entry is a distinct location.
    pub observed: Vec<PositionCandidate>,
    pub state: TrackerState,
    /// Set on the locked event that starts a misfit hold.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hold: Option<&'static str>,
    /// A slot-differing parallel span resolved.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relocated: Option<Relocated>,
    /// The session's first lock has not yet heard a word outside every slot-differing span.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub span_hold: Option<bool>,
    /// Tilawa-v2, while `ambiguous`: the competing hypotheses retained, best first.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hypotheses: Option<Vec<PositionCandidate>>,
}

/// The fields `unchanged` compares: everything but time, `spanHold` and trace.
#[derive(Serialize)]
struct Bare<'a> {
    #[serde(rename = "type")]
    kind: &'static str,
    v: u32,
    #[serde(rename = "referenceVersion")]
    reference_version: &'a str,
    expected: &'a Option<WordRef>,
    observed: &'a Vec<PositionCandidate>,
    state: TrackerState,
    #[serde(skip_serializing_if = "Option::is_none")]
    hold: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    relocated: &'a Option<Relocated>,
    #[serde(skip_serializing_if = "Option::is_none")]
    hypotheses: &'a Option<Vec<PositionCandidate>>,
}

impl PositionEvent {
    pub fn new(time_ms: i64, version: &str, expected: Option<WordRef>, observed: Vec<PositionCandidate>, state: TrackerState) -> Self {
        PositionEvent {
            kind: "position",
            v: EVENT_SCHEMA_VERSION,
            time_ms,
            reference_version: version.to_string(),
            expected,
            observed,
            state,
            hold: None,
            relocated: None,
            span_hold: None,
            hypotheses: None,
        }
    }

    /// JSON of the event without time and `spanHold`, as the original compares events for change.
    pub fn bare(&self) -> String {
        serde_json::to_string(&Bare {
            kind: self.kind,
            v: self.v,
            reference_version: &self.reference_version,
            expected: &self.expected,
            observed: &self.observed,
            state: self.state,
            hold: self.hold,
            relocated: &self.relocated,
            hypotheses: &self.hypotheses,
        })
        .unwrap_or_default()
    }
}

#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ErrClass {
    #[serde(rename = "wrong_word")]
    WrongWord,
    #[serde(rename = "omitted_word")]
    OmittedWord,
    #[serde(rename = "added_word")]
    AddedWord,
    #[serde(rename = "skipped_passage")]
    SkippedPassage,
}

#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum CheckerState {
    Suspected,
    Confirmed,
    Resolved,
    Uncertain,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct CheckerEvent {
    #[serde(rename = "type")]
    pub kind: &'static str,
    pub v: u32,
    pub id: String,
    pub time_ms: i64,
    pub state: CheckerState,
    pub error_class: ErrClass,
    pub location: WordRef,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expected: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub observed: Option<String>,
    pub confidence: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub occurrence: Option<u32>,
}
