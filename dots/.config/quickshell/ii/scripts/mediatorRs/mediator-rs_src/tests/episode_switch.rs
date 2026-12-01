//! Changing episode inside a real mpv, without video or audio output. Needs mpv and ffmpeg:
//! `cargo test --test episode_switch -- --ignored`
use mediator::anime_provider::{Provider, ProviderError, Source};
use mediator::native_player::{play, Play};
use mediator::{native_progress as np, player};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const SHOW: &str = "test:show";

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
        let result = play(&Provider::new(), SHOW, "e1", Play {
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
