#!/usr/bin/env python3
"""compare-selftest.py oracle.json ours.json : section-by-section diff of the leaf-module outputs."""
import json, sys
a, b = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
def eq(x, y):
    if isinstance(x, (int, float)) and isinstance(y, (int, float)) and not isinstance(x, bool):
        return x == y or abs(x - y) <= 1e-9 * (1 + abs(x))
    if isinstance(x, list) and isinstance(y, list): return len(x) == len(y) and all(eq(p, q) for p, q in zip(x, y))
    return x == y
bad = 0
for k in a:
    if k not in b: print(k, "MISSING"); bad += 1; continue
    if len(a[k]) != len(b[k]): print(k, "length", len(a[k]), len(b[k])); bad += 1
    diffs = [i for i, (x, y) in enumerate(zip(a[k], b[k])) if not eq(x, y)]
    print(f"{k}: {len(a[k])} items, {len(diffs)} differ")
    for i in diffs[:3]: print("   oracle", json.dumps(a[k][i], ensure_ascii=False)[:200], "\n   ours  ", json.dumps(b[k][i], ensure_ascii=False)[:200])
    bad += bool(diffs)
print("MATCH" if not bad else "DIFFERENCES")
