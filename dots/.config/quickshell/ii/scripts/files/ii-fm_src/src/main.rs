//! The part of the file manager's backend that stays running: searching, listing directories,
//! watching them, and the drive, network and phone queries the window repeats. Every other request goes to `fm_helper.py`, which is started when one
//! arrives and closed once it has nothing left to do. The wire protocol is the Python
//! helper's. Usage: ii-fm <path to fm_helper.py>
mod devices;
mod list;
mod search;
mod types;

use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const IDLE: Duration = Duration::from_secs(15);

fn emit(line: &str) {
    emit_bytes(line.as_bytes());
}

fn emit_bytes(line: &[u8]) {
    let mut out = std::io::stdout().lock();
    if out.write_all(line).and_then(|_| out.write_all(b"\n")).and_then(|_| out.flush()).is_err() {
        std::process::exit(0);
    }
}

fn reply(id: &Value, event: &str, mut body: Map<String, Value>) {
    body.insert("id".into(), id.clone());
    body.insert("event".into(), json!(event));
    emit(&Value::Object(body).to_string());
}

fn one(key: &str, value: Value) -> Map<String, Value> {
    Map::from_iter([(key.to_string(), value)])
}

// ───────────────────────── the Python helper ─────────────────────────

struct Python {
    child: Child,
    stdin: ChildStdin,
    reader: Option<thread::JoinHandle<()>>,
    busy: Arc<Mutex<HashSet<String>>>,
    used: Arc<Mutex<Instant>>,
}

impl Python {
    fn start(script: &str) -> std::io::Result<Python> {
        let mut child = Command::new("/usr/bin/python3").arg(script).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn()?;
        let stdin = child.stdin.take().expect("piped");
        let stdout = child.stdout.take().expect("piped");
        let busy = Arc::new(Mutex::new(HashSet::<String>::new()));
        let used = Arc::new(Mutex::new(Instant::now()));
        let (b, u) = (busy.clone(), used.clone());
        let reader = thread::spawn(move || {
            for line in BufReader::new(stdout).split(b'\n') {
                let Ok(line) = line else { break };
                let m: Value = serde_json::from_str(&String::from_utf8_lossy(&line)).unwrap_or(Value::Null);
                if m["event"] == "ready" && m.get("id").is_none() {
                    continue;
                }
                emit_bytes(&line);
                *u.lock().unwrap() = Instant::now();
                if m["event"] == "result" || m["event"] == "error" {
                    b.lock().unwrap().remove(&m["id"].to_string());
                }
            }
        });
        Ok(Python { child, stdin, reader: Some(reader), busy, used })
    }

    /// Closing its input is the Python helper's signal to clean up and leave.
    fn stop(self) {
        let Python { mut child, stdin, .. } = self;
        drop(stdin);
        let deadline = Instant::now() + Duration::from_secs(7);
        while Instant::now() < deadline {
            if !matches!(child.try_wait(), Ok(None)) {
                return;
            }
            thread::sleep(Duration::from_millis(20));
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

type Shared = Arc<Mutex<Option<Python>>>;

fn forward(python: &Shared, script: &str, id: &Value, line: &str) {
    let mut guard = python.lock().unwrap();
    if guard.as_mut().is_some_and(|p| !matches!(p.child.try_wait(), Ok(None))) {
        guard.take();
    }
    if guard.is_none() {
        match Python::start(script) {
            Ok(p) => *guard = Some(p),
            Err(e) => return reply(id, "error", one("message", json!(list::message(&e)))),
        }
    }
    let p = guard.as_mut().expect("just started");
    p.busy.lock().unwrap().insert(id.to_string());
    *p.used.lock().unwrap() = Instant::now();
    if writeln!(p.stdin, "{line}").is_err() {
        reply(id, "error", one("message", json!("The file helper stopped")));
    }
}

/// Closes an idle Python helper, and answers for one that died with requests open.
fn supervise(python: Shared) {
    loop {
        thread::sleep(Duration::from_millis(500));
        let mut guard = python.lock().unwrap();
        let Some(p) = guard.as_mut() else { continue };
        let dead = !matches!(p.child.try_wait(), Ok(None));
        let idle = p.busy.lock().unwrap().is_empty() && p.used.lock().unwrap().elapsed() >= IDLE;
        if !dead && !idle {
            continue;
        }
        let mut p = guard.take().expect("checked");
        drop(guard);
        if dead {
            thread::sleep(Duration::from_millis(200));
            for id in p.busy.lock().unwrap().drain() {
                let id: Value = serde_json::from_str(&id).unwrap_or(Value::Null);
                reply(&id, "error", one("message", json!("The file helper stopped")));
            }
            p.reader.take();
        } else {
            p.stop();
        }
    }
}

// ───────────────────────── watching ─────────────────────────

type Watchers = Arc<Mutex<HashMap<String, u32>>>;

fn unwatch(watchers: &Watchers, id: &str) {
    if let Some(pid) = watchers.lock().unwrap().remove(id) {
        // SAFETY: our own child, which its pump thread has not reaped while it was in the map.
        unsafe { libc::kill(pid as i32, libc::SIGTERM) };
    }
}

fn watch(watchers: &Watchers, id: String, path: &str) -> std::io::Result<bool> {
    use std::os::unix::process::CommandExt;
    unwatch(watchers, &id);
    if !std::path::Path::new(path).is_dir() {
        return Ok(false);
    }
    let mut cmd = Command::new("inotifywait");
    cmd.args(["-m", "-q", "-e", "create,delete,move,attrib,close_write,delete_self,move_self", "--format", "%e|%f", path])
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    // SAFETY: prctl is async-signal-safe.
    unsafe {
        cmd.pre_exec(|| {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
            Ok(())
        })
    };
    // The thread that spawns must outlive the child, or PR_SET_PDEATHSIG fires: the main one does
    let mut child = cmd.spawn()?;
    let stdout = child.stdout.take().expect("piped");
    watchers.lock().unwrap().insert(id.clone(), child.id());
    let watchers = watchers.clone();
    thread::spawn(move || {
        let pending = Arc::new(AtomicBool::new(false));
        let changed = json!({"event": "changed", "watchId": id}).to_string();
        for line in BufReader::new(stdout).split(b'\n') {
            let Ok(line) = line else { break };
            let line = String::from_utf8_lossy(&line);
            let name = line.split_once('|').map_or("", |x| x.1);
            // A copy in flight writes these; the finished file raises its own event
            if name.ends_with(".part") || name.starts_with(".fm-extract-") {
                continue;
            }
            if !pending.swap(true, Ordering::SeqCst) {
                let (pending, changed) = (pending.clone(), changed.clone());
                thread::spawn(move || {
                    thread::sleep(Duration::from_millis(200));
                    pending.store(false, Ordering::SeqCst);
                    emit(&changed);
                });
            }
        }
        let mut map = watchers.lock().unwrap();
        // Still ours: the directory itself went away, so the window should notice
        if map.get(&id) == Some(&child.id()) {
            map.remove(&id);
            emit(&changed);
        }
        drop(map);
        let _ = child.wait();
    });
    Ok(true)
}

// ───────────────────────── requests ─────────────────────────

fn main() {
    // Asked by fm_helper_run.sh: getting here means the system's libraries load
    if std::env::args().nth(1).as_deref() == Some("--check") {
        return;
    }
    let script = Arc::new(std::env::args().nth(1).expect("usage: ii-fm <fm_helper.py>"));
    let home = std::env::var("HOME").unwrap_or_else(|_| "/".into());
    let home = std::fs::canonicalize(&home).map(|p| p.to_string_lossy().into_owned()).unwrap_or(home);
    let data = std::env::var("XDG_DATA_HOME").unwrap_or_else(|_| format!("{home}/.local/share"));
    let types = Arc::new(Mutex::new(list::Types::new(&home)));
    let python: Shared = Arc::default();
    let watchers: Watchers = Arc::default();
    let jobs: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>> = Arc::default();
    {
        let python = python.clone();
        thread::spawn(move || supervise(python));
    }
    emit(&json!({"event": "ready", "home": home}).to_string());

    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let line = line.trim().to_string();
        let Ok(req) = serde_json::from_str::<Value>(&line) else { continue };
        let id = req["id"].clone();
        match req["op"].as_str().unwrap_or("") {
            "cancel" | "pause" | "resume" | "resolve" => {
                let target = req["target"].to_string();
                if let Some(job) = jobs.lock().unwrap().get(&target) {
                    if req["op"] == "cancel" {
                        job.store(true, Ordering::Relaxed);
                    }
                } else if let Some(p) = python.lock().unwrap().as_mut() {
                    let _ = writeln!(p.stdin, "{line}");
                }
            }
            "watch" => {
                let wid = req["watchId"].as_str().map(String::from).unwrap_or_else(|| req["watchId"].to_string());
                let mut path = req["path"].as_str().unwrap_or("").to_string();
                if path.starts_with("trash:") {
                    path = format!("{data}/Trash/files");
                }
                match watch(&watchers, wid, &path) {
                    Ok(ok) => reply(&id, "result", one("ok", json!(ok))),
                    Err(e) => reply(&id, "error", one("message", json!(list::message(&e)))),
                }
            }
            "unwatch" => {
                let wid = req["watchId"].as_str().map(String::from).unwrap_or_else(|| req["watchId"].to_string());
                unwatch(&watchers, &wid);
                reply(&id, "result", one("ok", json!(true)));
            }
            "list" if req["path"].as_str().is_some_and(|p| !["trash:", "recent:", "starred:"].iter().any(|v| p.starts_with(v))) => {
                let cancelled = Arc::new(AtomicBool::new(false));
                jobs.lock().unwrap().insert(id.to_string(), cancelled.clone());
                let (types, jobs, python, script, home) = (types.clone(), jobs.clone(), python.clone(), script.clone(), home.clone());
                thread::spawn(move || {
                    let path = req["path"].as_str().unwrap_or("");
                    let outcome = list::list(path, &home, &types, &cancelled, &|m| reply(&id, "partial", m));
                    jobs.lock().unwrap().remove(&id.to_string());
                    match outcome {
                        list::Outcome::Done(m) => reply(&id, "result", m),
                        list::Outcome::Failed(why) => reply(&id, "error", one("message", json!(why))),
                        list::Outcome::Cancelled => reply(&id, "result", Map::from_iter([("ok".into(), json!(false)), ("cancelled".into(), json!(true))])),
                        list::Outcome::Unsupported => forward(&python, &script, &id, &line),
                    }
                });
            }
            op @ ("devices" | "net_places" | "kdc_devices") => {
                let query = match op {
                    "devices" => devices::devices,
                    "net_places" => devices::net_places,
                    _ => devices::kdc_devices,
                };
                thread::spawn(move || match query() {
                    Ok(Value::Object(m)) => reply(&id, "result", m),
                    Ok(_) => {}
                    Err(why) => reply(&id, "error", one("message", json!(why))),
                });
            }
            "search" => {
                let cancelled = Arc::new(AtomicBool::new(false));
                jobs.lock().unwrap().insert(id.to_string(), cancelled.clone());
                let (jobs, home) = (jobs.clone(), home.clone());
                thread::spawn(move || {
                    let outcome = search::search(&req, &home, &cancelled, &|m| reply(&id, "partial", m));
                    jobs.lock().unwrap().remove(&id.to_string());
                    match outcome {
                        Ok(m) => reply(&id, "result", m),
                        Err(why) => reply(&id, "error", one("message", json!(why))),
                    }
                });
            }
            _ => forward(&python, &script, &id, &line),
        }
    }
    let ids: Vec<String> = watchers.lock().unwrap().keys().cloned().collect();
    for id in ids {
        unwatch(&watchers, &id);
    }
    // Paused copies are cancelled and remove their part files before Python leaves
    let child = python.lock().unwrap().take();
    if let Some(p) = child {
        p.stop();
    }
}
