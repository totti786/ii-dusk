//! `list` for a real directory.
use crate::types;
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

fn filemode(mode: u32) -> String {
    let kind = match mode & libc::S_IFMT {
        libc::S_IFLNK => 'l',
        libc::S_IFSOCK => 's',
        libc::S_IFREG => '-',
        libc::S_IFBLK => 'b',
        libc::S_IFDIR => 'd',
        libc::S_IFCHR => 'c',
        libc::S_IFIFO => 'p',
        _ => '?',
    };
    let mut s = String::from(kind);
    for (shift, special, lower) in [(6, 0o4000, 's'), (3, 0o2000, 's'), (0, 0o1000, 't')] {
        let bits = mode >> shift;
        s.push(if bits & 4 != 0 { 'r' } else { '-' });
        s.push(if bits & 2 != 0 { 'w' } else { '-' });
        s.push(match (mode & special != 0, bits & 1 != 0) {
            (true, true) => lower,
            (true, false) => lower.to_ascii_uppercase(),
            (false, true) => 'x',
            (false, false) => '-',
        });
    }
    s
}

pub fn entry(path: &str, name: &str) -> (Value, String) {
    let hidden = name.starts_with('.');
    let Ok(lst) = std::fs::symlink_metadata(path) else {
        let mime = "application/octet-stream";
        return (json!({"name": name, "path": path, "isDir": false, "isLink": false, "size": 0, "mtime": 0, "kind": "file",
            "mime": mime, "hidden": hidden, "mode": "", "broken": true}), mime.into());
    };
    let is_link = lst.file_type().is_symlink();
    let (mut broken, mut target) = (false, String::new());
    let mut st = lst;
    if is_link {
        target = std::fs::read_link(path).map(|t| t.to_string_lossy().into_owned()).unwrap_or_default();
        match std::fs::metadata(path) {
            Ok(m) => st = m,
            Err(_) => broken = true,
        }
    }
    let is_dir = st.is_dir();
    let mime = types::mime(name, is_dir, (st.is_file() && st.len() > 0).then_some(path));
    let mtime = st.mtime() as f64 + st.mtime_nsec() as f64 * 1e-9;
    (json!({"name": name, "path": path, "isDir": is_dir, "isLink": is_link, "target": target, "broken": broken,
        "size": if is_dir { 0 } else { st.len() }, "mtime": mtime, "mode": filemode(st.mode()), "mime": mime,
        "kind": types::kind_of(name, &mime, is_dir, st.mode()), "hidden": hidden}), mime)
}

/// Python's `os.path.abspath(os.path.expanduser(p))`.
pub fn absolute(path: &str, home: &str) -> String {
    let p = match path.strip_prefix('~') {
        Some(rest) if rest.is_empty() || rest.starts_with('/') => format!("{home}{rest}"),
        _ => path.to_string(),
    };
    let p = if p.starts_with('/') {
        p
    } else {
        format!("{}/{p}", std::env::current_dir().map(|d| d.to_string_lossy().into_owned()).unwrap_or_default())
    };
    let mut parts: Vec<&str> = Vec::new();
    for part in p.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            _ => parts.push(part),
        }
    }
    format!("/{}", parts.join("/"))
}

pub fn message(e: &std::io::Error) -> String {
    let s = e.to_string();
    s.split(" (os error").next().unwrap_or(&s).to_string()
}

#[derive(Default)]
pub struct Types {
    icons: HashMap<String, Vec<String>>,
    thumbnailers: HashMap<String, String>,
}

impl Types {
    pub fn new(home: &str) -> Self {
        Types { icons: HashMap::new(), thumbnailers: types::thumbnailers(home) }
    }

    fn describe(&mut self, mimes: &HashSet<String>, out: &mut Map<String, Value>) {
        let mut icons = Map::new();
        for m in mimes {
            let names = self.icons.entry(m.clone()).or_insert_with(|| types::icon_names(m));
            icons.insert(m.clone(), json!(names));
        }
        out.insert("icons".into(), Value::Object(icons));
        out.insert("thumbable".into(), json!(mimes.iter().filter(|m| self.thumbnailers.contains_key(*m)).collect::<Vec<_>>()));
    }
}

pub enum Outcome {
    Done(Map<String, Value>),
    Cancelled,
    Failed(String),
    /// A name that is not UTF-8: Python's to handle.
    Unsupported,
}

pub fn list(path: &str, home: &str, types: &std::sync::Mutex<Types>, cancelled: &AtomicBool, partial: &dyn Fn(Map<String, Value>)) -> Outcome {
    let p = absolute(path, home);
    if !std::path::Path::new(&p).is_dir() {
        return Outcome::Failed(format!("Not a directory: {p}"));
    }
    let reader = match std::fs::read_dir(&p) {
        Ok(r) => r,
        Err(e) => return Outcome::Failed(message(&e)),
    };
    let mut entries = Vec::new();
    let mut mimes = HashSet::new();
    let (mut streamed, mut shown) = (false, None::<Instant>);
    let mut total_read = 0usize;
    for item in reader {
        if cancelled.load(Ordering::Relaxed) {
            return Outcome::Cancelled;
        }
        let item = match item {
            Ok(i) => i,
            Err(e) => return Outcome::Failed(message(&e)),
        };
        let os_name = item.file_name();
        let name = match std::str::from_utf8(os_name.as_bytes()) {
            Ok(n) => n.into(),
            // Python starts the listing over, which only works before any of it has been sent
            Err(_) if !streamed => return Outcome::Unsupported,
            Err(_) => os_name.to_string_lossy(),
        };
        let full = if p == "/" { format!("/{name}") } else { format!("{p}/{name}") };
        let (value, mime) = entry(&full, &name);
        entries.push(value);
        mimes.insert(mime);
        total_read += 1;
        // A huge folder shows up while it is still being read. After that only a slow read sends more
        if entries.len() >= 800 && total_read >= 1600 && shown.map_or(true, |t| t.elapsed() >= Duration::from_millis(700)) {
            shown = Some(Instant::now());
            let mut m = Map::new();
            m.insert("entries".into(), Value::Array(std::mem::take(&mut entries)));
            types.lock().unwrap().describe(&mimes, &mut m);
            partial(m);
            streamed = true;
        }
    }
    let (mut free, mut total, mut writable) = (0u64, 0u64, false);
    if let Ok(c) = std::ffi::CString::new(p.as_str()) {
        // SAFETY: a valid C string and a zeroed statvfs to fill.
        unsafe {
            let mut s: libc::statvfs = std::mem::zeroed();
            if libc::statvfs(c.as_ptr(), &mut s) == 0 {
                free = s.f_bavail as u64 * s.f_frsize as u64;
                total = s.f_blocks as u64 * s.f_frsize as u64;
            }
            writable = libc::access(c.as_ptr(), libc::W_OK) == 0;
        }
    }
    let mut m = Map::new();
    m.insert("path".into(), json!(p));
    m.insert("entries".into(), Value::Array(entries));
    m.insert("streamed".into(), json!(streamed));
    m.insert("free".into(), json!(free));
    m.insert("total".into(), json!(total));
    m.insert("writable".into(), json!(writable));
    types.lock().unwrap().describe(&mimes, &mut m);
    Outcome::Done(m)
}
