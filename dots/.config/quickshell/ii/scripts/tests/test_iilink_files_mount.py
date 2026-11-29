#!/usr/bin/env python3
"""The phone's SFTP mount must read the password the phone sent, never ask the user for it."""

import re
import unittest
from pathlib import Path

SERVICE = Path(__file__).resolve().parents[2] / "services" / "IiLinkService.qml"


class PhoneFilesMount(unittest.TestCase):
    def test_askpass_cannot_take_over_the_password(self):
        source = SERVICE.read_text(encoding="utf-8")
        self.assertIn("password_stdin", source)
        environment = re.search(r"filesMount\.environment = \{([^}]*)\}", source).group(1)
        self.assertRegex(environment, r'SSH_ASKPASS_REQUIRE:\s*"never"')


if __name__ == "__main__":
    unittest.main()
