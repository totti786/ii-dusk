//! File types, as `fm_helper.py` decides them: shared-mime-info through GIO.
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};

extern "C" {
    fn g_content_type_guess(name: *const c_char, data: *const u8, size: usize, uncertain: *mut c_int) -> *mut c_char;
    fn g_content_type_is_a(a: *const c_char, b: *const c_char) -> c_int;
    fn g_content_type_get_icon(t: *const c_char) -> *mut c_void;
    fn g_themed_icon_get_names(icon: *mut c_void) -> *const *const c_char;
    fn g_object_unref(o: *mut c_void);
    fn g_free(p: *mut c_void);
}

const SNIFF_BYTES: usize = 4096;
const NO_SNIFF_PREFIXES: [&str; 3] = ["/run/user/", "/media/", "/mnt/"];
const GENERIC: [&str; 3] = ["application/octet-stream", "text/plain", "application/x-zerosize"];

fn cstr(s: &str) -> CString {
    CString::new(s.replace('\0', "")).unwrap_or_default()
}

fn guess(name: Option<&str>, data: Option<&[u8]>) -> String {
    let name = name.map(cstr);
    let mut uncertain = 0;
    // SAFETY: the pointers are valid for the call; the result is ours to free.
    unsafe {
        let r = g_content_type_guess(
            name.as_ref().map_or(std::ptr::null(), |n| n.as_ptr()),
            data.map_or(std::ptr::null(), |d| d.as_ptr()),
            data.map_or(0, |d| d.len()),
            &mut uncertain,
        );
        let out = CStr::from_ptr(r).to_string_lossy().into_owned();
        g_free(r.cast());
        out
    }
}

fn is_a(a: &str, b: &str) -> bool {
    // SAFETY: two valid C strings.
    unsafe { g_content_type_is_a(cstr(a).as_ptr(), cstr(b).as_ptr()) != 0 }
}

/// `file` is the path of a non-empty regular file whose head may be read.
pub fn mime(name: &str, is_dir: bool, file: Option<&str>) -> String {
    if is_dir {
        return "inode/directory".into();
    }
    let data = file.filter(|p| !NO_SNIFF_PREFIXES.iter().any(|x| p.starts_with(x))).and_then(|p| {
        use std::io::Read;
        let mut buf = Vec::with_capacity(SNIFF_BYTES);
        std::fs::File::open(p).ok()?.take(SNIFF_BYTES as u64).read_to_end(&mut buf).ok()?;
        Some(buf)
    });
    let by_name = guess(Some(name), None);
    let Some(data) = data.filter(|d| !d.is_empty()) else { return by_name };
    let by_content = guess(None, Some(&data));
    let generic = |m: &str| GENERIC.contains(&m);
    if generic(&by_content) {
        guess(Some(name), Some(&data))
    } else if generic(&by_name) || is_a(&by_name, &by_content) {
        if generic(&by_name) { by_content } else { by_name }
    } else if is_a(&by_content, "text/plain") && is_a(&by_name, "text/plain") {
        by_name
    } else {
        by_content
    }
}

pub fn icon_names(mime: &str) -> Vec<String> {
    let mut out = Vec::new();
    // SAFETY: a content type icon is a GThemedIcon; its names end with NULL and live as long as it.
    unsafe {
        let icon = g_content_type_get_icon(cstr(mime).as_ptr());
        if icon.is_null() {
            return out;
        }
        let mut p = g_themed_icon_get_names(icon);
        while !p.is_null() && !(*p).is_null() {
            let n = CStr::from_ptr(*p).to_string_lossy();
            if !n.ends_with("-symbolic") {
                out.push(n.into_owned());
            }
            p = p.add(1);
        }
        g_object_unref(icon);
    }
    out.truncate(6);
    out
}

/// mime type -> command, from the freedesktop .thumbnailer files.
pub fn thumbnailers(home: &str) -> HashMap<String, String> {
    let data = std::env::var("XDG_DATA_HOME").unwrap_or_else(|_| format!("{home}/.local/share"));
    let mut out = HashMap::new();
    for dir in ["/usr/share/thumbnailers".into(), "/usr/local/share/thumbnailers".into(), format!("{data}/thumbnailers")] {
        let dir: String = dir;
        let Ok(rd) = std::fs::read_dir(&dir) else { continue };
        let mut files: Vec<_> = rd.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "thumbnailer")).collect();
        files.sort();
        for f in files {
            let Ok(raw) = std::fs::read(f) else { continue };
            let (mut exec, mut mimes) = (String::new(), String::new());
            for line in String::from_utf8_lossy(&raw).lines() {
                if let Some(v) = line.strip_prefix("Exec=") {
                    exec = v.trim().into();
                } else if let Some(v) = line.strip_prefix("MimeType=") {
                    mimes = v.into();
                }
            }
            for m in mimes.split(';') {
                if !m.is_empty() && !exec.is_empty() {
                    out.insert(m.trim().to_string(), exec.clone());
                }
            }
        }
    }
    out
}
const CODE_EXT: &[&str] = &["bash", "c", "cc", "cmake", "conf", "cpp", "cs", "css", "diff", "fish", "go", "h", "hpp", "htm", "html", "ini", "java", "js", "json", "jsx", "kt", "lua", "mk", "nix", "patch", "php", "py", "qml", "rb", "rs", "scss", "sh", "sql", "svelte", "swift", "toml", "ts", "tsx", "vue", "xml", "yaml", "yml", "zsh"];
const ARCHIVE_MIME: &[&str] = &["application/gzip", "application/java-archive", "application/vnd.debian.binary-package", "application/vnd.rar", "application/x-7z-compressed", "application/x-archive", "application/x-bzip-compressed-tar", "application/x-bzip2", "application/x-cd-image", "application/x-compressed-tar", "application/x-cpio", "application/x-iso9660-image", "application/x-lzma", "application/x-rar", "application/x-rpm", "application/x-tar", "application/x-xz", "application/x-xz-compressed-tar", "application/x-zstd-compressed-tar", "application/zip", "application/zstd"];
const ARCHIVE_EXT: &[&str] = &[".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2", ".tgz", ".txz", ".zip", ".7z", ".rar", ".tar", ".iso"];
const TEXT_EXTRA: &[&str] = &["application/javascript", "application/json", "application/sql", "application/toml", "application/x-desktop", "application/x-shellscript", "application/x-yaml", "application/xml", "image/svg+xml"];
const CODE_MIME: &[&str] = &["application/x-perl", "application/x-php", "application/x-ruby", "application/x-sh", "text/css", "text/html", "text/javascript", "text/x-c++hdr", "text/x-c++src", "text/x-chdr", "text/x-cmake", "text/x-csrc", "text/x-diff", "text/x-go", "text/x-java", "text/x-lua", "text/x-makefile", "text/x-patch", "text/x-python", "text/x-qml", "text/x-rust", "text/x-script.python", "text/x-shellscript", "text/x-sql"];
const BOOK_MIME: &[&str] = &["application/vnd.comicbook+zip", "application/vnd.comicbook-rar", "application/x-cbr", "application/x-cbz", "application/x-mobipocket-ebook", "image/vnd.djvu"];
const EXEC_MIME: &[&str] = &["application/vnd.microsoft.portable-executable", "application/x-executable", "application/x-mach-binary", "application/x-msdownload", "application/x-pie-executable", "application/x-sharedlib"];

/// The coarse category the views map to an icon and a colour.
pub fn kind_of(name: &str, mime: &str, is_dir: bool, mode: u32) -> &'static str {
    if is_dir {
        return "folder";
    }
    let low = name.to_lowercase();
    let ext = low.rsplit_once('.').map_or("", |x| x.1);
    let generic = GENERIC.contains(&mime);
    let by_ext = |list: &[&str]| generic && list.contains(&ext);
    if mime.starts_with("image/") {
        "image"
    } else if mime.starts_with("video/") {
        "video"
    } else if mime.starts_with("audio/") {
        "audio"
    } else if mime == "application/pdf" {
        "pdf"
    } else if ARCHIVE_MIME.contains(&mime) || (generic && ARCHIVE_EXT.iter().any(|x| low.ends_with(x))) {
        "archive"
    } else if TEXT_EXTRA.contains(&mime) || (generic && CODE_EXT.contains(&ext)) || CODE_MIME.contains(&mime) {
        "code"
    } else if mime.contains("spreadsheet") || mime.contains("ms-excel") || mime == "text/csv" || by_ext(&["xlsx", "xls", "ods", "csv"]) {
        "sheet"
    } else if mime.starts_with("text/") {
        "text"
    } else if mime.contains("presentation") || mime.contains("ms-powerpoint") || by_ext(&["pptx", "ppt", "odp"]) {
        "slides"
    } else if mime.contains("wordprocessing") || mime.contains("msword") || mime == "application/rtf" || by_ext(&["docx", "doc", "odt", "rtf"]) {
        "doc"
    } else if mime.contains("epub") || BOOK_MIME.contains(&mime) || by_ext(&["epub", "mobi", "azw3", "djvu", "cbz", "cbr"]) {
        "book"
    } else if mime.starts_with("font/") || mime.contains("font") || by_ext(&["ttf", "otf", "woff", "woff2"]) {
        "font"
    } else if EXEC_MIME.contains(&mime) || (mode & 0o111 != 0 && generic) {
        "exec"
    } else {
        "file"
    }
}
