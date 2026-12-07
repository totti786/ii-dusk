#!/usr/bin/env python3
"""Look inside an archive without unpacking all of it, for File Manager.

  archive_helper.py list ARCHIVE
  archive_helper.py extract ARCHIVE DEST MEMBER...     (a folder member takes its contents)

Prints one JSON object. A password, if needed, is read from stdin so it never shows in `ps`.
Tar archives use tarfile (its "data" filter refuses unsafe members); the rest use 7z.
"""

import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

LIMIT = 20000
TARS = (".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar.zst", ".tzst")


class Failed(Exception):
    def __init__(self, message, password=False):
        super().__init__(message)
        self.password = password


def safe(name):
    """The member as a relative path inside the target, or None if it would leave it."""
    parts = [p for p in name.replace("\\", "/").split("/") if p not in ("", ".")]
    if not parts or ".." in parts or name.startswith("/"):
        return None
    return "/".join(parts)


def is_tar(path):
    return path.lower().endswith(TARS)


def seven(args, password):
    done = subprocess.run(["7z", *args], input=(password + "\n").encode(), capture_output=True, timeout=600)
    out = done.stdout.decode("utf-8", "surrogateescape")
    if done.returncode:
        text = out + done.stderr.decode("utf-8", "replace")
        if "password" in text.lower():
            raise Failed("This archive needs a password." if not password else "That password did not work.", True)
        raise Failed("This archive can't be read.")
    return out


def listing(path, password):
    entries = {}
    encrypted = truncated = False

    def add(name, folder, size):
        clean = safe(name)
        if clean is None:
            return
        parts = clean.split("/")
        for depth in range(1, len(parts)):  # archives often leave parent folders out
            entries.setdefault("/".join(parts[:depth]), {"dir": True, "size": 0})
        entries[clean] = {"dir": folder, "size": size}

    if is_tar(path):
        with tarfile.open(path) as tar:
            for member in tar:
                add(member.name, member.isdir(), member.size)
                if len(entries) >= LIMIT:
                    truncated = True
                    break
    else:
        out = seven(["l", "-slt", "--", path], password)
        body = out.split("\n----------\n", 1)
        for block in (body[1] if len(body) > 1 else "").split("\n\n"):
            fields = dict(line.split(" = ", 1) for line in block.splitlines() if " = " in line)
            if "Path" not in fields:
                continue
            folder = fields.get("Folder") == "+" or fields.get("Attributes", "").startswith("D")
            add(fields["Path"], folder, int(fields.get("Size") or 0))
            encrypted |= fields.get("Encrypted") == "+"
            if len(entries) >= LIMIT:
                truncated = True
                break
    rows = [{"path": name, **info} for name, info in entries.items()]
    return {"entries": rows, "encrypted": encrypted, "truncated": truncated}


def free_name(path):
    stem, ext = os.path.splitext(path)
    candidate, n = path, 2
    while os.path.lexists(candidate):
        candidate, n = f"{stem} ({n}){ext}", n + 1
    return candidate


def prune(cache):
    """Drop week-old copies made for "open a file inside"."""
    if os.path.basename(cache) != "ii-archive":
        return
    for entry in os.scandir(cache):
        if entry.is_dir(follow_symlinks=False) and time.time() - entry.stat().st_mtime > 7 * 86400:
            shutil.rmtree(entry.path, ignore_errors=True)


def extract(path, dest, members, password):
    members = [m for m in (safe(m) for m in members) if m]
    if not members:
        raise Failed("Nothing to extract.")
    os.makedirs(dest, exist_ok=True)
    prune(os.path.dirname(dest))
    # unpack aside, then move only what was asked for: nothing is ever overwritten
    with tempfile.TemporaryDirectory(dir=dest, prefix=".ii-extract-") as stage:
        if is_tar(path):
            with tarfile.open(path) as tar:
                wanted = [m for m in tar if any((safe(m.name) or "") == w or (safe(m.name) or "").startswith(w + "/")
                                                for w in members)]
                tar.extractall(stage, members=wanted, filter="data")
        else:
            # -spd: member names are literal, never wildcards
            seven(["x", "-y", "-spd", f"-o{stage}", "--", path, *members], password)
        made = []
        root = os.path.realpath(stage)
        for member in members:
            source = os.path.join(stage, member)
            if not os.path.lexists(source) or not os.path.realpath(os.path.dirname(source)).startswith(root):
                continue
            target = os.path.join(dest, os.path.basename(member))
            if os.path.basename(os.path.dirname(dest)) != "ii-archive":
                target = free_name(target)
            elif os.path.isdir(target) and not os.path.islink(target):
                shutil.rmtree(target)  # opened before: replace the cached copy
            elif os.path.lexists(target):
                os.unlink(target)
            shutil.move(source, target)
            made.append(target)
    if not made:
        raise Failed("Nothing was extracted.")
    return {"made": made}


def main(argv):
    password = "" if sys.stdin.isatty() else sys.stdin.readline().rstrip("\n")
    try:
        if len(argv) == 2 and argv[0] == "list":
            result = listing(argv[1], password)
        elif len(argv) > 3 and argv[0] == "extract":
            result = extract(argv[1], argv[2], argv[3:], password)
        else:
            print(__doc__)
            return 2
        result["ok"] = True
    except Failed as why:
        result = {"ok": False, "error": str(why), "password": why.password}
    except (OSError, tarfile.TarError, subprocess.TimeoutExpired) as why:
        result = {"ok": False, "error": str(why), "password": False}
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
