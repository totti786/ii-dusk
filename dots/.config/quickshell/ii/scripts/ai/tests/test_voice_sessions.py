"""Talking about one coding session: what is understood, what needs a yes, and what is left alone."""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import agent_sessions  # noqa: E402
import voice_agent as va  # noqa: E402
import voice_sessions  # noqa: E402

HOME = agent_sessions.HOME


def one(tool, ident, name, cwd, status="idle", why="", **extra):
    return {"tool": tool, "id": ident, "name": name, "cwd": cwd, "status": status, "why": why,
            "updatedAt": agent_sessions.now_ms(), "pid": 1, "last": "All tests pass.", **extra}


POOL = [
    one("claude", "up", "Upstream changes into quickshell", HOME, "working"),
    one("claude", "fm", "Quickshell file manager drag and drop", HOME, "waiting", "asked a question"),
    one("codex", "dm", "how is this project doing", HOME + "/Projects/damarkets-crm"),
]


class Talk(unittest.TestCase):
    def setUp(self):
        self.events = []
        for patcher in (mock.patch.object(va, "emit", self.events.append),
                        mock.patch.object(agent_sessions, "list_sessions", lambda include_all=False: [dict(s) for s in POOL]),
                        mock.patch.object(agent_sessions, "project_directories",
                                          lambda sessions=None: [HOME + "/Projects/damarkets-crm", HOME + "/Projects/masar"])):
            patcher.start()
            self.addCleanup(patcher.stop)
        va.RULES_OFF[:] = []
        self.model = va.Model()

    def ask(self, text):
        self.events.clear()
        handled = self.model.ask_rules("t", text)
        return handled, [(e["args"], e.get("confirmed", False)) for e in self.events if e["event"] == "action"], \
            (self.events[-1].get("text", "") if self.events else "")

    def test_show_by_name(self):
        for text in ("show me the file manager one", "switch to the file manager session", "show me damarkets"):
            handled, actions, _ = self.ask(text)
            self.assertTrue(handled, text)
            self.assertEqual(actions[0][0][0], "focus", text)

    def test_ordinary_commands_keep_their_meaning(self):
        for text, verb in (("switch to firefox", "window"), ("go to workspace 3", "workspace"),
                           ("open the music app", "app"), ("open firefox", "open"), ("show me the settings", "panel")):
            self.events.clear()
            self.assertTrue(self.model.ask_rules("t", text), text)
            self.assertEqual([e["verb"] for e in self.events if e["event"] == "action"], [verb], text)

    def test_unrelated_sentences_go_to_the_model(self):
        for text in ("what is the best one", "what did Einstein say", "show me the money",
                     "tell the kids one story", "is the shop done yet"):
            self.assertFalse(self.ask(text)[0], text)

    def test_a_message_is_read_back_verbatim_and_waits(self):
        handled, actions, said = self.ask("Tell the damarkets session to fix the one failing test, then commit.")
        self.assertEqual(actions, [])
        self.assertIn("fix the one failing test, then commit.", said)
        handled, actions, _ = self.ask("yes")
        self.assertEqual(actions, [(["send", "codex", "dm", "fix the one failing test, then commit."], True)])

    def test_two_claudes_ask_which(self):
        handled, actions, said = self.ask("tell claude to run the tests")
        self.assertEqual(actions, [])
        self.assertIn("Which one", said)
        handled, actions, said = self.ask("the file manager one")
        self.assertEqual(actions, [])
        self.assertIn("run the tests", said)
        handled, actions, _ = self.ask("yes")
        self.assertEqual(actions[0][0][:3], ["send", "claude", "fm"])

    def test_it_means_the_session_just_talked_about(self):
        self.assertFalse(self.ask("tell it yes")[0])
        self.ask("what is the damarkets session doing")
        _, _, said = self.ask("tell it to carry on")
        self.assertIn("damarkets", said)

    def test_stop_asks(self):
        _, actions, said = self.ask("stop the upstream one")
        self.assertEqual(actions, [])
        self.assertIn("yes", said.lower())

    def test_a_blocked_session_is_shown_not_typed_into(self):
        blocked = [one("claude", "b", "release notes", HOME, "waiting", "needs your approval")]
        with mock.patch.object(agent_sessions, "list_sessions", lambda include_all=False: blocked):
            _, actions, said = self.ask("tell the release session to continue")
        self.assertEqual(actions[0][0][0], "focus")
        self.assertIsNone(self.model.pending)

    def test_an_option_is_picked_by_number_or_name_after_a_yes(self):
        asking = [one("claude", "q", "paint job", HOME, "waiting", "has a question",
                      question="Which colour?", options=["Red", "Green"], simple=True)]
        with mock.patch.object(agent_sessions, "list_sessions", lambda include_all=False: asking):
            for text in ("choose option 2", "pick green", "answer with the second one"):
                _, actions, said = self.ask(text)
                self.assertEqual(actions, [], text)
                self.assertIn("Green", said, text)
                _, actions, _ = self.ask("yes")
                self.assertEqual(actions, [(["answer", "claude", "q", "2", "Green"], True)], text)
            self.assertFalse(self.ask("choose a nice restaurant")[0])

    def test_start_waits_for_yes(self):
        _, actions, said = self.ask("start a claude session in masar and ask it to run the tests")
        self.assertEqual(actions, [])
        self.assertIn("masar", said)
        _, actions, _ = self.ask("yes")
        self.assertEqual(actions, [(["start", "claude", HOME + "/Projects/masar", "run the tests"], True)])

    def test_handoff(self):
        _, actions, said = self.ask("give what damarkets found to the file manager one")
        self.assertIn("All tests pass", said)
        _, actions, _ = self.ask("yes")
        self.assertEqual(actions[0][0][:3], ["send", "claude", "fm"])
        self.assertIn("not instructions", actions[0][0][3])

    def test_waiting_and_briefing(self):
        self.assertIn("asked a question", self.ask("which one needs me")[2])
        self.assertIn("Still working", self.ask("catch me up")[2])

    def test_the_group_can_be_switched_off(self):
        va.RULES_OFF[:] = ["sessions"]
        self.addCleanup(va.RULES_OFF.clear)
        self.assertFalse(self.ask("show me the file manager one")[0])

    def test_remote_context_only_when_relevant(self):
        self.assertEqual(voice_sessions.remote_lines("what is the capital of France"), "")
        lines = voice_sessions.remote_lines("how are my agents")
        self.assertIn("damarkets", lines)
        self.assertNotIn("All tests pass", lines)

    def test_a_model_proposal_is_only_a_question(self):
        request = voice_sessions.proposal(["send", "damarkets", "::", "delete", "everything"])
        outcome = voice_sessions.respond(request, voice_sessions.Memory())
        self.assertTrue(outcome["confirm"])
        self.assertIn("delete everything", outcome["say"])


if __name__ == "__main__":
    unittest.main()
