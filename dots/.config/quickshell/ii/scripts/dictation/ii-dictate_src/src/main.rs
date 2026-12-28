//! Speech to text for the shell's dictation, on this machine, with TinyASR.
//!
//! ```text
//! ii-dictate record     --models DIR [--lang ar] [--threads N]
//! ii-dictate transcribe --models DIR [--lang ar] [--threads N] FILE.wav
//! ```
//!
//! `record` listens until a line arrives on stdin: `stop` transcribes what was said, `cancel` (or stdin
//! closing, so a shell that goes away never leaves a microphone open) throws it away. It writes JSON lines:
//!
//! ```text
//! {"state":"recording"}            the first audio has arrived
//! {"rms":0.0312,"peak":0.2110}     the level, every 50 ms: the frames mic_level.py also writes
//! {"state":"transcribing"}
//! {"text":"...","audio":3.2,"took":0.21}
//! {"error":"microphone"|"models","detail":"..."}
//! ```
//!
//! The model loads while the first words are being spoken, so nothing has to stay in memory between turns.

use std::io::{BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitCode, Stdio};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::Instant;

const RATE: usize = tinyasr::SAMPLE_RATE as usize;
/// 50 ms: one level frame.
const LEVEL: usize = RATE / 20;
/// Never hold more than this, whatever the shell's own limit is.
const MAX_SECS: usize = 15 * 60;

struct Args {
    models: PathBuf,
    lang: String,
    threads: usize,
    file: Option<PathBuf>,
}

fn json(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn say(line: &str) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

fn fail(kind: &str, detail: &str) -> ExitCode {
    say(&format!("{{\"error\":{},\"detail\":{}}}", json(kind), json(detail)));
    ExitCode::from(1)
}

fn load(dir: &Path, threads: usize) -> Result<tinyasr::Models, String> {
    let read = |name: &str| std::fs::read(dir.join(name)).map_err(|e| format!("{name}: {e}"));
    let (asr, vad) = (read("ar.tzf")?, read("silero_vad.onnx")?);
    let mut models = tinyasr::Models::load(tinyasr::Files { asr: &asr, vad: &vad })?;
    models.set_threads(threads);
    Ok(models)
}

/// The words as running text. `join` marks a word written without a space before it.
fn transcribe(models: &tinyasr::Models, audio: &[f32], lang: &str) -> Result<String, String> {
    if !models.langs().iter().any(|l| l.eq_ignore_ascii_case(lang)) {
        return Err(format!("the model has no language {lang}"));
    }
    let mut text = String::new();
    for word in tinyasr::Transcription::new(models, audio, &[lang], tinyasr::DEFAULT_BEAM).flatten() {
        if !text.is_empty() && !word.join {
            text.push(' ');
        }
        text.push_str(&word.text);
    }
    Ok(text.split_whitespace().collect::<Vec<_>>().join(" "))
}

fn result(models: &tinyasr::Models, audio: &[f32], lang: &str) -> ExitCode {
    let started = Instant::now();
    match transcribe(models, audio, lang) {
        Ok(text) => {
            say(&format!(
                "{{\"text\":{},\"audio\":{:.2},\"took\":{:.3}}}",
                json(&text),
                audio.len() as f32 / RATE as f32,
                started.elapsed().as_secs_f32()
            ));
            ExitCode::SUCCESS
        }
        Err(e) => fail("models", &e),
    }
}

enum Msg {
    Audio(Vec<u8>),
    AudioEnd,
    Stop,
    Cancel,
}

fn recorder(tx: Sender<Msg>) -> Result<Child, String> {
    let mut child = Command::new("pw-record")
        .args(["--raw", "--rate", "16000", "--channels", "1", "--format", "s16", "--latency", "40ms", "-"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("pw-record: {e}"))?;
    let mut out = child.stdout.take().ok_or("pw-record has no output")?;
    std::thread::spawn(move || {
        let mut buf = [0u8; 4096];
        while let Ok(n) = out.read(&mut buf) {
            if n == 0 || tx.send(Msg::Audio(buf[..n].to_vec())).is_err() {
                break;
            }
        }
        let _ = tx.send(Msg::AudioEnd);
    });
    Ok(child)
}

fn listen_to_stdin(tx: Sender<Msg>) {
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let msg = match line.as_deref().map(str::trim) {
                Ok("stop") => Msg::Stop,
                Ok("cancel") | Err(_) => Msg::Cancel,
                Ok(_) => continue,
            };
            if tx.send(msg).is_err() {
                return;
            }
        }
        let _ = tx.send(Msg::Cancel);
    });
}

fn level(samples: &[f32]) {
    let peak = samples.iter().fold(0f32, |m, s| m.max(s.abs()));
    let rms = (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt();
    say(&format!("{{\"rms\":{rms:.4},\"peak\":{peak:.4}}}"));
}

/// Everything said until `stop`; None when it was cancelled.
fn capture(rx: &Receiver<Msg>) -> Result<Option<Vec<f32>>, String> {
    let (mut audio, mut odd, mut metered) = (Vec::<f32>::new(), None::<u8>, 0usize);
    for msg in rx {
        match msg {
            Msg::Audio(bytes) => {
                if audio.is_empty() {
                    say("{\"state\":\"recording\"}");
                }
                // A read can end in the middle of a sample.
                let mut bytes = odd.take().into_iter().chain(bytes);
                while let Some(low) = bytes.next() {
                    match bytes.next() {
                        Some(high) => audio.push(i16::from_le_bytes([low, high]) as f32 / 32768.0),
                        None => odd = Some(low),
                    }
                }
                while audio.len() - metered >= LEVEL {
                    level(&audio[metered..metered + LEVEL]);
                    metered += LEVEL;
                }
                if audio.len() >= MAX_SECS * RATE {
                    return Ok(Some(audio));
                }
            }
            Msg::AudioEnd if audio.is_empty() => return Err("no audio arrived".into()),
            // The device went away: keep what was said and wait to be told what to do with it.
            Msg::AudioEnd => {}
            Msg::Stop => return Ok(Some(audio)),
            Msg::Cancel => return Ok(None),
        }
    }
    Ok(None)
}

fn record(args: Args) -> ExitCode {
    let (tx, rx) = channel();
    let mut mic = match recorder(tx.clone()) {
        Ok(child) => child,
        Err(e) => return fail("microphone", &e),
    };
    listen_to_stdin(tx);
    let (dir, threads) = (args.models.clone(), args.threads);
    let loading = std::thread::spawn(move || load(&dir, threads));
    let heard = capture(&rx);
    let _ = mic.kill();
    let _ = mic.wait();
    let audio = match heard {
        Ok(Some(audio)) => audio,
        Ok(None) => return ExitCode::SUCCESS,
        Err(e) => return fail("microphone", &e),
    };
    say("{\"state\":\"transcribing\"}");
    match loading.join() {
        Ok(Ok(models)) => result(&models, &audio, &args.lang),
        Ok(Err(e)) => fail("models", &e),
        Err(_) => fail("models", "the model could not be loaded"),
    }
}

/// 16 kHz mono 16-bit WAV, for tests and for checking a recording by hand.
fn wav(path: &Path) -> Result<Vec<f32>, String> {
    let b = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if b.len() < 12 || &b[..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return Err("not a WAV file".into());
    }
    let (mut at, mut format_ok) = (12, false);
    while at + 8 <= b.len() {
        let size = u32::from_le_bytes([b[at + 4], b[at + 5], b[at + 6], b[at + 7]]) as usize;
        let body = &b[at + 8..b.len().min((at + 8).saturating_add(size))];
        match &b[at..at + 4] {
            b"fmt " if body.len() >= 16 => {
                let half = |i: usize| u16::from_le_bytes([body[i], body[i + 1]]) as usize;
                let rate = u32::from_le_bytes([body[4], body[5], body[6], body[7]]) as usize;
                format_ok = half(2) == 1 && rate == RATE && half(14) == 16;
            }
            b"data" if format_ok => {
                return Ok(body.chunks_exact(2).map(|s| i16::from_le_bytes([s[0], s[1]]) as f32 / 32768.0).collect());
            }
            _ => {}
        }
        at = at.saturating_add(8).saturating_add(size).saturating_add(size & 1);
    }
    Err("only 16 kHz mono 16-bit WAV files can be read".into())
}

fn parse(mut argv: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut args = Args { models: PathBuf::new(), lang: "ar".into(), threads: 2, file: None };
    while let Some(a) = argv.next() {
        let mut value = || argv.next().ok_or(format!("{a} needs a value"));
        match a.as_str() {
            "--models" => args.models = value()?.into(),
            "--lang" => args.lang = value()?,
            "--threads" => args.threads = value()?.parse::<usize>().map_err(|e| e.to_string())?.clamp(1, 16),
            _ if a.starts_with("--") => return Err(format!("unknown option {a}")),
            _ => args.file = Some(a.into()),
        }
    }
    if args.models.as_os_str().is_empty() {
        return Err("--models is missing".into());
    }
    Ok(args)
}

fn main() -> ExitCode {
    let mut argv = std::env::args().skip(1);
    let command = argv.next().unwrap_or_default();
    let args = match parse(argv) {
        Ok(args) => args,
        Err(e) => {
            eprintln!("ii-dictate: {e}\nusage: ii-dictate record|transcribe --models DIR [--lang ar] [--threads N] [FILE.wav]");
            return ExitCode::from(2);
        }
    };
    match (command.as_str(), &args.file) {
        ("record", _) => record(args),
        ("transcribe", Some(file)) => match (wav(file), load(&args.models, args.threads)) {
            (Ok(audio), Ok(models)) => result(&models, &audio, &args.lang),
            (Err(e), _) => fail("microphone", &e),
            (_, Err(e)) => fail("models", &e),
        },
        _ => {
            eprintln!("ii-dictate: say record, or transcribe and a file");
            ExitCode::from(2)
        }
    }
}
