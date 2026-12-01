//! The running player's playlist: feeding it the episodes that follow, and changing episode
//! inside it. A front end sends `script-message mediator-goto <episode-id> [torrent]` to mpv's
//! socket; the episode is resolved while the current one keeps playing and then loaded into the
//! same window. A switch that fails leaves, or puts back, what was playing.
use crate::anime_provider::{ProviderError, Source};
use crate::native_player::{label, titled_entry, ResolveNext};
use crate::player;
use serde_json::{json, Value};
use std::collections::{HashMap, VecDeque};
use std::io::{BufRead, BufReader};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::Mutex;
use std::thread::Scope;
use std::time::{Duration, Instant};

pub const MESSAGE: &str = "mediator-goto";

/// Resolves an episode a front end asked for; the flag says a torrent was explicitly accepted.
pub type ResolveGoto<'a> = &'a (dyn Fn(&str, bool) -> Result<(Value, Source), ProviderError> + Sync);
/// Told how a requested switch went: `switching`, then `switched` or `switch_failed`.
pub type Report<'a> = &'a (dyn Fn(Value) + Sync);
/// Stream URL -> (episode id, episode, player title)
pub type ByUrl = HashMap<String, (String, Value, String)>;

struct Feed {
    pending: VecDeque<String>,
    /// Bumped whenever the playlist is replaced, so a slower lookup for the old one is dropped
    generation: u64,
}

/// Set while a switch is loading
struct Held {
    /// the player's own `idle` and `force-window`
    idle: Value,
    window: Value,
    /// what was playing before, to go back to
    back: Option<String>,
}

#[derive(PartialEq)]
enum Opened {
    Yes,
    No,
    /// a newer request took over, or the player is closing
    Superseded,
}

pub struct Playlist<'a> {
    sock: &'a str,
    name: &'a str,
    episodes: &'a [Value],
    order: &'a [String],
    by_url: &'a Mutex<ByUrl>,
    done: &'a AtomicBool,
    window: i64,
    /// the player was started with a user agent and origin for the whole run
    global_headers: bool,
    resolve_next: ResolveNext<'a>,
    resolve_goto: Option<ResolveGoto<'a>>,
    report: Option<Report<'a>>,
    open_timeout: Duration,
    sources: Mutex<HashMap<String, Source>>,
    feed: Mutex<Feed>,
    latest: AtomicU64,
    held: Mutex<Option<Held>>,
    lookups: AtomicUsize,
}

pub struct Setup<'a> {
    pub sock: &'a str,
    pub name: &'a str,
    pub episodes: &'a [Value],
    pub order: &'a [String],
    pub queue: Vec<String>,
    pub first: Source,
    pub by_url: &'a Mutex<ByUrl>,
    pub done: &'a AtomicBool,
    pub window: i64,
    pub resolve_next: ResolveNext<'a>,
    pub resolve_goto: Option<ResolveGoto<'a>>,
    pub report: Option<Report<'a>>,
}

/// mpv's options for one playlist entry.
fn entry_options(label: &str, source: &Source) -> String {
    let mut opts = vec![format!("force-media-title={}", player::kv_value(label))];
    if !source.subtitles.is_empty() {
        opts.push(format!("sub-file={}", player::kv_value(&source.subtitles)));
    }
    if !source.referer.is_empty() {
        opts.push(format!("referrer={}", player::kv_value(&source.referer)));
        if let Ok(u) = url::Url::parse(&source.referer) {
            if let Some(h) = u.host_str() {
                let port = u.port().map(|p| format!(":{p}")).unwrap_or_default();
                opts.push(format!("user-agent={}", player::kv_value(crate::http::UA)));
                opts.push(format!("http-header-fields={}", player::kv_value(&format!("Origin: {}://{h}{port}", u.scheme()))));
            }
        }
    }
    opts.join(",")
}

impl<'a> Playlist<'a> {
    pub fn new(s: Setup<'a>) -> Self {
        Playlist {
            sock: s.sock, name: s.name, episodes: s.episodes, order: s.order, by_url: s.by_url, done: s.done, window: s.window,
            global_headers: !s.first.referer.is_empty(),
            resolve_next: s.resolve_next, resolve_goto: s.resolve_goto, report: s.report,
            open_timeout: Duration::from_secs(45),
            sources: Mutex::new(HashMap::from([(s.first.url.clone(), s.first)])),
            feed: Mutex::new(Feed { pending: s.queue.into(), generation: 0 }),
            latest: AtomicU64::new(0),
            held: Mutex::new(None),
            lookups: AtomicUsize::new(0),
        }
    }

    /// A source is being looked up, which cannot be interrupted and may take minutes.
    pub fn looking_up(&self) -> bool {
        self.lookups.load(Ordering::SeqCst) > 0
    }

    fn lookup<T>(&self, find: impl FnOnce() -> T) -> T {
        self.lookups.fetch_add(1, Ordering::SeqCst);
        let found = find();
        self.lookups.fetch_sub(1, Ordering::SeqCst);
        found
    }

    fn command(&self, command: &[Value]) -> bool {
        player::ipc_command(self.sock, command, 5.0).map(|r| r["error"] == "success").unwrap_or(false)
    }

    fn get(&self, property: &str) -> Option<Value> {
        let r = player::ipc_command(self.sock, &[json!("get_property"), json!(property)], 5.0)?;
        (r["error"] == "success").then(|| r["data"].clone())
    }

    fn nap(&self, time: Duration) {
        let end = Instant::now() + time;
        while Instant::now() < end && !self.done.load(Ordering::SeqCst) {
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    fn wait_for_player(&self) {
        for _ in 0..200 {
            if std::path::Path::new(self.sock).exists() || self.done.load(Ordering::SeqCst) {
                return;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    /// The episodes that follow `episode_id`.
    fn after(&self, episode_id: &str) -> VecDeque<String> {
        let from = self.order.iter().position(|x| x == episode_id).map(|p| p + 1).unwrap_or(self.order.len());
        self.order[from..].iter().cloned().collect()
    }

    // ── feeding ─────────────────────────────────────────────────────────────

    /// Keeps `window` episodes ahead of the one playing.
    pub fn feed(&self) {
        self.wait_for_player();
        while !self.done.load(Ordering::SeqCst) {
            let job = {
                let mut feed = self.feed.lock().unwrap();
                let ahead = || {
                    let at = self.get("playlist-pos")?.as_i64().filter(|p| *p >= 0)?;
                    Some(self.get("playlist-count")?.as_i64()? - at - 1)
                };
                if !feed.pending.is_empty() && ahead().map(|n| n < self.window).unwrap_or(false) {
                    let generation = feed.generation;
                    feed.pending.pop_front().map(|e| (e, generation))
                } else {
                    None
                }
            };
            let Some((episode_id, generation)) = job else {
                self.nap(Duration::from_secs(2));
                continue;
            };
            let found = self.lookup(|| (self.resolve_next)(&episode_id));
            let mut feed = self.feed.lock().unwrap();
            if feed.generation != generation || self.done.load(Ordering::SeqCst) {
                continue;
            }
            let added = match found {
                Ok((episode, source)) => self.append(&episode_id, episode, source),
                Err(_) => false,
            };
            if !added {
                feed.pending.clear(); // stop here rather than skip around it
            }
        }
    }

    fn remember(&self, episode_id: &str, episode: Value, source: &Source) -> String {
        let title = label(self.name, &episode);
        self.sources.lock().unwrap().insert(source.url.clone(), source.clone());
        self.by_url.lock().unwrap().insert(source.url.clone(), (episode_id.to_string(), episode, title.clone()));
        title
    }

    fn append(&self, episode_id: &str, episode: Value, source: Source) -> bool {
        let title = self.remember(episode_id, episode, &source);
        // its own subtitle file (and headers the player was not started with) can only travel as
        // loadfile options
        if !source.subtitles.is_empty() || (!self.global_headers && !source.referer.is_empty()) {
            self.command(&[json!("loadfile"), json!(source.url), json!("append"), json!(-1), json!(entry_options(&title, &source))])
        } else {
            // a one-entry m3u gives the playlist menu the episode's name, not its URL
            titled_entry(&title, &source.url).map(|f| self.command(&[json!("loadlist"), json!(f), json!("append")])).unwrap_or(false)
        }
    }

    // ── switching ───────────────────────────────────────────────────────────

    /// Listens for requests until the player closes; each one runs beside the listener, so a
    /// newer request can overtake a slow one.
    pub fn listen<'scope, 'env>(&'scope self, scope: &'scope Scope<'scope, 'env>) {
        self.wait_for_player();
        while !self.done.load(Ordering::SeqCst) {
            let Ok(stream) = std::os::unix::net::UnixStream::connect(self.sock) else {
                self.nap(Duration::from_millis(500));
                continue;
            };
            let _ = stream.set_read_timeout(Some(Duration::from_secs(1)));
            let mut reader = BufReader::new(stream);
            let mut line = Vec::new();
            while !self.done.load(Ordering::SeqCst) {
                match reader.read_until(b'\n', &mut line) {
                    Ok(0) => break, // mpv went away; the outer loop reconnects if it comes back
                    Ok(_) => {
                        let msg = serde_json::from_slice::<Value>(&line).unwrap_or(Value::Null);
                        line.clear();
                        if msg["event"] != "client-message" || msg["args"][0] != MESSAGE {
                            continue;
                        }
                        let Some(episode_id) = msg["args"][1].as_str().filter(|e| !e.is_empty()).map(String::from) else { continue };
                        let torrent = msg["args"][2] == "torrent";
                        let ticket = self.latest.fetch_add(1, Ordering::SeqCst) + 1;
                        self.tell(json!({"ok": true, "switching": episode_id}));
                        scope.spawn(move || self.switch(&episode_id, torrent, ticket));
                    }
                    // a partial line stays in `line` and is finished by the next read
                    Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => continue,
                    Err(_) => break,
                }
            }
            self.nap(Duration::from_millis(200));
        }
    }

    fn tell(&self, message: Value) {
        if let Some(report) = self.report {
            report(message);
        }
    }

    fn osd(&self, text: &str, millis: u64) {
        self.command(&[json!("show-text"), json!(text), json!(millis)]);
    }

    fn stale(&self, ticket: u64) -> bool {
        self.latest.load(Ordering::SeqCst) != ticket || self.done.load(Ordering::SeqCst)
    }

    fn playing(&self) -> (Option<String>, Option<String>) {
        let path = self.get("path").and_then(|p| p.as_str().map(String::from));
        let episode = path.as_ref().and_then(|p| self.by_url.lock().unwrap().get(p).map(|v| v.0.clone()));
        (path, episode)
    }

    /// The playlist position and URL of this episode, when it is already queued further on.
    fn queued_ahead(&self, episode_id: &str) -> Option<(usize, String)> {
        let list = self.get("playlist")?;
        let list = list.as_array()?;
        let at = list.iter().position(|e| e["current"] == true)?;
        let known = self.by_url.lock().unwrap();
        list.iter().enumerate().skip(at + 1).find_map(|(i, e)| {
            let url = e["filename"].as_str()?;
            (known.get(url)?.0 == episode_id).then(|| (i, url.to_string()))
        })
    }

    /// Without this, a stream that will not open would end the playlist and close the window.
    /// A request overtaken while loading keeps the first one's way back.
    fn hold_open(&self, back: Option<String>) {
        let mut held = self.held.lock().unwrap();
        if held.is_none() {
            let idle = self.get("idle").unwrap_or(json!(false));
            let window = self.get("force-window").unwrap_or(json!(false));
            *held = Some(Held { idle, window, back });
        }
        self.command(&[json!("set_property"), json!("idle"), json!("yes")]);
        self.command(&[json!("set_property"), json!("force-window"), json!("yes")]);
    }

    fn let_go(&self) {
        if let Some(held) = self.held.lock().unwrap().take() {
            self.command(&[json!("set_property"), json!("idle"), held.idle]);
            self.command(&[json!("set_property"), json!("force-window"), held.window]);
        }
    }

    /// Puts back what was playing before a switch that did not work out.
    fn go_back(&self, feed: &mut Feed, failed: Option<&str>, ticket: u64) {
        let Some(back) = self.held.lock().unwrap().as_ref().map(|h| h.back.clone()) else { return };
        let Some(back) = back else { return };
        let episode = self.by_url.lock().unwrap().get(&back).map(|v| v.0.clone());
        feed.generation += 1;
        feed.pending = episode.map(|e| self.after(&e)).unwrap_or_default();
        // saved progress puts it back where it was
        if self.replace(&back) && self.wait_open(&back, failed, ticket) == Opened::Yes {
            self.let_go();
        }
    }

    fn wait_open(&self, url: &str, previous: Option<&str>, ticket: u64) -> Opened {
        let end = Instant::now() + self.open_timeout;
        let mut idle = 0;
        while Instant::now() < end {
            if self.stale(ticket) {
                return Opened::Superseded;
            }
            idle = if self.get("idle-active") == Some(json!(true)) { idle + 1 } else { 0 };
            if idle >= 2 {
                return Opened::No;
            }
            match self.get("path").as_ref().and_then(Value::as_str) {
                Some(path) if path == url => {
                    if self.get("duration").is_some() || self.get("time-pos").is_some() {
                        return Opened::Yes;
                    }
                }
                // mpv gave up on it and moved to another entry
                Some(path) if Some(path) != previous => return Opened::No,
                _ => {}
            }
            std::thread::sleep(Duration::from_millis(150));
        }
        Opened::No
    }

    fn replace(&self, url: &str) -> bool {
        let Some(source) = self.sources.lock().unwrap().get(url).cloned() else { return false };
        let title = self.by_url.lock().unwrap().get(url).map(|v| v.2.clone()).unwrap_or_else(|| self.name.to_string());
        self.command(&[json!("loadfile"), json!(url), json!("replace"), json!(-1), json!(entry_options(&title, &source))])
    }

    fn switch(&self, episode_id: &str, torrent: bool, ticket: u64) {
        let title = self.episodes.iter().find(|e| e["id"] == episode_id).map(|e| label(self.name, e)).unwrap_or_else(|| self.name.to_string());
        if self.playing().1.as_deref() == Some(episode_id) {
            self.osd("", 1);
            self.tell(json!({"ok": true, "switched": episode_id}));
            return;
        }
        self.osd(&format!("Loading {title}\u{2026}"), 600_000);
        // Already queued: move there. Otherwise look it up while the current one keeps playing.
        let queued = self.queued_ahead(episode_id);
        let found = match &queued {
            Some(_) => None,
            None => Some(self.lookup(|| match self.resolve_goto {
                Some(resolve) => resolve(episode_id, torrent),
                None => (self.resolve_next)(episode_id),
            })),
        };
        if self.stale(ticket) {
            return;
        }
        let mut feed = self.feed.lock().unwrap();
        if self.stale(ticket) {
            return;
        }
        let previous = self.playing().0;
        let (url, accepted) = match (queued, found) {
            (Some((index, url)), _) => {
                self.hold_open(previous.clone());
                let accepted = self.command(&[json!("playlist-play-index"), json!(index)]);
                (url, accepted)
            }
            (None, Some(Ok((episode, source)))) => {
                self.remember(episode_id, episode, &source);
                self.hold_open(previous.clone());
                feed.generation += 1;
                feed.pending = self.after(episode_id);
                let accepted = self.replace(&source.url);
                (source.url, accepted)
            }
            (None, Some(Err(e))) => {
                self.tell(json!({"ok": true, "switch_failed": episode_id, "reason": e.0}));
                // an overtaken request may have left its own half-loaded
                self.go_back(&mut feed, previous.as_deref(), ticket);
                self.osd(&format!("Couldn't load {title}"), 5000);
                return;
            }
            (None, None) => return,
        };
        let opened = if accepted { self.wait_open(&url, previous.as_deref(), ticket) } else { Opened::No };
        match opened {
            Opened::Yes => {
                self.let_go();
                self.osd(&title, 2000);
                self.tell(json!({"ok": true, "switched": episode_id}));
            }
            Opened::Superseded => {}
            Opened::No => {
                self.tell(json!({"ok": true, "switch_failed": episode_id, "reason": "the stream would not open", "url": url}));
                self.go_back(&mut feed, Some(&url), ticket);
                self.osd(&format!("Couldn't load {title}"), 5000);
            }
        }
    }
}
