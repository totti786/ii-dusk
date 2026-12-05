#!/usr/bin/env python3
"""One list of the coding-agent sessions running on this machine, and a few things to do with them.

The voice orb uses this to know what Claude Code, Codex and OpenCode are up to, report it, and
(with a spoken yes) steer them. Nothing here talks to a model: it reads what each tool already
records and calls the local server OpenCode already runs.

    agent_sessions.py list [--all]            JSON: [{tool, id, name, cwd, status, ...}]
    agent_sessions.py detail <tool> <id>      JSON: the same plus the last few messages
    agent_sessions.py send <tool> <id> <text> steer a session (OpenCode's server; a tmux pane; else typing into its terminal)
    agent_sessions.py interrupt <tool> <id>   stop what it is doing
    agent_sessions.py answer <tool> <id> <n>  pick option n of the question a Claude session is showing
    agent_sessions.py focus <tool> <id>       bring its terminal window to the front
    agent_sessions.py resolve <tool> [hint]   which session a request means
    agent_sessions.py match <hint>            the sessions a spoken name could mean, any tool
    agent_sessions.py start <tool> <directory> [prompt]
                                              a new session in tmux, shown in a terminal

Sources:
  Claude Code  ~/.claude/sessions/<pid>.json (one per live process: status, name, cwd) and the
               transcript under ~/.claude/projects/ for the title and the last exchange.
  Codex        the newest rollout files under ~/.codex/sessions/ (started/complete events say
               whether a turn is running). A running `codex` process in the same directory
               gives the session its window.
  OpenCode     the local server (`GET /api/session`), through opencode_bridge's connection.

status is one of: working, idle, waiting (needs you). A session nothing has touched for a day
is left out unless --all.
"""
import difflib
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
DAY_MS = 24 * 3600 * 1000
TAIL_BYTES = 192 * 1024
IDLE_MS = 3 * 3600 * 1000      # an idle session older than this is not worth mentioning


def now_ms():
    return int(time.time() * 1000)


def tail_lines(path, size=TAIL_BYTES):
    """The last records of a JSONL file, oldest first, without reading all of it."""
    try:
        with open(path, "rb") as handle:
            handle.seek(0, os.SEEK_END)
            end = handle.tell()
            handle.seek(max(0, end - size))
            data = handle.read().decode("utf-8", "replace")
    except OSError:
        return []
    lines = data.split("\n")
    if end > size:
        lines = lines[1:]            # the first line is cut in half
    out = []
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            out.append(json.loads(line))
        except ValueError:
            continue
    return out


def clip(text, limit=220):
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "…"


def alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError):
        return False


# ── Claude Code ──────────────────────────────────────────────────────────────

def claude_text(content):
    if isinstance(content, str):
        return content
    parts = []
    for block in content or []:
        if isinstance(block, dict) and block.get("type") == "text":
            parts.append(block.get("text", ""))
    return "\n".join(parts)


def claude_transcript(session_id, cwd):
    folder = cwd.replace("/", "-").replace(".", "-")
    path = os.path.join(HOME, ".claude", "projects", folder, session_id + ".jsonl")
    if not os.path.exists(path):
        found = glob.glob(os.path.join(HOME, ".claude", "projects", "*", session_id + ".jsonl"))
        path = found[0] if found else ""
    return path


def entry_time(entry):
    """Seconds since the epoch of a transcript record, or 0."""
    stamp = str(entry.get("timestamp") or "")
    try:
        return time.mktime(time.strptime(stamp[:19], "%Y-%m-%dT%H:%M:%S")) - time.timezone
    except ValueError:
        return 0.0


HOOK_DIR = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "quickshell", "ai-status")


def hook_state(session_id, pid):
    """What claude_status_hook.py last wrote for this live session, or {}."""
    try:
        with open(os.path.join(HOOK_DIR, session_id + ".json")) as handle:
            record = json.load(handle)
    except (OSError, ValueError):
        return {}
    if record.get("pid") not in (0, None, pid):
        return {}
    return record


def asked_question(tool_input):
    """The question an AskUserQuestion call is showing: its text, its option labels, and whether picking
    one number answers the whole call (one question, one choice)."""
    questions = (tool_input or {}).get("questions") or []
    if not questions or not isinstance(questions[0], dict):
        return "", [], False
    options = [clip(o.get("label"), 60) for o in questions[0].get("options") or [] if isinstance(o, dict)]
    simple = len(questions) == 1 and not questions[0].get("multiSelect") and 0 < len(options) <= 9
    return clip(questions[0].get("question"), 300), options, simple


def claude_sessions(include_all=False):
    out = []
    for path in glob.glob(os.path.join(HOME, ".claude", "sessions", "*.json")):
        try:
            with open(path) as handle:
                record = json.load(handle)
        except (OSError, ValueError):
            continue
        pid = record.get("pid")
        if not pid or not alive(pid):
            continue
        # The orb's own warm helper and other headless runs are not sessions a person is in.
        if record.get("entrypoint") not in ("cli", None) or record.get("kind") != "interactive":
            continue
        session_id = str(record.get("sessionId", ""))
        cwd = str(record.get("cwd", ""))
        title, prompt, answer = "", "", ""
        pending_tool, pending_at = "", 0.0
        asked_in_text = False
        question_text, options, simple = "", [], False
        transcript = claude_transcript(session_id, cwd)
        for entry in tail_lines(transcript, 2 * 1024 * 1024) if transcript else []:
            kind = entry.get("type")
            if kind == "ai-title":
                title = str(entry.get("aiTitle") or entry.get("title") or title)
            elif kind == "user" and not entry.get("isMeta"):
                text = claude_text((entry.get("message") or {}).get("content"))
                if text.strip() and not text.lstrip().startswith("<"):
                    prompt = text
            elif kind == "assistant":
                content = (entry.get("message") or {}).get("content")
                text = claude_text(content)
                if text.strip():
                    answer = text
                    asked_in_text = text.rstrip().endswith("?")
                tools = [b for b in content or [] if isinstance(b, dict) and b.get("type") == "tool_use"]
                if tools:
                    pending_tool = str(tools[-1].get("name", ""))
                    pending_at = entry_time(entry)
                    question_text, options, simple = (asked_question(tools[-1].get("input"))
                                                      if pending_tool == "AskUserQuestion" else ("", [], False))
                else:
                    pending_tool = ""
            if kind == "user" and any(isinstance(b, dict) and b.get("type") == "tool_result"
                                      for b in ((entry.get("message") or {}).get("content") or []) if isinstance(b, (dict,))):
                pending_tool = ""
        status = {"busy": "working", "idle": "idle"}.get(str(record.get("status")), "idle")
        question = ""
        if pending_tool in ("AskUserQuestion", "ExitPlanMode") and time.time() - pending_at > 2:
            status = "waiting"
            question = "has a question" if pending_tool == "AskUserQuestion" else "has a plan for you to approve"
        elif record.get("status") in ("waiting", "needs_input", "needsAction"):
            status, question = "waiting", "needs you"
        elif status == "idle" and asked_in_text:
            # It finished its turn on a question: it is waiting for an answer, not done.
            status, question = "waiting", "asked a question"
        # The status hook, where installed, tells a permission prompt from a question and names the tool
        # in use. The CLI's own busy/idle stays authoritative: Escape fires no hook.
        hooked = hook_state(session_id, pid)
        activity = ""
        if record.get("status") != "idle":
            if hooked.get("state") == "needsAction":
                status, question = "waiting", "needs your approval"
            elif hooked.get("state") == "asking" and status != "waiting":
                status, question = "waiting", "has a question"
        if status == "working" and (hooked.get("state") == "tool" or pending_tool):
            activity = str(hooked.get("tool") or pending_tool)
        if status != "waiting" or pending_tool != "AskUserQuestion":
            question_text, options, simple = "", [], False
        updated = int(record.get("statusUpdatedAt") or record.get("updatedAt") or 0)
        out.append({"tool": "claude", "id": session_id, "name": title or record.get("name") or session_id[:8],
                    "cwd": cwd, "status": status, "updatedAt": updated, "pid": pid,
                    "prompt": clip(prompt), "last": clip(answer, 400), "why": question,
                    "activity": activity, "question": question_text, "options": options, "simple": simple})
    return out


# ── Codex ────────────────────────────────────────────────────────────────────

def codex_processes():
    """{directory: [pid]} of the interactive Codex CLIs running now (not its background services)."""
    found = {}
    for entry in glob.glob("/proc/[0-9]*"):
        try:
            with open(entry + "/comm") as handle:
                if handle.read().strip() != "codex":
                    continue
            with open(entry + "/cmdline", "rb") as handle:
                args = handle.read().decode("utf-8", "replace").split("\0")
            if "app-server" in " ".join(args) or any(a in ("exec", "mcp", "mcp-server", "login") for a in args[1:2]):
                continue
            if not os.readlink(entry + "/fd/0").startswith("/dev/pts/"):
                continue
            found.setdefault(os.readlink(entry + "/cwd"), []).append(int(os.path.basename(entry)))
        except OSError:
            continue
    return found


TURN_EVENTS = ("task_started", "task_complete", "turn_aborted")
# How far back to look for the event that opened a long turn
TURN_SEARCH_BYTES = 64 * 1024 * 1024
# A turn that stopped writing this long ago, with no Codex holding its file, is abandoned
QUIET_SECONDS = 600
# ...and with one holding it, after this long: a command can be silent for the better part of an hour
HELD_QUIET_SECONDS = 6 * 3600


def codex_last_turn_event(path, chunk=1024 * 1024):
    """The newest turn event in a rollout, however far back, or "". A working turn writes far more than the
    tail holds, so its start is usually not in it."""
    try:
        with open(path, "rb") as handle:
            end = handle.seek(0, os.SEEK_END)
            floor = max(0, end - TURN_SEARCH_BYTES)
            carry = b""
            while end > floor:
                start = max(floor, end - chunk)
                handle.seek(start)
                lines = (handle.read(end - start) + carry).split(b"\n")
                # The first piece may be half a line: it is finished by the chunk before it
                carry = lines.pop(0) if start > 0 else b""
                for line in reversed(lines):
                    if not any(name.encode() in line for name in TURN_EVENTS):
                        continue
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    kind = (entry.get("payload") or {}).get("type")
                    if entry.get("type") == "event_msg" and kind in TURN_EVENTS:
                        return kind
                end = start
    except OSError:
        pass
    return ""


def codex_open_rollouts():
    """The rollout files some running Codex process, its app server included, has open."""
    found = set()
    for entry in glob.glob("/proc/[0-9]*"):
        try:
            with open(entry + "/comm") as handle:
                if handle.read().strip() != "codex":
                    continue
            for fd in os.listdir(entry + "/fd"):
                try:
                    target = os.readlink(entry + "/fd/" + fd)
                except OSError:
                    continue
                if target.endswith(".jsonl"):
                    found.add(target)
        except OSError:
            continue
    return found


def codex_first_prompt(path):
    """The first thing the user asked: it names the session, and a long one has scrolled out of the tail."""
    try:
        with open(path, errors="replace") as handle:
            for _, line in zip(range(60), handle):
                try:
                    payload = json.loads(line).get("payload") or {}
                except ValueError:
                    continue
                if payload.get("type") == "message" and payload.get("role") == "user":
                    text = " ".join(part.get("text", "") for part in payload.get("content") or [] if isinstance(part, dict))
                    if text.strip() and not text.lstrip().startswith(("<", "# AGENTS.md")):
                        return text
    except OSError:
        pass
    return ""


def codex_sessions(include_all=False):
    cutoff = time.time() - (30 * 86400 if include_all else 86400)
    files = []
    for path in glob.glob(os.path.join(HOME, ".codex", "sessions", "*", "*", "*", "rollout-*.jsonl")):
        try:
            mtime = os.path.getmtime(path)
        except OSError:
            continue
        if mtime >= cutoff:
            files.append((mtime, path))
    files.sort(reverse=True)
    processes = codex_processes()
    held = codex_open_rollouts()
    claimed = set()
    out = []
    for mtime, path in files[:60]:
        if len(out) >= 8:
            break
        meta = {}
        try:
            with open(path) as handle:
                first = json.loads(handle.readline())
            meta = first.get("payload") or {}
        except (OSError, ValueError):
            continue
        # Helpers a session spawned for itself are not sessions a person is in.
        if meta.get("thread_source") == "subagent":
            continue
        prompt, answer, state, why = "", "", "idle", ""
        turn_seen = False
        for entry in tail_lines(path):
            payload = entry.get("payload") or {}
            if entry.get("type") == "response_item" and payload.get("type") == "message" and payload.get("role") == "user":
                text = " ".join(part.get("text", "") for part in payload.get("content") or [] if isinstance(part, dict))
                if text.strip() and not text.lstrip().startswith("<"):
                    prompt = text
                continue
            if entry.get("type") != "event_msg":
                continue
            kind = payload.get("type")
            turn_seen = turn_seen or kind in TURN_EVENTS
            if kind == "task_started":
                state = "working"
            elif kind in ("task_complete", "turn_aborted"):
                state = "idle"
                why = ""
                answer = payload.get("last_agent_message") or answer
            elif kind in ("exec_approval_request", "apply_patch_approval_request", "request_user_input", "request_permissions"):
                state, why = "waiting", "needs your approval" if "approval" in kind or "permission" in kind else "has a question"
        if not turn_seen and state == "idle" and codex_last_turn_event(path) == "task_started":
            state = "working"
        quiet = HELD_QUIET_SECONDS if os.path.realpath(path) in held else QUIET_SECONDS
        if state == "working" and time.time() - mtime > quiet:
            state = "idle"
        cwd = str(meta.get("cwd", ""))
        session = {"tool": "codex", "id": str(meta.get("id", "")),
                   "name": clip(codex_first_prompt(path) or prompt, 60) or "Codex session",
                   "cwd": cwd, "status": state, "updatedAt": int(mtime * 1000),
                   "prompt": clip(prompt), "last": clip(answer, 400), "why": why}
        # One CLI in this directory: it is the newest rollout's. Two or more cannot be told apart.
        pids = processes.get(cwd, [])
        if len(pids) == 1 and cwd not in claimed and meta.get("originator") != "codex_exec":
            session["pid"] = pids[0]
            claimed.add(cwd)
        out.append(session)
    return out


# ── OpenCode ─────────────────────────────────────────────────────────────────

def opencode_server():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import opencode_bridge
    return opencode_bridge.connect(False)


def opencode_sessions(include_all=False):
    try:
        server = opencode_server()
        listing = server.call("GET", "/api/session?limit=12", timeout=6) or {}
    except Exception:
        return []
    out = []
    for item in listing.get("data", []):
        stamps = item.get("time") or {}
        updated = int(stamps.get("updated") or 0)
        if not include_all and now_ms() - updated > DAY_MS:
            continue
        busy = int(stamps.get("busy") or 0) > int(stamps.get("idle") or 0)
        status, why = ("working" if busy else "idle"), ""
        if busy:
            try:
                pending = server.call("GET", f"/api/session/{item.get('id')}/permission", timeout=3) or {}
                if pending.get("data") if isinstance(pending, dict) else pending:
                    status, why = "waiting", "needs your approval"
            except Exception:
                pass
        out.append({"tool": "opencode", "id": str(item.get("id", "")), "name": str(item.get("title") or "OpenCode session"),
                    "cwd": str((item.get("location") or {}).get("directory", "")),
                    "status": status, "updatedAt": updated, "why": why,
                    "model": str((item.get("model") or {}).get("id", "")), "prompt": "", "last": ""})
    return out


def opencode_messages(session_id, limit=4):
    server = opencode_server()
    listing = server.call("GET", f"/api/session/{session_id}/message?limit={limit}", timeout=8) or {}
    out = []
    for item in listing.get("data", []):
        text = ""
        for part in item.get("parts") or item.get("content") or []:
            if isinstance(part, dict) and part.get("type") == "text":
                text += str(part.get("text", ""))
        role = (item.get("info") or item).get("role") or item.get("role") or ""
        if text.strip():
            out.append({"role": role, "text": clip(text, 500)})
    return out


# ── The list, the detail and the actions ─────────────────────────────────────

def list_sessions(include_all=False):
    sessions = []
    for source in (claude_sessions, codex_sessions, opencode_sessions):
        try:
            sessions.extend(source(include_all))
        except Exception:
            continue
    if not include_all:
        sessions = [s for s in sessions if s["status"] != "idle" or now_ms() - int(s.get("updatedAt") or 0) < IDLE_MS]
    order = {"waiting": 0, "working": 1, "idle": 2}
    sessions.sort(key=lambda s: (order.get(s["status"], 3), -int(s.get("updatedAt") or 0)))
    return sessions


def find(tool, session_id):
    if not session_id:
        return resolve(tool)
    for session in list_sessions(True):
        if session["tool"] == tool and (session["id"] == session_id or session["id"].startswith(session_id)):
            return session
    return None


def detail(tool, session_id):
    session = find(tool, session_id)
    if not session:
        return None
    if tool == "opencode":
        try:
            session["messages"] = opencode_messages(session["id"])
        except Exception:
            session["messages"] = []
    return session


# ── Finding a session from what was said ─────────────────────────────────────

TOOLS = ("claude", "codex", "opencode")
LABELS = {"claude": "Claude", "codex": "Codex", "opencode": "OpenCode"}
# Words that say "a session" without saying which one.
EMPTY_WORDS = frozenset("""session sessions agent agents one instance terminal window the that this for with
about its his her their my our in on of and to a an claude codex opencode code coding project""".split())


def words_of(text):
    return [w for w in re.split(r"[^a-z0-9\u0600-\u06ff]+", str(text).lower()) if len(w) > 1 and w not in EMPTY_WORDS]


def project(session):
    path = str(session.get("cwd", "")).rstrip("/")
    if path == HOME:
        return "home"
    return os.path.basename(path) or "root"


def score(session, words):
    """How well spoken words name a session: each word found in its title or project counts once, a
    misheard word counts a little less."""
    known = words_of(session.get("name", "")) + words_of(project(session))
    squashed = "".join(known)
    total = 0.0
    for word in words:
        if word in known:
            total += 1.0
        elif len(word) > 3 and any(k.startswith(word) or (len(k) > 3 and word.startswith(k)) for k in known):
            total += 0.9
        elif len(word) > 4 and word in squashed:
            total += 0.8
        elif len(word) > 3 and difflib.get_close_matches(word, known, 1, 0.8):
            total += 0.7
    return total


def match(hint, tool="", sessions=None):
    """The sessions the words could mean: those with the best score, provided most of the words were found.
    More than one result means the words do not pick between them."""
    words = words_of(hint)
    if not words:
        return []
    if sessions is None:
        sessions = list_sessions()
    scored = [(score(s, words), s) for s in sessions if not tool or s["tool"] == tool]
    best = max((value for value, _ in scored), default=0.0)
    if best < max(0.7, 0.6 * len(words)):
        return []
    return [s for value, s in scored if value >= best - 0.05]


def candidates(tool="", hint="", sessions=None):
    """Every session a request could mean. With a name: those matching it. Without one: all of that tool
    that are active (or, when none is, its most recent)."""
    active = list_sessions() if sessions is None else sessions
    if words_of(hint):
        found = match(hint, tool, active)
        if not found and sessions is None:
            found = match(hint, tool, list_sessions(True))
        return found
    pool = [s for s in active if not tool or s["tool"] == tool]
    if not pool and sessions is None:
        pool = [s for s in list_sessions(True) if not tool or s["tool"] == tool]
        pool.sort(key=lambda s: -int(s.get("updatedAt") or 0))
        pool = pool[:1]
    return pool


def resolve(tool, hint=""):
    """The one session a harmless request (show, read) means: the named one, else the one working now,
    else the most recently active. None when there is none. Anything that types into a session uses
    candidates() instead, and asks when there is more than one."""
    pool = candidates(tool, hint)
    if not pool:
        return None
    return sorted(pool, key=lambda s: (s["status"] != "working", -int(s.get("updatedAt") or 0)))[0]


def short_name(session, limit=40):
    return clip(session.get("name", ""), limit)


def spoken_choice(sessions, limit=3):
    """'"fix the tests" in app, or "write the docs" in app'."""
    items = [f"the {LABELS.get(s['tool'], s['tool'])} one called \"{short_name(s)}\" in {project(s)}" for s in sessions[:limit]]
    if len(sessions) > limit:
        items.append(f"{len(sessions) - limit} more")
    return ", or ".join(items)


def first_sentences(text, limit=280):
    text = " ".join(str(text or "").replace("*", "").replace("`", "").replace("#", "").split())
    if len(text) <= limit:
        return text
    cut = max(text.rfind(mark, 0, limit) for mark in (". ", "? ", "! "))
    return text[:cut + 1] if cut > 60 else text[:limit - 1].rstrip() + "…"


def spoken_detail(session):
    """One session, as a few spoken sentences."""
    where = "your home directory" if project(session) == "home" else project(session)
    head = f"{LABELS.get(session['tool'], session['tool'])} \"{short_name(session, 60)}\" in {where}"
    status = session.get("status")
    if status == "working":
        head += " is working" + (f", using {session['activity']}" if session.get("activity") else "") + "."
    elif status == "waiting":
        head += " " + (session.get("why") or "needs you") + "."
    else:
        head += " is idle."
    if session.get("question"):
        parts = [head, session["question"]]
        if session.get("options"):
            parts.append("The options are: " + "; ".join(f"{i}, {label}" for i, label in enumerate(session["options"], 1)) + ".")
        return " ".join(parts)
    last = session.get("last") or ""
    if not last and session.get("tool") == "opencode":
        try:
            replies = [m for m in opencode_messages(session["id"]) if m.get("role") == "assistant"]
            last = replies[-1]["text"] if replies else ""
        except Exception:
            last = ""
    if last:
        # The newest reply ends with what it asks or concluded.
        text = " ".join(str(last).split())
        said = text[-300:] if session.get("why") == "asked a question" and len(text) > 300 else first_sentences(text)
        return head + (" It asked: " if session.get("why") == "asked a question" else " It last said: ") + said.lstrip()
    return head


def context_lines(sessions, with_text=True, limit=6):
    """One line per session for a model's context."""
    out = []
    for s in sessions[:limit]:
        line = f"- {LABELS.get(s['tool'], s['tool'])} \"{short_name(s, 50)}\" ({project(s)}): {s['status']}"
        if s.get("why"):
            line += f", {s['why']}"
        if s.get("activity"):
            line += f", using {s['activity']}"
        if with_text and s.get("question"):
            line += f"; asks: {clip(s['question'], 120)}"
        elif with_text and s.get("last"):
            line += f"; last said: {clip(s['last'], 120)}"
        out.append(line)
    return "\n".join(out)


def project_directories(sessions=None):
    """Directories a new session could be started in: where sessions already are, then the usual places."""
    seen = []
    for s in list_sessions(True) if sessions is None else sessions:
        if os.path.isdir(s.get("cwd") or ""):
            seen.append(s["cwd"].rstrip("/"))
    for pattern in ("Projects/*", "Documents/GitHub/*", "Projects/*/*"):
        seen.extend(p for p in glob.glob(os.path.join(HOME, pattern)) if os.path.isdir(p))
    return list(dict.fromkeys(seen))


def find_directory(hint, directories=None):
    """Directories the spoken name could mean (best score only); "home" or nothing is the home directory."""
    if str(hint).strip().lower() in ("", "home", "my home", "home directory", "here"):
        return [HOME]
    words = words_of(hint)
    if not words:
        return []
    pool = project_directories() if directories is None else directories
    scored = [(score({"name": "", "cwd": d}, words), d) for d in pool if d != HOME]
    best = max((value for value, _ in scored), default=0.0)
    if best < max(0.7, 0.6 * len(words)):
        return []
    found = [d for value, d in scored if value >= best - 0.05]
    exact = [d for d in found if words_of(os.path.basename(d)) == words]
    return exact or found


def hypr_json(*args):
    import subprocess
    try:
        done = subprocess.run(["hyprctl", "-j", *args], capture_output=True, text=True, timeout=5)
        return json.loads(done.stdout or "null")
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def run(cmd, timeout=5):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return subprocess.CompletedProcess(cmd, 1, "", "")


def tmux_pane(pid):
    """(pane id, tmux session name) of the pane this process runs in, or None."""
    if not shutil.which("tmux"):
        return None
    done = run(["tmux", "list-panes", "-a", "-F", "#{pane_pid} #{pane_id} #{session_name}"])
    if done.returncode != 0:
        return None
    import focus_agent_window as focus
    panes = {}
    for line in done.stdout.splitlines():
        parts = line.split(" ", 2)
        if len(parts) == 3 and parts[0].isdigit():
            panes[int(parts[0])] = (parts[1], parts[2])
    return next((panes[p] for p in focus.ancestry(int(pid)) if p in panes), None)


def terminal_window(pid):
    """The Hyprland window the CLI with this pid runs in, or None. Under tmux the CLI's parents are the
    tmux server, so the window is that of a client attached to its session."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import focus_agent_window as focus
    clients = hypr_json("clients") or []
    pane = tmux_pane(pid)
    if pane:
        done = run(["tmux", "list-clients", "-t", pane[1], "-F", "#{client_pid}"])
        for line in done.stdout.split():
            window = focus.pick_window(focus.ancestry(int(line)), clients) if line.isdigit() else None
            if window:
                return window
        return None
    return focus.pick_window(focus.ancestry(int(pid)), clients)


def focus_window(address):
    """Hyprland's Lua config takes Lua dispatchers; an older config takes the classic form."""
    done = run(["hyprctl", "dispatch", f"hl.dsp.focus({{ window = \"address:{address}\" }})"])
    if done.stdout.strip().lower() != "ok":
        run(["hyprctl", "dispatch", "focuswindow", f"address:{address}"])


def type_into(pid, keys):
    """Send keys to a CLI. In tmux they go straight to its pane. Otherwise: focus its terminal, make sure
    it really has focus, type, and put focus back. `keys` is a list of ("text", str) or ("key", name).
    Nothing is typed anywhere else."""
    pane = tmux_pane(pid)
    if pane:
        for kind, value in keys:
            cmd = ["tmux", "send-keys", "-t", pane[0]] + (["-l", "--", value] if kind == "text"
                                                         else [{"Return": "Enter"}.get(value, value)])
            if run(cmd).returncode != 0:
                return "tmux did not take the keys."
            time.sleep(0.15)
        return ""
    window = terminal_window(pid)
    if not window:
        return "That session's terminal window was not found."
    before = hypr_json("activewindow") or {}
    address = window.get("address")
    focus_window(address)
    for _ in range(10):
        time.sleep(0.08)
        if (hypr_json("activewindow") or {}).get("address") == address:
            break
    else:
        return "Could not bring the terminal to the front, so nothing was typed."
    time.sleep(0.15)
    for kind, value in keys:
        if (hypr_json("activewindow") or {}).get("address") != address:
            return "The focus moved while typing, so it stopped."
        cmd = ["wtype", "--", value] if kind == "text" else ["wtype", "-k", value]
        run(cmd, 10)
        time.sleep(0.15)
    if before.get("address") and before.get("address") != address:
        time.sleep(0.2)
        focus_window(before["address"])
    return ""


def terminal_command():
    for name in ("alacritty", "kitty", "foot", "ghostty"):
        if shutil.which(name):
            return [name, "-e"] if name != "kitty" else [name]
    return None


def open_terminal(command):
    terminal = terminal_command()
    if not terminal:
        return "No terminal application was found."
    subprocess.Popen(terminal + command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)
    return ""


def focus(tool, session_id):
    session = find(tool, session_id)
    if not session:
        return {"ok": False, "error": "No such session."}
    pid = session.get("pid")
    if not pid:
        return {"ok": False, "error": f"I cannot tell which window the {LABELS.get(tool, tool)} session is in."}
    window = terminal_window(pid)
    if not window:
        pane = tmux_pane(pid)
        if pane:
            problem = open_terminal(["tmux", "attach", "-t", pane[1]])
            return {"ok": not problem, "note": f"Opened {session['name']}.", "error": problem}
        return {"ok": False, "error": "That session's terminal window was not found."}
    focus_window(window["address"])
    return {"ok": True, "note": f"Showing {session['name']}."}


def blocked(session):
    """Why text must not be typed into this session now, or "". On a permission prompt, a question with
    options or a plan, Return picks whatever is highlighted."""
    if session.get("status") == "waiting" and session.get("why") != "asked a question":
        return f"It {session.get('why') or 'needs you'}, so typing could answer that by accident. Show it and answer there."
    return ""


def send(tool, session_id, text):
    session = find(tool, session_id)
    if not session:
        return {"ok": False, "error": "No such session."}
    # One line: a newline typed into a terminal would submit half the message.
    text = " ".join(str(text).split())
    if not text or len(text) > 4000:
        return {"ok": False, "error": "Say what to send, up to 4000 characters."}
    if tool == "opencode":
        try:
            opencode_server().call("POST", f"/api/session/{session['id']}/prompt", {"text": text}, timeout=15)
            return {"ok": True, "note": f"Sent to {session['name']}."}
        except Exception as error:
            return {"ok": False, "error": f"OpenCode did not take it: {error}"}
    if not session.get("pid"):
        return {"ok": False, "error": f"I cannot tell which window that {LABELS.get(tool, tool)} session is in."}
    problem = blocked(session)
    if problem:
        return {"ok": False, "error": problem}
    problem = type_into(session["pid"], [("text", text), ("key", "Return")])
    return {"ok": not problem, "note": f"Sent to {session['name']}.", "error": problem}


def interrupt(tool, session_id):
    session = find(tool, session_id)
    if not session:
        return {"ok": False, "error": "No such session."}
    if tool == "opencode":
        try:
            opencode_server().call("POST", f"/api/session/{session['id']}/interrupt", timeout=10)
            return {"ok": True, "note": f"Stopped {session['name']}."}
        except Exception as error:
            return {"ok": False, "error": f"OpenCode did not take it: {error}"}
    if not session.get("pid"):
        return {"ok": False, "error": f"I cannot tell which window that {LABELS.get(tool, tool)} session is in."}
    if session.get("status") != "working":
        return {"ok": False, "error": "It is not working on anything right now."}
    problem = type_into(session["pid"], [("key", "Escape")])
    return {"ok": not problem, "note": f"Stopped {session['name']}.", "error": problem}


def answer(tool, session_id, number, expected=""):
    """Choose option `number` of the question on screen. Pressing the digit selects and submits it.
    `expected` is the label the user agreed to: if the question has changed since, nothing is pressed."""
    session = find(tool, session_id)
    if not session:
        return {"ok": False, "error": "No such session."}
    if tool != "claude" or not session.get("pid") or session.get("why") != "has a question" or not session.get("simple"):
        return {"ok": False, "error": "That session is not showing a question I can answer. Show it and answer there."}
    options = session.get("options") or []
    if not str(number).isdigit() or not 1 <= int(number) <= len(options):
        return {"ok": False, "error": "There is no such option."}
    label = options[int(number) - 1]
    if expected and label != expected:
        return {"ok": False, "error": "The question changed, so nothing was chosen."}
    problem = type_into(session["pid"], [("text", str(int(number)))])
    return {"ok": not problem, "note": f"Chose {label}.", "error": problem}


def start(tool, directory, prompt=""):
    """A new session in its own tmux session, shown in a terminal. It gets the tool's normal permissions:
    nothing here turns approval prompts off."""
    binary = shutil.which(tool) if tool in TOOLS else None
    if not binary:
        return {"ok": False, "error": f"{LABELS.get(tool, tool)} is not installed."}
    directory = os.path.abspath(os.path.expanduser(str(directory or HOME)))
    if not os.path.isdir(directory):
        return {"ok": False, "error": "That directory does not exist."}
    if not shutil.which("tmux"):
        return {"ok": False, "error": "tmux is needed to start sessions."}
    prompt = " ".join(str(prompt).split())[:4000]
    command = [binary]
    if prompt:
        command += ["--prompt", prompt] if tool == "opencode" else ["--", prompt]
    stem = re.sub(r"[^a-z0-9]+", "-", os.path.basename(directory).lower()).strip("-") or "home"
    name = f"ii-{tool}-{stem}-{int(time.time()) % 100000}"
    done = run(["tmux", "new-session", "-d", "-s", name, "-c", directory, "--", *command], 10)
    if done.returncode != 0:
        return {"ok": False, "error": "tmux could not start it: " + clip(done.stderr, 160)}
    problem = open_terminal(["tmux", "attach", "-t", name])
    where = "your home directory" if directory == HOME else os.path.basename(directory)
    note = f"Started {LABELS[tool]} in {where}."
    return {"ok": True, "note": note + (" " + problem if problem else ""), "tmux": name}


def spoken_summary(sessions, limit=5):
    """A short plain-English line for the orb to say or to carry in its context."""
    if not sessions:
        return "No coding sessions are running."
    names = {"claude": "Claude", "codex": "Codex", "opencode": "OpenCode"}
    working = [s for s in sessions if s["status"] == "working"]
    waiting = [s for s in sessions if s["status"] == "waiting"]
    head = f"{len(sessions)} coding session{'s' if len(sessions) != 1 else ''}"
    parts = [f"{len(working)} working" if working else "none working"]
    if waiting:
        parts.append(f"{len(waiting)} waiting for you")
    lines = [head + ": " + ", ".join(parts) + "."]
    for s in sessions[:limit]:
        place = "your home folder" if s["cwd"].rstrip("/") == HOME else os.path.basename(s["cwd"].rstrip("/")) or "the root folder"
        lines.append(f"{names.get(s['tool'], s['tool'])} \"{clip(s['name'], 50)}\" in {place} is {s['status']}.")
    return " ".join(lines)


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    verb = argv[1]
    if verb == "list":
        print(json.dumps(list_sessions("--all" in argv)))
    elif verb == "summary":
        print(spoken_summary(list_sessions()))
    elif verb == "detail" and len(argv) >= 4:
        print(json.dumps(detail(argv[2], argv[3])))
    elif verb == "send" and len(argv) >= 5:
        print(json.dumps(send(argv[2], argv[3], " ".join(argv[4:]))))
    elif verb == "focus" and len(argv) >= 4:
        print(json.dumps(focus(argv[2], argv[3])))
    elif verb == "resolve" and len(argv) >= 3:
        print(json.dumps(resolve(argv[2], " ".join(argv[3:]))))
    elif verb == "match" and len(argv) >= 3:
        print(json.dumps(match(" ".join(argv[2:]))))
    elif verb == "start" and len(argv) >= 4:
        print(json.dumps(start(argv[2], argv[3], " ".join(argv[4:]))))
    elif verb == "answer" and len(argv) >= 5:
        print(json.dumps(answer(argv[2], argv[3], argv[4], " ".join(argv[5:]))))
    elif verb == "interrupt" and len(argv) >= 4:
        print(json.dumps(interrupt(argv[2], argv[3])))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
