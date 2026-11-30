//! Direct HLS streams from vidy.st, looked up by IMDb id via its TMDB id (port of `mediator/vidy.py`).
//! vidy.st is a Next.js player fronting a REST sources API
//! (`api.wecollege.net/<city>/sources` — 18 city mirrors of the same backend). No token, no
//! captcha, no browser: the response is encrypted with a custom keystream cipher whose full
//! implementation ships in the site's own JS (reverse-engineered from chunk
//! `122-bb050f642789605a.js` in mpv-grab and validated against the live client).
//!
//! Flow: GET `/seed?mediaId=<tmdb>` (the seed rotates, ~30 s TTL) → GET
//! `/<city>/sources?title=…&mediaType=…&year=…&episodeId=…&seasonId=…&tmdbId=…&imdbId=…&enc=2&seed=…`
//! → base64url(`mvm1` ^ keystream + JSON). Streams are plain HLS needing only the player-origin
//! `Referer: https://www.vidy.st/`. vidy keys on the TMDB id, which Stremio show ids do not
//! carry — `meta` resolves it from Cinemeta (keyless) and caches it. Failing fast matters:
//! callers fall back to torrents, so a dead source costs seconds.
use base64::Engine;
use serde_json::{json, Value};
use std::time::Duration;

use crate::errors::{describe_http, StreamError};
use crate::http::{HttpError, Request};

pub const API: &str = "https://api.wecollege.net";
pub const SITE: &str = "https://www.vidy.st";
pub const TIMEOUT: f64 = 8.0;
pub const RETRIES: usize = 2;
pub const BACKOFF: f64 = 1.0;
pub const CITIES: [&str; 18] = [
    "miami", "boise", "nashville", "chicago", "vegas", "reno", "oakland", "seattle", "phoenix",
    "atlanta", "portland", "austin", "dallas", "munich", "berlin", "paris", "delhi", "cancun",
];

// ── The site's keystream cipher ─────────────────────────────────────────────────────
const MAGIC: &[u8; 4] = b"mvm1"; // decrypt integrity prefix
const K1: u32 = 2654435769; // the obfuscator's favorite prime

#[derive(Clone)]
pub struct Endpoints {
    pub api: String,
    pub site: String,
    pub cinemeta: String,
}

impl Default for Endpoints {
    fn default() -> Self {
        Endpoints { api: API.into(), site: SITE.into(), cinemeta: "https://v3-cinemeta.strem.io".into() }
    }
}

fn err(s: impl Into<String>) -> StreamError {
    StreamError(s.into())
}

fn imul(a: u32, b: u32) -> u32 {
    // Math.imul(x, y) >>> 0
    a.wrapping_mul(b)
}

fn fmix(h: u32) -> u32 {
    // murmur3 fmix32 — the client's `m`
    let mut h = h ^ (h >> 16);
    h = imul(h, 2246822507);
    h ^= h >> 13;
    h = imul(h, 3266489909);
    h ^= h >> 16;
    h
}

/// Even-branch state init (the odd/RC4 arm is dead code: `I(x) = (x*(x+1)&1)==1` is never
/// true, an obfuscator no-op). `S` is a sparse 61-slot table; unassigned slots read as 0 and
/// `d in S` matters in `next`.
struct State {
    s: [Option<u32>; 61],
    acc: u32,
}

fn init(seed: &str, media_id: u32) -> State {
    let mut fnv: u32 = 2166136261;
    for ch in seed.chars() {
        fnv = imul(fnv ^ (ch as u32), 16777619);
    }
    let mut s = fmix(fmix(fnv) ^ fmix((media_id) ^ K1));
    let mut st = State { s: [None; 61], acc: 0 };
    for e in 0u32..8 {
        let idx = (s % 61) as usize;
        s = s.wrapping_add(K1).rotate_left(7 + (7 & e));
        st.s[idx] = Some(s ^ fmix(s));
        s = fmix(s.wrapping_add(idx as u32));
    }
    st.acc = fmix(2779096485u32 ^ s);
    st
}

fn next(st: &mut State, counter: u32) -> u32 {
    let d = (st.acc % 61) as usize;
    let i = st.s[d].unwrap_or(0);
    let s = i ^ imul(K1, counter.wrapping_add(1));
    let odd = if st.s[d].is_some() { st.acc & s } else { 0 };
    let l = (st.acc ^ s) | odd;
    let l = l.wrapping_add(st.acc).rotate_left(d as u32) ^ st.acc.rotate_left(imul(d as u32, 7));
    st.acc = fmix(l.wrapping_add(K1));
    st.s[d] = Some(st.acc);
    st.acc
}

fn keystream(seed: &str, media_id: u32, length: usize) -> Vec<u8> {
    let mut st = init(seed, media_id);
    let mut out = Vec::with_capacity(length + 4);
    let mut counter = 0u32;
    while out.len() < length {
        let w = next(&mut st, counter);
        counter = counter.wrapping_add(1);
        out.extend_from_slice(&w.to_le_bytes());
    }
    out.truncate(length);
    out
}

fn decrypt(payload: &str, seed: &str, media_id: u32) -> Result<Value, StreamError> {
    let raw = base64::engine::general_purpose::URL_SAFE
        .decode(payload)
        .or_else(|_| {
            // the API sends unpadded base64url
            let mut p = payload.to_string();
            while !p.len().is_multiple_of(4) {
                p.push('=');
            }
            base64::engine::general_purpose::URL_SAFE.decode(p.as_bytes())
        })
        .map_err(|e| err(format!("the answer did not decrypt (base64: {e})")))?;
    let ks = keystream(seed, media_id, raw.len());
    let data: Vec<u8> = raw.iter().zip(ks.iter()).map(|(a, b)| a ^ b).collect();
    if data.len() < 4 || &data[..4] != MAGIC {
        // the cipher broke: every mirror would fail the same way, so stop here
        return Err(err("the answer did not decrypt (the site changed its seed or cipher)"));
    }
    serde_json::from_slice(&data[4..]).map_err(|e| err(format!("the decrypted answer was not JSON ({e})")))
}

// ── HTTP ────────────────────────────────────────────────────────────────────────────
fn get(url: &str, headers: &[(&str, &str)], timeout: f64, backoff: f64) -> Result<Vec<u8>, StreamError> {
    let mut last: Option<HttpError> = None;
    for attempt in 0..RETRIES {
        let mut r = Request::get(url).timeout(timeout).header("Accept", "*/*");
        for (k, v) in headers {
            r = r.header(k, v);
        }
        match r.send() {
            Ok(b) => return Ok(b),
            Err(HttpError::Status(c)) if c < 500 => return Err(err(describe_http(c))),
            Err(e) => last = Some(e),
        }
        if attempt + 1 < RETRIES {
            std::thread::sleep(Duration::from_secs_f64(backoff));
        }
    }
    Err(err(last.map(|e| e.describe()).unwrap_or_else(|| "no answer".into())))
}

/// Preflight: does the stream still serve a playlist?
pub fn manifest_ok(url: &str, referer: &str, backoff: f64) -> bool {
    get(url, &[("Referer", referer)], TIMEOUT, backoff).ok()
        .map(|b| String::from_utf8_lossy(&b).starts_with("#EXTM3U"))
        .unwrap_or(false)
}

fn pct(s: &str) -> String {
    const KEEP: &percent_encoding::AsciiSet = &percent_encoding::NON_ALPHANUMERIC
        .remove(b'_')
        .remove(b'.')
        .remove(b'-')
        .remove(b'~');
    percent_encoding::utf8_percent_encode(s, KEEP).to_string()
}

// ── IMDb → TMDB (vidy keys on the TMDB id) ──────────────────────────────────────────
pub fn meta_cache_path(imdb: &str) -> std::path::PathBuf {
    crate::config::cache_dir().join("vidy").join(format!("{imdb}.json"))
}

/// TMDB id, title and year for the sources request, resolved through Cinemeta. Cached forever:
/// an IMDb id does not change its TMDB id.
pub fn meta(ep: &Endpoints, kind: &str, imdb: &str) -> Result<Value, StreamError> {
    if let Ok(text) = std::fs::read_to_string(meta_cache_path(imdb)) {
        if let Ok(cached) = serde_json::from_str::<Value>(&text) {
            if cached["tmdb"].as_str().map(|s| !s.is_empty()).unwrap_or(false) {
                return Ok(cached);
            }
        }
    }
    let typ = if kind == "tv" { "series" } else { "movie" };
    let body = get(&format!("{}/meta/{typ}/{imdb}.json", ep.cinemeta),
                   &[("Accept", "application/json")], TIMEOUT, BACKOFF)?;
    let info = &serde_json::from_slice::<Value>(&body).map_err(|e| err(format!("Cinemeta answered with invalid JSON ({e})")))?["meta"];
    let out = json!({
        "tmdb": info["moviedb_id"].as_i64().map(|v| v.to_string()).unwrap_or_default(),
        "title": info["name"].as_str().unwrap_or(""),
        "year": info["releaseInfo"].as_str().unwrap_or("").chars().take(4).collect::<String>(),
    });
    if out["tmdb"].as_str().map(|s| s.is_empty()).unwrap_or(true) {
        return Err(err(format!("Cinemeta has no TMDB id for {imdb}")));
    }
    let _ = crate::fileio::atomic_write_text(&meta_cache_path(imdb), &out.to_string(), 0o644);
    Ok(out)
}

/// Stream dicts in the shape `stremio` uses, best quality first.
pub fn streams(ep: &Endpoints, kind: &str, imdb: &str, season: i64, episode: i64, check: bool) -> Result<Vec<Value>, StreamError> {
    streams_with(ep, kind, imdb, season, episode, check, TIMEOUT, BACKOFF)
}

#[allow(clippy::too_many_arguments)]
pub fn streams_with(ep: &Endpoints, kind: &str, imdb: &str, season: i64, episode: i64, check: bool, timeout: f64, backoff: f64) -> Result<Vec<Value>, StreamError> {
    if kind != "movie" && kind != "tv" {
        return Err(err(format!("unsupported kind '{kind}'")));
    }
    let m = meta(ep, kind, imdb)?;
    let media_id = m["tmdb"].as_str().unwrap_or("").parse::<u32>().map_err(|_| err("bad TMDB id"))?;
    let mut params = vec![
        ("title".to_string(), m["title"].as_str().unwrap_or("").to_string()),
        ("mediaType".to_string(), kind.to_string()),
        ("year".to_string(), m["year"].as_str().unwrap_or("").to_string()),
        ("tmdbId".to_string(), media_id.to_string()),
        ("imdbId".to_string(), imdb.to_string()),
        ("enc".to_string(), "2".to_string()),
    ];
    if kind == "tv" {
        params.push(("seasonId".to_string(), season.max(1).to_string()));
        params.push(("episodeId".to_string(), episode.max(1).to_string()));
    }
    let site = ep.site.clone();
    let referer = format!("{site}/");
    let mut urls: Vec<Value> = vec![];
    let mut problems: Vec<String> = vec![];
    for city in CITIES {
        let seed = match get(&format!("{}/seed?mediaId={media_id}", ep.api),
                             &[("Accept", "application/json"), ("Origin", site.as_str()), ("Referer", referer.as_str())], timeout, backoff)
            .and_then(|b| serde_json::from_slice::<Value>(&b).map_err(|e| err(format!("the seed endpoint answered with invalid JSON ({e})"))))
            .and_then(|j| j["seed"].as_str().map(str::to_string).ok_or_else(|| err("the seed endpoint gave no seed")))
        {
            Ok(s) => s,
            Err(e) => { problems.push(format!("{city}: {}", e.0)); continue; }
        };
        let mut qs: Vec<String> = params.iter().map(|(k, v)| format!("{k}={}", pct(v))).collect();
        qs.push(format!("seed={}", pct(&seed)));
        let sources_url = format!("{}/{city}/sources?{}", ep.api, qs.join("&"));
        match get(&sources_url, &[("Accept", "*/*"), ("Origin", site.as_str()), ("Referer", referer.as_str())], timeout, backoff)
            .and_then(|b| String::from_utf8(b).map_err(|e| err(format!("the sources answer was not text ({e})"))))
            .and_then(|t| decrypt(&t, &seed, media_id))
        {
            Err(e) if e.0.contains("did not decrypt") => return Err(e),
            Err(e) => { problems.push(format!("{city}: {}", e.0)); continue; }
            Ok(j) => {
                urls = j["sources"].as_array().cloned().unwrap_or_default().into_iter()
                    .filter(|s| s["url"].as_str().map(|u| u.starts_with("http")).unwrap_or(false))
                    .collect();
            }
        }
        if !urls.is_empty() {
            break;
        }
    }
    if urls.is_empty() {
        return Err(err(format!("no source from any city server ({})", problems.join("; "))));
    }
    let mut out = vec![];
    for (i, s) in urls.iter().enumerate() {
        let url = s["url"].as_str().unwrap_or_default().to_string();
        let q = s["quality"].as_str().unwrap_or("").to_lowercase();
        if check && !manifest_ok(&url, &referer, backoff) {
            continue;
        }
        out.push(json!({"infoHash": "", "fileIdx": -1, "url": url,
            "quality": if q.ends_with('p') { q } else { "hls".to_string() },
            "seeds": 0, "bingeGroup": "vidy", "filename": "", "referer": referer, "source": i + 1}));
        if check {
            break; // the first live source is the one played; the rest are only listed on request
        }
    }
    if out.is_empty() {
        return Err(err("every source failed its playlist check"));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::testserver::serve;
    use std::collections::HashMap;

    const SEED: &str = "a-rotating-seed";
    const TMDB: u32 = 27205;

    fn enc(body: &Value, media_id: u32) -> String {
        let mut raw = MAGIC.to_vec();
        raw.extend_from_slice(body.to_string().as_bytes());
        let ks = keystream(SEED, media_id, raw.len());
        let blob: Vec<u8> = raw.iter().zip(ks.iter()).map(|(a, b)| a ^ b).collect();
        base64::engine::general_purpose::URL_SAFE.encode(blob)
    }

    fn ep(base: &str) -> Endpoints {
        Endpoints { api: base.into(), site: base.into(), cinemeta: base.into() }
    }

    /// The test server answers the whole flow: Cinemeta meta, the rotating seed, encrypted
    /// sources and plain manifests.
    /// The test server answers the whole flow: Cinemeta meta, the rotating seed, encrypted
    /// sources and plain manifests. The sources route must carry the exact query the
    /// implementation sends (the tiny server matches path+query).
    fn sources_route(kind: &str, tmdb: u32, imdb: &str, title: &str, year: &str, body: String) -> (String, (u16, String)) {
        let media = if kind == "tv" { "tv" } else { "movie" };
        let mut qs = format!("title={}&mediaType={media}&year={year}&tmdbId={tmdb}&imdbId={imdb}&enc=2", pct(title));
        if kind == "tv" {
            qs = format!("title={}&mediaType=tv&year={year}&tmdbId={tmdb}&imdbId={imdb}&enc=2&seasonId=2&episodeId=5", pct(title));
        }
        (format!("/miami/sources?{qs}&seed={SEED}"), (200, body))
    }

    fn vidy_server(sources: &str) -> crate::http::testserver::Server {
        let meta = r#"{"meta": {"moviedb_id": 27205, "name": "Inception", "releaseInfo": "2010-07-16"}}"#;
        let body = enc(&json!({ "sources": serde_json::from_str::<Value>(sources).unwrap() }), TMDB);
        serve(HashMap::from([
            ("/meta/movie/tt1.json".into(), (200, meta.into())),
            ("/meta/series/tt1.json".into(), (200, meta.into())),
            (format!("/seed?mediaId={TMDB}"), (200, format!(r#"{{"seed":"{SEED}"}}"#))),
            sources_route("movie", TMDB, "tt1", "Inception", "2010", body),
            ("/live.m3u8".into(), (200, "#EXTM3U\n#EXTINF:4,\n/seg.ts\n".into())),
            ("/dead.m3u8".into(), (404, "gone".into())),
        ]))
    }

    #[test]
    fn cipher_roundtrip() {
        let body = json!({"sources": [{"url": "https://h/v/1.m3u8", "quality": "1080p"}]});
        let j = decrypt(&enc(&body, TMDB), SEED, TMDB).unwrap();
        assert_eq!(j["sources"][0]["quality"], "1080p");
        assert!(decrypt("bm90LWNpcGhlci10ZXh0", SEED, TMDB).unwrap_err().0.contains("did not decrypt"));
    }

    #[test]
    fn keystream_is_deterministic() {
        assert_eq!(keystream(SEED, TMDB, 64), keystream(SEED, TMDB, 64));
        assert_eq!(keystream(SEED, TMDB, 64).len(), 64);
        assert_ne!(keystream(SEED, TMDB, 64), keystream(SEED, 999, 64));
    }

    #[test]
    fn unsupported_kind() {
        assert_eq!(streams_with(&ep("http://127.0.0.1:1"), "show", "tt1", 0, 0, false, 2.0, 0.0).unwrap_err().0,
                   "unsupported kind 'show'");
    }

    #[test]
    fn full_flow_movie() {
        let dir = tempfile::tempdir().unwrap();
        std::env::set_var("MEDIATOR_CACHE_DIR", dir.path());
        let s = vidy_server(r#"[{"url": "https://x/live.m3u8", "quality": "1080p"},
                               {"url": "https://x/other.m3u8", "quality": "480p"}]"#);
        // check=false: the sources are listed without the playlist preflight (that check is
        // tested on its own below; a fake host here would only burn timeouts)
        let v = streams_with(&ep(&s.base), "movie", "tt1", 0, 0, false, 3.0, 0.0).unwrap();
        std::env::remove_var("MEDIATOR_CACHE_DIR");
        assert_eq!(v.len(), 2);
        assert_eq!(v[0]["url"], "https://x/live.m3u8");
        assert_eq!(v[0]["quality"], "1080p");
        assert_eq!(v[1]["source"], 2);
        assert_eq!(v[0]["bingeGroup"], "vidy");
        assert_eq!(v[0]["referer"], format!("{}/", s.base));
    }

    #[test]
    fn check_picks_the_first_live_manifest() {
        // An inline server (port known before the routes are built) lets the sources body
        // carry urls on the server itself: one dead playlist, one live.
        use std::io::{BufRead, BufReader, Write};
        use std::net::TcpListener;
        use std::sync::{Arc, Mutex};

        let dir = tempfile::tempdir().unwrap();
        std::env::set_var("MEDIATOR_CACHE_DIR", dir.path());

        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", l.local_addr().unwrap());
        let served = Arc::new(Mutex::new(vec![]));
        let served2 = served.clone();
        let sources_body = enc(&json!({"sources": [
            {"url": format!("{base}/dead.m3u8"), "quality": "1080p"},
            {"url": format!("{base}/live.m3u8"), "quality": "480p"}]}), TMDB);
        std::thread::spawn(move || {
            for stream in l.incoming().flatten() {
                let mut s = stream;
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut line = String::new();
                if r.read_line(&mut line).is_err() { continue }
                let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
                loop {
                    let mut h = String::new();
                    if r.read_line(&mut h).unwrap_or(0) <= 2 { break }
                }
                served2.lock().unwrap().push(path.clone());
                let (code, body): (u16, String) = if path.starts_with("/meta/") {
                    (200, r#"{"meta": {"moviedb_id": 27205, "name": "Inception", "releaseInfo": "2010-07-16"}}"#.into())
                } else if path.starts_with("/seed?") {
                    (200, format!(r#"{{"seed":"{SEED}"}}"#))
                } else if path.starts_with("/miami/sources") {
                    (200, sources_body.clone())
                } else if path.starts_with("/live.m3u8") {
                    (200, "#EXTM3U\n#EXTINF:4,\n/seg.ts\n".into())
                } else {
                    (404, "gone".into())
                };
                let _ = write!(s, "HTTP/1.1 {code} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
            }
        });
        let v = streams_with(&ep(&base), "movie", "tt1", 0, 0, true, 3.0, 0.0).unwrap();
        std::env::remove_var("MEDIATOR_CACHE_DIR");
        assert_eq!(v.len(), 1);
        assert_eq!(v[0]["url"], format!("{base}/live.m3u8"));
        assert_eq!(v[0]["quality"], "480p"); // the dead 1080p one is skipped
        let hits = served.lock().unwrap();
        assert!(hits.iter().any(|p| p.starts_with("/live.m3u8")));
    }

    #[test]
    fn full_flow_tv_carries_season_and_episode() {
        let dir = tempfile::tempdir().unwrap();
        std::env::set_var("MEDIATOR_CACHE_DIR", dir.path());
        // the city server echoes what it was asked: prove the season/episode numbers travel
        let body = enc(&json!({"echo": true, "sources": [{"url": "https://x/live.m3u8", "quality": "720p"}]}), 1396);
        let s = serve(HashMap::from([
            ("/meta/series/tt1.json".into(), (200, r#"{"meta":{"moviedb_id":1396,"name":"Breaking Bad","releaseInfo":"2008"}}"#.into())),
            (format!("/seed?mediaId=1396"), (200, format!(r#"{{"seed":"{SEED}"}}"#))),
            sources_route("tv", 1396, "tt1", "Breaking Bad", "2008", body),
            ("/live.m3u8".into(), (200, "#EXTM3U\n".into())),
        ]));
        let ep = Endpoints { api: s.base.clone(), site: s.base.clone(), cinemeta: s.base.clone() };
        let v = streams_with(&ep, "tv", "tt1", 2, 5, false, 3.0, 0.0).unwrap();
        std::env::remove_var("MEDIATOR_CACHE_DIR");
        assert_eq!(v[0]["quality"], "720p");
        // and the request that carried them reached the mirror
        let binding = s.hits.lock().unwrap();
        let asked = binding.iter().find(|r| r.contains("/miami/sources")).unwrap();
        assert!(asked.contains("seasonId=2") && asked.contains("episodeId=5") && asked.contains("tmdbId=1396"), "{asked}");
    }

    #[test]
    fn every_city_empty_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        std::env::set_var("MEDIATOR_CACHE_DIR", dir.path());
        let body = enc(&json!({"sources": []}), 1);
        let s = serve(HashMap::from([
            ("/meta/movie/tt1.json".into(), (200, r#"{"meta":{"moviedb_id":1,"name":"x"}}"#.into())),
            ("/seed?mediaId=1".into(), (200, r#"{"seed":"s"}"#.into())),
            sources_route("movie", 1, "tt1", "x", "", body),
        ]));
        let ep = Endpoints { api: s.base.clone(), site: s.base.clone(), cinemeta: s.base.clone() };
        let e = streams_with(&ep, "movie", "tt1", 0, 0, false, 3.0, 0.0).unwrap_err().0;
        std::env::remove_var("MEDIATOR_CACHE_DIR");
        assert!(e.contains("no source from any city server"), "{e}");
    }

    #[test]
    fn cinemeta_without_tmdb_id_is_a_clear_error() {
        let s = serve(HashMap::from([
            ("/meta/movie/tt9.json".into(), (200, r#"{"meta": {"name": "Obscure"}}"#.into())),
        ]));
        let ep = Endpoints { api: "http://127.0.0.1:1".into(), site: "http://127.0.0.1:1".into(), cinemeta: s.base.clone() };
        assert!(meta(&ep, "movie", "tt9").unwrap_err().0.contains("no TMDB id"));
    }
}
