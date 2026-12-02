//! Tilawa-v2 confirmation gating: dual-head LLR fusion and uncertainty-adaptive margins. Port of `engine/gating.ts`.

use crate::events::ErrClass;
use crate::multihead::FrameStats;

#[derive(Clone, Copy, Debug)]
pub struct Ramp {
    pub clean: f64,
    pub noisy: f64,
}

/// `GatingConfig`; `None` fields take the defaults from `gating.ts`.
#[derive(Clone, Debug, Default)]
pub struct GatingConfig {
    pub enabled: Option<bool>,
    pub alpha: [Option<f64>; 4],
    pub entropy: Option<Ramp>,
    pub conf: Option<Ramp>,
    pub conf_min: Option<Ramp>,
    pub snr: Option<Ramp>,
    pub absence_span_quality: bool,
    pub margin_gain: Option<f64>,
    pub agree_above: Option<f64>,
    pub agree_share: Option<f64>,
    pub suppress_above: Option<f64>,
}

fn class_index(c: ErrClass) -> usize {
    match c {
        ErrClass::WrongWord => 0,
        ErrClass::OmittedWord => 1,
        ErrClass::SkippedPassage => 2,
        ErrClass::AddedWord => 3,
    }
}

pub fn default_alpha(c: ErrClass) -> f64 {
    match c {
        ErrClass::WrongWord => 0.5,
        ErrClass::OmittedWord | ErrClass::SkippedPassage | ErrClass::AddedWord => 0.8,
    }
}

pub struct GateInput {
    pub cls: ErrClass,
    pub llr_final: f64,
    pub llr_inter1: Option<f64>,
    pub need: f64,
    pub stats: FrameStats,
}

pub struct GateResult {
    pub pass: bool,
    pub fused: f64,
    pub required: f64,
    pub uncertainty: f64,
    pub agree: bool,
}

/// 0 at `good`, 1 at `bad`, smoothstep between; either direction. Undefined input adds nothing.
fn ramp(x: Option<f64>, good: f64, bad: f64) -> f64 {
    let Some(x) = x else { return 0.0 };
    if !x.is_finite() || good == bad {
        return 0.0;
    }
    let t = ((x - good) / (bad - good)).max(0.0).min(1.0);
    t * t * (3.0 - 2.0 * t)
}

pub fn uncertainty(stats: &FrameStats, cfg: &GatingConfig, cls: Option<ErrClass>) -> f64 {
    let e = cfg.entropy.unwrap_or(Ramp { clean: 0.5, noisy: 1.5 });
    let c = cfg.conf.unwrap_or(Ramp { clean: 0.85, noisy: 0.45 });
    let s = cfg.snr.unwrap_or(Ramp { clean: 25.0, noisy: 5.0 });
    let entropy = ramp(stats.entropy, e.clean, e.noisy);
    let mean = ramp(stats.conf_mean, c.clean, c.noisy);
    let snr = ramp(stats.snr, s.clean, s.noisy);
    if cfg.absence_span_quality && matches!(cls, Some(ErrClass::OmittedWord) | Some(ErrClass::SkippedPassage)) {
        return entropy.max(if stats.conf_mean.is_some_and(|v| v.is_finite()) { mean } else { snr });
    }
    let cm = cfg.conf_min.unwrap_or(Ramp { clean: 0.6, noisy: 0.15 });
    let min = ramp(stats.conf_min, cm.clean, cm.noisy);
    1.0 - (1.0 - entropy) * (1.0 - mean) * (1.0 - min) * (1.0 - snr)
}

pub fn gate(input: &GateInput, cfg: &GatingConfig) -> GateResult {
    let alpha = cfg.alpha[class_index(input.cls)].unwrap_or_else(|| default_alpha(input.cls));
    let inter1 = input.llr_inter1.filter(|v| v.is_finite());
    let fused = match inter1 {
        Some(i) if input.llr_final.is_finite() => alpha * input.llr_final + (1.0 - alpha) * i,
        _ => input.llr_final,
    };
    let u = uncertainty(&input.stats, cfg, Some(input.cls));
    let required = input.need * (1.0 + cfg.margin_gain.unwrap_or(1.0) * u);
    let agree = u <= cfg.agree_above.unwrap_or(0.35)
        || inter1.is_none()
        || inter1.unwrap() >= cfg.agree_share.unwrap_or(0.5) * input.need;
    let pass = u < cfg.suppress_above.unwrap_or(0.95) && fused >= required && agree;
    GateResult { pass, fused, required, uncertainty: u, agree }
}
