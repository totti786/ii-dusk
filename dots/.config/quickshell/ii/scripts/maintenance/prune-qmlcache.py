#!/usr/bin/env python3
"""Prune Quickshell's compiled-QML cache (~/.cache/quickshell/qmlcache).

Qt names each entry after the SHA-1 of its source file's path and stores that path inside it,
so the cache only grows with new paths: scratch copies, test trees, old backups. Those entries
are never read again. This removes entries whose source file no longer exists.

Shell and app sources are served from a tmpfs (/run/user/<uid>/quickshell/vfs/<id>/...) that
only exists while that shell or app runs, and comes back under the same id. Those entries are
kept unless they are older than --vfs-days (an app not opened for that long recompiles once).

At most once per --every-hours (a stamp in the cache directory). Prints what it removed.
"""

import argparse
import os
import re
import sys
import time

URL = re.compile(rb"f\x00i\x00l\x00e\x00:\x00/\x00/\x00((?:[^\x00]\x00)+)")
VFS = re.compile(r"^/run/user/\d+/quickshell/vfs/")


def source_path(data: bytes):
    match = URL.search(data)
    return match.group(1).decode("utf-16-le", "replace") if match else None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--cache", default=os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "quickshell", "qmlcache"))
    parser.add_argument("--vfs-days", type=float, default=30)
    parser.add_argument("--every-hours", type=float, default=24)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if not os.path.isdir(args.cache):
        return 0
    stamp = os.path.join(args.cache, ".ii-pruned")
    now = time.time()
    try:
        if now - os.path.getmtime(stamp) < args.every_hours * 3600 and not args.dry_run:
            return 0
    except OSError:
        pass

    removed = freed = kept = 0
    vfs_cutoff = now - args.vfs_days * 86400
    for name in os.listdir(args.cache):
        if not (name.endswith(".qmlc") or name.endswith(".jsc")):
            continue
        path = os.path.join(args.cache, name)
        try:
            info = os.stat(path)
            with open(path, "rb") as file:
                source = source_path(file.read())
        except OSError:
            continue
        if source is None:
            stale = info.st_mtime < vfs_cutoff
        elif VFS.match(source):
            stale = info.st_mtime < vfs_cutoff
        else:
            stale = not os.path.exists(source)
        if not stale:
            kept += 1
            continue
        if not args.dry_run:
            try:
                os.remove(path)
            except OSError:
                continue
        removed += 1
        freed += info.st_size

    if not args.dry_run:
        with open(stamp, "w"):
            pass
    print(f"qmlcache: {'would remove' if args.dry_run else 'removed'} {removed} entries "
          f"({freed / 1048576:.0f} MB), kept {kept}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
