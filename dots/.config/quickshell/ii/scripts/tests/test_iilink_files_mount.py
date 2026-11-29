#!/usr/bin/env python3
"""The phone's SFTP mount: its password, and the calls the file manager makes about it."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / "services" / "IiLinkService.qml"
CLIENT = ROOT / "apps" / "filemanager" / "ops" / "IiPhoneFiles.qml"


class PhoneFilesMount(unittest.TestCase):
    def test_askpass_cannot_take_over_the_password(self):
        source = SERVICE.read_text(encoding="utf-8")
        self.assertIn("password_stdin", source)
        environment = re.search(r"filesMount\.environment = \{([^}]*)\}", source).group(1)
        self.assertRegex(environment, r'SSH_ASKPASS_REQUIRE:\s*"never"')

    def test_the_file_manager_only_calls_what_the_shell_offers(self):
        source = SERVICE.read_text(encoding="utf-8")
        client = CLIENT.read_text(encoding="utf-8")
        called = set(re.findall(r'"((?:mount|unmount|files)[A-Z]\w*)"', client))
        self.assertEqual(called, {"filesPhones", "mountFiles", "unmountFiles"})
        handler = source[source.index('target: "iiLink"'):]
        for name in called:
            self.assertRegex(handler, rf"function {name}\(")


if __name__ == "__main__":
    unittest.main()
