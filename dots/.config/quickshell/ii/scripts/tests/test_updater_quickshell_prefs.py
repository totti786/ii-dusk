"""The updater's saved preferences, and when it rebuilds the fork's Quickshell package."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SETUP = next((p / "setup-ii-dusk.sh" for p in SCRIPTS.parents if (p / "setup-ii-dusk.sh").is_file()), None)

FAKES = {
    "pacman": """case "$1" in
-Qq) [ -n "$DUSK" ] ;;
-Q) echo "quickshell-dusk-git 0.3.2.r24.g$DUSK-1" ;;
-Qqo) echo "$OWNER" ;;
esac""",
    "quickshell": 'if [ "${COMPAT:-0}" != 0 ]; then echo "${COMPAT_TEXT:-built against Qt 6.9.0 but the system updated to Qt 6.10.0}"; fi; exit ${COMPAT:-0}',
    "git": 'printf "%s\\trefs/heads/dusk\\n" "$REMOTE"',
    "yay": 'echo "YAY $*"',
    "sudo": "exit 0",
}


@unittest.skipIf(SETUP is None, "the updater only exists in a checkout")
class QuickshellPlanTest(unittest.TestCase):
    def run_script(self, body, *, update=None, answer="", **env):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            bin_dir = home / "bin"
            bin_dir.mkdir()
            for name, text in FAKES.items():
                (bin_dir / name).write_text(f"#!/bin/sh\n{text}\n")
                (bin_dir / name).chmod(0o755)
            if update is not None:
                config = home / ".config/illogical-impulse"
                config.mkdir(parents=True)
                (config / "config.json").write_text(json.dumps({"update": update}))
            library = home / "setup.sh"
            library.write_text(SETUP.read_text().replace('main "$@"; exit', ""))
            # A clean environment: inherited XDG_* variables would point at the real home
            clean = {"HOME": tmp, "PATH": f"{bin_dir}:/usr/bin:/bin", **env}
            # ui_confirm wants a terminal, so the answer is given by a stand-in
            stub = f'ui_confirm() {{ echo "ASKED $1"; [ "{answer}" = y ]; }}'
            done = subprocess.run(
                ["bash", "-c", f'source "{library}"; trap - EXIT; LOG_FILE=/dev/null; {stub}; {body}'],
                env=clean, capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(done.returncode, 0, done.stderr + done.stdout)
            return done.stdout

    def plan(self, fork="dusk", setup="", **kwargs):
        return self.run_script(f'{setup} plan_quickshell {fork}; echo "BUILD=$QS_DUSK_BUILD"', **kwargs)

    def test_nothing_to_do_asks_nothing(self):
        out = self.plan(DUSK="abc1234", REMOTE="abc1234ffff")
        self.assertNotIn("ASKED", out)
        self.assertIn("BUILD=false", out)

    def test_a_newer_build_is_asked_about(self):
        out = self.plan(DUSK="abc1234", REMOTE="def5678ffff", answer="y")
        self.assertIn("ASKED", out)
        self.assertIn("BUILD=true", out)

    def test_never_is_remembered(self):
        out = self.plan(DUSK="abc1234", REMOTE="def5678ffff", update={"quickshellRebuild": "never"})
        self.assertNotIn("ASKED", out)
        self.assertIn("BUILD=false", out)

    def test_auto_does_not_ask(self):
        out = self.plan(DUSK="abc1234", REMOTE="def5678ffff", update={"quickshellRebuild": "auto"})
        self.assertNotIn("ASKED", out)
        self.assertIn("BUILD=true", out)

    def test_unattended_rebuilds_only_for_a_qt_mismatch(self):
        newer = self.plan(setup="OPT_ASSUME_YES=true;", DUSK="abc1234", REMOTE="def5678ffff")
        self.assertIn("BUILD=false", newer)
        broken = self.plan(setup="OPT_ASSUME_YES=true;", DUSK="abc1234", REMOTE="abc1234ffff", COMPAT="1")
        self.assertIn("BUILD=true", broken)

    def test_a_build_without_the_qt_probe_is_not_a_mismatch(self):
        out = self.plan(setup="OPT_ASSUME_YES=true;", DUSK="abc1234", REMOTE="abc1234ffff", COMPAT="1",
                        COMPAT_TEXT="The following argument was not expected: --private-check-compat")
        self.assertIn("BUILD=false", out)

    def test_another_quickshell_is_offered_for_this_fork_only(self):
        self.assertIn("ASKED", self.plan(OWNER="quickshell-git"))
        self.assertNotIn("ASKED", self.plan(fork="end4", OWNER="quickshell-git"))
        self.assertNotIn("ASKED", self.plan(OWNER="quickshell-ii-git"))

    def test_another_fork_is_not_offered_a_newer_build(self):
        out = self.plan(fork="end4", DUSK="abc1234", REMOTE="def5678ffff")
        self.assertNotIn("ASKED", out)
        self.assertIn("BUILD=false", out)

    def test_the_build_is_forced_from_the_aur(self):
        out = self.run_script("aur_dusk_build", DUSK="abc1234")
        self.assertIn("YAY -S --rebuild aur/quickshell-dusk-git", out)
        self.assertNotIn("--needed", out)

    def test_auto_builds_without_the_helpers_questions(self):
        out = self.run_script("plan_quickshell dusk; run_quickshell_plan",
                              DUSK="abc1234", REMOTE="def5678ffff", update={"quickshellRebuild": "auto"})
        self.assertIn("YAY -S --rebuild --noconfirm aur/quickshell-dusk-git", out)

    def test_an_unreachable_remote_is_not_a_failure(self):
        out = self.run_script('QS_DUSK_REPO=x; git() { return 128; }; plan_quickshell dusk; echo "BUILD=$QS_DUSK_BUILD"',
                              DUSK="abc1234")
        self.assertIn("BUILD=false", out)

    def test_published_helpers_download_without_a_question(self):
        body = """mkdir -p "$HOME/stage/scripts"
printf '%s\n' 'case "$1" in prebuilt) echo sni_watcher ;; built-here) ;; status) echo "sni_watcher stale" ;; esac' >"$HOME/stage/scripts/rust-helpers.sh"
plan_helper_rebuild "$HOME/stage"; echo "FETCH=${HELPERS_TO_FETCH[*]}" """
        out = self.run_script(body)
        self.assertNotIn("ASKED", out)
        self.assertIn("FETCH=sni_watcher", out)

    def test_a_declined_hook_stays_declined_until_it_changes(self):
        body = """g="$HOME/ii/scripts/quickshell-guard"; mkdir -p "$g"
echo 'echo outdated' >"$g/install-hook.sh"; echo one >"$g/ii-quickshell-qt.hook"; : >"$g/quickshell-qt-check.sh"
offer() { OPT_ASSUME_YES=false; offer_qt_hook "$HOME/ii" </dev/ptmx; }
offer; echo SECOND; offer; echo CHANGED; echo two >"$g/ii-quickshell-qt.hook"; offer"""
        first, rest = self.run_script(body).split("SECOND")
        second, changed = rest.split("CHANGED")
        self.assertIn("ASKED", first)
        self.assertNotIn("ASKED", second)
        self.assertIn("ASKED", changed)

    def test_backups_share_identical_files(self):
        body = """b="$XDG_STATE_HOME/ii-dusk/backups"; for n in ii_a ii_b; do mkdir -p "$b/$n/x/__pycache__"; echo same >"$b/$n/x/f"; echo $n >"$b/$n/x/own"; done
share_backup_files
stat -c %i "$b/ii_a/x/f" "$b/ii_b/x/f" | uniq | wc -l; cat "$b/ii_a/x/own" "$b/ii_b/x/own"; ls "$b/ii_a/x" """
        out = self.run_script(body)
        self.assertEqual(out.split(), ["1", "ii_a", "ii_b", "f", "own"])

    def test_only_files_changed_since_the_last_deploy_are_local_edits(self):
        body = """l="$HOME/live"; s="$HOME/stage"; mkdir -p "$l" "$s"
for f in kept updated edited pushed; do echo old >"$l/$f.qml"; done
tree_files manifest "$l" >"$l/.active-manifest"
cp "$l"/*.qml "$s"/
echo new >"$s/updated.qml"
echo mine >"$l/edited.qml"
echo same >"$l/pushed.qml"; echo same >"$s/pushed.qml"
echo mine >"$l/added.qml"; echo x >"$l/binary"; echo x >"$l/app.env"
find_local_edits "$l" "$s" ""; echo "$LOCAL_BASE ${LOCAL_EDITS[*]}" """
        self.assertEqual(self.run_script(body).split(), ["true", "added.qml", "edited.qml"])

    def test_without_a_record_nothing_is_called_a_local_edit(self):
        body = """l="$HOME/live"; s="$HOME/stage"; mkdir -p "$l" "$s"; echo a >"$l/f.qml"; echo b >"$s/f.qml"
find_local_edits "$l" "$s" ""; edits_at_risk && echo risk || echo "$LOCAL_BASE" """
        self.assertEqual(self.run_script(body).split(), ["false"])

    def agree(self, answer, setup="", confirm="y"):
        body = f"""STAGE_DIR="$HOME/stage"; {setup}
ui_plan() {{ echo "PLANNED $2 $3" >&2; echo {answer}; }}
sudo_prime() {{ echo SUDO; }}
rc=0; agree_plan dusk/dev || rc=$?
echo "rc=$rc hypr=$OPT_HYPR build=${{HELPERS_TO_BUILD[*]}} skip=$SKIP_DEPS reset=$RESET_ANSWER hook=$HOOK_ANSWER" """
        return self.run_script(body, answer=confirm)

    EXTRAS = 'PLAN_HYPR=true; PLAN_PACKAGES=(jq); HELPERS_TO_BUILD=(x); PLAN_RESET=true; PLAN_HOOK=outdated;'

    def test_one_yes_accepts_the_plan_but_never_resets(self):
        out = self.agree("yes", self.EXTRAS)
        self.assertIn("rc=0 hypr=true build=x skip=false reset=no hook=yes", out)
        self.assertNotIn("ASKED", out)
        self.assertIn("SUDO", out)

    def test_choosing_asks_about_each(self):
        out = self.agree("choose", self.EXTRAS, confirm="n")
        self.assertEqual(out.count("ASKED"), 5)
        self.assertIn("rc=0 hypr=false build= skip=true reset=no hook=no", out)

    def test_no_cancels(self):
        self.assertIn("rc=2", self.agree("no"))

    def test_unattended_local_edits_need_force(self):
        edits = "OPT_ASSUME_YES=true; LOCAL_BASE=true; LOCAL_EDITS=(a.qml);"
        self.assertIn("rc=1", self.agree("yes", edits))
        self.assertIn("rc=0", self.agree("yes", edits + "OPT_FORCE=true;"))

    def test_a_handover_is_a_yes_only_from_a_copy_that_had_asked(self):
        self.assertIn("true", self.run_script('echo $CONFIRMED', II_SETUP_HANDOFF="1"))
        self.assertIn("false", self.run_script('echo $CONFIRMED', II_SETUP_HANDOFF="1", II_SETUP_UNCONFIRMED="1"))

    def test_an_earlier_yes_does_not_cover_local_edits(self):
        out = self.agree("no", "CONFIRMED=true; LOCAL_BASE=true; LOCAL_EDITS=(a.qml);")
        self.assertIn("rc=2", out)

    def test_preferences_keep_false_apart_from_unset(self):
        out = self.run_script('echo "[$(read_pref replaceHyprConfig)][$(read_pref missing)]"',
                              update={"replaceHyprConfig": False})
        self.assertIn("[false][]", out)


if __name__ == "__main__":
    unittest.main()
