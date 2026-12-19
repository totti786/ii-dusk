"""Gradium's Phonon voice catalog, read from the local Hugging Face cache (no network)."""
import json
import os
from pathlib import Path


def cache_root():
    base = os.environ.get("HF_HOME")
    return Path(base) / "hub" if base else Path.home() / ".cache/huggingface/hub"


def snapshot(repo="models--gradium--phonon-voices"):
    refs = cache_root() / repo / "snapshots"
    if not refs.is_dir():
        return None
    shots = sorted(refs.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True)
    return shots[0] if shots else None


def voices(lang="ar"):
    shot = snapshot()
    if shot is None or not (shot / "voices.jsonl").is_file():
        return []
    found = []
    for line in (shot / "voices.jsonl").read_text().splitlines():
        try:
            item = json.loads(line)
        except ValueError:
            continue
        if item.get("language") != lang:
            continue
        found.append({"name": item["name"], "description": item.get("description", ""),
                      "gender": item.get("gender", ""), "cached": (shot / item["filename"]).exists()})
    return found
