#!/usr/bin/env python3
"""The one GitHub helper, for the cheatsheet's GitHub tab and the File Manager's Home heatmap.

  contrib_helper.py [--repos-json JSON]    the heatmap: 371 days ending today, total, streaks
  contrib_helper.py --force                the same, asking GitHub even if the saved copy is fresh
  contrib_helper.py --dashboard            fetch, save and print everything the cheatsheet shows
  contrib_helper.py --dashboard --cached   print the saved copy (or {}) without touching the network

Both read the same saved copy, ~/.cache/github-dash/data.json, so they show the same numbers. The
heatmap asks GitHub only when that copy is older than TTL, falls back to it however old it is, and
without one counts the commits in the File Manager's tracked repositories. The token never passes
through this script: `gh` does the authenticating.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

DAYS = 53 * 7
TTL = 300
HERE = Path(__file__).resolve().parent
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "github-dash" / "data.json"


def emit(obj: dict, rc: int = 0) -> int:
    out = os.fdopen(1, "w", encoding="utf-8", closefd=False)
    out.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n")
    out.flush()
    return rc


def gh(*args, timeout=40):
    out = subprocess.run(["gh", *args], capture_output=True, text=True, timeout=timeout)
    if out.returncode != 0:
        raise RuntimeError((out.stderr or "gh failed").strip().splitlines()[-1][:200])
    return json.loads(out.stdout or "null")


def streaks(counts: list[int]) -> tuple[int, int]:
    """(current, longest) runs in daily counts ending today. Today without one does not break a run."""
    longest = run = 0
    for value in counts:
        run = run + 1 if value > 0 else 0
        longest = max(longest, run)
    current = 0
    for value in reversed(counts if counts and counts[-1] > 0 else counts[:-1]):
        if value <= 0:
            break
        current += 1
    return current, longest


def describe(ev):
    p = ev.get("payload") or {}
    t = ev["type"]
    if t == "PushEvent":
        n = p.get("size") or len(p.get("commits") or []) or 1
        msg = ((p.get("commits") or [{}])[-1].get("message") or "").splitlines()[:1]
        return "commit", f"Pushed {n} commit{'s' if n != 1 else ''}", (msg[0] if msg else "")
    if t == "CreateEvent":
        return "add_circle", f"Created {p.get('ref_type', 'repository')}", p.get("ref") or ""
    if t == "DeleteEvent":
        return "delete", f"Deleted {p.get('ref_type', 'branch')}", p.get("ref") or ""
    if t == "WatchEvent":
        return "star", "Starred", ""
    if t == "ForkEvent":
        return "fork_right", "Forked", ""
    if t == "PullRequestEvent":
        pr = p.get("pull_request") or {}
        verb = "Merged" if pr.get("merged") else p.get("action", "updated").capitalize()
        return "merge", f"{verb} pull request", pr.get("title") or ""
    if t == "IssuesEvent":
        return "adjust", f"{p.get('action', 'updated').capitalize()} issue", (p.get("issue") or {}).get("title") or ""
    if t in ("IssueCommentEvent", "CommitCommentEvent", "PullRequestReviewCommentEvent"):
        return "chat", "Commented", ""
    if t == "PullRequestReviewEvent":
        return "rate_review", "Reviewed a pull request", ""
    if t == "ReleaseEvent":
        return "sell", "Released", (p.get("release") or {}).get("tag_name") or ""
    if t == "PublicEvent":
        return "public", "Made public", ""
    return "code", t.replace("Event", ""), ""


def fetch():
    query = (HERE / "viewer.graphql").read_text()
    with ThreadPoolExecutor(2) as pool:
        f_main = pool.submit(gh, "api", "graphql", "-f", f"query={query}")
        f_notes = pool.submit(gh, "api", "notifications?per_page=15")
        main = f_main.result()
        try:
            notes = f_notes.result()
        except RuntimeError:
            notes = []
    v = main["data"]["viewer"]
    try:
        events = gh("api", f"users/{v['login']}/events?per_page=30")
    except RuntimeError:
        events = []

    cal = v["contributionsCollection"]["contributionCalendar"]
    weeks = [[d["contributionCount"] for d in w["contributionDays"]] for w in cal["weeks"]]
    dates = [[d["date"] for d in w["contributionDays"]] for w in cal["weeks"]]
    flat = [d for w in cal["weeks"] for d in w["contributionDays"]]
    today = date.today().isoformat()
    cur, longest = streaks([d["contributionCount"] for d in flat if d["date"] <= today])
    busiest = max(flat, key=lambda d: d["contributionCount"]) if flat else {"date": "", "contributionCount": 0}

    langs = {}
    repos = []
    for r in v["repos"]["nodes"]:
        lang = r.get("primaryLanguage") or {}
        if lang:
            langs.setdefault(lang["name"], {"name": lang["name"], "color": lang.get("color") or "#888", "repos": 0})["repos"] += 1
        head = ((r.get("defaultBranchRef") or {}).get("target")) or {}
        repos.append({
            "name": r["name"], "full": r["nameWithOwner"], "desc": r.get("description") or "", "url": r["url"],
            "private": r["isPrivate"], "archived": r["isArchived"], "stars": r["stargazerCount"], "forks": r["forkCount"],
            "pushed": r["pushedAt"], "lang": lang.get("name", ""), "langColor": lang.get("color") or "",
            "commit": head.get("messageHeadline", ""), "ci": (head.get("statusCheckRollup") or {}).get("state", ""),
        })

    def pr(n):
        roll = ((n.get("commits") or {}).get("nodes") or [{}])[0].get("commit", {}) if n.get("commits") else {}
        return {"title": n["title"], "url": n["url"], "number": n["number"], "repo": n["repository"]["nameWithOwner"],
                "updated": n["updatedAt"], "draft": n.get("isDraft", False), "review": n.get("reviewDecision") or "",
                "ci": ((roll or {}).get("statusCheckRollup") or {}).get("state", "")}

    notifications = [{"title": n["subject"]["title"], "type": n["subject"]["type"], "repo": n["repository"]["full_name"],
                      "reason": n["reason"].replace("_", " "), "updated": n["updated_at"], "unread": n["unread"]} for n in notes]
    feed = []
    for e in events:
        icon, title, detail = describe(e)
        feed.append({"icon": icon, "title": title, "detail": detail, "repo": e["repo"]["name"], "time": e["created_at"]})

    total = sum(1 for _ in v["allStars"]["nodes"])
    stars = sum(n["stargazerCount"] for n in v["allStars"]["nodes"])
    return {
        "ok": True, "fetched": datetime.now(timezone.utc).isoformat(),
        "user": {"login": v["login"], "name": v.get("name") or v["login"], "bio": v.get("bio") or "", "location": v.get("location") or "",
                 "company": v.get("company") or "", "url": v["url"], "avatar": v["avatarUrl"], "since": v["createdAt"],
                 "followers": v["followers"]["totalCount"], "following": v["following"]["totalCount"],
                 "publicRepos": v["repositories"]["totalCount"], "starred": v["starredRepositories"]["totalCount"]},
        "contrib": {"total": cal["totalContributions"], "weeks": weeks, "dates": dates, "current": cur, "longest": longest,
                    "busiest": busiest["date"], "busiestCount": busiest["contributionCount"],
                    "commits": v["contributionsCollection"]["totalCommitContributions"],
                    "prs": v["contributionsCollection"]["totalPullRequestContributions"],
                    "issues": v["contributionsCollection"]["totalIssueContributions"],
                    "reviews": v["contributionsCollection"]["totalPullRequestReviewContributions"],
                    "private": v["contributionsCollection"]["restrictedContributionsCount"]},
        "stars": stars, "repoCount": total,
        "languages": sorted(langs.values(), key=lambda l: -l["repos"]),
        "repos": repos,
        "pullRequests": {"count": v["pullRequests"]["totalCount"], "items": [pr(n) for n in v["pullRequests"]["nodes"]]},
        "issues": {"count": v["issues"]["totalCount"], "items": [
            {"title": n["title"], "url": n["url"], "number": n["number"], "repo": n["repository"]["nameWithOwner"],
             "updated": n["updatedAt"], "comments": n["comments"]["totalCount"]} for n in v["issues"]["nodes"]]},
        "reviews": {"count": main["data"]["reviews"]["issueCount"], "items": [
            {"title": n["title"], "url": n["url"], "number": n["number"], "repo": n["repository"]["nameWithOwner"],
             "updated": n["updatedAt"], "author": (n.get("author") or {}).get("login", "")} for n in main["data"]["reviews"]["nodes"] if n]},
        "notifications": notifications, "feed": feed[:20],
    }


def load_cache() -> dict | None:
    try:
        data = json.loads(CACHE.read_text(encoding="utf-8"))
        return data if "contrib" in data and "user" in data else None
    except (OSError, ValueError, TypeError):
        return None


def save_cache(data: dict) -> None:
    # Named per process: the cheatsheet and the File Manager can fetch at the same moment
    tmp = CACHE.with_name(f"{CACHE.name}.{os.getpid()}.tmp")
    try:
        CACHE.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text(json.dumps(data), encoding="utf-8")
        os.replace(tmp, CACHE)
    except OSError:
        tmp.unlink(missing_ok=True)


def refresh() -> tuple[dict | None, dict | None]:
    """(document, None) when fetched and saved, or (None, error)."""
    if not shutil.which("gh"):
        return None, {"ok": False, "error": "The GitHub CLI (gh) is not installed", "kind": "missing"}
    try:
        data = fetch()
    except (OSError, RuntimeError, subprocess.SubprocessError, KeyError, TypeError, json.JSONDecodeError) as e:
        msg = str(e)
        kind = "auth" if any(w in msg.lower() for w in ("auth", "login", "token", "401")) else "network"
        return None, {"ok": False, "error": msg or "The request failed", "kind": kind}
    save_cache(data)
    return data, None


def git_login() -> str:
    for scope in ("global", None):
        try:
            cmd = ["git", "config"] + (["--global"] if scope else []) + ["user.name"]
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
            name = proc.stdout.strip()
            if name:
                return name
        except (OSError, subprocess.SubprocessError):
            pass
    return ""


def local_calendar(repos: list[str]) -> tuple[list[int], int]:
    """Real per-day commit counts from the app's tracked repositories."""
    counts = [0] * DAYS
    start = date.today() - timedelta(days=DAYS - 1)
    since = start.isoformat() + "T00:00:00"
    email = ""
    try:
        proc = subprocess.run(["git", "config", "--global", "user.email"],
                              capture_output=True, text=True, timeout=5)
        email = proc.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    author = ["--author", email] if email else []
    scanned = 0
    for raw in repos[:16]:
        repo = str(raw or "").strip()
        if not repo or not (Path(repo) / ".git").exists():
            continue
        try:
            proc = subprocess.run(
                ["git", "-C", repo, "log", f"--since={since}", "--pretty=format:%cs"]
                + author, capture_output=True, text=True, timeout=15,
            )
            scanned += 1
            for line in proc.stdout.splitlines()[:8000]:
                d = datetime.strptime(line.strip()[:10], "%Y-%m-%d").date()
                idx = (d - start).days
                if 0 <= idx < DAYS:
                    counts[idx] += 1
        except (OSError, ValueError, subprocess.SubprocessError):
            continue
    return counts, scanned


def calendar_days(contrib: dict) -> list[int]:
    """The saved calendar laid out by date, so an old copy still lands on the right squares."""
    counts = {}
    for dates, values in zip(contrib["dates"], contrib["weeks"]):
        counts.update(zip(dates, values))
    first = date.today() - timedelta(days=DAYS - 1)
    return [max(0, int(counts.get((first + timedelta(days=i)).isoformat(), 0))) for i in range(DAYS)]


def heatmap(repos: list[str], force: bool = False) -> dict:
    data = load_cache()
    source = "cache"
    try:
        stale = data is None or time.time() - CACHE.stat().st_mtime > TTL
    except OSError:
        stale = True
    error = None
    if stale or force:
        fresh, error = refresh()
        if fresh is not None:
            data, source = fresh, "github"

    scanned = 0
    if data is not None:
        contrib = data["contrib"]
        days = calendar_days(contrib)
        total, current, longest = contrib["total"], contrib["current"], contrib["longest"]
        login = data["user"]["login"]
    else:
        source = "git-local"
        days, scanned = local_calendar(repos)
        total = sum(days[-365:])
        current, longest = streaks(days)
        login = git_login()
    return {
        "ok": True,
        "backend": "python",
        "source": source,
        "login": login,
        "ghInstalled": shutil.which("gh") is not None,
        # An old saved copy after a failed request does not prove the sign-in still works
        "ghAuthenticated": data is not None and error is None and shutil.which("gh") is not None,
        "days": days,
        "total": total,
        "maxCount": max(days),
        "currentStreak": current,
        "longestStreak": longest,
        "repositories": scanned,
        "cached": source == "cache",
        "generated": int(time.time()),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="GitHub data for the cheatsheet and the ii File Manager")
    parser.add_argument("--dashboard", action="store_true")
    parser.add_argument("--cached", action="store_true")
    parser.add_argument("--repos-json", default="[]")
    parser.add_argument("--force", action="store_true", help="Bypass on-disk cache and query GitHub directly")
    args = parser.parse_args()
    if args.dashboard:
        if args.cached:
            return emit(load_cache() or {})
        data, error = refresh()
        return emit(data or error)
    try:
        repos = json.loads(args.repos_json)
        if not isinstance(repos, list):
            repos = []
    except ValueError:
        repos = []
    return emit(heatmap(repos, args.force))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        sys.exit(emit({"ok": False, "error": str(exc)}, 1))
