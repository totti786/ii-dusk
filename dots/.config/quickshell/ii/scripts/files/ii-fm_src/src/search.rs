//! `search`: names through fd, contents through rg; filters narrow either.
use crate::list;
use serde_json::{json, Map, Value};
use std::io::{BufRead, BufReader};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, RecvTimeoutError};
use std::time::{Duration, Instant, SystemTime};

const LIMIT: usize = 3000;

fn extensions(kind: &str) -> Option<&'static str> {
    Some(match kind {
        "image" => "jpg jpeg png gif webp bmp svg avif heic tiff tif ico jxl",
        "video" => "mp4 mkv webm avi mov m4v wmv flv ogv mpg mpeg",
        "audio" => "mp3 flac ogg opus wav m4a aac wma aiff",
        "document" => "pdf doc docx odt rtf txt md epub djvu xls xlsx ods csv ppt pptx odp",
        "archive" => "zip 7z rar tar gz xz bz2 zst iso",
        "code" => "py js ts jsx tsx qml c cpp h hpp rs go java kt sh lua json yaml yml toml html css",
        _ => return None,
    })
}

fn kind_matches(kind: &str, entry: &Value) -> bool {
    let is_dir = entry["isDir"] == true;
    if kind == "folder" {
        return is_dir;
    }
    let Some(exts) = extensions(kind) else { return true };
    let name = entry["name"].as_str().unwrap_or("");
    let ext = name.rsplit('.').next().unwrap_or("").to_lowercase();
    !is_dir && exts.split(' ').any(|x| x == ext)
}

fn number(v: &Value) -> f64 {
    v.as_f64().or_else(|| v.as_str().and_then(|s| s.parse().ok())).unwrap_or(0.0)
}

fn command(req: &Value, root: &str) -> Command {
    let query = req["query"].as_str().unwrap_or("");
    let kind = req["kind"].as_str().unwrap_or("");
    let (hidden, days) = (req["hidden"] == true, number(&req["days"]) as i64);
    let mut min_mb = number(&req["minMb"]);
    let content = req["content"] == true && !query.is_empty() && std::env::var_os("PATH").is_some_and(|p| std::env::split_paths(&p).any(|d| d.join("rg").is_file()));
    let mut cmd = Command::new(if content { "rg" } else { "fd" });
    if content {
        // .gitignore and friends decide what a project builds, not what a person wants to find
        cmd.args(["--files-with-matches", "--smart-case", "--fixed-strings", "--max-filesize", "5M", "--max-count", "1", "--no-messages", "--no-ignore"]);
        if hidden {
            cmd.arg("--hidden");
        }
        cmd.args(["--", query, root]);
        return cmd;
    }
    cmd.args(["--color", "never", "--absolute-path", "--ignore-case", "--no-ignore", "--max-results", "3000"]);
    if hidden {
        cmd.arg("--hidden");
    } else {
        cmd.args(["--exclude", "node_modules", "--exclude", "__pycache__"]);
    }
    if kind == "folder" {
        cmd.args(["--type", "d"]);
        min_mb = 0.0; // folders have no size to filter on
    } else if let Some(exts) = extensions(kind) {
        cmd.args(["--type", "f"]);
        for ext in exts.split(' ') {
            cmd.args(["-e", ext]);
        }
    }
    if days > 0 {
        cmd.args(["--changed-within", &format!("{days}d")]);
    }
    if min_mb > 0.0 {
        cmd.args(["--type", "f", "--size", &format!("+{}m", min_mb as i64)]);
    }
    // *.png, report-??.pdf and [ab]*.txt are globs; anything else is a plain substring
    cmd.arg(if query.contains(['*', '?', '[']) { "--glob" } else { "--fixed-strings" });
    cmd.args(["--", query, root]);
    cmd
}

pub fn search(req: &Value, home: &str, cancelled: &AtomicBool, partial: &dyn Fn(Map<String, Value>)) -> Result<Map<String, Value>, String> {
    let root = list::absolute(req["path"].as_str().unwrap_or(""), home);
    let kind = req["kind"].as_str().unwrap_or("");
    let content = req["content"] == true;
    let (days, min_mb) = (number(&req["days"]) as i64, number(&req["minMb"]));
    let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0);
    let mut child = command(req, &root).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|e| list::message(&e))?;
    let stdout = child.stdout.take().expect("piped");
    // Read aside, so a cancel is seen while the tool has nothing to say
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        for line in BufReader::new(stdout).split(b'\n') {
            let Ok(line) = line else { break };
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    let mut batch = Vec::new();
    let mut total = 0;
    let mut last = Instant::now();
    loop {
        if cancelled.load(Ordering::Relaxed) {
            break;
        }
        let line = match rx.recv_timeout(Duration::from_millis(50)) {
            Ok(l) => l,
            Err(RecvTimeoutError::Timeout) => continue,
            Err(RecvTimeoutError::Disconnected) => break,
        };
        let line = String::from_utf8_lossy(&line);
        if line.is_empty() {
            continue;
        }
        let path = line.trim_end_matches('/');
        let entry = list::entry(path, path.rsplit('/').next().unwrap_or(path)).0;
        if content
            && ((!kind.is_empty() && !kind_matches(kind, &entry))
                || (days > 0 && now - number(&entry["mtime"]) > days as f64 * 86400.0)
                || (min_mb > 0.0 && number(&entry["size"]) < min_mb * 1e6))
        {
            continue;
        }
        batch.push(entry);
        total += 1;
        if batch.len() >= 50 || last.elapsed() > Duration::from_millis(200) {
            partial(Map::from_iter([("entries".to_string(), Value::Array(std::mem::take(&mut batch)))]));
            last = Instant::now();
        }
        if total >= LIMIT {
            break;
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    Ok(Map::from_iter([
        ("entries".to_string(), Value::Array(batch)),
        ("count".to_string(), json!(total)),
        ("cancelled".to_string(), json!(cancelled.load(Ordering::Relaxed))),
    ]))
}
