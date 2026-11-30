"""One GitHub helper feeds the cheatsheet tab and the File Manager heatmap; both read one saved copy."""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import date, timedelta
from pathlib import Path

HELPER = Path(__file__).resolve().parents[1] / "filemanager" / "contrib_helper.py"
CACHED = Path("github-dash") / "data.json"

FAKE_GH = r"""#!/bin/sh
echo "$*" >> "$FAKE_DIR/calls"
if [ -f "$FAKE_DIR/offline" ]; then echo "error connecting to api.github.com" >&2; exit 1; fi
case "$*" in
  *graphql*) cat "$FAKE_DIR/viewer.json" ;;
  *) echo "[]" ;;
esac
"""


def viewer(counts):
    """A graphql answer whose calendar ends today with these daily counts."""
    first = date.today() - timedelta(days=len(counts) - 1)
    days = [{"date": (first + timedelta(days=i)).isoformat(), "contributionCount": c} for i, c in enumerate(counts)]
    empty = {"totalCount": 0, "nodes": []}
    return {"data": {"viewer": {
        "login": "someone", "avatarUrl": "https://example.invalid/a", "url": "https://example.invalid", "createdAt": "2020-01-01T00:00:00Z",
        "followers": empty, "following": empty, "repositories": empty, "starredRepositories": empty,
        "contributionsCollection": {
            "totalCommitContributions": 1, "totalIssueContributions": 0, "totalPullRequestContributions": 0,
            "totalPullRequestReviewContributions": 0, "restrictedContributionsCount": 0,
            "contributionCalendar": {"totalContributions": sum(counts), "weeks": [
                {"contributionDays": days[i:i + 7]} for i in range(0, len(days), 7)]}},
        "repos": empty, "allStars": empty, "pullRequests": empty, "issues": empty,
    }, "reviews": {"issueCount": 0, "nodes": []}}}


class GithubHelperTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "bin").mkdir()
        gh = self.root / "bin" / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        self.answer([0, 2, 3, 1, 4, 0])  # nothing yet today, four days before it

    def answer(self, counts):
        (self.root / "viewer.json").write_text(json.dumps(viewer(counts)))

    def run_helper(self, *args, gh=True):
        env = {"HOME": str(self.root), "XDG_CACHE_HOME": str(self.root / "cache"), "FAKE_DIR": str(self.root),
               "PATH": f"{self.root / 'bin'}:/usr/bin:/bin" if gh else str(self.root / "nothing")}
        out = subprocess.run([sys.executable, "-I", str(HELPER), *args], capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(out.returncode, 0, out.stderr)
        return json.loads(out.stdout)

    def calls(self):
        log = self.root / "calls"
        return log.read_text().count("graphql") if log.exists() else 0

    def age_cache(self, seconds):
        stamp = time.time() - seconds
        os.utime(self.root / "cache" / CACHED, (stamp, stamp))

    def test_both_views_report_the_same_numbers_from_one_fetch(self):
        dash = self.run_helper("--dashboard")
        heat = self.run_helper()
        self.assertEqual(self.calls(), 1)
        self.assertEqual((dash["contrib"]["total"], dash["contrib"]["current"], dash["contrib"]["longest"]), (10, 4, 4))
        self.assertEqual((heat["total"], heat["currentStreak"], heat["longestStreak"]), (10, 4, 4))
        self.assertEqual((heat["login"], heat["source"], heat["maxCount"], len(heat["days"])), ("someone", "cache", 4, 371))
        self.assertEqual(heat["days"][-6:], [0, 2, 3, 1, 4, 0])

    def test_heatmap_fetches_for_both_when_nothing_is_saved(self):
        self.assertEqual(self.run_helper()["source"], "github")
        self.assertEqual(self.run_helper("--dashboard", "--cached")["contrib"]["total"], 10)

    def test_dashboard_always_asks_again(self):
        self.run_helper("--dashboard")
        self.answer([5])
        self.assertEqual(self.run_helper("--dashboard")["contrib"]["total"], 5)

    def test_heatmap_refreshes_a_stale_copy(self):
        self.run_helper("--dashboard")
        self.age_cache(3600)
        self.answer([7])
        self.assertEqual(self.run_helper()["total"], 7)

    def test_offline_old_copy_keeps_each_day_on_its_date(self):
        self.run_helper("--dashboard")
        path = self.root / "cache" / CACHED
        data = json.loads(path.read_text())
        # as if it had been saved three days ago
        data["contrib"]["dates"] = [[(date.fromisoformat(d) - timedelta(days=3)).isoformat() for d in w]
                                    for w in data["contrib"]["dates"]]
        path.write_text(json.dumps(data))
        self.age_cache(3 * 86400)
        (self.root / "offline").touch()
        heat = self.run_helper()
        self.assertEqual(heat["source"], "cache")
        self.assertEqual(heat["days"][-9:], [0, 2, 3, 1, 4, 0, 0, 0, 0])
        self.assertEqual(heat["total"], 10)
        error = self.run_helper("--dashboard")
        self.assertEqual((error["ok"], error["kind"]), (False, "network"))
        self.assertEqual(self.run_helper("--dashboard", "--cached")["contrib"]["total"], 10)

    def test_without_gh_the_heatmap_counts_local_commits(self):
        self.assertEqual(self.run_helper("--dashboard", gh=False)["kind"], "missing")
        heat = self.run_helper(gh=False)
        self.assertEqual((heat["ok"], heat["source"], heat["total"], len(heat["days"])), (True, "git-local", 0, 371))

    def test_nothing_saved_prints_an_empty_document(self):
        self.assertEqual(self.run_helper("--dashboard", "--cached"), {})
        self.assertEqual(self.calls(), 0)


if __name__ == "__main__":
    unittest.main()
