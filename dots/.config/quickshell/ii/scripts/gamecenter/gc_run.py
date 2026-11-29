#!/usr/bin/env python3
"""Runs one game detached from the Game Center and records the session.

    gc_run.py <game-json-file>

The Game Center starts this with setsid, so closing the app neither stops the game nor loses
the playtime. The game gets its own session; the run counts as over once no process in that
session is left (launchers that fork and exit are followed). While it runs,
run/<id>.json says so; the log goes to logs/<id>.log.
"""

import json
import os
import signal
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gc_common as C  # noqa: E402
import gc_launch as L  # noqa: E402
import gc_shell as SH  # noqa: E402


def session_alive(sid):
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % pid) as f:
                stat = f.read()
            # Fields after the comm, which may hold spaces: state ppid pgrp session
            rest = stat[stat.rfind(")") + 2:].split()
            if int(rest[3]) == sid and rest[0] != "Z":
                return True
        except (OSError, ValueError, IndexError):
            continue
    return False


def main():
    if len(sys.argv) < 2:
        print("usage: gc_run.py <game-json-file>", file=sys.stderr)
        return 2
    with open(sys.argv[1], encoding="utf-8") as f:
        game = json.load(f)
    try:
        os.unlink(sys.argv[1])
    except OSError:
        pass
    C.ensure_dirs()
    gid = game["id"]
    name = C.safe_name(gid)
    run_path = os.path.join(C.RUN_DIR, name + ".json")
    log_path = os.path.join(C.LOG_DIR, name + ".log")

    try:
        with open(log_path, "w", encoding="utf-8", errors="replace") as plog:
            L.prepare(game, log=plog)
        argv, env_extra, cwd = L.build(game)
    except Exception as e:  # noqa: BLE001
        C.write_json_atomic(run_path + ".error", {"id": gid, "error": str(e), "time": C.now()})
        return 1

    env = dict(os.environ)
    env.update({k: str(v) for k, v in env_extra.items()})
    if cwd and not os.path.isdir(cwd):
        cwd = None
    log = open(log_path, "a", encoding="utf-8", errors="replace")
    log.write("$ %s\n" % " ".join(argv))
    log.write("# env: %s\n# cwd: %s\n\n" % (" ".join("%s=%s" % kv for kv in env_extra.items()), cwd or ""))
    log.flush()
    start = time.time()
    try:
        proc = subprocess.Popen(argv, env=env, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, start_new_session=True)
    except OSError as e:
        log.write("failed to start: %s\n" % e)
        log.close()
        C.write_json_atomic(run_path + ".error", {"id": gid, "error": str(e), "time": C.now()})
        return 1

    C.write_json_atomic(run_path, {"id": gid, "title": game.get("title", ""), "pid": os.getpid(),
                                   "child": proc.pid, "sid": proc.pid, "start": int(start),
                                   "cover": (game.get("art") or {}).get("cover", "")})
    SH.ping_running()

    def stop(_sig, _frm):
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except OSError:
            pass

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    proc.wait()
    # Follow children that outlive the launcher (Wine, store launchers)
    while session_alive(proc.pid):
        time.sleep(2)
    end = time.time()
    log.write("\n# exited with %s after %d s\n" % (proc.returncode, int(end - start)))
    log.close()
    if end - start >= 20:
        C.add_session(gid, start, end)
    try:
        os.unlink(run_path)
    except OSError:
        pass
    SH.ping_running()
    if end - start >= 60 and C.settings().get("playtimeNotify", True):
        total = (C.read_json(C.PLAYTIME_PATH, {}) or {}).get(gid, {}).get("seconds", 0)
        body = "Played for %s" % SH.duration_text(end - start)
        if total > end - start + 59:
            body += ", %s in total" % SH.duration_text(total)
        SH.notify(game.get("title") or "Game", body)
    if proc.returncode not in (0, None) and end - start < 15:
        C.write_json_atomic(run_path + ".error", {"id": gid, "error": "Exited with code %s after %d s. See the log." % (proc.returncode, int(end - start)),
                                                  "log": log_path, "time": C.now()})
    return 0


if __name__ == "__main__":
    sys.exit(main())
