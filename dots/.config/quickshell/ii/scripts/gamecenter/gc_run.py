#!/usr/bin/env python3
"""Runs one game detached from Games and records the session.

    gc_run.py <game-json-file>

Games starts this with setsid, so closing the app neither stops the game nor loses
the playtime. The game gets its own session; the run counts as over once no process in that
session is left (launchers that fork and exit are followed). While it runs,
run/<id>.json says so, along with what a launch is still waiting for (`stage`, `percent`);
the log goes to logs/<id>.log. A game that never started, or closed right away, leaves
run/<id>.json.error for the app to report.
"""

import json
import os
import re
import signal
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gc_common as C  # noqa: E402
import gc_launch as L  # noqa: E402
import gc_shell as SH  # noqa: E402
import gc_umudb as UDB  # noqa: E402

QUICK_SECONDS = 20  # a game gone sooner than this after starting is reported
SETTLE_SECONDS = 45  # with nothing being set up, a game not spotted by then counts as started
FRESH_SETTLE_SECONDS = 240  # a new prefix has Windows files to make first
# umu's own lines while it fetches or checks the Linux runtime, and the ones that end that
RUNTIME_BUSY = re.compile(r"Setting up Unified Launcher|Downloading (latest )?(steamrt|sniper|umu runtime|SteamLinuxRuntime)"
                          r"|Restoring Runtime|Updating steamrt|Extracting SteamLinuxRuntime")
RUNTIME_DONE = re.compile(r"mtree is OK|steamrt\S* is up to date|^Proton: |^ProtonFixes", re.M)


class Stopped(BaseException):
    """Stop was asked for while the launch was still being prepared."""


def processes():
    """(pid, parent, session) of every live process."""
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % pid) as f:
                stat = f.read()
            # Fields after the comm, which may hold spaces: state ppid pgrp session
            rest = stat[stat.rfind(")") + 2:].split()
            if rest[0] != "Z":
                yield int(pid), int(rest[1]), int(rest[3])
        except (OSError, ValueError, IndexError):
            continue


def session_alive(sid):
    return any(s == sid for _pid, _parent, s in processes())


def family(root, procs):
    """The processes that descend from `root` or share its session. umu's container and Wine
    start sessions of their own, but stay its descendants."""
    children = {}
    for pid, parent, _sid in procs:
        children.setdefault(parent, []).append(pid)
    found = {pid for pid, _parent, sid in procs if sid == root or pid == root}
    queue = list(found)
    while queue:
        for child in children.get(queue.pop(), []):
            if child not in found:
                found.add(child)
                queue.append(child)
    return found


def exe_names(game, argv):
    """The file names the game's own Windows process may go by, lower case."""
    names = {os.path.basename(a).lower() for a in argv if a.lower().endswith(".exe")}
    own = os.path.basename(str(game.get("exe") or "")).lower()
    if own:
        names.add(own if own.endswith(".exe") else own + ".exe")
    return names


def is_game_process(argv0, names):
    """Wine names a Windows program's process after its Windows path; the launchers in front of
    it keep Unix paths."""
    return "\\" in argv0 and argv0.replace("\\", "/").rsplit("/", 1)[-1].lower() in names


def game_started(root, names):
    for pid in family(root, list(processes())):
        try:
            with open("/proc/%d/cmdline" % pid, "rb") as f:
                argv0 = f.read().split(b"\0", 1)[0].decode("utf-8", "replace")
        except OSError:
            continue
        if is_game_process(argv0, names):
            return True
    return False


def runtime_busy(text, busy):
    """Whether umu is still at its runtime after printing `text`, given it was `busy` before."""
    for line in text.splitlines():
        line = re.sub(r"^(INFO|WARNING|DEBUG): ", "", line)
        if RUNTIME_BUSY.search(line):
            busy = True
        elif RUNTIME_DONE.search(line):
            busy = False
    return busy


def failure(started, ready, end, code, stopped):
    """The error record for a run that went wrong, or None. `ready` is when the game itself
    was first seen (None if never)."""
    if stopped:
        return None
    if ready is None:
        if code in (0, None) and end - started >= QUICK_SECONDS:
            return None
    elif end - ready >= QUICK_SECONDS:
        return None
    seconds = int(end - (started if ready is None else ready))
    # gamescope and some launchers report success whatever the game did
    how = "Closed" if code in (0, None) else "Exited with code %s" % code
    rec = {"error": "%s after %d s. See the log." % (how, seconds)}
    if ready is not None:
        rec["quick"] = seconds
    return rec


class Run:
    def __init__(self, game):
        self.game = game
        self.gid = game["id"]
        name = C.safe_name(self.gid)
        self.path = os.path.join(C.RUN_DIR, name + ".json")
        self.stop_path = os.path.join(C.RUN_DIR, name + ".stopping")
        self.log_path = os.path.join(C.LOG_DIR, name + ".log")
        # Stays after the run (the window takes the .error file away), for `profile try`
        self.result_path = os.path.join(C.LOG_DIR, name + ".result.json")
        self.record = {"id": self.gid, "title": game.get("title", ""), "pid": os.getpid(), "child": 0, "sid": 0,
                       "start": int(time.time()), "cover": (game.get("art") or {}).get("cover", ""),
                       "stage": "", "percent": None}
        self.proc = None
        self.stopped = False

    def save(self, **changes):
        self.record.update(changes)
        C.write_json_atomic(self.path, self.record)

    def stage(self, stage, percent=None):
        percent = None if percent is None else int(percent)
        if (stage, percent) != (self.record["stage"], self.record["percent"]):
            self.save(stage=stage, percent=percent)

    def forget(self):
        for path in (self.path, self.stop_path):
            try:
                os.unlink(path)
            except OSError:
                pass
        SH.ping_running()

    def fail(self, rec):
        C.write_json_atomic(self.path + ".error", dict(rec, id=self.gid, log=self.log_path, time=C.now()))
        self.result(**rec)
        # Games usually closes once a game is up, so nobody else may be there to say it
        try:
            if not SH.window_open():
                SH.notify(self.game.get("title") or "Game", "%s\nOpen Games to see the log." % rec["error"],
                          icon="dialog-error")
        except Exception:  # noqa: BLE001 — a notification must never leave the run record behind
            pass

    def result(self, **fields):
        C.write_json_atomic(self.result_path, dict(fields, id=self.gid, time=C.now()))

    def signalled(self, _sig, _frm):
        self.stopped = True
        if self.proc is None:
            raise Stopped
        try:
            os.killpg(self.proc.pid, signal.SIGTERM)
        except OSError:
            pass

    def prepare(self):
        """Everything before the game's own command. Returns (argv, env, cwd, new prefix)."""
        game = self.game
        windows = game.get("source") in L.WINDOWS_SOURCES and game.get("platform") != "linux"
        fresh = windows and not os.path.isfile(os.path.join(L.prefix_for(game), "system.reg"))
        with open(self.log_path, "w", encoding="utf-8", errors="replace") as log:
            if windows:
                UDB.refresh()
                with SH.ShellJob("proton", "Proton") as ring:
                    used = []

                    def progress(percent, text):
                        used.append(1)
                        self.stage("unpack" if text.startswith("Unpacking") else "proton", percent)
                        ring.update(percent, text)

                    note = L.ensure_proton(game, progress=progress)
                    ring.on = ring.on and bool(used)  # no ring to take down if nothing was fetched
                if note:
                    log.write(note + "\n")
                    log.flush()
                self.stage("setup" if fresh else "")
            L.prepare(game, log=log)
        argv, env, cwd = L.build(game)
        return argv, env, cwd, fresh

    def watch(self, argv, fresh, offset):
        """Waits for the game to end. Returns when its process was first seen, or None."""
        names = exe_names(self.game, argv)
        windows = self.game.get("source") in L.WINDOWS_SOURCES and self.game.get("platform") != "linux"
        launched = time.time()
        ready = None if windows else launched
        if ready:
            self.save(ready=ready)
        busy, quiet_since = False, launched
        settle = FRESH_SETTLE_SECONDS if fresh else SETTLE_SECONDS
        # Follow children that outlive the launcher (Wine, store launchers)
        while self.proc.poll() is None or session_alive(self.proc.pid):
            if ready is None:
                try:
                    with open(self.log_path, "rb") as f:
                        f.seek(offset)
                        chunk = f.read()
                except OSError:
                    chunk = b""
                chunk = chunk[:chunk.rfind(b"\n") + 1]  # whole lines only
                offset += len(chunk)
                busy = runtime_busy(chunk.decode("utf-8", "replace"), busy)
                if busy:
                    quiet_since = time.time()
                if game_started(self.proc.pid, names):
                    ready = time.time()
                elif not busy and time.time() - quiet_since >= settle:
                    ready = quiet_since
                if ready is None:
                    self.stage("runtime" if busy else "setup" if fresh else "starting")
                else:
                    self.stage("")
                    # Time spent getting ready is not time played
                    self.save(start=int(ready), ready=ready)
                    SH.ping_running()
            time.sleep(1 if ready is None else 2)
        return ready

    def main(self):
        for path in (self.stop_path, self.path + ".error", self.result_path):
            try:
                os.unlink(path)
            except OSError:
                pass
        signal.signal(signal.SIGTERM, self.signalled)
        signal.signal(signal.SIGINT, self.signalled)
        self.save()
        SH.ping_running()
        try:
            return self.launch()
        except Stopped:
            self.result(stopped=True)
            self.forget()
            return 0

    def launch(self):
        try:
            argv, env_extra, cwd, fresh = self.prepare()
        except Exception as e:  # noqa: BLE001
            self.fail({"error": str(e)})
            self.forget()
            return 1

        env = dict(os.environ)
        env.update({k: str(v) for k, v in env_extra.items()})
        if not cwd or not os.path.isdir(cwd):
            cwd = None  # "" for a program named without a path
        log = open(self.log_path, "a", encoding="utf-8", errors="replace")
        log.write("$ %s\n" % " ".join(argv))
        log.write("# env: %s\n# cwd: %s\n\n" % (" ".join("%s=%s" % kv for kv in env_extra.items()), cwd or ""))
        log.flush()
        offset = os.path.getsize(self.log_path)
        started = time.time()
        try:
            self.proc = subprocess.Popen(argv, env=env, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                         stdin=subprocess.DEVNULL, start_new_session=True)
        except OSError as e:
            log.write("failed to start: %s\n" % e)
            log.close()
            self.fail({"error": str(e)})
            self.forget()
            return 1

        self.save(child=self.proc.pid, sid=self.proc.pid, start=int(started))
        SH.ping_running()
        ready = self.watch(argv, fresh, offset)
        end = time.time()
        code = self.proc.returncode
        stopped = self.stopped or os.path.exists(self.stop_path)
        log.write("\n# exited with %s after %d s\n" % (code, int(end - started)))
        log.close()
        played_from = started if ready is None else ready
        # A run that never got to the game only counts if it ended cleanly
        counts = end - played_from >= 20 and (ready is not None or code == 0)
        if counts:
            C.add_session(self.gid, played_from, end)
        problem = failure(started, ready, end, code, stopped)
        outcome = {"code": code, "seconds": int(end - played_from), "started": ready is not None, "stopped": stopped}
        if problem:
            self.fail(dict(problem, **outcome))
        else:
            self.result(**outcome)
        self.forget()
        if counts and end - played_from >= 60 and C.settings().get("playtimeNotify", True):
            total = (C.read_json(C.PLAYTIME_PATH, {}) or {}).get(self.gid, {}).get("seconds", 0)
            body = "Played for %s" % SH.duration_text(end - played_from)
            if total > end - played_from + 59:
                body += ", %s in total" % SH.duration_text(total)
            SH.notify(self.game.get("title") or "Game", body)
        return 0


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
    return Run(game).main()


if __name__ == "__main__":
    sys.exit(main())
