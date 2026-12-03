"""The optional shared knowledge tool desktop tasks may read."""
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import agent_memory as memory  # noqa: E402


class Shared(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        patch = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": self.root.name})
        patch.start()
        self.addCleanup(patch.stop)

    def tool(self, body):
        path = Path(self.root.name) / "illogical-impulse/brain"
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def test_absent_or_broken_gives_nothing(self):
        self.assertEqual(memory.shared_search("tea", "memory", 3), [])
        for body in ("echo nonsense", "exit 3", "echo '{}'"):
            self.tool(body)
            self.assertEqual(memory.shared_search("tea", "memory", 3), [], body)

    def test_results_are_marked_as_shared(self):
        self.tool("""echo '[{"id": "memory/tea", "kind": "memory", "title": "Tea", "content": "Mint", "author": "codex"}]'""")
        row = memory.shared_search("tea", "memory", 3)[0]
        self.assertEqual((row["id"], row["kind"], row["metadata"]["author"]), ("shared:memory/tea", "shared memory", "codex"))


if __name__ == "__main__":
    unittest.main()
