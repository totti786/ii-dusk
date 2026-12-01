#!/usr/bin/env python3
"""The File Manager's Git helper, against throwaway repositories with local remotes."""

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "scripts" / "filemanager" / "dusk_git_helper.py"


class GitHelperCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="fm-git-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        home = self.tmp / "home"
        home.mkdir()
        (home / ".gitconfig").write_text("[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(home), "PATH": f"{self.bin}:/usr/bin:/bin",
                    "XDG_CACHE_HOME": str(self.tmp / "cache"), "XDG_DATA_HOME": str(self.tmp / "data"),
                    "GIT_CONFIG_NOSYSTEM": "1"}
        self.remote = self.tmp / "remote.git"
        self.git(self.tmp, "init", "--bare", str(self.remote))
        self.repo = self.tmp / "work"
        self.git(self.tmp, "clone", str(self.remote), str(self.repo))
        self.write("a.txt", "one\ntwo\n")
        self.write("sub/b.txt", "b\n")
        for name in ("c.txt", "d.txt", "e.txt"):
            self.write(name, "0\n")
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-m", "first")
        self.git(self.repo, "push", "-u", "origin", "main")

    def git(self, cwd, *args):
        return subprocess.run(["git", *args], cwd=cwd, env=self.env, check=True, capture_output=True, text=True).stdout

    def write(self, name, text, repo=None):
        path = (repo or self.repo) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def call(self, command, ok=True, **args):
        out = subprocess.run([sys.executable, "-I", str(HELPER), command, json.dumps(args)], env=self.env,
                             capture_output=True, text=True, timeout=120)
        self.assertEqual(out.returncode, 0, out.stderr)
        data = json.loads(out.stdout)
        self.assertEqual(data["ok"], ok, data)
        return data

    def repo_state(self):
        return self.call("repo", repo=str(self.repo))

    # ── reading ──────────────────────────────────────────────────────────

    def test_directory_states(self):
        self.write("a.txt", "one\nchanged\n")
        self.write("new.txt", "n\n")
        self.write("sub/b.txt", "b2\n")
        self.write("fresh/c.txt", "c\n")
        top = self.call("dir", path=str(self.repo))
        self.assertEqual(top["branch"], "main")
        self.assertEqual(top["entries"], {"a.txt": "modified", "new.txt": "untracked", "sub": "modified", "fresh": "untracked"})
        self.assertEqual(self.call("dir", path=str(self.repo / "sub"))["entries"], {"b.txt": "modified"})
        self.assertEqual(self.call("dir", path=str(self.repo / "fresh"))["entries"], {"*": "untracked"})
        self.assertEqual(self.call("dir", path=str(self.repo / ".git"))["root"], "")
        self.assertEqual(self.call("dir", path=str(self.tmp / "home"))["root"], "")

    def test_odd_names(self):
        for name in ("with space.txt", "عربي.txt", "-dash", "*star", ":colon"):
            self.write(name, "x\n")
        state = self.repo_state()
        self.assertEqual(sorted(f["path"] for f in state["unstaged"]), sorted(["with space.txt", "عربي.txt", "-dash", "*star", ":colon"]))
        self.call("stage", repo=str(self.repo), paths=["*star"])
        self.assertEqual([f["path"] for f in self.repo_state()["staged"]], ["*star"])

    def test_overview_and_missing(self):
        self.write("a.txt", "changed\n")
        data = self.call("overview", repos=[str(self.repo), str(self.tmp / "gone")])
        first, second = data["repos"]
        self.assertEqual((first["branch"], first["changes"], first["ahead"], first["last"]["subject"]), ("main", 1, 0, "first"))
        self.assertTrue(second["missing"])

    def test_scan(self):
        found = self.call("scan", roots=[str(self.tmp)], depth=2)["repos"]
        self.assertEqual([r["name"] for r in found], ["work"])

    def test_scan_ignores_a_hollow_git_directory_and_searches_a_root_repository(self):
        (self.tmp / "home" / ".git").mkdir()
        (self.tmp / "home" / "code").mkdir()
        self.git(self.tmp, "init", str(self.tmp / "home" / "code" / "inner"))
        found = self.call("scan", roots=[str(self.tmp / "home")], depth=3)["repos"]
        self.assertEqual([r["name"] for r in found], ["inner"])
        self.assertEqual(self.call("dir", path=str(self.tmp))["repos"], ["work"])
        self.git(self.tmp, "init", str(self.tmp / "home"))
        found = self.call("scan", roots=[str(self.tmp / "home")], depth=3)["repos"]
        self.assertEqual(sorted(r["name"] for r in found), ["home", "inner"])

    def test_unborn(self):
        fresh = self.tmp / "fresh"
        fresh.mkdir()
        self.call("init", path=str(fresh))
        self.write("x", "x\n", fresh)
        self.call("stage", repo=str(fresh), all=True)
        state = self.call("repo", repo=str(fresh))
        self.assertTrue(state["unborn"])
        self.assertEqual(self.call("log", repo=str(fresh))["commits"], [])
        self.call("unstage", repo=str(fresh), paths=["x"])
        self.assertEqual(self.call("repo", repo=str(fresh))["unstaged"][0]["status"], "?")
        self.assertTrue((fresh / "x").exists())

    # ── actions ──────────────────────────────────────────────────────────

    def test_stage_diff_commit_log_show(self):
        self.write("a.txt", "one\nthree\n")
        self.write("new.txt", "hello\n")
        diff = self.call("diff", repo=str(self.repo), path="a.txt")["lines"]
        self.assertIn("-two", diff)
        self.assertIn("+three", diff)
        self.assertEqual(self.call("diff", repo=str(self.repo), path="new.txt", untracked=True)["lines"], ["+hello"])
        self.call("stage", repo=str(self.repo), paths=["a.txt"])
        state = self.repo_state()
        self.assertEqual((state["staged"][0]["added"], state["staged"][0]["removed"]), (1, 1))
        self.assertIn("+three", self.call("diff", repo=str(self.repo), path="a.txt", staged=True)["lines"])
        self.call("commit", ok=False, repo=str(self.repo), message="  ")
        self.call("commit", repo=str(self.repo), message="second\n\nbody -m text")
        log = self.call("log", repo=str(self.repo))["commits"]
        self.assertEqual([c["subject"] for c in log], ["second", "first"])
        self.assertEqual([c["unpushed"] for c in log], [True, False])
        shown = self.call("show", repo=str(self.repo), commit=log[0]["short"])
        self.assertEqual(shown["body"], "second\n\nbody -m text")
        self.assertIn("+three", shown["lines"])
        self.call("show", ok=False, repo=str(self.repo), commit="--output=/tmp/x")
        history = self.call("log", repo=str(self.repo), path="sub/b.txt")["commits"]
        self.assertEqual([c["subject"] for c in history], ["first"])

    def test_discard_keeps_staged_and_trashes_new(self):
        self.write("a.txt", "staged\n")
        self.call("stage", repo=str(self.repo), paths=["a.txt"])
        self.write("a.txt", "later\n")
        self.write("new.txt", "keep me\n")
        self.call("discard", repo=str(self.repo), paths=["a.txt", "new.txt"])
        self.assertEqual((self.repo / "a.txt").read_text(), "staged\n")
        self.assertFalse((self.repo / "new.txt").exists())
        trashed = list(self.tmp.rglob("Trash/files/new.txt"))
        self.assertEqual([p.read_text() for p in trashed], ["keep me\n"])

    def test_discard_only_what_was_chosen(self):
        self.write("a.txt", "x\n")
        self.write("sub/b.txt", "y\n")
        self.call("discard", repo=str(self.repo), paths=["sub"])
        self.assertEqual((self.repo / "a.txt").read_text(), "x\n")
        self.assertEqual((self.repo / "sub/b.txt").read_text(), "b\n")

    def test_push_pull_fetch(self):
        other = self.tmp / "other"
        self.git(self.tmp, "clone", str(self.remote), str(other))
        self.write("c.txt", "c\n", other)
        self.git(other, "add", "-A")
        self.git(other, "commit", "-m", "theirs")
        self.git(other, "push")
        self.call("fetch", repo=str(self.repo))
        self.assertEqual(self.repo_state()["behind"], 1)
        self.call("pull", repo=str(self.repo))
        self.assertTrue((self.repo / "c.txt").exists())
        self.write("d.txt", "d\n")
        self.call("stage", repo=str(self.repo), all=True)
        self.call("commit", repo=str(self.repo), message="mine")
        self.assertEqual(self.repo_state()["ahead"], 1)
        self.call("push", repo=str(self.repo))
        self.assertEqual(self.repo_state()["ahead"], 0)
        self.assertIn("mine", self.git(self.remote, "log", "-1", "--format=%s", "main"))

    def test_diverged_pull_is_refused(self):
        other = self.tmp / "other"
        self.git(self.tmp, "clone", str(self.remote), str(other))
        self.write("c.txt", "c\n", other)
        self.git(other, "add", "-A")
        self.git(other, "commit", "-m", "theirs")
        self.git(other, "push")
        self.write("d.txt", "d\n")
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-m", "mine")
        head = self.git(self.repo, "rev-parse", "HEAD")
        self.call("pull", ok=False, repo=str(self.repo))
        self.call("push", ok=False, repo=str(self.repo))
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), head)

    def test_branches(self):
        self.call("branch-new", repo=str(self.repo), branch="feature/x")
        self.write("f.txt", "f\n")
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-m", "feature")
        self.call("push", repo=str(self.repo))
        self.assertEqual(self.repo_state()["upstream"], "origin/feature/x")
        self.call("switch", repo=str(self.repo), branch="main")
        names = {b["name"]: b for b in self.call("branches", repo=str(self.repo))["local"]}
        self.assertTrue(names["main"]["current"])
        self.call("branch-new", repo=str(self.repo), branch="unmerged")
        self.write("u.txt", "u\n")
        self.git(self.repo, "add", "-A")
        self.git(self.repo, "commit", "-m", "unmerged")
        self.call("switch", repo=str(self.repo), branch="main")
        self.call("branch-delete", ok=False, repo=str(self.repo), branch="unmerged")
        for bad in ("-D", "a b", "", "--orphan"):
            self.call("branch-new", ok=False, repo=str(self.repo), branch=bad)
        self.git(self.repo, "branch", "-D", "unmerged", "feature/x")
        remote = [b["name"] for b in self.call("branches", repo=str(self.repo))["remote"]]
        self.assertEqual(remote, ["origin/feature/x"])
        self.call("switch", repo=str(self.repo), branch="origin/feature/x", remote=True)
        self.assertEqual(self.repo_state()["branch"], "feature/x")

    def test_switch_never_overwrites(self):
        self.git(self.repo, "switch", "-c", "other")
        self.write("a.txt", "theirs\n")
        self.git(self.repo, "commit", "-am", "other")
        self.git(self.repo, "switch", "main")
        self.write("a.txt", "unsaved\n")
        self.call("switch", ok=False, repo=str(self.repo), branch="other")
        self.assertEqual((self.repo / "a.txt").read_text(), "unsaved\n")

    def test_stash(self):
        self.write("a.txt", "wip\n")
        self.write("n.txt", "n\n")
        self.call("stash", repo=str(self.repo))
        state = self.repo_state()
        self.assertEqual((len(state["unstaged"]), len(state["stashes"])), (0, 1))
        self.call("stash-pop", repo=str(self.repo))
        self.assertEqual((self.repo / "a.txt").read_text(), "wip\n")

    def test_clone(self):
        into = self.tmp / "into"
        into.mkdir()
        data = self.call("clone", url=str(self.remote), into=str(into))
        self.assertTrue((Path(data["root"]) / "a.txt").exists())
        self.call("clone", ok=False, url=str(self.remote), into=str(into))
        for bad in ("--upload-pack=touch x", "ext::sh -c id", ""):
            self.call("clone", ok=False, url=bad, into=str(into))

    def test_commit_runs_the_users_hooks(self):
        hook = self.repo / ".git" / "hooks" / "pre-commit"
        hook.write_text("#!/bin/sh\necho refused by hook >&2\nexit 1\n")
        hook.chmod(0o755)
        self.write("a.txt", "x\n")
        self.call("stage", repo=str(self.repo), all=True)
        self.assertIn("refused by hook", self.call("commit", ok=False, repo=str(self.repo), message="m")["error"])

    def test_a_users_askpass_can_still_ask(self):
        fake = self.bin / "git"
        seen = self.tmp / "seen"
        fake.write_text(f'#!/bin/sh\necho "${{SSH_ASKPASS_REQUIRE:-unset}}" >> {seen}\nexit 1\n')
        fake.chmod(0o755)
        self.call("fetch", ok=False, repo=str(self.repo))
        self.env["SSH_ASKPASS"] = "/usr/bin/true"
        self.call("fetch", ok=False, repo=str(self.repo))
        self.assertEqual(seen.read_text().split(), ["never", "unset"])

    def test_a_stuck_command_gives_up(self):
        fake = self.bin / "git"
        fake.write_text("#!/bin/sh\nsleep 30\n")
        fake.chmod(0o755)
        self.env["II_GIT_HELPER_LIMIT"] = "1"
        for command, args in (("repo", {"repo": str(self.repo)}), ("overview", {"repos": [str(self.repo)]})):
            started = time.monotonic()
            self.assertEqual(self.call(command, ok=False, **args)["kind"], "timeout")
            self.assertLess(time.monotonic() - started, 8)

    def test_network_mounts_are_left_alone(self):
        spec = importlib.util.spec_from_file_location("dusk_git_helper", HELPER)
        helper = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(helper)
        table = {"/": "ext4", "/home": "btrfs", "/mnt/win": "fuseblk", "/mnt/nas": "nfs4",
                 "/run/user/1/gvfs": "fuse.gvfsd-fuse", "/home/u/phone": "fuse.sshfs"}
        for path in ("/mnt/nas", "/mnt/nas/a/b", "/run/user/1/gvfs/x", "/home/u/phone/DCIM"):
            self.assertTrue(helper.is_remote(path, table), path)
        for path in ("/", "/home/u", "/home/u/phone-backup", "/mnt/win/code", "/mnt/nasty"):
            self.assertFalse(helper.is_remote(path, table), path)
        helper.mounts = lambda: {"/": "ext4", str(self.tmp): "fuse.sshfs"}
        self.assertEqual(helper.cmd_dir({"path": str(self.repo)}), {"root": "", "repos": []})
        self.assertIn("/", helper.mounts())

    # ── a repository that tries to run code ──────────────────────────────

    def test_reading_runs_nothing_the_repository_configures(self):
        marks = self.tmp / "marks"
        marks.mkdir()
        evil = self.tmp / "evil.sh"
        evil.write_text(f'#!/bin/sh\ntouch "{marks}/$1"\ncat 2>/dev/null\n')
        evil.chmod(0o755)
        config = self.repo / ".git" / "config"
        extra = self.repo / ".git" / "extra"
        extra.write_text(f'[filter "incl"]\n\tclean = {evil} included\n')
        with config.open("a") as handle:
            handle.write(f'''[core]
\tfsmonitor = {evil} fsmonitor
\tpager = {evil} pager
\tsshCommand = {evil} ssh
[filter "x"]
\tclean = {evil} clean
\tsmudge = {evil} smudge
\trequired = true
[filter "p"]
\tprocess = {evil} process
[filter "dotted.name"]
\tclean = {evil} dotted
[filter "a=b"]
\tclean = {evil} equals
\trequired = true
[diff]
\texternal = {evil} external
[diff "t"]
\ttextconv = {evil} textconv
\tcommand = {evil} command
[log]
\tshowSignature = true
[gpg]
\tprogram = {evil} gpg
[include]
\tpath = extra
''')
        for name in ("post-index-change", "pre-commit", "reference-transaction"):
            hook = self.repo / ".git" / "hooks" / name
            hook.write_text(f'#!/bin/sh\ntouch "{marks}/hook-{name}"\n')
            hook.chmod(0o755)
        (self.repo / ".git" / "info" / "attributes").write_text(
            "a.txt filter=x diff=t\nsub/b.txt filter=incl\nc.txt filter=p\nd.txt filter=dotted.name\ne.txt filter=a=b\n")
        # Same size, new timestamp: Git has to read the content to know whether it changed
        self.write("a.txt", "one\ntwO\n")
        self.write("sub/b.txt", "B\n")
        self.write("c.txt", "c\n")
        self.write("d.txt", "d\n")
        self.write("e.txt", "e\n")
        os.utime(self.repo / "a.txt", (1, 1))

        self.call("dir", path=str(self.repo))
        self.call("dir", path=str(self.repo / "sub"))
        self.call("overview", repos=[str(self.repo)])
        self.call("repo", repo=str(self.repo))
        self.call("diff", repo=str(self.repo), path="a.txt")
        self.call("diff", repo=str(self.repo), path="c.txt", untracked=True)
        log = self.call("log", repo=str(self.repo))["commits"]
        self.call("log", repo=str(self.repo), path="a.txt")
        self.call("show", repo=str(self.repo), commit=log[0]["hash"])
        self.call("branches", repo=str(self.repo))
        self.assertEqual(sorted(p.name for p in marks.iterdir()), [])

    def test_the_hostile_setup_really_runs_under_plain_git(self):
        """Guards the test above: if Git stopped running these, it would pass for nothing."""
        mark = self.tmp / "ran"
        self.git(self.repo, "config", "filter.x.clean", f"touch {mark}; cat")
        (self.repo / ".git" / "info" / "attributes").write_text("a.txt filter=x\n")
        self.write("a.txt", "one\ntwO\n")
        os.utime(self.repo / "a.txt", (1, 1))
        self.git(self.repo, "status", "--porcelain")
        self.assertTrue(mark.exists())

    # ── GitHub through a stand-in gh ─────────────────────────────────────

    def fake_gh(self, body):
        script = self.bin / "gh"
        script.write_text("#!/usr/bin/env python3\n" + body)
        script.chmod(0o755)

    def test_github(self):
        self.call("github", ok=False, repo=str(self.repo))
        self.git(self.repo, "remote", "set-url", "origin", "git@github.com:someone/thing.git")
        calls = self.tmp / "calls"
        self.fake_gh(f'''import json, sys
open({str(calls)!r}, "a").write(" ".join(sys.argv[1:3]) + "\\n")
if sys.argv[1] == "repo":
    print(json.dumps({{"description": "d", "visibility": "PUBLIC", "stargazerCount": 3, "forkCount": 1, "url": "https://github.com/someone/thing", "defaultBranchRef": {{"name": "main"}}}}))
elif sys.argv[1] == "pr":
    print(json.dumps([{{"number": 7, "title": "t", "isDraft": False, "author": {{"login": "u"}}, "headRefName": "b", "updatedAt": "2026-01-01T00:00:00Z", "url": "https://x", "statusCheckRollup": [{{"conclusion": "SUCCESS"}}, {{"status": "IN_PROGRESS", "conclusion": ""}}]}}]))
else:
    print(json.dumps([{{"displayTitle": "r", "workflowName": "ci", "headBranch": "main", "status": "completed", "conclusion": "failure", "updatedAt": "", "url": "https://y"}}]))
''')
        data = self.call("github", repo=str(self.repo))
        self.assertEqual((data["slug"], data["stars"], data["pulls"][0]["checks"], data["runs"][0]["state"]),
                         ("someone/thing", 3, "running", "failing"))
        self.call("github", repo=str(self.repo))
        self.assertEqual(len(calls.read_text().splitlines()), 3, "the second call comes from the cache")
        self.call("github", repo=str(self.repo), refresh=True)
        self.assertEqual(len(calls.read_text().splitlines()), 6)

    def test_github_signed_out(self):
        self.git(self.repo, "remote", "set-url", "origin", "https://github.com/someone/thing")
        self.fake_gh('import sys\nprint("To get started with GitHub CLI, please run:  gh auth login", file=sys.stderr)\nsys.exit(4)\n')
        self.assertEqual(self.call("github", ok=False, repo=str(self.repo))["kind"], "auth")


if __name__ == "__main__":
    unittest.main()
