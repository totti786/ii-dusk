//! Playing what was downloaded instead of streaming it: a real headless mpv, no network.
use serde_json::{json, Value};
use std::path::Path;
use std::process::{Command, Stdio};

fn write(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

#[test]
#[ignore = "needs mpv and ffmpeg"]
fn downloaded_episodes_play_from_disk_one_after_the_other() {
    // socket paths are limited to 108 bytes, so stay directly under /tmp
    let dir = tempfile::Builder::new().prefix("md-").tempdir_in("/tmp").unwrap();
    let d = dir.path();
    std::fs::create_dir_all(d.join("run")).unwrap();
    // the folder differs from the show's title in case and punctuation; episode 2 has no job left
    let season = d.join("shows/SOME  Show (2018)/Season 1");
    std::fs::create_dir_all(&season).unwrap();
    for name in ["Some Show S01E01.mkv", "Some Show S01E02.mkv"] {
        let made = Command::new("ffmpeg").args(["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x64:rate=10:duration=3"])
            .arg(season.join(name)).status().unwrap();
        assert!(made.success());
    }
    write(&d.join("config/mediator/config.toml"), &format!("[libraries]\nshows = \"{}\"\n", d.join("shows").display()));
    let show = "stremio:series:tt0000001";
    write(&d.join("state/mediator/native-stream.json"), &json!({
        "show_id": show, "title": "Some: Show", "episode_id": "tt0000001:1:1", "episode_number": "S01E01",
        "episodes": [{"id": "tt0000001:1:1", "number": "S01E01"}, {"id": "tt0000001:1:2", "number": "S01E02"}]
    }).to_string());
    let jobs = json!({"ok": true, "jobs": [{"tag": format!("stremio-hls:{show}|tt0000001:1:1"), "status": "done",
        "file": season.join("Some Show S01E01.mkv")}]});
    write(&d.join("jobs.json"), &jobs.to_string());

    let out = Command::new(env!("CARGO_BIN_EXE_mediator")).args(["stream-play", show, "tt0000001:1:1", "--title", "Some: Show", "--json"])
        .env("HOME", d).env("XDG_RUNTIME_DIR", d.join("run")).env("XDG_STATE_HOME", d.join("state"))
        .env("XDG_CACHE_HOME", d.join("cache")).env("XDG_CONFIG_HOME", d.join("config")).env("XDG_DATA_HOME", d.join("data"))
        .env("MEDIATOR_YTDL", format!("sh -c 'cat {}' ytdl", d.join("jobs.json").display()))
        .env("MEDIATOR_MPV", "mpv --no-config --vo=null --ao=null").env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent")
        // nothing here may go online
        .env("http_proxy", "http://127.0.0.1:1").env("https_proxy", "http://127.0.0.1:1")
        .stdin(Stdio::null()).output().unwrap();
    let said = String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr);
    assert!(out.status.success(), "{said}");
    assert!(said.contains("Opening the download"), "{said}");
    assert!(!said.contains("Finding"), "{said}");
    let state: Value = serde_json::from_str(&std::fs::read_to_string(d.join("state/mediator/native-stream.json")).unwrap()).unwrap();
    assert_eq!(state["show_id"], show);
    assert_eq!(state["episode_id"], "tt0000001:1:2", "the next episode followed from disk: {said}");
    assert_eq!(state["watched"], true, "{state}");
}
