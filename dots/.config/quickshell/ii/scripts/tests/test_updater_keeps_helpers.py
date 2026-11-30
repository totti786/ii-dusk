"""An update replaces the shell directory, so every program built inside it must be carried over."""
import re
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SETUP = next((p / "setup-ii-dusk.sh" for p in SCRIPTS.parents if (p / "setup-ii-dusk.sh").is_file()), None)

# Installed outside the shell directory, so an update never touches it
INSTALLED_ELSEWHERE = {"app_stats_net"}


def array(text: str, name: str) -> list[str]:
    body = re.search(rf"^{name}=\(\n(.*?)^\)", text, re.M | re.S).group(1)
    return re.findall(r'^\s*"([^"]+)"', body, re.M)


@unittest.skipIf(SETUP is None, "the updater only exists in a checkout")
class UpdaterKeepsHelpersTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.kept = array(SETUP.read_text(), "PROTECTED_PATTERNS")

    def test_every_rust_helper_is_carried_over(self):
        helpers = array((SCRIPTS / "rust-helpers.sh").read_text(), "HELPERS")
        self.assertTrue(helpers)
        missing = [
            f"scripts/{directory}/{name}"
            for name, directory in (h.split(":") for h in helpers)
            if name not in INSTALLED_ELSEWHERE and f"scripts/{directory}/{name}" not in self.kept
        ]
        self.assertEqual(missing, [], "add these to PROTECTED_PATTERNS in setup-ii-dusk.sh")

    def test_the_books_helper_is_carried_over(self):
        self.assertIn("vendor/books-rs", self.kept)


if __name__ == "__main__":
    unittest.main()
