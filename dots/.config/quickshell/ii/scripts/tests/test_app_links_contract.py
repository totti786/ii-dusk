"""The standalone apps reach shell components through links; a merge has dropped them before."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APPS = ROOT / "apps"


class AppLinksContractTest(unittest.TestCase):
    def test_links_into_the_shell_resolve(self):
        for link in ("modules/ii/fileManager", "modules/ii/clock/components"):
            path = APPS / link
            self.assertTrue(path.is_symlink(), f"apps/{link} must be a link")
            self.assertEqual(path.resolve(), (ROOT / link).resolve())

    def test_every_imported_module_exists_for_apps(self):
        pattern = re.compile(r"^import (qs\.modules\.[\w.]+)", re.M)
        for qml in [*(APPS / "filemanager").rglob("*.qml"), APPS / "services/FileOps.qml"]:
            for module in pattern.findall(qml.read_text()):
                folder = APPS.joinpath(*module.split(".")[1:])
                self.assertTrue(folder.is_dir(), f"{qml.name} imports {module}, which apps/ does not have")


if __name__ == "__main__":
    unittest.main()
