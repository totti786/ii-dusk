//! The daemon describing a stream whose player has a local playlist as its path, not a URL.
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

struct Kill(Child);
impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
fn a_local_playlist_stream_keeps_its_show_details() {
    // socket paths are limited to 108 bytes, so stay directly under /tmp
    let dir = tempfile::Builder::new().prefix("md-").tempdir_in("/tmp").unwrap();
    let sub = |name: &str| {
        let p = dir.path().join(name);
        std::fs::create_dir_all(&p).unwrap();
        p
    };
    let run = sub("run");
    let state = sub("state");
    std::fs::create_dir_all(state.join("mediator")).unwrap();
    let name = format!("mediator-{}.sock", std::process::id());
    let player = UnixListener::bind(run.join(&name)).unwrap();
    std::fs::write(state.join("mediator/native-stream.json"), json!({
        "show_id": "test:show", "title": "Barry", "poster": "https://example.invalid/p.jpg",
        "episode_id": "test:2", "episode_number": "S01E02", "episode_title": "Chapter Two",
        "session": {"socket_id": name}
    }).to_string()).unwrap();

    // a downloaded episode: a file the library also knows
    let downloaded = sub("shows").join("Other Name/Season 1/Other Name S01E02.mkv");
    std::fs::create_dir_all(downloaded.parent().unwrap()).unwrap();
    std::fs::write(&downloaded, "video").unwrap();
    std::fs::create_dir_all(sub("config").join("mediator")).unwrap();
    std::fs::write(dir.path().join("config/mediator/config.toml"), format!("[libraries]\nshows = \"{}\"\n", dir.path().join("shows").display())).unwrap();
    let downloaded = downloaded.to_str().unwrap().to_string();

    let (send, paths) = mpsc::channel::<String>();
    std::thread::spawn(move || {
        let (mut conn, _) = player.accept().unwrap();
        for path in paths {
            let line = json!({"event": "property-change", "name": "path", "data": path});
            writeln!(conn, "{line}").unwrap();
        }
    });
    let _daemon = Kill(Command::new(env!("CARGO_BIN_EXE_mediator")).args(["daemon", "run"])
        .env("HOME", sub("home")).env("XDG_RUNTIME_DIR", &run).env("XDG_STATE_HOME", &state)
        .env("XDG_CACHE_HOME", sub("cache")).env("XDG_CONFIG_HOME", sub("config")).env("XDG_DATA_HOME", sub("data"))
        .env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent").env_remove("MEDIATOR_DAEMON_SOCK")
        .stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap());

    let end = Instant::now() + Duration::from_secs(20);
    let mut client = loop {
        match UnixStream::connect(run.join("mediator-daemon.sock")) {
            Ok(c) => break c,
            Err(e) => assert!(Instant::now() < end, "daemon did not start: {e}"),
        }
        std::thread::sleep(Duration::from_millis(50));
    };
    client.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    writeln!(client, "{}", json!({"cmd": "subscribe"})).unwrap();
    let mut lines = BufReader::new(client).lines();
    let mut session = |path: &str| loop {
        assert!(Instant::now() < end, "no session with path {path}");
        let v: Value = serde_json::from_str(&lines.next().unwrap().unwrap()).unwrap();
        if v["sessions"][0]["path"] == path {
            return v["sessions"][0].clone();
        }
    };

    let edl = "/tmp/mediator-stream-0123/abcd.edl";
    send.send(edl.to_string()).unwrap();
    let s = session(edl);
    assert_eq!(s["title"], "Barry");
    assert_eq!(s["episode_title"], "Chapter Two");
    assert_eq!(s["label"], "S01E02");
    assert_eq!(s["poster"], "https://example.invalid/p.jpg");

    // mpv reports an empty path while it opens the next episode
    send.send(String::new()).unwrap();
    send.send("/tmp/mediator-stream-0123/next.edl".into()).unwrap();
    let between = session(edl);
    assert_eq!(between["title"], "Barry");

    // played by the stream worker, so it stays the streamed show rather than becoming the library's
    send.send(downloaded.clone()).unwrap();
    let s = session(&downloaded);
    assert_eq!(s["title"], "Barry");
    assert_eq!(s["lib"], "online");
}
