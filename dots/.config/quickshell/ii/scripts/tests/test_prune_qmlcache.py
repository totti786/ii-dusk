import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "maintenance" / "prune-qmlcache.py"


def entry(cache: Path, name: str, source: str, age_days: float = 0) -> Path:
    path = cache / name
    path.write_bytes(b"qv4cdata" + b"\x00" * 16 + ("file://" + source).encode("utf-16-le") + b"\x00\x00tail")
    stamp = time.time() - age_days * 86400
    os.utime(path, (stamp, stamp))
    return path


class PruneQmlCacheTest(unittest.TestCase):
    def test_removes_entries_whose_source_is_gone(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp) / "qmlcache"
            cache.mkdir()
            existing = Path(tmp) / "Real.qml"
            existing.write_text("Item {}")
            kept = entry(cache, "a.qmlc", str(existing), age_days=90)
            gone = entry(cache, "b.qmlc", str(Path(tmp) / "Deleted.qml"))
            vfs_recent = entry(cache, "c.qmlc", "/run/user/1000/quickshell/vfs/abc/filevfs/qs/A.qml", age_days=2)
            vfs_old = entry(cache, "d.jsc", "/run/user/1000/quickshell/vfs/abc/filevfs/qs/B.js", age_days=45)
            other = cache / "notes.txt"
            other.write_text("x")

            run = subprocess.run([sys.executable, "-I", str(SCRIPT), "--cache", str(cache)],
                                 capture_output=True, text=True, check=True)

            self.assertIn("removed 2 entries", run.stdout)
            self.assertTrue(kept.exists())
            self.assertFalse(gone.exists())
            self.assertTrue(vfs_recent.exists())
            self.assertFalse(vfs_old.exists())
            self.assertTrue(other.exists())

            again = subprocess.run([sys.executable, "-I", str(SCRIPT), "--cache", str(cache)],
                                   capture_output=True, text=True, check=True)
            self.assertEqual(again.stdout, "", "a second run within a day does nothing")


if __name__ == "__main__":
    unittest.main()
