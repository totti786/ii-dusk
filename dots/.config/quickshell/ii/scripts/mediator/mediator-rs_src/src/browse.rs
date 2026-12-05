//! What the Streaming tab shows before anything plays: Stremio (Cinemeta) catalogs, search,
//! titles and stream lists, the AniList anime catalogs, and remembering a hand-picked stream.
//! Replaces the shell's `scripts/stremio/stremio.py` and `scripts/anime/browse.py`; every
//! command prints one JSON value, and a failure is `{"error": "..."}` (the interface never crashes).
use crate::fileio;
use crate::http::Request;
use crate::parse::rx;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::path::PathBuf;

pub const CINEMETA: &str = "https://v3-cinemeta.strem.io";
const UA: &str = "ii-shell-stremio/1";
const CATALOG_TTL: f64 = 30.0 * 60.0;
const SEARCH_TTL: f64 = 10.0 * 60.0;
const META_TTL: f64 = 60.0 * 60.0;

type Res = Result<Value, String>;

fn quote(s: &str) -> String {
    percent_encoding::utf8_percent_encode(s, percent_encoding::NON_ALPHANUMERIC).to_string()
}

fn http_dir() -> PathBuf {
    crate::config::cache_dir().join("http")
}

fn cache_file(key: &str) -> PathBuf {
    http_dir().join(format!("{}.json", fileio::hex(&Sha256::digest(key.as_bytes()))))
}

fn fresh(path: &std::path::Path, ttl: f64) -> Option<Value> {
    let age = std::fs::metadata(path).ok()?.modified().ok()?.elapsed().ok()?.as_secs_f64();
    if age >= ttl {
        return None;
    }
    serde_json::from_str(&std::fs::read_to_string(path).ok()?).ok()
}

/// GET with a small disk cache: catalogs and metadata change slowly, so a repeat visit is
/// instant. A stale copy still answers when the network does not.
fn cached_fetch(url: &str, ttl: f64) -> Res {
    let path = cache_file(url);
    if let Some(v) = fresh(&path, ttl) {
        return Ok(v);
    }
    match Request::get(url).header("Content-Type", "application/json").agent(UA).json() {
        Ok(v) => {
            let _ = fileio::atomic_write_text(&path, &v.to_string(), 0o644);
            Ok(v)
        }
        Err(e) => match std::fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str(&t).ok()) {
            Some(stale) => Ok(stale), // stale beats nothing
            None => Err(e.describe()),
        },
    }
}

fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().map(|f| f != 0.0).unwrap_or(true),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

/// Python's `a or b or c`.
fn first(vals: &[&Value]) -> Value {
    vals.iter().find(|v| truthy(v)).map(|v| (*v).clone()).unwrap_or(Value::Null)
}

/// `str(value or "")`
fn text(v: &Value) -> String {
    match v {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        Value::Bool(false) => String::new(),
        other => other.to_string(),
    }
}

fn or_str(v: &Value) -> Value {
    json!(text(v))
}

fn or_list(vals: &[&Value]) -> Value {
    let v = first(vals);
    if v.is_null() { json!([]) } else { v }
}

fn card(m: &Value) -> Value {
    let year: String = text(&first(&[&m["releaseInfo"], &m["year"]])).chars().take(9).collect();
    json!({
        "id": first(&[&m["imdb_id"], &m["id"]]),
        "type": m["type"],
        "name": or_str(&m["name"]),
        "year": year,
        "poster": or_str(&m["poster"]),
        "rating": or_str(&m["imdbRating"]),
        "background": or_str(&m["background"]),
        "logo": or_str(&m["logo"]),
        "description": or_str(&m["description"]),
        "genres": or_list(&[&m["genres"], &m["genre"]]),
        "runtime": or_str(&m["runtime"]),
    })
}

fn metas(v: &Value) -> Vec<Value> {
    v["metas"].as_array().cloned().unwrap_or_default()
}

pub fn search(query: &str) -> Res {
    let one = |kind: &str| -> Vec<Value> {
        let url = format!("{CINEMETA}/catalog/{kind}/top/search={}.json", quote(query));
        cached_fetch(&url, SEARCH_TTL).map(|v| metas(&v).iter().take(12).map(card).collect()).unwrap_or_default()
    };
    let (movies, series) = std::thread::scope(|s| {
        let m = s.spawn(|| one("movie"));
        let t = s.spawn(|| one("series"));
        (m.join().unwrap_or_default(), t.join().unwrap_or_default())
    });
    Ok(Value::Array(movies.into_iter().chain(series).collect()))
}

pub fn top(kind: &str) -> Res {
    let v = cached_fetch(&format!("{CINEMETA}/catalog/{kind}/top.json"), CATALOG_TTL)?;
    Ok(Value::Array(metas(&v).iter().take(30).map(card).collect()))
}

/// One page (~50) of a Cinemeta catalog: sort is popular|top|year, filter a genre (or a year for
/// sort=year), skip the number of titles already shown.
pub fn browse(kind: &str, sort: &str, filter: &str, skip: i64) -> Res {
    let catalog = match sort { "popular" => "top", "top" => "imdbRating", "year" => "year", _ => "imdbRating" };
    let mut extras = vec![];
    if !filter.is_empty() {
        extras.push(format!("genre={}", quote(filter)));
    }
    if skip > 0 {
        extras.push(format!("skip={skip}"));
    }
    let tail = if extras.is_empty() { String::new() } else { format!("/{}", extras.join("&")) };
    let v = cached_fetch(&format!("{CINEMETA}/catalog/{kind}/{catalog}{tail}.json"), CATALOG_TTL)?;
    Ok(Value::Array(metas(&v).iter().map(card).collect()))
}

/// Cinemeta leaves HTML entities in names and text (O&apos;Connor).
fn clean(v: &Value) -> Value {
    match v {
        Value::String(s) => json!(html_escape::decode_html_entities(s).into_owned()),
        Value::Array(a) => Value::Array(a.iter().map(clean).collect()),
        Value::Object(o) => Value::Object(o.iter().map(|(k, x)| (k.clone(), clean(x))).collect()),
        other => other.clone(),
    }
}

fn num(v: &Value) -> f64 {
    v.as_f64().unwrap_or(0.0)
}

const ARABCITY: &str = "https://arabcity.fly.dev";

fn arabcity_base() -> String {
    std::env::var("MEDIATOR_ARABCITY_URL").unwrap_or_else(|_| ARABCITY.to_string()).trim_end_matches('/').to_string()
}

pub(crate) fn arabcity_target(ident: &str) -> Option<(&str, &str)> {
    let (kind, id) = ident.strip_prefix("arabcity:")?.split_once(':')?;
    (matches!(kind, "ArabCity-Akwam" | "ArabCity-alooytv") && id.starts_with("arabcity:")).then_some((kind, id))
}

pub(crate) fn kisskh_id(ident: &str) -> Option<&str> {
    let id = ident.strip_prefix("kisskh:")?;
    (!id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())).then_some(id)
}

fn ako_id(ident: &str) -> Option<&str> {
    let raw = ident.strip_prefix("ako:")?;
    let (provider, id) = raw.split_once(':')?;
    (matches!(provider, "shooflive" | "esheeeq" | "shoofvod" | "vidiplay" | "krmzy" | "stardima" |
        "txcima" | "arabfleex" | "topcinema" | "dimatoon" | "arabseed") && !id.is_empty()).then_some(raw)
}

pub(crate) fn arabic_id(ident: &str) -> bool {
    ako_id(ident).is_some() || arabcity_target(ident).is_some()
}

pub(crate) fn regional_id(ident: &str) -> bool {
    kisskh_id(ident).is_some() || arabic_id(ident)
}

pub(crate) fn kisskh(verb: &str, request: Value) -> Res {
    let addon = crate::addon::list().into_iter().find(|a| a.name == "kisskh")
        .ok_or("KissKH is disabled or missing")?;
    crate::addon::call(&addon, verb, request, crate::addon::SEARCH_TIME)
}

/// Keep the provider's internal id and type together; neither has an IMDb equivalent.
pub fn regional(region: &str, kind: &str, query: &str, skip: i64, filter: &str) -> Res {
    if !matches!(kind, "movie" | "series") {
        return Err("choose movies or series".into());
    }
    if region == "korean" {
        return Ok(kisskh("catalog", json!({"kind": kind, "query": query, "skip": skip, "sort": filter}))?["items"].clone());
    }
    if region != "arabic" {
        return Err("unknown streaming catalog".into());
    }
    let mut items = vec![];
    if let Some(base) = crate::stremio::ako_base() {
        // a search looks through the whole category mix; browsing narrows to the chosen shelf
        let shelves = if query.is_empty() { arabic_shelves(kind, filter) } else { arabic_shelves(kind, "") };
        let pages: Vec<Vec<Value>> = std::thread::scope(|scope| {
            let jobs: Vec<_> = shelves.iter().map(|(key, genre)| {
                let url = addon_path(&base, &format!("/catalog/{kind}/{key}{}.json", catalog_tail(query, skip, genre)));
                scope.spawn(move || cached_fetch(&url, SEARCH_TTL).ok().map(|reply| metas(&reply)).unwrap_or_default())
            }).collect();
            jobs.into_iter().map(|job| job.join().unwrap_or_default()).collect()
        });
        // take one title from each shelf in turn, so a page mixes providers instead of showing
        // one provider's block after another; the same title on two providers shows once
        let mut seen = std::collections::HashSet::new();
        for round in 0..pages.iter().map(Vec::len).max().unwrap_or(0) {
            for page in &pages {
                let Some(m) = page.get(round) else { continue };
                let Some(raw) = m["id"].as_str() else { continue };
                let id = format!("ako:{raw}");
                // search also returns single episodes and clips; a tab lists only whole titles
                if ako_id(&id).is_none() || !id.contains(&format!(":{kind}~")) { continue; }
                let mut c = card(m);
                c["name"] = json!(arabic_name(c["name"].as_str().unwrap_or("")));
                if !seen.insert(c["name"].as_str().unwrap_or("").to_string()) { continue; }
                c["id"] = json!(id);
                c["type"] = json!(kind);
                items.push(c);
            }
        }
    }
    // ArabCity provides a second catalog when AKO has nothing for the requested page or search.
    if items.is_empty() {
        let base = arabcity_base();
        let key = if kind == "movie" { "akoam-movies-29" } else { "akoam-series-29" };
        let ty = "ArabCity-Akwam";
        let reply = cached_fetch(&format!("{base}/catalog/{ty}/{key}{}.json", catalog_tail(query, skip, "")), SEARCH_TTL)?;
        items.extend(metas(&reply).iter().filter_map(|m| {
            let raw = m["id"].as_str()?.strip_prefix("arabcity:")?;
            let mut c = card(m);
            c["id"] = json!(format!("arabcity:{ty}:arabcity:{raw}"));
            c["type"] = json!(kind);
            Some(c)
        }));
    }
    Ok(Value::Array(items))
}

fn catalog_tail(query: &str, skip: i64, genre: &str) -> String {
    let mut extras = vec![];
    if !genre.is_empty() { extras.push(format!("genre={}", quote(genre))); }
    if skip > 0 { extras.push(format!("skip={skip}")); }
    if !query.is_empty() { extras.push(format!("search={}", quote(query))); }
    if extras.is_empty() { String::new() } else { format!("/{}", extras.join("&")) }
}

/// The add-on catalogs behind each Arabic shelf, as (catalog id, genre option).
fn arabic_shelves(kind: &str, shelf: &str) -> Vec<(&'static str, &'static str)> {
    let movies = kind == "movie";
    match (movies, shelf) {
        (false, "arabic") => vec![("shooflive-arabic-series", ""), ("shoofvod-series", "Arabic"), ("vidiplay-arabic-series", "")],
        (false, "ramadan") => vec![("shooflive-ramadan", ""), ("shoofvod-ramadan", ""), ("shoofvod-series", "Ramadan")],
        (false, "turkish") => vec![("shoofvod-turkish", ""), ("esheeeq-series", ""), ("krmzy-series", ""), ("vidiplay-turkish-series", "")],
        (false, "foreign") => vec![("shooflive-series", "Foreign"), ("vidiplay-series", "Foreign"), ("topcinema-series", ""), ("shooflive-series", "Dubbed")],
        (false, "asian") => vec![("shooflive-series", "Asian"), ("txcima-series", "Asian"), ("vidiplay-series", "Anime")],
        (false, "kids") => vec![("dimatoon-series", ""), ("vidiplay-series", "Anime")],
        (false, _) => vec![("shooflive-arabic-series", ""), ("shoofvod-series", "Arabic"), ("vidiplay-arabic-series", ""),
            ("shoofvod-turkish", ""), ("esheeeq-series", ""), ("shooflive-ramadan", "")],
        (true, "arabic") => vec![("shooflive-arabic-movies", ""), ("shoofvod-movies", "Arabic"), ("vidiplay-arabic-movies", ""), ("txcima-arabic-movies", "")],
        (true, "classic") => vec![("shoofvod-classic-movies", "")],
        (true, "turkish") => vec![("esheeeq-movies", ""), ("shooflive-movies", "Turkish"), ("vidiplay-movies", "Turkish")],
        (true, "foreign") => vec![("shooflive-movies", "Foreign"), ("vidiplay-movies", "Foreign"), ("topcinema-movies", "")],
        (true, "indian") => vec![("shooflive-movies", "Indian"), ("vidiplay-movies", "Indian")],
        (true, "kids") => vec![("shoofvod-movies", "Kids"), ("vidiplay-movies", "Cartoon"), ("stardima-movies", "")],
        (true, _) => vec![("shooflive-arabic-movies", ""), ("shoofvod-movies", "Arabic"), ("vidiplay-arabic-movies", ""),
            ("txcima-arabic-movies", ""), ("esheeeq-movies", ""), ("shoofvod-classic-movies", "")],
    }
}

/// Providers put the word for "series" or "film" in front of every title; the tab already says so.
fn arabic_name(name: &str) -> String {
    let mut name = name.trim();
    'strip: loop {
        for word in ["مشاهدة", "مسلسلات", "مسلسل", "فيلم", "انمي", "أنمي"] {
            // only a whole word: مسلسلاتي would be a different title
            if let Some(rest) = name.strip_prefix(word).filter(|r| r.starts_with(char::is_whitespace) && !r.trim().is_empty()) {
                name = rest.trim();
                continue 'strip;
            }
        }
        return name.to_string();
    }
}

fn addon_path(base: &str, route: &str) -> String {
    let (base, query) = base.split_once('?').unwrap_or((base, ""));
    let query = if query.is_empty() { String::new() } else { format!("?{query}") };
    format!("{}{route}{query}", base.trim_end_matches('/'))
}

fn arabic_target<'a>(kind: &'a str, ident: &'a str) -> Result<(String, &'a str, &'a str, &'static str), String> {
    if let Some(id) = ako_id(ident) {
        let base = crate::stremio::ako_base().ok_or("AKO needs a configured add-on URL")?;
        return Ok((base, kind, id, "AKO"));
    }
    let (ty, id) = arabcity_target(ident).ok_or("invalid Arabic title")?;
    Ok((arabcity_base(), ty, id, "ArabCity"))
}

pub(crate) fn arabic_streams(kind: &str, ident: &str, episode: &str) -> Res {
    let (base, ty, raw, label) = arabic_target(kind, ident)?;
    let target = if ident == episode { raw } else { episode };
    let url = crate::stremio::addon_stream_url(&base, ty, target);
    let mut data = crate::http::get_json_retry(&url, 12.0, 2).map_err(|e| e.describe())?;
    if label == "AKO" && data["streams"].as_array().is_some_and(Vec::is_empty) {
        // Some mirrors hand back an empty successful response during source discovery.
        data = Request::get(&url).timeout(12.0).once().json().unwrap_or(data);
    }
    Ok(Value::Array(data["streams"].as_array().into_iter().flatten()
        .filter(|s| s["url"].as_str().is_some_and(|url| url.starts_with("https://") || url.starts_with("http://")))
        .map(|s| parse_stream(s, label)).collect()))
}

pub fn meta(kind: &str, ident: &str) -> Res {
    if let Some(id) = kisskh_id(ident) {
        let meta = kisskh("regional-meta", json!({"kind": kind, "id": id}))?;
        if kind == "series" {
            warm_episode_cache(ident, meta["videos"].as_array().map(Vec::as_slice).unwrap_or_default());
        }
        return Ok(meta);
    }
    let url = if arabic_id(ident) {
        let (base, ty, id, _) = arabic_target(kind, ident)?;
        addon_path(&base, &format!("/meta/{ty}/{}.json", quote(id)))
    } else {
        format!("{CINEMETA}/meta/{kind}/{}.json", quote(ident))
    };
    let raw = cached_fetch(&url, META_TTL)?;
    let m = clean(&raw["meta"]);
    let mut videos: Vec<Value> = vec![];
    for (index, v) in m["videos"].as_array().cloned().unwrap_or_default().into_iter().enumerate() {
        if !truthy(&v["season"]) && kind == "series" && !regional_id(ident) {
            continue; // Cinemeta specials without a season number
        }
        let overview = text(&first(&[&v["overview"], &v["description"]])).replace('\r', "");
        let episode = first(&[&v["episode"], &v["number"]]);
        videos.push(json!({
            "id": v["id"],
            "season": v["season"].as_i64().filter(|n| *n > 0).unwrap_or(if regional_id(ident) { 1 } else { 0 }),
            "episode": if episode.is_null() { json!(if regional_id(ident) { index+1 } else { 0 }) } else { episode },
            "title": text(&first(&[&v["title"], &v["name"]])),
            "released": text(&v["released"]).chars().take(10).collect::<String>(),
            "thumbnail": or_str(&v["thumbnail"]),
            "overview": overview.trim(),
        }));
    }
    videos.sort_by(|a, b| (num(&a["season"]), num(&a["episode"])).partial_cmp(&(num(&b["season"]), num(&b["episode"]))).unwrap_or(std::cmp::Ordering::Equal));
    if kind == "series" && !videos.is_empty() {
        warm_episode_cache(ident, &videos);
    }
    let mut out = card(&m).as_object().cloned().unwrap_or_default();
    if regional_id(ident) {
        if m.is_null() { return Err("the Arabic add-on returned no details for this title".into()); }
        out.insert("id".into(), json!(ident));
        out.insert("type".into(), json!(kind));
        if let Some(name) = out.get("name").and_then(Value::as_str).map(arabic_name) {
            out.insert("name".into(), json!(name));
        }
    }
    let take = |v: &Value, n: usize| -> Value { Value::Array(v.as_array().map(|a| a.iter().take(n).cloned().collect()).unwrap_or_default()) };
    out.insert("description".into(), or_str(&m["description"]));
    out.insert("runtime".into(), or_str(&m["runtime"]));
    out.insert("genres".into(), or_list(&[&m["genres"]]));
    out.insert("background".into(), or_str(&m["background"]));
    out.insert("logo".into(), or_str(&m["logo"]));
    out.insert("cast".into(), take(&m["cast"], 12));
    out.insert("director".into(), or_list(&[&m["director"]]));
    out.insert("country".into(), or_str(&m["country"]));
    out.insert("writer".into(), take(&m["writer"], 4));
    out.insert("released".into(), json!(text(&m["released"]).chars().take(10).collect::<String>()));
    out.insert("awards".into(), or_str(&m["awards"]));
    out.insert("status".into(), or_str(&m["status"]));
    let trailer = m["trailers"].as_array().and_then(|t| t.iter().find_map(|t| t["source"].as_str().filter(|s| !s.is_empty()))).unwrap_or("");
    out.insert("trailer".into(), json!(trailer));
    out.insert("videos".into(), Value::Array(videos));
    Ok(Value::Object(out))
}

/// Share the episode list with the player (same file, same shape as its own fetch), so pressing
/// Play right after opening a title needs no second Cinemeta request.
fn warm_episode_cache(imdb: &str, videos: &[Value]) {
    let eps: Vec<Value> = videos.iter().filter(|v| truthy(&v["id"]) && truthy(&v["season"])).map(|v| json!({
        "id": v["id"], "number": format!("S{:02}E{:02}", v["season"].as_i64().unwrap_or(0), v["episode"].as_i64().unwrap_or(0)), "title": v["title"],
    })).collect();
    if !eps.is_empty() {
        crate::stremio::store_episodes(imdb, &eps);
    }
}

pub(crate) fn parse_stream(s: &Value, addon: &str) -> Value {
    let title = text(&first(&[&s["title"], &s["description"]]));
    let name = text(&s["name"]).replace('\n', " ");
    let seeds = rx(r"👤\s*(\d+)").captures(title.as_str()).ok().flatten().and_then(|c| c[1].parse::<i64>().ok()).unwrap_or(0);
    let size = rx(r"💾\s*([\d.]+\s*[KMGT]B)").captures(title.as_str()).ok().flatten().map(|c| c[1].to_string()).unwrap_or_default();
    let quality = rx(r"(?i)\b(2160p|4k|1080p|720p|480p)\b").captures(format!("{name} {title}").as_str()).ok().flatten().map(|c| c[1].to_lowercase()).unwrap_or_default();
    let hints = &s["behaviorHints"];
    let request = hints["proxyHeaders"]["request"].as_object();
    let header = |name: &str| request.into_iter().flatten().find(|(k, _)| k.eq_ignore_ascii_case(name))
        .and_then(|(_, value)| value.as_str()).filter(|value| !value.chars().any(char::is_control)).unwrap_or("");
    let url = s["url"].as_str().unwrap_or("");
    let hls = url::Url::parse(url).is_ok_and(|url| url.path().to_ascii_lowercase().ends_with(".m3u8"));
    let subtitle = s["subtitles"].as_array().into_iter().flatten().find_map(|sub| sub["url"].as_str()).unwrap_or("");
    json!({
        "name": name, "title": title.replace('\n', "  ·  "), "seeds": seeds, "size": size, "quality": quality,
        "infoHash": or_str(&s["infoHash"]),
        "fileIdx": if s["fileIdx"].is_null() { json!(-1) } else { s["fileIdx"].clone() },
        "url": or_str(&s["url"]), "filename": or_str(&hints["filename"]), "bingeGroup": or_str(&hints["bingeGroup"]),
        "sources": or_list(&[&s["sources"]]), "addon": addon, "server": if name.is_empty() { addon } else { &name }, "hls": hls,
        "referer": header("Referer"), "origin": header("Origin"), "userAgent": header("User-Agent"),
        "subtitles": subtitle,
    })
}

pub fn streams(kind: &str, ident: &str, title_id: &str) -> Res {
    if arabic_id(title_id) {
        return arabic_streams(kind, title_id, ident);
    }
    if kisskh_id(title_id).is_some() {
        return Ok(json!([]));
    }
    let mut out: Vec<Value> = vec![];
    let endpoints = crate::stremio::Endpoints::default();
    let mut bases = crate::stremio::direct_addons(&endpoints);
    for base in crate::stremio::addons(&endpoints) {
        if !bases.contains(&base) { bases.push(base); }
    }
    for base in bases {
        let url = crate::stremio::addon_stream_url(&base, kind, ident);
        let Ok(data) = Request::get(&url).header("Content-Type", "application/json").agent(UA).timeout(25.0).json() else { continue };
        out.extend(data["streams"].as_array().cloned().unwrap_or_default().iter()
            .filter(|s| truthy(&s["infoHash"]) || truthy(&s["url"])).map(|s| parse_stream(s, &base)));
    }
    out.sort_by_key(|s| (s["url"].as_str().unwrap_or("").is_empty(), std::cmp::Reverse(s["seeds"].as_i64().unwrap_or(0))));
    out.truncate(40);
    Ok(Value::Array(out))
}

/// Remember the stream picked for an episode; the player reads this file.
pub fn choose(args: &Value) -> Res {
    let show = text(&args["showId"]);
    let ep = text(&args["episodeId"]);
    if show.is_empty() || ep.is_empty() {
        return Err("showId and episodeId are required".into());
    }
    let path = crate::stremio::store_path();
    if truthy(&args["clear"]) {
        // "Use the direct stream": forget a hand-picked torrent so the player resolves normally
        fileio::update_json(&path, |d| {
            d.remove(&format!("{show}|{ep}"));
            d.remove(&format!("{show}|last"));
        }).map_err(|e| e.to_string())?;
        return Ok(json!({"ok": true}));
    }
    let mut keep = Map::new();
    for k in ["infoHash", "fileIdx", "url", "quality", "bingeGroup", "filename", "referer", "origin", "userAgent", "hls", "subtitles", "addon", "server"] {
        keep.insert(k.into(), args.get(k).cloned().unwrap_or(Value::Null));
    }
    keep.insert("chosen".into(), json!(true)); // picked by hand: played instead of the direct HLS stream
    let keep = Value::Object(keep);
    fileio::update_json(&path, |d| {
        d.insert(format!("{show}|{ep}"), keep.clone());
        d.insert(format!("{show}|last"), keep.clone());
    }).map_err(|e| e.to_string())?;
    Ok(json!({"ok": true}))
}

// ---- anime catalogs (AniList, no login) ----

const ANILIST: &str = "https://graphql.anilist.co";
const ANIME_QUERY: &str = "
query ($page: Int, $sort: [MediaSort], $search: String, $season: MediaSeason, $year: Int, $id: Int,
    $genres: [String], $tags: [String], $format: [MediaFormat], $status: MediaStatus, $notStatus: [MediaStatus],
    $source: [MediaSource], $country: CountryCode, $minScore: Int, $minPopularity: Int, $maxPopularity: Int,
    $minEpisodes: Int, $maxEpisodes: Int, $startAfter: FuzzyDateInt, $startBefore: FuzzyDateInt) {
  Page(page: $page, perPage: 30) {
    media(id: $id, type: ANIME, sort: $sort, search: $search, season: $season, seasonYear: $year,
        genre_in: $genres, tag_in: $tags, format_in: $format, status: $status, status_not_in: $notStatus,
        source_in: $source, countryOfOrigin: $country, averageScore_greater: $minScore,
        popularity_greater: $minPopularity, popularity_lesser: $maxPopularity,
        episodes_greater: $minEpisodes, episodes_lesser: $maxEpisodes,
        startDate_greater: $startAfter, startDate_lesser: $startBefore, isAdult: false) {
      id format episodes seasonYear averageScore description(asHtml: false) genres duration
      title { romaji english }
      bannerImage status season source
      nextAiringEpisode { episode airingAt }
      studios(isMain: true) { nodes { name } }
      trailer { id site }
      coverImage { extraLarge large }
    }
  }
}
";

fn current_season() -> (&'static str, i64) {
    let secs = crate::state::now() as i64;
    let days = secs.div_euclid(86400);
    // civil date from days since 1970-01-01
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + if month <= 2 { 1 } else { 0 };
    (["WINTER", "WINTER", "WINTER", "SPRING", "SPRING", "SPRING", "SUMMER", "SUMMER", "SUMMER", "FALL", "FALL", "FALL"][(month - 1) as usize], year)
}

fn title_case(s: &str) -> String {
    s.replace('_', " ").split(' ').map(|w| {
        let mut c = w.chars();
        match c.next() {
            Some(f) => f.to_uppercase().collect::<String>() + &c.as_str().to_lowercase(),
            None => String::new(),
        }
    }).collect::<Vec<_>>().join(" ")
}

const SEASONS: [&str; 4] = ["WINTER", "SPRING", "SUMMER", "FALL"];

/// The season `step` places from the given one, carrying the year across December.
fn shift_season(season: &str, year: i64, step: i64) -> (&'static str, i64) {
    let at = year * 4 + SEASONS.iter().position(|s| *s == season).unwrap_or(0) as i64 + step;
    (SEASONS[at.rem_euclid(4) as usize], at.div_euclid(4))
}

/// The GraphQL variables for one list: what the category asks for, then what the filters
/// change. A variable left out does not filter, so only chosen ones are set.
fn anime_variables(mode: &str, arg: &str, filters: &Value, page: i64) -> Res {
    if mode == "media" {
        return Ok(json!({"id": arg.parse::<i64>().map_err(|_| "media needs an AniList id".to_string())?}));
    }
    let (season, year) = current_season();
    let mut v = match mode {
        "season" | "next" | "last" => {
            let (s, y) = shift_season(season, year, match mode { "next" => 1, "last" => -1, _ => 0 });
            json!({"sort": ["POPULARITY_DESC"], "season": s, "year": y})
        }
        "airing" => json!({"sort": ["TRENDING_DESC"], "status": "RELEASING"}),
        "popular" => json!({"sort": ["POPULARITY_DESC"]}),
        "top" => json!({"sort": ["SCORE_DESC"]}),
        "favourites" => json!({"sort": ["FAVOURITES_DESC"]}),
        // well liked, not widely seen
        "gems" => json!({"sort": ["SCORE_DESC"], "minScore": 74, "minPopularity": 3000, "maxPopularity": 40000}),
        "new" => json!({"sort": ["START_DATE_DESC"], "notStatus": ["NOT_YET_RELEASED", "CANCELLED"], "minPopularity": 500}),
        "upcoming" => json!({"sort": ["POPULARITY_DESC"], "status": "NOT_YET_RELEASED"}),
        "movies" => json!({"sort": ["POPULARITY_DESC"], "format": ["MOVIE"]}),
        "donghua" => json!({"sort": ["POPULARITY_DESC"], "country": "CN"}),
        "search" => json!({"sort": ["SEARCH_MATCH"], "search": arg}),
        _ => json!({"sort": ["TRENDING_DESC"]}),
    };
    let map = v.as_object_mut().expect("an object");
    map.insert("page".into(), json!(page.max(1)));
    let chosen = |key: &str| filters[key].as_str().filter(|s| !s.is_empty());
    for key in ["genres", "tags"] {
        if filters[key].as_array().is_some_and(|a| !a.is_empty()) {
            map.insert(key.into(), filters[key].clone());
        }
    }
    for key in ["format", "source"] {
        if let Some(one) = chosen(key) {
            map.insert(key.into(), json!([one]));
        }
    }
    for key in ["status", "country"] {
        if let Some(one) = chosen(key) {
            map.insert(key.into(), json!(one));
        }
    }
    if let Some(sort) = chosen("sort") {
        map.insert("sort".into(), json!([sort]));
    }
    if let Some(score) = filters["minScore"].as_i64().filter(|n| *n > 0) {
        // AniList's bound is exclusive
        map.insert("minScore".into(), json!(score - 1));
    }
    let length = match chosen("length") {
        Some("short") => (None, Some(14)),
        Some("cour") => (Some(10), Some(27)),
        Some("long") => (Some(26), Some(101)),
        Some("epic") => (Some(100), None),
        _ => (None, None),
    };
    if let Some(n) = length.0 {
        map.insert("minEpisodes".into(), json!(n));
    }
    if let Some(n) = length.1 {
        map.insert("maxEpisodes".into(), json!(n));
    }
    // A chosen season or year replaces the category's own, never half of it
    let (when, span) = (chosen("season"), chosen("year"));
    if when.is_some() || span.is_some() {
        map.remove("season");
        map.remove("year");
        if let Some(s) = when {
            map.insert("season".into(), json!(s));
        }
        if let Some(span) = span {
            if let Ok(one) = span.parse::<i64>() {
                if when.is_some() {
                    map.insert("year".into(), json!(one));
                } else {
                    // by start date: films and specials often carry no season year
                    map.insert("startAfter".into(), json!(one * 10000));
                    map.insert("startBefore".into(), json!((one + 1) * 10000));
                }
            } else if let Some(decade) = span.strip_suffix('s').and_then(|d| d.parse::<i64>().ok()) {
                map.insert("startAfter".into(), json!(decade * 10000));
                map.insert("startBefore".into(), json!((decade + 10) * 10000));
            } else if span == "older" {
                map.insert("startBefore".into(), json!(19800000));
            }
        }
    }
    Ok(v)
}

pub fn anime(mode: &str, arg: &str) -> Res {
    anime_page(mode, arg, &Value::Null, 1)
}

/// One page (30 titles at most) of a category or search, narrowed by `filters`.
pub fn anime_page(mode: &str, arg: &str, filters: &Value, page: i64) -> Res {
    let variables = anime_variables(mode, arg, filters, page)?;
    // Lists change slowly: a repeat visit is answered from disk (a searched title for a few
    // minutes, a list for half an hour). A stale copy covers a dead network.
    let ttl = if mode == "search" { 600.0 } else if mode == "media" { 3600.0 } else { 1800.0 };
    let path = http_dir().join(format!("anilist-{}.json", fileio::hex(&Sha256::digest(format!("{variables}v4").as_bytes()))));
    let media = match fresh(&path, ttl) {
        Some(m) => m,
        None => {
            let body = json!({"query": ANIME_QUERY, "variables": variables}).to_string();
            let fetched = Request::get(ANILIST).header("Content-Type", "application/json").header("Accept", "application/json")
                .agent("ii-shell-anime/1").post(body.as_bytes()).json().map(|v| v["data"]["Page"]["media"].clone());
            match fetched {
                Ok(m) if m.is_array() => {
                    let _ = fileio::atomic_write_text(&path, &m.to_string(), 0o644);
                    m
                }
                other => match std::fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()) {
                    Some(stale) => stale,
                    None => return Err(match other { Err(e) => e.describe(), _ => "AniList sent no list".into() }),
                },
            }
        }
    };
    let cards: Vec<Value> = media.as_array().cloned().unwrap_or_default().iter().map(|m| {
        let t = &m["title"];
        let cover = &m["coverImage"];
        let desc = rx(r"<[^>]+>").replace_all(&text(&m["description"]).replace("<br>", " "), "").trim().to_string();
        let trailer = if m["trailer"]["site"] == "youtube" { m["trailer"]["id"].clone() } else { json!("") };
        json!({
            "id": m["id"],
            "title": text(&first(&[&t["english"], &t["romaji"]])),
            "search": text(&first(&[&t["romaji"], &t["english"]])),
            "poster": text(&first(&[&cover["extraLarge"], &cover["large"]])),
            "year": first(&[&m["seasonYear"]]).as_i64().map(|n| json!(n)).unwrap_or(json!("")),
            "rating": if truthy(&m["averageScore"]) { json!(format!("{:.1}", num(&m["averageScore"]) / 10.0)) } else { json!("") },
            "format": or_str(&m["format"]),
            "episodes": first(&[&m["episodes"]]).as_i64().map(|n| json!(n)).unwrap_or(json!(0)),
            "description": desc,
            "genres": or_list(&[&m["genres"]]),
            "banner": or_str(&m["bannerImage"]),
            "runtime": if truthy(&m["duration"]) { json!(format!("{} min", m["duration"])) } else { json!("") },
            "status": title_case(&text(&m["status"])),
            "next_airing": m["nextAiringEpisode"].get("episode")
                .map(|n| json!({"episode": n, "at": m["nextAiringEpisode"]["airingAt"]})),
            "season": title_case(&text(&m["season"])),
            "source": title_case(&text(&m["source"])),
            "studios": m["studios"]["nodes"].as_array().map(|a| a.iter().filter_map(|n| n["name"].as_str().filter(|s| !s.is_empty()).map(|s| json!(s))).collect::<Vec<_>>()).unwrap_or_default(),
            "trailer": trailer,
        })
    }).collect();
    Ok(Value::Array(cards))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cards_take_the_first_filled_field() {
        let c = card(&json!({"id": "tt1", "imdb_id": "", "type": "movie", "name": "Dune", "releaseInfo": "", "year": 2021, "genre": ["Sci-Fi"]}));
        assert_eq!(c["id"], "tt1");
        assert_eq!(c["year"], "2021");
        assert_eq!(c["genres"], json!(["Sci-Fi"]));
        assert_eq!(c["poster"], "");
    }

    #[test]
    fn arabic_titles_lose_the_word_for_series() {
        assert_eq!(arabic_name("مسلسل بيت بابا"), "بيت بابا");
        assert_eq!(arabic_name("  فيلم الجواهرجي 2026 "), "الجواهرجي 2026");
        assert_eq!(arabic_name("مسلسلات تركية"), "تركية");
        assert_eq!(arabic_name("مسلسلاتي"), "مسلسلاتي");
        assert_eq!(arabic_name("مسلسل"), "مسلسل");
        assert_eq!(arabic_name("مشاهدة فيلم ليلة"), "ليلة");
        assert_eq!(arabic_name("انمي Boku no Hero"), "Boku no Hero");
        assert_eq!(arabic_name("المهرج"), "المهرج");
    }

    #[test]
    fn request_headers_survive_the_picker_with_any_case() {
        let s = parse_stream(&json!({"url": "https://cdn.example/v/1.m3u8", "name": "AKO", "behaviorHints": {"proxyHeaders": {"request": {
            "referer": "https://site.example/", "ORIGIN": "https://site.example", "user-agent": "Mozilla/5.0 Test"}}}}), "https://a");
        assert_eq!((s["referer"].as_str(), s["origin"].as_str(), s["userAgent"].as_str()),
            (Some("https://site.example/"), Some("https://site.example"), Some("Mozilla/5.0 Test")));
        let src = crate::source::Source::from_json(&s).unwrap();
        assert_eq!((src.referer.as_str(), src.user_agent(), src.origin_header().as_deref()),
            ("https://site.example/", "Mozilla/5.0 Test", Some("https://site.example")));
        assert!(src.needs_headers() && src.hls);
        // a header with a line break is dropped, not forwarded to mpv
        let bad = parse_stream(&json!({"url": "https://h/x.mp4", "behaviorHints": {"proxyHeaders": {"request": {"Referer": "https://a\r\nCookie: x"}}}}), "https://a");
        assert_eq!(bad["referer"], "");
        // a source without custom headers keeps the default agent
        let plain = crate::source::Source::from_json(&parse_stream(&json!({"url": "https://h/x.mp4"}), "https://a")).unwrap();
        assert!(!plain.needs_headers());
    }

    #[test]
    fn streams_are_read_the_way_the_picker_expects() {
        let s = parse_stream(&json!({"name": "Torrentio\n1080p", "title": "Dune.2021.mkv\n👤 42 💾 3.1 GB", "infoHash": "abc", "behaviorHints": {"filename": "Dune.mkv"}}), "https://a");
        assert_eq!((s["seeds"].as_i64(), s["size"].as_str(), s["quality"].as_str()), (Some(42), Some("3.1 GB"), Some("1080p")));
        assert_eq!(s["fileIdx"], -1);
        assert_eq!(s["title"], "Dune.2021.mkv  ·  👤 42 💾 3.1 GB");
        assert_eq!(s["filename"], "Dune.mkv");
    }

    #[test]
    fn seasons_carry_across_the_year() {
        assert_eq!(shift_season("FALL", 2026, 1), ("WINTER", 2027));
        assert_eq!(shift_season("WINTER", 2026, -1), ("FALL", 2025));
        assert_eq!(shift_season("SPRING", 2026, 0), ("SPRING", 2026));
    }

    #[test]
    fn anime_filters_narrow_a_category() {
        let plain = anime_variables("trending", "", &Value::Null, 0).unwrap();
        assert_eq!(plain, json!({"sort": ["TRENDING_DESC"], "page": 1}));
        let v = anime_variables("popular", "", &json!({"genres": ["Action"], "tags": [], "format": "TV",
            "status": "", "minScore": 80, "length": "cour", "sort": "SCORE_DESC", "year": "2010s"}), 3).unwrap();
        assert_eq!(v, json!({"sort": ["SCORE_DESC"], "page": 3, "genres": ["Action"], "format": ["TV"],
            "minScore": 79, "minEpisodes": 10, "maxEpisodes": 27, "startAfter": 20100000, "startBefore": 20200000}));
        let search = anime_variables("search", "naruto", &json!({"country": "JP"}), 1).unwrap();
        assert_eq!((search["search"].as_str(), search["sort"][0].as_str(), search["country"].as_str()),
            (Some("naruto"), Some("SEARCH_MATCH"), Some("JP")));
        assert!(anime_variables("media", "x", &Value::Null, 1).is_err());
    }

    #[test]
    fn a_chosen_year_replaces_the_season_category() {
        let year = anime_variables("season", "", &json!({"year": "2020"}), 1).unwrap();
        assert!(year.get("season").is_none() && year.get("year").is_none());
        assert_eq!(year["startAfter"], 20200000);
        let both = anime_variables("season", "", &json!({"year": "2020", "season": "FALL"}), 1).unwrap();
        assert_eq!((both["season"].as_str(), both["year"].as_i64()), (Some("FALL"), Some(2020)));
        let untouched = anime_variables("next", "", &json!({}), 1).unwrap();
        assert!(untouched["season"].is_string() && untouched["year"].is_i64());
    }

    #[test]
    fn entities_and_titles_are_cleaned() {
        assert_eq!(clean(&json!({"a": ["O&apos;Connor"]})), json!({"a": ["O'Connor"]}));
        assert_eq!(title_case("NOT_YET_RELEASED"), "Not Yet Released");
        let (season, year) = current_season();
        assert!(["WINTER", "SPRING", "SUMMER", "FALL"].contains(&season) && year >= 2025);
    }
}
