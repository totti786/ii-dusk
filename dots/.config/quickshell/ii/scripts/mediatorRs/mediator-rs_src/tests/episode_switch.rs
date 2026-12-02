//! Changing episode inside a real mpv, without video or audio output. Needs mpv and ffmpeg:
//! `cargo test --test episode_switch -- --ignored`
use mediator::source::{ProviderError, Source};
use mediator::native_player::{play, Play};
use mediator::{native_progress as np, player};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const SHOW: &str = "test:show";

/// Both tests use this process's player socket and environment.
static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());

fn get(sock: &str, property: &str) -> Option<Value> {
    let r = player::ipc_command(sock, &[json!("get_property"), json!(property)], 3.0)?;
    (r["error"] == "success").then(|| r["data"].clone())
}

fn until(what: &str, mut ok: impl FnMut() -> bool) {
    let end = Instant::now() + Duration::from_secs(25);
    while !ok() {
        assert!(Instant::now() < end, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Answers every request with `body`, recording the request headers.
fn serve(host: TcpListener, body: Vec<u8>, asked: Arc<Mutex<Vec<String>>>) {
    std::thread::spawn(move || {
        for stream in host.incoming().flatten() {
            let (body, asked) = (body.clone(), asked.clone());
            std::thread::spawn(move || {
                let mut out = stream.try_clone().unwrap();
                let mut lines = BufReader::new(stream);
                let mut line = String::new();
                let mut stalled = false;
                while lines.read_line(&mut line).unwrap_or(0) > 2 {
                    stalled |= line.starts_with("GET /stall");
                    asked.lock().unwrap().push(line.trim_end().to_string());
                    line.clear();
                }
                if stalled {
                    std::thread::sleep(Duration::from_secs(60));
                }
                let head = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                let _ = out.write_all(head.as_bytes()).and_then(|_| out.write_all(&body));
            });
        }
    });
}

/// Quits the player however the driver ends, so a failed assertion does not hang the test.
struct Quit(String);
impl Drop for Quit {
    fn drop(&mut self) {
        let _ = player::ipc_command(&self.0, &[json!("quit")], 3.0);
    }
}

#[test]
#[ignore = "needs mpv and ffmpeg"]
fn switches_episodes_in_the_same_player() {
    let _alone = ONE_AT_A_TIME.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    for (key, sub) in [("HOME", "home"), ("XDG_RUNTIME_DIR", "run"), ("XDG_STATE_HOME", "state"), ("XDG_CACHE_HOME", "cache"), ("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data")] {
        let path = dir.path().join(sub);
        std::fs::create_dir_all(&path).unwrap();
        std::env::set_var(key, path);
    }
    std::env::set_var("MEDIATOR_MPV", "mpv --no-config --vo=null --ao=null");
    let file = |id: &str| dir.path().join(format!("{id}.mkv")).to_string_lossy().into_owned();
    let ids: Vec<String> = (1..=6).map(|n| format!("e{n}")).collect();
    let made = std::process::Command::new("ffmpeg")
        .args(["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5", "-t", "120", &file("e1")])
        .status()
        .unwrap();
    assert!(made.success());
    for id in &ids[1..] {
        std::fs::copy(file("e1"), file(id)).unwrap();
    }

    let episodes: Vec<Value> = ids.iter().enumerate().map(|(i, id)| json!({"id": id, "number": format!("S01E0{}", i + 1), "title": ""})).collect();
    // a stand-in stream host that keeps the headers it was asked with
    let host = TcpListener::bind("127.0.0.1:0").unwrap();
    let web = format!("http://{}/web.mkv", host.local_addr().unwrap());
    let asked: Arc<Mutex<Vec<String>>> = Arc::default();
    serve(host, std::fs::read(file("e1")).unwrap(), asked.clone());

    let sound = dir.path().join("sound.m4a").to_string_lossy().into_owned();
    let made = std::process::Command::new("ffmpeg")
        .args(["-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "120", &sound])
        .status()
        .unwrap();
    assert!(made.success());

    // a referer makes every later load carry the whole set of per-file options
    let source = |path: String| {
        let mut s = Source::new(path);
        s.referer = "https://player.example/".into();
        s
    };
    let found = |id: &str| -> Result<(Value, Source), ProviderError> {
        let episode = episodes.iter().find(|e| e["id"] == id).cloned().unwrap_or_else(|| json!({"id": id, "number": "", "title": ""}));
        match id {
            "gone" => Err(ProviderError("no source".into())),
            "broken" => Ok((episode, source(file("missing")))),
            "e5" => {
                let mut s = source(file(id));
                s.audio = sound.clone();
                Ok((episode, s))
            }
            "stall" => Ok((episode, source(web.replace("web.mkv", "stall")))),
            "web" => {
                let mut s = Source::new(web.clone());
                s.referer = "https://other.example:8443/".into();
                Ok((episode, s))
            }
            _ => {
                if id == "e4" {
                    std::thread::sleep(Duration::from_secs(3));
                }
                Ok((episode, source(file(id))))
            }
        }
    };
    let resolve_goto = |id: &str, _torrent: bool| found(id);
    let reports: Mutex<Vec<Value>> = Mutex::new(vec![]);
    let report = |v: Value| reports.lock().unwrap().push(v);
    let sock = player::socket_path();

    std::thread::scope(|sc| {
        let driver = sc.spawn(|| {
            let _quit = Quit(sock.clone());
            let playing = || get(&sock, "path").and_then(|p| p.as_str().map(String::from)).unwrap_or_default();
            let names = || -> Vec<String> {
                get(&sock, "playlist").and_then(|l| l.as_array().cloned()).unwrap_or_default().iter()
                    .filter_map(|e| e["filename"].as_str().and_then(|f| f.rsplit('/').next()).map(String::from)).collect()
            };
            let goto = |id: &str| {
                player::ipc_command(&sock, &[json!("script-message"), json!("mediator-goto"), json!(id)], 3.0);
            };
            let said = |key: &str, id: &str| reports.lock().unwrap().iter().any(|r| r[key] == id);
            let arrived = |id: &str| {
                until(&format!("switched to {id}"), || said("switched", id));
                assert_eq!(playing(), file(id));
            };
            let position = || get(&sock, "time-pos").and_then(|p| p.as_f64()).unwrap_or(-1.0);

            until("first episode and two queued", || playing() == file("e1") && names() == ["e1.mkv", "e2.mkv", "e3.mkv"] && position() >= 0.0);
            let pid = get(&sock, "pid").unwrap();
            player::ipc_command(&sock, &[json!("seek"), json!(40), json!("absolute")], 3.0);
            until("the seek", || position() >= 39.0);

            // queued further on: jump within the playlist
            goto("e3");
            arrived("e3");
            until("saved progress of e1", || np::load_episode(SHOW, "e1")["position"].as_f64().unwrap_or(0.0) >= 39.0);

            // backwards: the playlist is replaced, resumed, and fed from there
            goto("e1");
            until("switched to e1", || said("switched", "e1"));
            until("resume of e1", || playing() == file("e1") && position() >= 38.0);
            until("e1 fed again", || names() == ["e1.mkv", "e2.mkv", "e3.mkv"]);
            assert_eq!(get(&sock, "idle-active"), Some(json!(false)));
            assert_eq!(get(&sock, "idle"), Some(json!(false)), "the player's own idle setting is put back");

            // nothing found: playback is not touched
            let before = position();
            goto("gone");
            until("gone refused", || said("switch_failed", "gone"));
            assert_eq!(playing(), file("e1"));
            assert!(position() >= before);

            // found but will not open: what was playing comes back, in the same window
            goto("broken");
            until("broken refused", || said("switch_failed", "broken"));
            until("e1 back", || playing() == file("e1") && position() >= 38.0);
            until("idle put back", || get(&sock, "idle") == Some(json!(false)));
            until("e1 fed after the failure", || names() == ["e1.mkv", "e2.mkv", "e3.mkv"]);

            // a queued entry that has stopped opening
            std::fs::rename(file("e3"), file("e3-away")).unwrap();
            goto("e3");
            until("e3 refused", || said("switch_failed", "e3"));
            until("e1 back again", || playing() == file("e1") && position() >= 38.0);
            std::fs::rename(file("e3-away"), file("e3")).unwrap();

            // overtaken while loading by one that is not found: back to what was playing
            goto("stall");
            until("the stalled load", || playing().ends_with("/stall"));
            reports.lock().unwrap().retain(|r| r["switch_failed"] != "gone");
            goto("gone");
            until("gone refused again", || said("switch_failed", "gone"));
            until("e1 after the stall", || playing() == file("e1") && position() >= 38.0);
            until("idle put back after the stall", || get(&sock, "idle") == Some(json!(false)));
            until("e1 fed after the stall", || names() == ["e1.mkv", "e2.mkv", "e3.mkv"]);

            // a newer request overtakes a slow one
            goto("e4");
            std::thread::sleep(Duration::from_millis(400));
            goto("e6");
            arrived("e6");
            std::thread::sleep(Duration::from_secs(4));
            assert_eq!(playing(), file("e6"));
            assert!(!said("switched", "e4") && !said("switch_failed", "e4"));
            assert_eq!(names(), ["e6.mkv"]);

            // from the last episode back to the middle: feeding starts again
            goto("e2");
            arrived("e2");
            until("e2 fed", || names() == ["e2.mkv", "e3.mkv", "e4.mkv"]);
            assert_eq!(get(&sock, "pid").unwrap(), pid, "one player the whole time");
            assert_eq!(get(&sock, "media-title"), Some(json!("Show S01E02")));

            // a source with its sound in a second file gets it, and the next one does not
            let tracks = || -> Vec<String> {
                get(&sock, "track-list").and_then(|l| l.as_array().cloned()).unwrap_or_default().iter()
                    .filter(|t| t["type"] == "audio").map(|t| t["external-filename"].as_str().unwrap_or("").to_string()).collect()
            };
            goto("e5");
            arrived("e5");
            until("the separate audio", || tracks() == [sound.clone()]);
            goto("e6");
            until("switched to e6 again", || playing() == file("e6"));
            until("no audio left over", || tracks().is_empty());

            // a stream host gets that source's own headers, not the first one's
            asked.lock().unwrap().clear(); // the stalled load asked this host too
            goto("web");
            until("switched to web", || said("switched", "web"));
            let request = asked.lock().unwrap().join("\n");
            assert!(request.contains("Referer: https://other.example:8443/"), "{request}");
            assert!(request.contains("Origin: https://other.example:8443"), "{request}");
            assert!(!request.contains("Origin: https://player.example"), "{request}");
            assert!(request.contains(&format!("User-Agent: {}", mediator::http::UA)), "{request}");
            assert_eq!(get(&sock, "pid").unwrap(), pid);
        });
        let result = play(SHOW, "e1", Play {
            title: "Show".into(),
            terminal: Some(false),
            finish_tail: 2.0,
            direct: Some((episodes.clone(), episodes[0].clone(), source(file("e1")))),
            queue: ids[1..].to_vec(),
            order: ids.clone(),
            resolve_next: Some(&found),
            resolve_goto: Some(&resolve_goto),
            report: Some(&report),
            ..Play::default()
        });
        driver.join().unwrap();
        assert!(result.is_ok(), "{:?}", result.err().map(|e| e.0));
    });
    // nothing that failed to open was credited to the episode being watched
    assert!(np::load_episode(SHOW, "e1")["position"].as_f64().unwrap() >= 38.0);
}

#[test]
#[ignore = "needs mpv"]
fn a_stream_that_never_starts_is_given_up_on() {
    let _alone = ONE_AT_A_TIME.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    for (key, sub) in [("HOME", "home"), ("XDG_RUNTIME_DIR", "run"), ("XDG_STATE_HOME", "state"), ("XDG_CACHE_HOME", "cache"), ("XDG_CONFIG_HOME", "config")] {
        let path = dir.path().join(sub);
        std::fs::create_dir_all(&path).unwrap();
        std::env::set_var(key, path);
    }
    std::env::set_var("MEDIATOR_MPV", "mpv --no-config --vo=null --ao=null");
    let host = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}/stall", host.local_addr().unwrap());
    serve(host, vec![], Arc::default());
    let episode = json!({"id": "1", "number": "1", "title": ""});
    let began = Instant::now();
    let result = play("test:stall", "1", Play {
        terminal: Some(false),
        direct: Some((vec![episode.clone()], episode, Source::new(url))),
        start_timeout: Some(Duration::from_secs(4)),
        ..Play::default()
    });
    assert_eq!(result.unwrap_err().0, "the stream did not start within 4 s");
    assert!(began.elapsed() < Duration::from_secs(15), "{:?}", began.elapsed());
}

/// Serves the files below `root`.
fn serve_files(root: std::path::PathBuf) -> String {
    let host = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}/", host.local_addr().unwrap());
    std::thread::spawn(move || {
        for stream in host.incoming().flatten() {
            let root = root.clone();
            std::thread::spawn(move || {
                let mut out = stream.try_clone().unwrap();
                let mut lines = BufReader::new(stream);
                let (mut first, mut line) = (String::new(), String::new());
                lines.read_line(&mut first).ok()?;
                while lines.read_line(&mut line).unwrap_or(0) > 2 {
                    line.clear();
                }
                let path = first.split_whitespace().nth(1)?.trim_start_matches('/').split('?').next()?.to_string();
                let (status, body) = std::fs::read(root.join(path)).map(|b| ("200 OK", b)).unwrap_or(("404 Not Found", vec![]));
                let head = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                out.write_all(head.as_bytes()).and_then(|_| out.write_all(&body)).ok()
            });
        }
    });
    base
}

fn ffmpeg(dir: &std::path::Path, args: &str) {
    // \u{1} stands for a space inside one argument
    let args_list: Vec<String> = args.split_whitespace().map(|a| a.replace('\u{1}', " ")).collect();
    let made = std::process::Command::new("ffmpeg").current_dir(dir).args(["-loglevel", "error"]).args(&args_list).status().unwrap();
    assert!(made.success(), "{args}");
}

#[test]
#[ignore = "needs mpv and ffmpeg"]
fn changes_quality_in_the_same_player() {
    let _alone = ONE_AT_A_TIME.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    for (key, sub) in [("HOME", "home"), ("XDG_RUNTIME_DIR", "run"), ("XDG_STATE_HOME", "state"), ("XDG_CACHE_HOME", "cache"), ("XDG_CONFIG_HOME", "config")] {
        let path = dir.path().join(sub);
        std::fs::create_dir_all(&path).unwrap();
        std::env::set_var(key, path);
    }
    std::env::remove_var("MEDIATOR_CACHE_DIR");
    std::env::set_var("MEDIATOR_MPV", "mpv --no-config --vo=null --ao=null");
    // pieces at two sizes, and an HLS playlist listing both of them
    let www = dir.path().join("www");
    let sizes = [("big", "640x360"), ("small", "426x240")];
    for (name, size) in sizes {
        std::fs::create_dir_all(www.join(name)).unwrap();
        ffmpeg(&www.join(name), &format!("-f lavfi -i testsrc=size={size}:rate=5 -f lavfi -i sine -t 90 -c:v mpeg2video -g 20 -c:a aac -f dash -seg_duration 4 out.mpd"));
    }
    std::fs::create_dir_all(www.join("hls")).unwrap();
    ffmpeg(&www.join("hls"), "-f lavfi -i testsrc=size=640x360:rate=5 -t 90 -filter_complex [0:v]split=2[a][b];[b]scale=426:240[c] -map [a] -map [c] -c:v mpeg2video -b:v:0 900k -b:v:1 200k -f hls -hls_time 4 -hls_playlist_type vod -master_pl_name master.m3u8 -var_stream_map v:0\u{1}v:1 v%v.m3u8");
    let web = serve_files(www.clone());
    let saved = mediator::config::cache_dir().join("vidy/dash");
    std::fs::create_dir_all(&saved).unwrap();
    for (name, _) in sizes {
        // the pieces ffmpeg wrote, listed the way the add-on lists them for mpv
        let q = |piece: &str| {
            let link = format!("{web}{name}/{piece}");
            format!("%{}%{link}", link.len())
        };
        let mut list = String::from("# mpv EDL v0\n");
        for track in 0..2 {
            if track > 0 {
                list += "!new_stream\n";
            }
            list += &format!("!no_clip\n!mp4_dash,init={}\n", q(&format!("init-stream{track}.m4s")));
            let mut n = 1;
            while www.join(name).join(format!("chunk-stream{track}-{n:05}.m4s")).exists() {
                list += &format!("{},length=4.000000\n", q(&format!("chunk-stream{track}-{n:05}.m4s")));
                n += 1;
            }
            assert!(n > 20, "{name} track {track}: {n} pieces");
        }
        std::fs::write(saved.join(format!("{name}.edl")), list).unwrap();
    }
    let file = |name: &str| saved.join(format!("{name}.edl")).to_string_lossy().into_owned();
    let pieces = |name: &str, height: i64| Source::from_json(&json!({"url": file(name), "format": "edl", "height": height})).unwrap();
    // the smaller variant's own bandwidth, as an add-on would read it from the playlist
    let master = std::fs::read_to_string(www.join("hls/master.m3u8")).unwrap();
    let small_rate: i64 = master.lines().find(|l| l.contains("RESOLUTION=426x240")).and_then(|l| l.split("BANDWIDTH=").nth(1)?.split(',').next()?.parse().ok()).unwrap();
    let listed = Source::from_json(&json!({"url": format!("{web}hls/master.m3u8"), "hls": true, "height": 238, "bandwidth": small_rate})).unwrap();

    let episodes: Vec<Value> = (1..=3).map(|n| json!({"id": format!("e{n}"), "number": format!("S01E0{n}"), "title": ""})).collect();
    // subtitles and a bandwidth, as the add-ons send them: both are settings of the entry's own
    std::fs::write(www.join("next.srt"), "1\n00:00:00,000 --> 00:01:00,000\nnext\n").unwrap();
    let subtitles = format!("{web}next.srt");
    let asked_next: Mutex<Vec<(String, String)>> = Mutex::new(vec![]);
    let quality = Mutex::new("best".to_string());
    let episode = |id: &str| episodes.iter().find(|e| e["id"] == id).cloned().unwrap();
    let resolve_next = |id: &str| -> Result<(Value, Source), ProviderError> {
        asked_next.lock().unwrap().push((id.to_string(), quality.lock().unwrap().clone()));
        if id == "e3" {
            std::fs::copy(file("small"), file("third")).unwrap();
            return Ok((episode(id), pieces("third", 240))); // a queued list of pieces
        }
        let mut s = Source::new(format!("{web}hls/v0.m3u8?{id}-{}", quality.lock().unwrap()));
        s.hls = true;
        s.subtitles = subtitles.clone();
        s.bandwidth = 5_000_000;
        Ok((episode(id), s))
    };
    let requality = |id: &str, wanted: &str| -> Result<(Value, Source), ProviderError> {
        *quality.lock().unwrap() = wanted.to_string();
        match wanted {
            "240" => Ok((episode(id), pieces("small", 240))),
            "720" => Ok((episode(id), pieces("small", 240))),
            "480" => Ok((episode(id), pieces("missing", 480))),
            "360" => Ok((episode(id), listed.clone())),
            // the address the entry was queued with, asking for another variant of it
            "1080" => {
                let mut s = Source::new(format!("{web}hls/v0.m3u8?e2-360"));
                (s.hls, s.bandwidth, s.height) = (true, 4_000_000, 1080);
                s.subtitles = subtitles.clone();
                Ok((episode(id), s))
            }
            _ => Err(ProviderError("no source".into())),
        }
    };
    let reports: Mutex<Vec<Value>> = Mutex::new(vec![]);
    let report = |v: Value| reports.lock().unwrap().push(v);
    let sock = player::socket_path();

    std::thread::scope(|sc| {
        let driver = sc.spawn(|| {
            let _quit = Quit(sock.clone());
            let playing = || get(&sock, "path").and_then(|p| p.as_str().map(String::from)).unwrap_or_default();
            let position = || get(&sock, "time-pos").and_then(|p| p.as_f64()).unwrap_or(-1.0);
            let picture = || get(&sock, "video-params").and_then(|v| v["h"].as_i64()).unwrap_or(0);
            let ask = |q: &str| {
                player::ipc_command(&sock, &[json!("script-message"), json!("mediator-quality"), json!(q)], 3.0);
            };
            let said = |key: &str, q: &str| reports.lock().unwrap().iter().find(|r| r[key] == q).cloned();
            let video = |h: i64| reports.lock().unwrap().iter().rev().find(|r| r.get("video").is_some()).is_some_and(|r| r["video"] == h);

            until("the list of pieces", || playing() == file("big") && picture() == 360 && position() >= 0.0);
            until("it is reported", || video(360));
            let pid = get(&sock, "pid").unwrap();
            for to in [70, 12, 40] {
                player::ipc_command(&sock, &[json!("seek"), json!(to), json!("absolute")], 3.0);
                until("the seek", || position() >= f64::from(to) - 1.0 && position() < f64::from(to) + 6.0);
            }
            until("both tracks", || get(&sock, "track-list").is_some_and(|t| t.as_array().is_some_and(|t| t.len() == 2)));
            until("the queue", || asked_next.lock().unwrap().len() >= 2);
            // queued entries carry settings of their own and still have a name before they play
            let titles = || -> Vec<String> {
                get(&sock, "playlist").and_then(|l| l.as_array().cloned()).unwrap_or_default().iter().skip(1)
                    .map(|e| e["title"].as_str().unwrap_or("").to_string()).collect()
            };
            until("queued names", || titles() == ["Show S01E02", "Show S01E03"]);

            ask("240");
            until("the smaller one", || said("quality_switched", "240").is_some());
            assert_eq!(said("quality_switched", "240").unwrap()["height"], 240);
            until("from the same place", || playing() == file("small") && picture() == 240 && position() >= 39.0);
            until("it is reported again", || video(240));
            until("what follows is looked up again", || asked_next.lock().unwrap().iter().filter(|(_, q)| q == "240").count() == 2);

            // nothing different to be had: playback is left alone
            let before = position();
            ask("720");
            until("kept", || said("quality_kept", "720").is_some());
            assert!(playing() == file("small") && position() >= before);

            ask("best");
            until("not found", || said("quality_failed", "best").is_some());
            assert_eq!(playing(), file("small"));

            // found but will not open: back to where it was
            let before = position();
            ask("480");
            until("refused", || said("quality_failed", "480").is_some());
            until("back", || playing() == file("small") && position() >= before - 1.0);
            until("idle put back", || get(&sock, "idle") == Some(json!(false)));

            // a playlist that lists several is told which one to play
            let before = position();
            ask("360");
            until("the listed one", || said("quality_switched", "360").is_some());
            until("its smaller variant", || picture() == 240 && playing().ends_with("master.m3u8") && position() >= before - 1.0);
            assert_eq!(get(&sock, "pid").unwrap(), pid, "one player the whole time");
            assert_eq!(get(&sock, "media-title"), Some(json!("Show S01E01")));

            // a queued entry gets its settings as it opens
            until("the queue again", || get(&sock, "playlist-count") == Some(json!(3)));
            player::ipc_command(&sock, &[json!("playlist-next")], 3.0);
            until("the next episode", || playing().contains("v0.m3u8?e2") && position() >= 0.0);
            assert_eq!(get(&sock, "media-title"), Some(json!("Show S01E02")));
            assert_eq!(get(&sock, "options/hls-bitrate"), Some(json!(5000000)));
            until("its subtitles", || get(&sock, "track-list").is_some_and(|t| t.as_array().is_some_and(|t|
                t.iter().any(|t| t["external-filename"] == subtitles.as_str()))));

            // the settings it was queued with do not come back over the new ones
            ask("1080");
            until("the other variant", || said("quality_switched", "1080").is_some());
            assert_eq!(get(&sock, "options/hls-bitrate"), Some(json!(4000000)));

            // a queued list of pieces opens from a playlist file too
            until("the last one queued", || get(&sock, "playlist-count") == Some(json!(2)) && titles() == ["Show S01E03"]);
            player::ipc_command(&sock, &[json!("playlist-next")], 3.0);
            until("its pieces", || playing() == file("third") && picture() == 240 && position() >= 0.0);
            assert_eq!(get(&sock, "media-title"), Some(json!("Show S01E03")));
        });
        let result = play(SHOW, "e1", Play {
            title: "Show".into(),
            terminal: Some(false),
            finish_tail: 2.0,
            direct: Some((episodes.clone(), episodes[0].clone(), pieces("big", 360))),
            queue: vec!["e2".into(), "e3".into()],
            order: vec!["e1".into(), "e2".into(), "e3".into()],
            resolve_next: Some(&resolve_next),
            requality: Some(&requality),
            report: Some(&report),
            ..Play::default()
        });
        driver.join().unwrap();
        assert!(result.is_ok(), "{:?}", result.err().map(|e| e.0));
    });
}
