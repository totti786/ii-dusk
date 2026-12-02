#!/usr/bin/env python3
"""Precompute the expected Quran phonetic script for the tajweed check, so the helper needs no Python at run time.

  pip install quran-transcript==0.6.4 levenshtein   # 0.7 no longer tags the madd and qalqalah rules
  gen_tajweed_ref.py <dir holding HisnLabs/tajweed-v2's imam.py> <out.json> [--verify N]

For every word four forms are stored: inside a breath (m), opening one (s), closing one (e) and alone (a); only the
first and last word of a breath differ from the continuous reading. A form is [script, [[offset, length, rule, golden,
char], ...] (the tagged madd and qalqalah rules), 1 if a final nun vanishes into the next word]. Equal forms are null.
"""
import json, random, sys
from multiprocessing import Pool

sys.path.insert(0, sys.argv[1])
import imam
from quran_transcript import Aya


def forms(words):
    r = imam.expected(words)
    # the words must tile the script; where a mapping leaves a sound to no word (7:69), the following word takes it
    spans, end = [], 0
    for k, (a, z) in enumerate(r.spans):
        z = len(r.phonemes) if k == len(r.spans) - 1 else max(z, end)
        spans.append((end, z))
        end = z
    mp = imam.quran_phonetizer(' '.join(words), imam.default_moshaf(), remove_spaces=True).mappings
    pos, out = 0, []
    for k, w in enumerate(words):
        tail = mp[pos:pos + len(w)][-3:]
        v = any(m.deleted for m in tail) and (w.rstrip('ْۡ').endswith('ن') or any(c in w for c in 'ًࣰٌࣱٍࣲ'))
        pos += len(w) + 1
        a, z = spans[k]
        tagged = [[u.s - a, u.e - u.s, 'Qalqalah' if u.kind == 'qalqalah' else u.rule, u.golden, u.char]
                  for u in r.units if u.word == k and u.kind in ('madd', 'qalqalah')]
        out.append([r.phonemes[a:z], tagged, int(v)])
    return out


def ayah(job):
    key, words = job
    n = len(words)
    medial = forms(words)
    out = []
    for i in range(n):
        s = forms(words[i:i + 3])[0] if i else medial[0]
        lo = max(0, i - 2)
        e = forms(words[lo:i + 1])[-1] if i < n - 1 else medial[-1]
        a = forms([words[i]])[0]
        m = medial[i]
        out.append([m, None if s == m else s, None if e == m else e, None if a == m else a])
    return key, out


def compose(table, a, b):
    ph = []
    for i in range(a, b):
        m, s, e, al = table[i]
        f = (al or m) if b - a == 1 else (s or m) if i == a else (e or m) if i == b - 1 else m
        ph.append(f[0])
    return ''.join(ph)


if __name__ == '__main__':
    assert any(r.kind == 'qalqalah' for r in imam.expected(['أَحَدٌ']).units), 'this quran-transcript tags no tajweed rules'
    jobs = []
    for s in range(1, 115):
        for a in range(1, Aya(s, 1).get().num_ayat_in_sura + 1):
            jobs.append((f'{s}:{a}', Aya(s, a).get().uthmani.split(' ')))
    with Pool() as pool:
        table = dict(pool.map(ayah, jobs, chunksize=8))
    json.dump({'version': 1, 'source': 'quran-transcript 0.6.4 (MIT), rules of HisnLabs/tajweed-v2 imam.py (Apache-2.0)',
               'ayahs': {k: table[k] for k, _ in jobs}}, open(sys.argv[2], 'w'), ensure_ascii=False, separators=(',', ':'))
    if '--verify' in sys.argv:
        random.seed(7)
        bad = []
        for _ in range(int(sys.argv[sys.argv.index('--verify') + 1])):
            key, words = random.choice(jobs)
            a = random.randrange(len(words))
            b = random.randrange(a + 1, min(len(words), a + 25) + 1)
            want = imam.expected(words[a:b]).phonemes
            if compose(table[key], a, b) != want:
                bad.append((key, a, b, compose(table[key], a, b), want))
        print('verify mismatches', len(bad))
        for x in bad[:8]:
            print(x)
