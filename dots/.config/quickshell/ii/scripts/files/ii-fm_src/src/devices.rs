//! `devices`, `net_places` and `kdc_devices`: the window asks every few seconds, so they
//! are answered here or the Python helper would never close.
use serde_json::{json, Value};
use std::io::Read;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const KDC_DEV: &str = "/modules/kdeconnect/devices/";

/// (success, stdout, stderr). Err when it could not start or overran `timeout`.
fn run(cmd: &str, args: &[&str], timeout: u64) -> Result<(bool, String, String), String> {
    let mut child = Command::new(cmd)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| crate::list::message(&e))?;
    fn drain(mut r: impl Read + Send + 'static) -> std::thread::JoinHandle<String> {
        std::thread::spawn(move || {
            let mut b = Vec::new();
            let _ = r.read_to_end(&mut b);
            String::from_utf8_lossy(&b).into_owned()
        })
    }
    let out = drain(child.stdout.take().expect("piped"));
    let err = drain(child.stderr.take().expect("piped"));
    let end = Instant::now() + Duration::from_secs(timeout);
    loop {
        if let Some(status) = child.try_wait().map_err(|e| crate::list::message(&e))? {
            return Ok((status.success(), out.join().unwrap_or_default(), err.join().unwrap_or_default()));
        }
        if Instant::now() >= end {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!("Command '{cmd}' timed out after {timeout} seconds"));
        }
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn installed(cmd: &str) -> bool {
    std::env::var_os("PATH").is_some_and(|p| std::env::split_paths(&p).any(|d| d.join(cmd).is_file()))
}

fn size_label(n: u64) -> String {
    for (unit, div) in [("TB", 1e12), ("GB", 1e9), ("MB", 1e6)] {
        if n as f64 >= div {
            let v = n as f64 / div;
            return if v >= 10.0 || unit == "MB" { format!("{v:.0} {unit}") } else { format!("{v:.1} {unit}") };
        }
    }
    format!("{n} B")
}

fn text<'a>(n: &'a Value, key: &str) -> &'a str {
    n[key].as_str().unwrap_or("")
}

fn number(n: &Value) -> u64 {
    n.as_u64().or_else(|| n.as_f64().map(|f| f as u64)).or_else(|| n.as_str().and_then(|s| s.parse().ok())).unwrap_or(0)
}

fn flag(n: &Value) -> bool {
    n.as_bool().unwrap_or_else(|| number(n) != 0)
}

/// A readable title and a one-line detail for a block device.
fn device_name(n: &Value, parent: Option<&Value>, removable: bool, mp: &str) -> (String, String) {
    let fs = text(n, "fstype");
    let size = number(&n["size"]);
    let fsname = match fs {
        "ntfs" => "NTFS".into(),
        "vfat" => "FAT32".into(),
        "exfat" => "exFAT".into(),
        "ext4" => "ext4".into(),
        "btrfs" => "Btrfs".into(),
        "xfs" => "XFS".into(),
        "f2fs" => "F2FS".into(),
        "iso9660" => "Disc".into(),
        other => other.to_uppercase(),
    };
    let label = text(n, "label").trim();
    let part = text(n, "partlabel").trim();
    let model = text(parent.unwrap_or(n), "model").trim().replace('_', " ");
    let or = |a: &str, b: &str| if a.is_empty() { b.to_string() } else { a.to_string() };
    let title = if mp == "/" {
        or(label, "System")
    } else if mp == "/home" {
        or(label, "Home partition")
    } else if !label.is_empty() {
        label.into()
    } else if !part.is_empty() && !["basic data partition", "linux filesystem", "linux data"].contains(&part.to_lowercase().as_str()) {
        part.into()
    } else if (fs == "ntfs" || fs == "exfat") && !removable {
        "Windows drive".into()
    } else if removable {
        or(&model, "Removable drive")
    } else if !model.is_empty() {
        format!("{model} ({})", size_label(size))
    } else {
        format!("{fsname} volume")
    };
    let detail = [size_label(size), fsname].into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join(" · ");
    (title, detail)
}

fn walk(nodes: &Value, parent: Option<&Value>, out: &mut Vec<Value>) {
    for n in nodes.as_array().into_iter().flatten() {
        let mp = n["mountpoints"].as_array().into_iter().flatten().filter_map(Value::as_str).find(|m| !m.is_empty()).unwrap_or("");
        let fs = text(n, "fstype");
        if !fs.is_empty()
            && !["swap", "crypto_LUKS", "LVM2_member"].contains(&fs)
            && ["part", "disk", "crypt", "lvm"].contains(&text(n, "type"))
            && !(mp.starts_with("/boot") || mp.starts_with("/var/lib"))
        {
            let removable = flag(&n["rm"]) || flag(&n["hotplug"]);
            let (title, detail) = device_name(n, parent, removable, mp);
            let system = mp == "/" || mp == "/home";
            if !mp.is_empty() || removable || !system {
                out.push(json!({"dev": n["path"], "name": title, "detail": detail, "size": number(&n["size"]), "fs": fs,
                    "mount": mp, "removable": removable, "used": number(&n["fsused"]), "system": system}));
            }
        }
        walk(&n["children"], Some(n), out);
    }
}

pub fn devices() -> Result<Value, String> {
    let (_, stdout, _) = run("lsblk", &["-J", "-b", "-o", "NAME,PATH,LABEL,PARTLABEL,SIZE,FSTYPE,MOUNTPOINTS,RM,TYPE,HOTPLUG,PKNAME,FSUSED,MODEL,VENDOR"], 30)?;
    let mut out = Vec::new();
    if let Ok(data) = serde_json::from_str::<Value>(&stdout) {
        walk(&data["blockdevices"], None, &mut out);
    }
    Ok(json!({"devices": out}))
}

pub fn kdc_devices() -> Result<Value, String> {
    if !installed("kdeconnect-cli") {
        return Ok(json!({"devices": [], "available": false}));
    }
    let (_, stdout, _) = run("kdeconnect-cli", &["-a", "--id-name-only"], 10)?;
    let mut out = Vec::new();
    for line in stdout.lines() {
        let Some((did, name)) = line.trim().split_once(' ') else { continue };
        if did.is_empty() || name.is_empty() {
            continue;
        }
        let prop = |sub: &str, iface: &str, prop: &str| -> String {
            let path = format!("{KDC_DEV}{did}{sub}");
            let iface = format!("org.kde.kdeconnect.device{iface}");
            match run("busctl", &["--user", "get-property", "org.kde.kdeconnect", &path, &iface, prop], 3) {
                Ok((true, v, _)) => v.trim().split_once(' ').map_or(String::new(), |x| x.1.trim().trim_matches('"').to_string()),
                _ => String::new(),
            }
        };
        let kind = prop("", "", "type");
        let battery: i64 = prop("/battery", ".battery", "charge").parse().unwrap_or(-1);
        let charging = prop("/battery", ".battery", "isCharging") == "true";
        out.push(json!({"id": did, "name": name, "type": if kind.is_empty() { "smartphone".into() } else { kind },
            "battery": battery, "charging": charging}));
    }
    Ok(json!({"devices": out, "available": true}))
}

/// The gvfsd-fuse path of a mounted gvfs location: what `gio info` calls the local path.
fn local_path(uri: &str) -> String {
    let Ok((_, info, _)) = run("gio", &["info", "-a", "standard::name", uri], 5) else { return String::new() };
    let exists = |p: &str| std::path::Path::new(p).exists();
    if let Some(p) = info.lines().find_map(|l| l.strip_prefix("local path: ")).map(str::trim).filter(|p| exists(p)) {
        return p.into();
    }
    if let Some((scheme, rest)) = uri.split_once("://") {
        let host = rest.split('/').next().unwrap_or("");
        // SAFETY: getuid cannot fail.
        let guess = format!("/run/user/{}/gvfs/{scheme}:host={host}", unsafe { libc::getuid() });
        if exists(&guess) {
            return guess;
        }
    }
    String::new()
}

/// gvfs mounts that are mounted now, and phones that can be mounted.
pub fn net_places() -> Result<Value, String> {
    if !installed("gio") {
        return Ok(json!({"mounts": [], "available": false}));
    }
    let (_, stdout, _) = run("gio", &["mount", "-li"], 10)?;
    let scheme = |uri: &str| uri.split(':').next().unwrap_or("").to_string();
    // (name, uri, local path, mounted)
    let mut out: Vec<(String, String, String, bool)> = Vec::new();
    let mut idle: Vec<(String, String)> = Vec::new();
    let mut volume = String::new();
    for line in stdout.lines() {
        if let Some(name) = line.strip_prefix("Volume(").and_then(|r| r.split_once("): ")).map(|x| x.1) {
            volume = name.into();
            continue;
        }
        let indented = line.starts_with(char::is_whitespace);
        if let Some(root) = line.trim_start().strip_prefix("activation_root=").filter(|r| indented && !r.is_empty() && !r.contains(char::is_whitespace)) {
            if !volume.is_empty() {
                // A phone that is plugged in but not opened yet is only a volume, with no mount
                if ["mtp", "gphoto2", "afc"].contains(&scheme(root).as_str()) {
                    idle.push((volume.clone(), root.into()));
                }
                volume.clear();
                continue;
            }
        }
        let Some((name, uri)) = line.trim().strip_prefix("Mount(").and_then(|r| r.split_once("): ")).and_then(|x| x.1.split_once(" -> ")) else { continue };
        if uri.contains(char::is_whitespace) || ["file", "trash", "recent", "network"].contains(&scheme(uri).as_str()) {
            continue;
        }
        let local = local_path(uri);
        // The same mount is listed twice for a phone (a shadow mount and the real one)
        if let Some(dup) = out.iter_mut().find(|o| o.1.trim_end_matches('/') == uri.trim_end_matches('/')) {
            if dup.2.is_empty() {
                dup.2 = local;
            }
            continue;
        }
        out.push((name.into(), uri.into(), local, true));
    }
    let have: Vec<String> = out.iter().map(|o| o.1.trim_end_matches('/').to_string()).collect();
    for (name, uri) in idle {
        if !have.iter().any(|h| h == uri.trim_end_matches('/')) {
            out.push((name, uri, String::new(), false));
        }
    }
    let mounts: Vec<Value> = out.into_iter().map(|(name, uri, path, mounted)| json!({"name": name, "uri": uri, "scheme": scheme(&uri), "path": path, "mounted": mounted})).collect();
    Ok(json!({"mounts": mounts, "available": true}))
}
