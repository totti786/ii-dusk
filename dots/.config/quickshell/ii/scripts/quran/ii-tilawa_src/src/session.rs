//! A recitation session: listener, evidence grid, tracker (and, later, checker). Port of tilawa-core's
//! `runtime/session.ts` for the paths this model uses (no insertion teacher, no legacy gap recording).

use crate::backend::Backend;
use crate::checker::{Checker, CheckerOptions};
use crate::events::{CheckerEvent, PositionEvent};
use crate::evidence::{Phoneme, PhonemeEvidence, Posteriors};
use crate::heads::HeadsBuffer;
use crate::listener::{Listener, ListenerOptions, Manifest};
use crate::reference::{Phrase, ReferenceIndex, WordRef};
use crate::tracker::{tracker_input, Tracker, TrackerOptions, TRACKER_ACQUIRE_MS};

struct Post {
    k: usize,
    start_frame: i64,
    ids: Vec<usize>,
    probs: Vec<f64>,
}

/// Cuts an evidence stream into cells of `ms` audio by phoneme start, whatever chunks it arrives in. A cell is ready once
/// a phoneme from a later cell arrives or decoding has passed its end.
pub struct EvidenceGrid {
    ms: i64,
    held: Vec<Phoneme>,
    frame_ms: i64,
    inventory: String,
    post: Option<Post>,
    heads: HeadsBuffer,
}

impl EvidenceGrid {
    pub fn new(ms: i64) -> Self {
        EvidenceGrid { ms, held: vec![], frame_ms: 0, inventory: String::new(), post: None, heads: HeadsBuffer::default() }
    }

    fn cell_of(&self, frame: i64) -> i64 {
        (frame * self.frame_ms).div_euclid(self.ms)
    }

    fn cut(&mut self, n: usize, until: i64, decoded_to: Option<i64>) -> PhonemeEvidence {
        let rest = self.held.split_off(n);
        let phonemes = std::mem::replace(&mut self.held, rest);
        let mut e = PhonemeEvidence {
            inventory: self.inventory.clone(),
            frame_ms: self.frame_ms as u32,
            phonemes,
            posteriors: None,
            heads: None,
            decoded_to,
        };
        if let Some(post) = self.post.as_mut() {
            let have = post.start_frame + (post.ids.len() / post.k.max(1)) as i64;
            let take = (until.min(have) - post.start_frame).max(0);
            let cnt = take as usize * post.k;
            e.posteriors = Some(Posteriors {
                k: post.k,
                start_frame: post.start_frame,
                n_frames: take,
                ids: post.ids.drain(..cnt.min(post.ids.len())).collect(),
                probs: post.probs.drain(..cnt.min(post.probs.len())).collect(),
            });
            post.start_frame += take;
            if self.heads.len() > 0 {
                e.heads = self.heads.take(take);
            }
        }
        e
    }

    pub fn add(&mut self, e: PhonemeEvidence) {
        self.frame_ms = e.frame_ms as i64;
        self.inventory = e.inventory;
        self.held.extend(e.phonemes);
        if let Some(p) = e.posteriors {
            let post = self.post.get_or_insert(Post { k: p.k, start_frame: p.start_frame, ids: vec![], probs: vec![] });
            post.ids.extend(p.ids);
            post.probs.extend(p.probs);
        }
        if let Some(h) = e.heads {
            self.heads.add(h);
        }
    }

    /// Complete cells; `decoded`: the first frame whose phonemes may still be coming, when the source knows it.
    pub fn ready(&mut self, decoded: Option<i64>) -> Vec<PhonemeEvidence> {
        let mut out = Vec::new();
        while !self.held.is_empty() {
            let c = self.cell_of(self.held[0].start);
            let n = self.held.iter().position(|p| self.cell_of(p.start) > c);
            if n.is_none() && !decoded.map_or(false, |d| self.cell_of(d) > c) {
                break;
            }
            let end = (((c + 1) * self.ms) as f64 / self.frame_ms as f64).ceil() as i64;
            let (take, until) = match n {
                Some(n) => (n, self.held[n].start),
                None => (self.held.len(), end),
            };
            out.push(self.cut(take, until, Some(end)));
        }
        out
    }

    pub fn rest(&mut self) -> Vec<PhonemeEvidence> {
        let mut out = self.ready(None);
        let posts_left = self.post.as_ref().map_or(false, |p| !p.ids.is_empty());
        if !self.held.is_empty() || posts_left {
            let n = self.held.len();
            out.push(self.cut(n, i64::MAX, None));
        }
        out
    }
}

pub struct Session<'a, B: Backend> {
    listener: Listener<B>,
    grid: EvidenceGrid,
    tracker: Tracker<'a>,
    checker: Checker<'a>,
}

/// What a session emits, in `session.ts` order: a cell's tracker events, then its checker events.
#[derive(serde::Serialize)]
#[serde(untagged)]
pub enum Event {
    Position(PositionEvent),
    Checker(CheckerEvent),
}

impl<'a, B: Backend> Session<'a, B> {
    pub fn new(index: &'a ReferenceIndex, phrases: Vec<Phrase>, checker_phrases: &[Phrase], manifest: Manifest, backend: B, passage: Option<(WordRef, WordRef)>) -> Self {
        let memorization = passage.is_some();
        let frame_ms = manifest.frame_ms as i64;
        let listener = Listener::new(manifest, backend, ListenerOptions { posteriors: true, ..Default::default() });
        Session {
            listener,
            grid: EvidenceGrid::new(frame_ms),
            tracker: Tracker::new(index, TrackerOptions { memorization, acquire_ms: Some(TRACKER_ACQUIRE_MS), phrases }),
            checker: Checker::new(
                index,
                CheckerOptions { confirm: None, count_resolved: false, min_confidence: None, finalise_free: None, phrases: checker_phrases, passage },
            ),
        }
    }

    fn step(&mut self, cells: Vec<PhonemeEvidence>) -> Result<Vec<Event>, String> {
        let mut out = Vec::new();
        for e in cells {
            let pos = self.tracker.push(&tracker_input(&e))?;
            let chk = self.checker.push(&e, &pos)?;
            out.extend(pos.into_iter().map(Event::Position));
            out.extend(chk.into_iter().map(Event::Checker));
        }
        Ok(out)
    }

    /// How long a suspected mistake must hold before it is confirmed (the default is 2500 ms).
    pub fn set_confirm_ms(&mut self, ms: i64) {
        self.checker.confirm = crate::checker::Confirm::Delay(ms.clamp(0, 10_000));
    }

    /// 16 kHz mono audio.
    pub fn push_audio(&mut self, samples: &[f32]) -> Result<Vec<Event>, String> {
        if let Some(e) = self.listener.push(samples)? {
            self.grid.add(e);
        }
        let cells = self.grid.ready(Some(self.listener.decoded()));
        self.step(cells)
    }

    pub fn end(&mut self) -> Result<Vec<Event>, String> {
        if let Some(e) = self.listener.end()? {
            self.grid.add(e);
        }
        let cells = self.grid.rest();
        let mut out = self.step(cells)?;
        let pos = self.tracker.end();
        let chk = self.checker.end(&pos);
        out.extend(pos.into_iter().map(Event::Position));
        out.extend(chk.into_iter().map(Event::Checker));
        Ok(out)
    }

    pub fn mistakes(&self) -> Vec<CheckerEvent> {
        self.checker.mistakes()
    }
}
