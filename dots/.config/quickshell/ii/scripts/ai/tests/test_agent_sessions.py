"""Naming, matching and guarding the coding sessions the orb talks about."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import agent_sessions as sessions  # noqa: E402

HOME = sessions.HOME


def one(tool, name, cwd, status="idle", why="", updated=1, **extra):
    return {"tool": tool, "id": name, "name": name, "cwd": cwd, "status": status, "why": why, "updatedAt": updated, **extra}


POOL = [
    one("claude", "Upstream changes into quickshell", HOME, "working"),
    one("claude", "Quickshell file manager drag and drop", HOME, "waiting", "asked a question"),
    one("codex", "how is this project doing", HOME + "/Projects/damarkets-crm"),
]


class Matching(unittest.TestCase):
    def names(self, hint, tool=""):
        return [s["name"] for s in sessions.match(hint, tool, POOL)]

    def test_title_words(self):
        self.assertEqual(self.names("the file manager one"), ["Quickshell file manager drag and drop"])
        self.assertEqual(self.names("upstream"), ["Upstream changes into quickshell"])

    def test_project_name(self):
        self.assertEqual(self.names("damarkets"), ["how is this project doing"])

    def test_a_misheard_word_still_matches(self):
        self.assertEqual(self.names("the upstreem session"), ["Upstream changes into quickshell"])

    def test_a_shared_word_is_ambiguous(self):
        self.assertEqual(len(self.names("quickshell")), 2)

    def test_unrelated_words_match_nothing(self):
        for hint in ("firefox", "the weather in london", "session", "claude"):
            self.assertEqual(self.names(hint), [], hint)

    def test_tool_narrows(self):
        self.assertEqual(self.names("damarkets", "claude"), [])

    def test_no_name_gives_every_session_of_the_tool(self):
        self.assertEqual(len(sessions.candidates("claude", "", POOL)), 2)
        self.assertEqual(len(sessions.candidates("codex", "", POOL)), 1)

    def test_directory_by_name(self):
        directories = [HOME + "/Projects/damarkets-crm", HOME + "/Projects/ii-dusk", HOME + "/Projects/masar"]
        self.assertEqual(sessions.find_directory("damarkets", directories), directories[:1])
        self.assertEqual(sessions.find_directory("ii dusk", directories), [directories[1]])
        self.assertEqual(sessions.find_directory("home", directories), [HOME])
        self.assertEqual(sessions.find_directory("banana", directories), [])


class Speaking(unittest.TestCase):
    def test_a_question_is_read_with_its_options(self):
        text = sessions.spoken_detail(one("claude", "x", HOME, "waiting", "has a question",
                                          question="Which one?", options=["Red", "Blue"]))
        self.assertIn("Which one?", text)
        self.assertIn("1, Red; 2, Blue", text)

    def test_idle_reads_the_last_reply_without_markdown(self):
        text = sessions.spoken_detail(one("claude", "x", HOME, last="**Done.** Ran `tests`."))
        self.assertIn("Done. Ran tests.", text)


class Guard(unittest.TestCase):
    def send(self, session):
        with mock.patch.object(sessions, "find", return_value=session), \
                mock.patch.object(sessions, "type_into", return_value="") as typed:
            return sessions.send("claude", "x", "go\non"), typed

    def test_never_types_into_a_prompt_return_would_answer(self):
        for why in ("needs your approval", "has a question", "has a plan for you to approve", "needs you"):
            result, typed = self.send(one("claude", "x", HOME, "waiting", why, pid=1))
            self.assertFalse(result["ok"], why)
            typed.assert_not_called()

    def test_sends_one_line_when_it_is_safe(self):
        result, typed = self.send(one("claude", "x", HOME, "waiting", "asked a question", pid=1))
        self.assertTrue(result["ok"])
        self.assertEqual(typed.call_args[0][1][0], ("text", "go on"))

    def test_interrupt_only_while_working(self):
        with mock.patch.object(sessions, "find", return_value=one("claude", "x", HOME, "idle", pid=1)), \
                mock.patch.object(sessions, "type_into") as typed:
            self.assertFalse(sessions.interrupt("claude", "x")["ok"])
            typed.assert_not_called()


class HookState(unittest.TestCase):
    def test_a_file_from_another_process_is_ignored(self):
        with tempfile.TemporaryDirectory() as root, mock.patch.object(sessions, "HOOK_DIR", root):
            Path(root, "abc.json").write_text(json.dumps({"pid": 5, "state": "needsAction"}))
            self.assertEqual(sessions.hook_state("abc", 6), {})
            self.assertEqual(sessions.hook_state("abc", 5)["state"], "needsAction")


@unittest.skipUnless(shutil.which("tmux"), "tmux is not installed")
class Tmux(unittest.TestCase):
    """Typing into a pane of a private tmux server; nothing on the desktop is touched."""

    def test_keys_reach_the_pane(self):
        with tempfile.TemporaryDirectory() as root, \
                mock.patch.dict(os.environ, {"TMUX_TMPDIR": root}, clear=False):
            os.environ.pop("TMUX", None)
            out = Path(root, "out")
            subprocess.run(["tmux", "new-session", "-d", "-s", "t", "sh", "-c", f"head -n1 > {out}; sleep 20"], check=True)
            try:
                pid = int(subprocess.run(["tmux", "list-panes", "-t", "t", "-F", "#{pane_pid}"],
                                         capture_output=True, text=True, check=True).stdout)
                time.sleep(0.4)
                self.assertEqual(sessions.type_into(pid, [("text", "-n hello; $HOME"), ("key", "Return")]), "")
                time.sleep(0.5)
                self.assertEqual(out.read_text(), "-n hello; $HOME\n")
            finally:
                subprocess.run(["tmux", "kill-server"], capture_output=True)


class CodexTurns(unittest.TestCase):
    def state(self, events, filler, age=0, held=False):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home) / ".codex/sessions/2026/01/01"
            folder.mkdir(parents=True)
            path = folder / "rollout-x.jsonl"
            rows = [{"type": "session_meta", "payload": {"id": "x", "cwd": home}}]
            rows += [{"type": "event_msg", "payload": {"type": kind}} for kind in events]
            rows += [{"type": "response_item", "payload": {"type": "custom_tool_call_output", "output": "task_complete " + "y" * 4000}}] * filler
            path.write_text("".join(json.dumps(row) + "\n" for row in rows))
            os.utime(path, (time.time() - age,) * 2)
            opened = {os.path.realpath(path)} if held else set()
            with mock.patch.object(sessions, "HOME", home), mock.patch.object(sessions, "codex_processes", lambda: {}), \
                    mock.patch.object(sessions, "codex_open_rollouts", lambda: opened):
                return sessions.codex_sessions()[0]["status"]

    def test_long_turn_is_still_working(self):
        self.assertEqual(self.state(["task_started"], 700), "working")

    def test_ended_turn_stays_ended_however_far_back(self):
        self.assertEqual(self.state(["task_started", "task_complete"], 700), "idle")
        self.assertEqual(self.state(["task_started", "turn_aborted"], 0), "idle")

    def test_start_split_across_chunks_is_found(self):
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as handle:
            handle.write(json.dumps({"type": "event_msg", "payload": {"type": "task_started"}}) + "\n" + "{}\n" * 50)
            handle.flush()
            for chunk in range(1, 90):
                self.assertEqual(sessions.codex_last_turn_event(handle.name, chunk), "task_started", chunk)

    def test_silent_turn_survives_only_while_codex_holds_it(self):
        self.assertEqual(self.state(["task_started"], 0, age=1200, held=True), "working")
        self.assertEqual(self.state(["task_started"], 0, age=1200), "idle")
        self.assertEqual(self.state(["task_started"], 0, age=7 * 3600, held=True), "idle")


if __name__ == "__main__":
    unittest.main()
