#!/usr/bin/env python3
"""Git and GitHub backend for the standalone File Manager.

Usage: dusk_git_helper.py <command> '<json arguments>'
Prints one JSON object: {"ok": true, ...} or {"ok": false, "error": "...", "kind": "..."}.

Reading a directory must never run code that the repository chose: the File Manager reads the
status of whatever the user browses into, including a downloaded archive with its own .git.
"""

import concurrent.futures
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

READ_TIMEOUT = 20
NETWORK_TIMEOUT = 180
DIFF_LIMIT = 4000
FILE_LIMIT = 2000
LFS_FILTERS = {"git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs filter-process"}
# The longest each command may take altogether, so a stuck one cannot hold the app's queue
LIMITS = {"dir": 25, "scan": 15, "fetch": 200, "pull": 200, "push": 200, "commit": 200, "switch": 200, "clone": 930, "github": 150}
DEFAULT_LIMIT = 90
REMOTE_TYPES = {"nfs", "nfs4", "cifs", "smb3", "smbfs", "ncpfs", "afs", "ceph", "9p", "glusterfs", "lustre", "davfs"}
RUNNING = set()


class GitError(Exception):
    def __init__(self, message, kind="git"):
        super().__init__(message)
        self.kind = kind


def environment():
    env = dict(os.environ)
    # A GIT_DIR inherited from whatever started the app would redirect every command
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_CEILING_DIRECTORIES",
                 "GIT_CONFIG_COUNT", "GIT_CONFIG_PARAMETERS"):
        env.pop(name, None)
    env.update({"GIT_TERMINAL_PROMPT": "0", "GIT_PAGER": "cat", "PAGER": "cat", "LC_ALL": "C.UTF-8",
                "GIT_EDITOR": "true", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"})
    # There is no terminal to answer a passphrase prompt on. An askpass the user has set up
    # can still ask; without one, fail with a message instead of hanging
    if not env.get("SSH_ASKPASS"):
        env["SSH_ASKPASS_REQUIRE"] = "never"
    return env


def kill_group(pid):
    try:
        os.killpg(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def mounts():
    """Mount points and their types. Reading the table never touches the mounted filesystem."""
    table = {}
    try:
        with open("/proc/self/mountinfo", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                before, _, after = line.partition(" - ")
                fields, kind = before.split(), after.split()
                if len(fields) > 4 and kind:
                    point = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), fields[4])
                    table[point] = kind[0]
    except OSError:
        pass
    return table


def is_remote(path, table):
    """On a network, phone or other userspace mount, where every look is a round trip and a lost
    connection can hang it. (A local NTFS drive is "fuseblk", which does not count.)"""
    p = os.path.abspath(path)
    while p not in table and p != os.path.dirname(p):
        p = os.path.dirname(p)
    kind = table.get(p, "")
    return kind in REMOTE_TYPES or kind.startswith("fuse.")


def run(argv, cwd=None, timeout=READ_TIMEOUT, stdin=None, env=None):
    try:
        proc = subprocess.Popen(argv, cwd=cwd, env={**environment(), **(env or {})}, start_new_session=True,
                                stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except FileNotFoundError:
        raise GitError(f"{argv[0]} is not installed", "missing")
    RUNNING.add(proc.pid)
    try:
        out, err = proc.communicate(stdin.encode() if stdin is not None else None, timeout=timeout)
    except subprocess.TimeoutExpired:
        kill_group(proc.pid)
        proc.communicate()
        raise GitError("Timed out", "timeout")
    finally:
        RUNNING.discard(proc.pid)
    return proc.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace")


# Settings every command gets. Repository config cannot override values given with -c.
BASE = ["git", "--no-optional-locks",
        "-c", "core.fsmonitor=false", "-c", "core.quotePath=false", "-c", "log.showSignature=false",
        "-c", "protocol.ext.allow=never", "-c", "color.ui=false"]


def literal(*paths):
    """File names as pathspecs that match only themselves. (--literal-pathspecs would do it for
    the whole command, but stash then leaves new files behind.)"""
    return [f":(literal){p}" for p in paths]


def safe_environment(repo):
    """The environment for a command that only looks. It switches off the content filters that
    the repository itself defines (status and diff run them), and a partial clone's fetch of a
    missing object, whose transport command is repository config too."""
    code, out, err = run(BASE + ["-C", repo, "config", "--show-scope", "--includes", "-z",
                                 "--get-regexp", r"^filter\..*\.(clean|smudge|process)$"])
    if code not in (0, 1):  # 1: no such setting
        raise GitError(message_of(err, out))
    settings = [("core.hooksPath", "/dev/null")]
    parts = out.split("\0")
    for scope, entry in zip(parts[0::2], parts[1::2]):
        if scope not in ("local", "worktree"):
            continue
        key, _, value = entry.partition("\n")
        if value in LFS_FILTERS:
            continue
        settings += [(key, ""), (key.rsplit(".", 1)[0] + ".required", "false")]
    # Passed as separate key and value variables: with -c, a filter called "a=b" would split wrong
    env = {"GIT_NO_LAZY_FETCH": "1", "GIT_CONFIG_COUNT": str(len(settings))}
    for i, (key, value) in enumerate(settings):
        env[f"GIT_CONFIG_KEY_{i}"] = key
        env[f"GIT_CONFIG_VALUE_{i}"] = value
    return env


def read(repo, *args):
    """Run a command that only looks: nothing the repository configures may run."""
    return run(BASE + ["-C", repo, *args], env=safe_environment(repo))


def git(repo, *args):
    code, out, err = read(repo, *args)
    if code != 0:
        raise GitError(message_of(err, out))
    return out


def act(repo, *args, timeout=READ_TIMEOUT, stdin=None):
    """An action the user chose: their hooks and filters run, as they would in a terminal."""
    code, out, err = run(BASE + ["-C", repo, *args], timeout=timeout, stdin=stdin)
    if code != 0:
        raise GitError(message_of(err, out))
    return (out.strip() + "\n" + err.strip()).strip()


def message_of(err, out=""):
    lines = [l.strip() for l in (err.strip() or out.strip()).splitlines() if l.strip() and not l.startswith("hint:")]
    text = "\n".join(lines[:6])
    for prefix in ("fatal: ", "error: "):
        if text.startswith(prefix):
            text = text[len(prefix):]
    return text or "Git failed"


def has_git_dir(path):
    """Walk up looking for .git without starting git: most directories are not in a repository."""
    p = Path(path)
    for candidate in (p, *p.parents):
        if (candidate / ".git").exists():
            return True
    return False


def repo_root(path):
    if not os.path.isdir(path) or not has_git_dir(path):
        return None
    code, out, err = run(BASE + ["-C", path, "rev-parse", "--show-toplevel"])
    if code != 0:
        if "dubious ownership" in err:
            raise GitError("This repository belongs to another user, so Git will not read it", "unsafe")
        return None
    return out.rstrip("\n") or None


def require_repo(args):
    repo = args.get("repo") or ""
    root = repo_root(repo)
    if root is None:
        raise GitError("Not a Git repository", "norepo")
    return root


def parse_status(text):
    """Parse `status --porcelain=v2 --branch -z`."""
    info = {"branch": "", "head": "", "upstream": "", "ahead": 0, "behind": 0, "detached": False, "unborn": False}
    files = []
    fields = text.split("\0")
    i = 0
    while i < len(fields):
        line = fields[i]
        i += 1
        if not line:
            continue
        if line.startswith("# "):
            key, _, value = line[2:].partition(" ")
            if key == "branch.oid":
                info["unborn"] = value == "(initial)"
                info["head"] = "" if info["unborn"] else value
            elif key == "branch.head":
                info["detached"] = value == "(detached)"
                info["branch"] = "" if info["detached"] else value
            elif key == "branch.upstream":
                info["upstream"] = value
            elif key == "branch.ab":
                a, _, b = value.partition(" ")
                info["ahead"], info["behind"] = int(a), -int(b)
        elif line[0] == "1":
            parts = line.split(" ", 8)
            files.append({"path": parts[8], "x": parts[1][0], "y": parts[1][1], "orig": ""})
        elif line[0] == "2":
            parts = line.split(" ", 9)
            orig = fields[i] if i < len(fields) else ""
            i += 1
            files.append({"path": parts[9], "x": parts[1][0], "y": parts[1][1], "orig": orig})
        elif line[0] == "u":
            parts = line.split(" ", 10)
            files.append({"path": parts[10], "x": parts[1][0], "y": parts[1][1], "orig": "", "conflict": True})
        elif line[0] == "?":
            files.append({"path": line[2:], "x": "?", "y": "?", "orig": ""})
    return info, files


def code_of(entry):
    if entry.get("conflict"):
        return "conflict"
    if entry["x"] == "?":
        return "untracked"
    if entry["y"] != ".":
        return "modified" if entry["y"] != "D" else "deleted"
    return "staged"


# The strongest state wins when a directory holds several
RANK = {"untracked": 1, "staged": 2, "deleted": 3, "modified": 3, "conflict": 4}


def git_dir(root):
    return git(root, "rev-parse", "--absolute-git-dir").strip()


def operation(root):
    d = Path(git_dir(root))
    for name, label in (("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"),
                        ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect")):
        if (d / name).exists():
            return label
    return ""


def read_status(root, pathspec=None, untracked="normal"):
    args = ["status", "--porcelain=v2", "--branch", "-z", f"--untracked-files={untracked}",
            "--ignore-submodules=dirty", "--renames"]
    if pathspec:
        args += ["--", *literal(pathspec)]
    return parse_status(git(root, *args))


def looks_like_repo(path):
    """A work tree of its own: not just any directory that happens to be called .git."""
    marker = os.path.join(path, ".git")
    return os.path.isfile(marker) or os.path.isfile(os.path.join(marker, "HEAD"))


def child_repos(path, table):
    """Names of the directories here that are repositories themselves."""
    found = []
    try:
        with os.scandir(path) as it:
            for i, entry in enumerate(it):
                if i >= 3000:
                    break
                try:
                    if not is_remote(entry.path, table) and entry.is_dir() and looks_like_repo(entry.path):
                        found.append(entry.name)
                except OSError:
                    pass
    except OSError:
        pass
    return found


def cmd_dir(args):
    """What a directory view shows: the branch, the state of each entry in this directory, and
    which of its directories are repositories."""
    table = mounts()
    # Checked before and after resolving links, as resolving already looks at the filesystem
    if is_remote(args["path"], table):
        return {"root": "", "repos": []}
    path = os.path.realpath(args["path"])
    if is_remote(path, table):
        return {"root": "", "repos": []}
    repos = child_repos(path, table)
    root = repo_root(path)
    if root is None:
        return {"root": "", "repos": repos}
    inside = os.path.relpath(path, root)
    if inside == ".git" or inside.startswith(".git" + os.sep):
        return {"root": "", "repos": []}
    info, files = read_status(root, None if inside == "." else inside)
    prefix = "" if inside == "." else inside + "/"
    entries = {}
    for f in files:
        rel = f["path"]
        if not rel.startswith(prefix):
            # An untracked parent is reported instead of what is inside it
            if f["x"] == "?" and prefix.startswith(rel):
                entries["*"] = "untracked"
            continue
        name = rel[len(prefix):].split("/", 1)[0]
        if not name:
            entries["*"] = "untracked"
            continue
        state = code_of(f)
        if RANK[state] > RANK.get(entries.get(name), 0):
            entries[name] = state
    return {"root": root, "name": os.path.basename(root), "prefix": prefix, "repos": repos,
            "entries": entries, "changes": len(files), **info}


def remote_url(root, name="origin"):
    code, out, _ = run(BASE + ["-C", root, "config", "--get", f"remote.{name}.url"])
    return out.strip() if code == 0 else ""


def github_slug(url):
    m = re.match(r"^(?:https://(?:[^@/]+@)?github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", url)
    return f"{m.group(1)}/{m.group(2)}" if m else ""


def last_commit(root):
    code, out, _ = run(BASE + ["-C", root, "log", "-1", "--format=%h%x00%s%x00%an%x00%at"])
    if code != 0 or not out.strip():
        return None
    h, subject, author, at = out.rstrip("\n").split("\0")
    return {"short": h, "subject": subject, "author": author, "time": int(at)}


def summary(path):
    base = {"path": path, "name": os.path.basename(path.rstrip("/")) or path}
    try:
        root = repo_root(path)
        if root is None:
            return {**base, "missing": True}
        info, files = read_status(root)
        url = remote_url(root)
        return {**base, "missing": False, **info,
                "changes": len(files),
                "staged": sum(1 for f in files if f["x"] not in ".?" and not f.get("conflict")),
                "conflicts": sum(1 for f in files if f.get("conflict")),
                "remote": url, "github": github_slug(url), "last": last_commit(root)}
    except GitError as e:
        return {**base, "missing": True, "error": str(e)}


def cmd_overview(args):
    paths = [p for p in args.get("repos", []) if isinstance(p, str) and p]
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        return {"repos": list(pool.map(summary, paths))}


SKIP_DIRS = {"node_modules", "target", "build", "dist", "vendor", "__pycache__"}


def cmd_scan(args):
    """Repositories below the given directories, a few levels deep."""
    depth = max(1, min(int(args.get("depth", 3)), 5))
    found = []
    seen = set()
    deadline = time.monotonic() + 8
    table = mounts()

    def walk(path, level):
        if len(found) >= 300 or time.monotonic() > deadline:
            return
        try:
            # A .git file marks a submodule or extra worktree, which the list leaves out
            if os.path.isdir(os.path.join(path, ".git")) and looks_like_repo(path):
                real = os.path.realpath(path)
                if real not in seen:
                    seen.add(real)
                    try:
                        touched = os.stat(os.path.join(path, ".git")).st_mtime
                    except OSError:
                        touched = 0
                    found.append({"path": path, "name": os.path.basename(path), "time": int(touched)})
                # A repository's insides are not searched, except a starting point such as a
                # home directory that is one itself
                if level > 0:
                    return
            if level >= depth:
                return
            with os.scandir(path) as it:
                # Other mounts are skipped without being looked at
                children = [e.path for e in it if not e.name.startswith(".") and e.name not in SKIP_DIRS
                            and e.path not in table and e.is_dir(follow_symlinks=False)]
        except OSError:
            return
        for child in sorted(children):
            walk(child, level + 1)

    for start in args.get("roots", []):
        start = os.path.expanduser(start)
        if os.path.isdir(start):
            walk(start.rstrip("/") or "/", 0)
    found.sort(key=lambda r: -r["time"])
    return {"repos": found}


def numstat(root, staged):
    args = ["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--no-renames"]
    if staged:
        args.append("--cached")
    result = {}
    for record in git(root, *args).split("\0"):
        parts = record.split("\t", 2)
        if len(parts) == 3:
            added, removed, path = parts
            result[path] = (-1, -1) if added == "-" else (int(added), int(removed))
    return result


def cmd_repo(args):
    """Everything the repository page shows besides history and branches."""
    root = require_repo(args)
    info, files = read_status(root, untracked="all")
    staged_n, unstaged_n = numstat(root, True), numstat(root, False)
    staged, unstaged, conflicts = [], [], []
    for f in files:
        path = f["path"]
        if f.get("conflict"):
            conflicts.append({"path": path, "status": "U"})
            continue
        if f["x"] == "?":
            unstaged.append({"path": path, "status": "?", "added": -1, "removed": -1})
            continue
        if f["x"] != ".":
            a, r = staged_n.get(path, (-1, -1))
            staged.append({"path": path, "status": f["x"], "orig": f["orig"], "added": a, "removed": r})
        if f["y"] != ".":
            a, r = unstaged_n.get(path, (-1, -1))
            unstaged.append({"path": path, "status": f["y"], "added": a, "removed": r})
    url = remote_url(root)
    code, remotes, _ = run(BASE + ["-C", root, "remote"])
    code, stashes, _ = run(BASE + ["-C", root, "stash", "list", "--format=%gd%x00%s"])
    who = {}
    for key in ("user.name", "user.email"):
        c, out, _ = run(BASE + ["-C", root, "config", "--get", key])
        who[key.split(".")[1]] = out.strip() if c == 0 else ""
    return {"root": root, "name": os.path.basename(root), **info, "operation": operation(root),
            "staged": staged[:FILE_LIMIT], "unstaged": unstaged[:FILE_LIMIT], "conflicts": conflicts,
            "truncated": len(staged) > FILE_LIMIT or len(unstaged) > FILE_LIMIT,
            "remote": url, "remotes": remotes.split(), "github": github_slug(url),
            "stashes": [dict(zip(("ref", "subject"), l.split("\0", 1))) for l in stashes.splitlines() if "\0" in l],
            "identity": who, "last": last_commit(root)}


def cmd_log(args):
    root = require_repo(args)
    limit = max(1, min(int(args.get("limit", 60)), 200))
    skip = max(0, int(args.get("skip", 0)))
    fmt = "%H%x00%h%x00%s%x00%an%x00%at%x00%D%x00%P"
    argv = ["log", f"--max-count={limit + 1}", f"--skip={skip}", f"--format={fmt}%x1e", "--no-show-signature"]
    if args.get("path"):
        argv += ["--follow", "--", *literal(args["path"])]
    code, out, err = read(root, *argv)
    if code != 0:
        if "does not have any commits" in err or "bad default revision" in err:
            return {"commits": [], "more": False}
        raise GitError(message_of(err))
    code, ahead, _ = run(BASE + ["-C", root, "rev-list", "--max-count=500", "@{upstream}..HEAD"])
    unpushed = set(ahead.split()) if code == 0 else set()
    commits = []
    for record in out.split("\x1e"):
        record = record.lstrip("\n")
        if not record:
            continue
        full, short, subject, author, at, refs, parents = record.split("\0")
        commits.append({"hash": full, "short": short, "subject": subject, "author": author, "time": int(at),
                        "refs": [r.strip() for r in refs.split(",") if r.strip()],
                        "merge": len(parents.split()) > 1, "unpushed": full in unpushed})
    return {"commits": commits[:limit], "more": len(commits) > limit}


def cut(text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return {"lines": [l[:600] for l in lines[:DIFF_LIMIT]], "truncated": len(lines) > DIFF_LIMIT}


DIFF_FLAGS = ["--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--no-color"]


def cmd_diff(args):
    root = require_repo(args)
    path = args["path"]
    if args.get("untracked"):
        full = os.path.join(root, path)
        if os.path.islink(full):
            return {"lines": ["+" + os.readlink(full)], "truncated": False}
        if not os.path.isfile(full):
            return {"lines": [], "truncated": False}
        with open(full, "rb") as handle:
            data = handle.read(400_000)
        if b"\0" in data[:8000]:
            return {"lines": [], "truncated": False, "binary": True}
        out = cut(data.decode("utf-8", "replace"))
        out["lines"] = ["+" + l for l in out["lines"]]
        out["truncated"] = out["truncated"] or os.path.getsize(full) > len(data)
        return out
    argv = ["diff", *DIFF_FLAGS]
    if args.get("staged"):
        argv.append("--cached")
    return cut(git(root, *argv, "--", *literal(path)))


def check_hash(value):
    if not re.fullmatch(r"[0-9a-fA-F]{4,64}", value or ""):
        raise GitError("Not a commit")
    return value


def cmd_show(args):
    root = require_repo(args)
    commit = check_hash(args.get("commit"))
    head = git(root, "show", "-s", "--no-show-signature", "--format=%H%x00%an%x00%ae%x00%at%x00%B", commit)
    full, author, email, at, body = head.rstrip("\n").split("\0", 4)
    patch = git(root, "show", *DIFF_FLAGS, "--format=", "--stat", "--patch", "--first-parent", "-m", commit)
    return {"hash": full, "author": author, "email": email, "time": int(at), "body": body.strip(), **cut(patch.lstrip("\n"))}


def cmd_branches(args):
    root = require_repo(args)
    fmt = "%(refname)%00%(refname:short)%00%(upstream:short)%00%(upstream:track)%00%(committerdate:unix)%00%(HEAD)%00%(symref)%00%(subject)"
    out = git(root, "for-each-ref", "--sort=-committerdate", f"--format={fmt}", "refs/heads", "refs/remotes")
    local, remote = [], []
    for line in out.splitlines():
        parts = line.split("\0")
        if len(parts) != 8:
            continue
        ref, short, upstream, track, at, head, symref, subject = parts
        if symref:
            continue
        ahead = re.search(r"ahead (\d+)", track)
        behind = re.search(r"behind (\d+)", track)
        entry = {"name": short, "upstream": upstream, "gone": "gone" in track, "time": int(at or 0), "current": head == "*",
                 "ahead": int(ahead.group(1)) if ahead else 0, "behind": int(behind.group(1)) if behind else 0, "subject": subject}
        (local if ref.startswith("refs/heads/") else remote).append(entry)
    names = {b["name"] for b in local}
    remote = [b for b in remote if b["name"].split("/", 1)[-1] not in names]
    return {"local": local, "remote": remote[:100]}


# ── actions ─────────────────────────────────────────────────────────────

def paths_of(args):
    paths = [p for p in args.get("paths", []) if isinstance(p, str) and p]
    if not paths:
        raise GitError("Nothing selected")
    return paths


def unborn(root):
    code, _, _ = run(BASE + ["-C", root, "rev-parse", "--verify", "-q", "HEAD"])
    return code != 0


def cmd_stage(args):
    root = require_repo(args)
    if args.get("all"):
        act(root, "add", "-A")
    else:
        act(root, "add", "-A", "--", *literal(*paths_of(args)))
    return {}


def cmd_unstage(args):
    root = require_repo(args)
    paths = ["."] if args.get("all") else literal(*paths_of(args))
    if unborn(root):
        act(root, "rm", "--cached", "-r", "-q", "--force", "--", *paths)
    else:
        act(root, "restore", "--staged", "--", *paths)
    return {}


def cmd_discard(args):
    """Drop unstaged edits. Files Git does not know go to the trash, so they can be brought back."""
    root = require_repo(args)
    info, files = read_status(root, untracked="all")
    chosen = paths_of(args)

    def under(path):
        return any(path == c or path.startswith(c.rstrip("/") + "/") for c in chosen)

    conflicts = [f for f in files if f.get("conflict") and under(f["path"])]
    if conflicts:
        raise GitError("Resolve the conflicts first")
    tracked = [f["path"] for f in files if f["x"] != "?" and f["y"] != "." and under(f["path"])]
    untracked = [f["path"] for f in files if f["x"] == "?" and under(f["path"])]
    if untracked:
        if not shutil.which("gio"):
            raise GitError("gio is needed to move new files to the trash", "missing")
        code, _, err = run(["gio", "trash", "--", *[os.path.join(root, p) for p in untracked]])
        if code != 0:
            raise GitError(message_of(err))
    if tracked:
        act(root, "restore", "--worktree", "--", *literal(*tracked))
    return {"restored": len(tracked), "trashed": len(untracked)}


def cmd_commit(args):
    root = require_repo(args)
    message = (args.get("message") or "").strip()
    if not message:
        raise GitError("Write a commit message first")
    argv = ["commit", "-F", "-"]
    if args.get("amend"):
        argv.append("--amend")
    act(root, *argv, timeout=NETWORK_TIMEOUT, stdin=message + "\n")
    return {"last": last_commit(root)}


def cmd_fetch(args):
    root = require_repo(args)
    return {"output": act(root, "fetch", "--all", "--prune", timeout=NETWORK_TIMEOUT)}


def cmd_pull(args):
    root = require_repo(args)
    return {"output": act(root, "pull", "--ff-only", timeout=NETWORK_TIMEOUT)}


def cmd_push(args):
    root = require_repo(args)
    info, _ = read_status(root, untracked="no")
    if info["detached"]:
        raise GitError("No branch is checked out")
    if info["upstream"]:
        return {"output": act(root, "push", timeout=NETWORK_TIMEOUT)}
    code, remotes, _ = run(BASE + ["-C", root, "remote"])
    names = remotes.split()
    if not names:
        raise GitError("This repository has no remote to push to", "noremote")
    remote = "origin" if "origin" in names else names[0]
    return {"output": act(root, "push", "--set-upstream", remote, info["branch"], timeout=NETWORK_TIMEOUT)}


def check_branch(root, name):
    name = (name or "").strip()
    if not name or name.startswith("-"):
        raise GitError("Not a valid branch name")
    code, _, _ = run(BASE + ["-C", root, "check-ref-format", "--branch", name])
    if code != 0:
        raise GitError("Not a valid branch name")
    return name


def cmd_switch(args):
    root = require_repo(args)
    name = check_branch(root, args.get("branch"))
    if args.get("remote"):
        act(root, "switch", "--track", name, timeout=NETWORK_TIMEOUT)
    else:
        act(root, "switch", "--no-guess", name, timeout=NETWORK_TIMEOUT)
    return {}


def cmd_branch_new(args):
    root = require_repo(args)
    act(root, "switch", "--create", check_branch(root, args.get("branch")))
    return {}


def cmd_branch_delete(args):
    """Only merged branches: git refuses the rest, and there is no force here."""
    root = require_repo(args)
    act(root, "branch", "--delete", check_branch(root, args.get("branch")))
    return {}


def cmd_stash(args):
    root = require_repo(args)
    return {"output": act(root, "stash", "push", "--include-untracked")}


def cmd_stash_pop(args):
    root = require_repo(args)
    return {"output": act(root, "stash", "pop")}


def cmd_init(args):
    path = args.get("path") or ""
    if not os.path.isdir(path):
        raise GitError("Not a directory")
    if os.path.exists(os.path.join(path, ".git")):
        raise GitError("Already a Git repository")
    act(path, "init")
    return {"root": os.path.realpath(path)}


def cmd_clone(args):
    url = (args.get("url") or "").strip()
    into = args.get("into") or ""
    if not url or url.startswith("-") or "::" in url.split("/", 1)[0]:
        raise GitError("Not a repository address")
    if not os.path.isdir(into):
        raise GitError("Not a directory")
    name = re.sub(r"\.git$", "", url.rstrip("/").split("/")[-1].split(":")[-1])
    if not name or name in (".", ".."):
        raise GitError("Not a repository address")
    target = os.path.join(into, name)
    if os.path.exists(target):
        raise GitError(f"“{name}” already exists here")
    act(into, "clone", "--", url, target, timeout=900)
    return {"root": target}


# ── GitHub, through gh so the token never leaves it ─────────────────────

def cache_file(slug):
    base = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    return base / "ii-filemanager" / "github" / (slug.replace("/", "__") + ".json")


def gh(*argv):
    code, out, err = run(["gh", *argv], cwd="/", timeout=40)
    if code != 0:
        low = err.lower()
        kind = "auth" if "auth login" in low or "http 401" in low else "network"
        raise GitError(message_of(err), kind)
    return json.loads(out or "null")


def check_state(rollup):
    states = []
    for item in rollup or []:
        state = (item.get("conclusion") or item.get("state") or item.get("status") or "").upper()
        states.append(state)
    if not states:
        return ""
    if any(s in ("FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE") for s in states):
        return "failing"
    if any(s in ("PENDING", "IN_PROGRESS", "QUEUED", "EXPECTED", "WAITING", "REQUESTED") for s in states):
        return "running"
    return "passing"


def cmd_github(args):
    root = require_repo(args)
    slug = github_slug(remote_url(root))
    if not slug:
        raise GitError("The origin remote is not on GitHub", "nogithub")
    cache = cache_file(slug)
    if not args.get("refresh"):
        try:
            if time.time() - cache.stat().st_mtime < 300:
                return json.loads(cache.read_text())
        except (OSError, ValueError):
            pass
    data = {"slug": slug, "fetched": int(time.time()), "errors": []}
    info = gh("repo", "view", slug, "--json", "description,visibility,stargazerCount,forkCount,url,defaultBranchRef")
    data.update({"description": info.get("description") or "", "visibility": (info.get("visibility") or "").lower(),
                 "stars": info.get("stargazerCount", 0), "forks": info.get("forkCount", 0), "url": info.get("url", ""),
                 "defaultBranch": (info.get("defaultBranchRef") or {}).get("name", "")})
    try:
        pulls = gh("pr", "list", "-R", slug, "--limit", "30", "--json",
                   "number,title,isDraft,author,headRefName,updatedAt,url,statusCheckRollup")
        data["pulls"] = [{"number": p["number"], "title": p["title"], "draft": p.get("isDraft", False),
                          "author": (p.get("author") or {}).get("login", ""), "branch": p.get("headRefName", ""),
                          "updated": p.get("updatedAt", ""), "url": p.get("url", ""),
                          "checks": check_state(p.get("statusCheckRollup"))} for p in pulls or []]
    except GitError as e:
        data["pulls"] = []
        data["errors"].append(str(e))
    try:
        runs = gh("run", "list", "-R", slug, "--limit", "15", "--json",
                  "displayTitle,workflowName,headBranch,status,conclusion,updatedAt,url")
        data["runs"] = [{"title": r.get("displayTitle", ""), "workflow": r.get("workflowName", ""),
                         "branch": r.get("headBranch", ""), "updated": r.get("updatedAt", ""), "url": r.get("url", ""),
                         "state": check_state([{"conclusion": r.get("conclusion"), "status": r.get("status")}])} for r in runs or []]
    except GitError as e:
        data["runs"] = []
        data["errors"].append(str(e))
    result = dict(data)
    if not data["errors"]:
        try:
            cache.parent.mkdir(parents=True, exist_ok=True)
            tmp = cache.with_suffix(".tmp")
            tmp.write_text(json.dumps(result))
            os.replace(tmp, cache)
        except OSError:
            pass
    return result


COMMANDS = {name[4:].replace("_", "-"): fn for name, fn in globals().items() if name.startswith("cmd_")}


def expire(_signum, _frame):
    for pid in list(RUNNING):
        kill_group(pid)
    print(json.dumps({"ok": False, "error": "Timed out", "kind": "timeout"}), flush=True)
    os._exit(0)  # worker threads may still be stuck


def main(argv):
    try:
        if len(argv) < 2 or argv[1] not in COMMANDS:
            raise GitError("Unknown command", "usage")
        signal.signal(signal.SIGALRM, expire)
        signal.setitimer(signal.ITIMER_REAL, float(os.environ.get("II_GIT_HELPER_LIMIT") or LIMITS.get(argv[1], DEFAULT_LIMIT)))
        args = json.loads(argv[2]) if len(argv) > 2 else {}
        result = {"ok": True, **COMMANDS[argv[1]](args)}
    except GitError as e:
        result = {"ok": False, "error": str(e), "kind": e.kind}
    except Exception as e:  # the app needs an answer, whatever happened
        result = {"ok": False, "error": f"{type(e).__name__}: {e}", "kind": "internal"}
    json.dump(result, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
