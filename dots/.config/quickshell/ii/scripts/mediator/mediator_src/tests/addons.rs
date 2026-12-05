//! The add-on runner against add-ons that misbehave, and the move of old anime progress.
use mediator::addon::{self, Addon};
use mediator::native_progress as np;
use serde_json::{json, Value};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// The tests change the environment.
static ENV: Mutex<()> = Mutex::new(());

fn script(dir: &Path, name: &str, body: &str) -> Addon {
    let path = dir.join(name);
    std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    Addon { name: name.into(), path, user: false }
}

#[test]
fn a_bad_add_on_cannot_hang_or_flood_mediator() {
    let _env = ENV.lock().unwrap_or_else(|e| e.into_inner());
    let root = tempfile::tempdir().unwrap();
    let (bundled, user) = (root.path().join("bundled"), root.path().join("user"));
    std::fs::create_dir_all(&bundled).unwrap();
    std::fs::create_dir_all(&user).unwrap();
    let marker = root.path().join("survived");
    // every script is written before any is started: starting one while another is open for
    // writing can fail with "text file busy"
    let good = script(&bundled, "good", r#"read -r request; printf '{"api":1,"label":"Good one","provides":["anime"],"got":%s}' "$request""#);
    let hang = script(&bundled, "hang", &format!("(sleep 3; touch '{}') & sleep 60", marker.display()));
    let garbage = script(&bundled, "garbage", "echo '<html>Just a moment</html>'");
    let crash = script(&bundled, "crash", "echo 'Traceback' >&2; echo 'KeyError: seed' >&2; exit 3");
    let flood = script(&bundled, "flood", "yes x");
    let refuses = script(&bundled, "refuses", r#"echo '{"error":"no source for this title"}'; exit 1"#);
    let lingers = script(&bundled, "lingers", r#"sleep 30 & echo '{"ok":true}'"#);
    let deaf = script(&bundled, "deaf", r#"echo '{"ok":true}'"#);
    let old = script(&bundled, "old", r#"echo '{"api":0}'"#);
    std::fs::write(bundled.join("notes"), "not runnable").unwrap();
    script(&bundled, "good.bak~", "exit 0");
    script(&user, "good", "echo '{}'");

    let found = addon::list_in(&bundled, &user);
    let names: Vec<&str> = found.iter().map(|a| a.name.as_str()).collect();
    assert_eq!(names, ["crash", "deaf", "flood", "garbage", "good", "hang", "lingers", "old", "refuses"]);
    assert!(found.iter().find(|a| a.name == "good").unwrap().user, "the user's copy replaces the bundled one");

    let ask = |a: &Addon, secs: u64| addon::call(a, "resolve", json!({"id": "x"}), Duration::from_secs(secs));
    let reply = ask(&good, 10).unwrap();
    assert_eq!((reply["got"]["id"].as_str(), reply["got"]["api"].as_i64(), reply["got"]["deadline"].as_f64()), (Some("x"), Some(1), Some(10.0)));
    assert_eq!(addon::info(&good).unwrap().label, "Good one");
    assert!(addon::info(&old).unwrap_err().contains("add-on version 0"));

    let began = Instant::now();
    assert!(ask(&hang, 1).unwrap_err().contains("took longer than 1 s"));
    assert!(began.elapsed() < Duration::from_secs(3), "{:?}", began.elapsed());
    assert_eq!(ask(&garbage, 10).unwrap_err(), "gave an answer that could not be read");
    assert_eq!(ask(&crash, 10).unwrap_err(), "crashed: KeyError: seed");
    assert_eq!(ask(&refuses, 10).unwrap_err(), "no source for this title");
    let began = Instant::now();
    assert_eq!(ask(&flood, 20).unwrap_err(), "answered with far too much data");
    assert!(began.elapsed() < Duration::from_secs(10), "{:?}", began.elapsed());
    let began = Instant::now();
    assert_eq!(ask(&lingers, 20).unwrap()["ok"], true);
    assert!(began.elapsed() < Duration::from_secs(5), "{:?}", began.elapsed());
    // an add-on that never reads its request
    let big = json!({"id": "x".repeat(1 << 20)});
    assert_eq!(addon::call(&deaf, "resolve", big, Duration::from_secs(10)).unwrap()["ok"], true);
    std::thread::sleep(Duration::from_secs(4));
    assert!(!marker.exists(), "what a stopped add-on started was stopped with it");
}

#[test]
fn a_direct_link_that_would_not_play_is_not_offered_again() {
    let _env = ENV.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    let asked = dir.path().join("asked");
    script(dir.path(), "sites", &format!(r#"if [ "$1" = info ]; then echo '{{"api":1,"provides":["movie"]}}'; else cat > '{}'
echo '{{"streams":[{{"url":"https://a/1.m3u8","server":"miami"}},{{"url":"https://b/2.m3u8","server":"reno","height":480}}]}}'; fi"#, asked.display()));
    std::env::set_var("MEDIATOR_ADDON_DIR", dir.path());
    std::env::set_var("MEDIATOR_CONFIG", dir.path().join("none.toml"));
    std::env::set_var("XDG_CONFIG_HOME", dir.path().join("config"));
    let ask = |skip: &[&str]| {
        let skip: Vec<String> = skip.iter().map(|s| s.to_string()).collect();
        let wanted = mediator::stremio::Direct { quality: "720", skip: &skip, ..Default::default() };
        mediator::stremio::hls_stream("stremio:movie:tt1", "tt1", wanted)
    };
    assert_eq!(ask(&[]).unwrap()["server"], "miami");
    assert_eq!(ask(&["miami"]).unwrap()["server"], "reno");
    assert_eq!(ask(&["miami"]).unwrap()["height"], 480);
    let request: Value = serde_json::from_str(&std::fs::read_to_string(&asked).unwrap()).unwrap();
    assert_eq!((request["skip"][0].as_str(), request["deadline"].as_f64()), (Some("miami"), Some(90.0)));
    assert_eq!((request["quality"].as_str(), request["remote_only"].as_bool()), (Some("720"), Some(false)));
    assert!(ask(&["miami", "reno"]).is_err());
    // only a downloader is given a manifest, with the tracks it is to take
    script(dir.path(), "sites", &format!(r#"if [ "$1" = info ]; then echo '{{"api":1,"provides":["movie"]}}'; else cat > '{}'
echo '{{"streams":[{{"url":"https://a/m","format":"dash","tracks":["0","6"],"height":1080,"server":"miami"}}]}}'; fi"#, asked.display()));
    assert!(ask(&[]).is_err());
    let download = mediator::stremio::Direct { self_contained: true, original: true, check: true, ..Default::default() };
    let got = mediator::stremio::hls_stream("stremio:movie:tt1", "tt1", download).unwrap();
    assert_eq!((got["format"].as_str(), got["tracks"][1].as_str(), got["height"].as_i64()), (Some("dash"), Some("6"), Some(1080)));
    let request: Value = serde_json::from_str(&std::fs::read_to_string(&asked).unwrap()).unwrap();
    assert_eq!((request["original"].as_bool(), request["remote_only"].as_bool()), (Some(true), Some(false)));
    std::env::remove_var("MEDIATOR_ADDON_DIR");
}

#[test]
fn old_anime_progress_moves_to_the_add_on() {
    let _env = ENV.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().unwrap();
    std::env::set_var("MEDIATOR_STATE_DIR", dir.path().join("state"));
    std::env::set_var("XDG_STATE_HOME", dir.path());
    let episodes = vec![json!({"id": "4401", "number": "1", "title": "One"}), json!({"id": "4402", "number": "2", "title": "Two"})];
    let begin = |show: &str, ep: &str, number: &str, title: &str| {
        np::begin(show, ep, np::Begin {
            title: title.into(), poster: String::new(), episodes: Some(episodes.clone()), episode_number: number.into(),
            episode_title: String::new(), quality: Some("best".into()), dub: false, position: 300.0, duration: 1400.0,
            anilist_id: 16498, season: 1, total: 25,
        });
    };
    begin("stremio:series:tt1", "tt1:1:1", "S01E01", "A Series");
    begin("attack-on-titan-240", "4402", "2", "Attack on Titan");
    np::migrate_anime("ani-cli");

    let state: Value = np::load_episode("ani-cli:Attack on Titan", "2");
    assert_eq!(state["episode_id"], "2");
    assert_eq!(state["position"], 300.0);
    assert_eq!(state["episodes"][0]["id"], "1");
    assert_eq!(np::load()["show_id"], "ani-cli:Attack on Titan");
    assert_eq!(np::show_anilist_id("ani-cli:Attack on Titan"), 16498);
    assert!(np::is_empty(&np::load_episode("attack-on-titan-240", "4402")));
    assert!(!np::is_empty(&np::load_episode("stremio:series:tt1", "tt1:1:1")), "series are left alone");
    // a shell still holding the old ids is answered with the new ones
    assert_eq!(np::current_ids("attack-on-titan-240", "4401"), ("ani-cli:Attack on Titan".to_string(), "1".to_string()));
    assert_eq!(np::current_ids("stremio:series:tt1", "tt1:1:1").0, "stremio:series:tt1");
    let backup = mediator::config::state_dir().join("native-episodes.before-ani-cli");
    assert!(std::fs::read_dir(backup).unwrap().count() >= 2);
    np::migrate_anime("ani-cli"); // a second run changes nothing
    assert_eq!(np::load()["show_id"], "ani-cli:Attack on Titan");
}
