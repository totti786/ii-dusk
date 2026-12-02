//! Top-K competing tracker hypotheses across ambiguous (mutashabihat) phrases. Port of `engine/hypotheses.ts`.

#[derive(Clone, Copy, Debug)]
pub struct HypothesisCandidate {
    pub first_word: usize,
    pub last_word: usize,
    pub score: f64,
}

#[derive(Clone, Debug)]
pub struct Hypothesis {
    pub first_word: usize,
    pub last_word: usize,
    pub score: f64,
    /// Consecutive assessments this one was the leader.
    pub led: usize,
    /// Lead over the runner-up at each of those assessments.
    pub leads: Vec<f64>,
    pub missed: usize,
    /// Its last word advanced at the latest assessment.
    pub extended: bool,
}

pub struct Hypotheses {
    list: Vec<Hypothesis>,
    k: usize,
    resolve_after: usize,
    min_lead_share: f64,
    drop_after: usize,
}

impl Default for Hypotheses {
    fn default() -> Self {
        Hypotheses { list: vec![], k: 3, resolve_after: 2, min_lead_share: 0.5, drop_after: 2 }
    }
}

impl Hypotheses {
    pub fn retained(&self) -> &[Hypothesis] {
        &self.list
    }

    pub fn reset(&mut self) {
        self.list.clear();
    }

    /// One assessment: `pool` ranked best (lowest score) first, distinct locations. Returns whether the leader resolved
    /// the ambiguity given the commit margin `required`.
    pub fn update(&mut self, pool: &[HypothesisCandidate], required: f64) -> bool {
        let top = &pool[..pool.len().min(self.k)];
        let mut seen: Vec<bool> = vec![false; self.list.len()];
        for c in top {
            let found = (0..self.list.len()).find(|&i| !seen[i] && self.list[i].first_word <= c.last_word && c.first_word <= self.list[i].last_word);
            if let Some(i) = found {
                let h = &mut self.list[i];
                h.extended = c.last_word > h.last_word;
                h.first_word = c.first_word;
                h.last_word = c.last_word;
                h.score = c.score;
                h.missed = 0;
                seen[i] = true;
            } else {
                self.list.push(Hypothesis { first_word: c.first_word, last_word: c.last_word, score: c.score, led: 0, leads: vec![], missed: 0, extended: true });
                seen.push(true);
            }
        }
        for (i, h) in self.list.iter_mut().enumerate() {
            if !seen[i] {
                h.missed += 1;
                h.extended = false;
            }
        }
        // Listed hypotheses rank first: an unlisted one's score is stale, it no longer fits.
        let drop_after = self.drop_after;
        self.list.retain(|h| h.missed < drop_after);
        // Stable sort: ties keep insertion order, as Array.prototype.sort does.
        self.list.sort_by(|a, b| {
            (a.missed > 0).cmp(&(b.missed > 0)).then(a.score.partial_cmp(&b.score).unwrap_or(std::cmp::Ordering::Equal))
        });
        self.list.truncate(self.k);
        if self.list.is_empty() || self.list[0].missed > 0 {
            return false;
        }
        let lead = if self.list.len() > 1 && self.list[1].missed == 0 { self.list[1].score - self.list[0].score } else { f64::INFINITY };
        for h in self.list.iter_mut().skip(1) {
            h.led = 0;
            h.leads.clear();
        }
        let leader = &mut self.list[0];
        if lead > 0.0 {
            leader.led += 1;
            leader.leads.push(lead);
        } else {
            leader.led = 0;
            leader.leads.clear();
        }
        let steady = leader.leads.iter().enumerate().all(|(i, v)| i == 0 || *v >= leader.leads[i - 1]);
        let runner_extended = self.list.get(1).map(|r| r.extended).unwrap_or(false);
        let has_runner = self.list.len() > 1;
        let leader = &self.list[0];
        has_runner && leader.led >= self.resolve_after && steady && lead >= self.min_lead_share * required && leader.extended && !runner_extended
    }
}
