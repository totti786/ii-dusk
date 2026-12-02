#!/usr/bin/env python3
"""Compare two event JSONL files (Node oracle vs ii-tilawa). Words, states and flags must match exactly; numbers within
a tolerance. Usage: compare-events.py oracle.jsonl ours.jsonl [--types position,checker]"""
import json, sys, math

def load(p, types):
    return [e for e in (json.loads(l) for l in open(p) if l.strip()) if e and e.get("type") in types]

def diff(a, b, path, errs, tol):
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b)):
            if k not in a or k not in b:
                errs.append(f"{path}.{k}: {'only oracle' if k in a else 'only ours'} ({a.get(k, b.get(k))!r})"); continue
            diff(a[k], b[k], f"{path}.{k}", errs, tol)
    elif isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b): errs.append(f"{path}: length {len(a)} vs {len(b)}"); return
        for i, (x, y) in enumerate(zip(a, b)): diff(x, y, f"{path}[{i}]", errs, tol)
    elif isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool):
        if not (a == b or abs(a - b) <= tol * (1 + abs(a))): errs.append(f"{path}: {a} vs {b}")
    elif a != b:
        errs.append(f"{path}: {a!r} vs {b!r}")

if __name__ == "__main__":
    types = {"position", "checker"}
    args = [x for x in sys.argv[1:] if not x.startswith("--")]
    if "--types" in sys.argv: types = set(sys.argv[sys.argv.index("--types") + 1].split(","))
    args = [x for x in args if x not in (",".join(sorted(types)),)]
    a, b = load(args[0], types), load(args[1], types)
    print(f"events: oracle {len(a)}, ours {len(b)}")
    bad = 0
    for i in range(max(len(a), len(b))):
        if i >= len(a) or i >= len(b):
            print(f"[{i}] only in {'ours' if i >= len(a) else 'oracle'}: {json.dumps((b if i >= len(a) else a)[i])[:300]}"); bad += 1; continue
        errs = []; diff(a[i], b[i], f"[{i}]", errs, 1e-6)
        if errs:
            bad += 1
            if bad <= 8: print("\n".join(errs[:6]))
    print("MATCH" if not bad else f"{bad} differing events")
