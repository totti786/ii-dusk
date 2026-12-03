"""The optional approval step for skills the agent saves without being asked."""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import shell_tools_mcp as mcp  # noqa: E402

ARGS = {"name": "thing"}


class SkillGate(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        patch = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": self.root.name})
        patch.start()
        self.addCleanup(patch.stop)

    def gate(self, reply):
        path = Path(self.root.name) / "illogical-impulse/skill-gate"
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/sh\ncat >/dev/null\necho '" + reply + "'\n")
        path.chmod(0o755)

    def test_no_gate_changes_nothing(self):
        self.assertIsNone(mcp.skill_gate(ARGS, {"learningReview": True}))

    def test_gate_decides_for_unprompted_saves(self):
        self.gate('{"action": "held", "note": "waiting"}')
        for review in ({"learningReview": True, "userRequest": "save this as a skill"},
                       {"userRequest": "open the browser"}, {"userRequest": "what skills do you have"}, {}):
            result = mcp.skill_gate(ARGS, review)
            self.assertFalse(result.get("isError"), review)
            self.assertTrue(json.loads(result["text"])["pending"], review)

    def test_a_save_the_user_asked_for_goes_straight_through(self):
        self.gate('{"action": "held"}')
        for text in ("save this as a skill", "please make a skill for that", "احفظها كمهارة"):
            self.assertIsNone(mcp.skill_gate(ARGS, {"userRequest": text}), text)

    def test_allow_refuse_and_broken(self):
        self.gate('{"action": "allow"}')
        self.assertIsNone(mcp.skill_gate(ARGS, {}))
        self.gate('{"action": "refuse", "reason": "contains an email address"}')
        self.assertIn("email", mcp.skill_gate(ARGS, {})["text"])
        self.gate("not json")
        self.assertTrue(mcp.skill_gate(ARGS, {})["isError"])


if __name__ == "__main__":
    unittest.main()
