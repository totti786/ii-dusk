#!/usr/bin/env python3
"""Make recitation takes with known mistakes by splicing a clean take at word boundaries.
Word boundaries come from the oracle's locked position events (a word's span ends when its event fires).
  make-takes.py <clean.wav> <events.jsonl> <outdir> <prefix>
Writes <prefix>-<variant>.wav for several omit / add / replace / repeat / skip variants."""
import array, json, sys, wave

def read(p):
    w = wave.open(p); assert w.getframerate() == 16000 and w.getnchannels() == 1 and w.getsampwidth() == 2
    a = array.array("h"); a.frombytes(w.readframes(w.getnframes())); return a

def write(p, a):
    w = wave.open(p, "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(a.tobytes()); w.close()

clean, events, outdir, prefix = sys.argv[1:5]
a = read(clean)
end = {}  # word number -> ms when it was reached
for l in open(events):
    e = json.loads(l)
    if e["type"] == "position" and e["state"] == "locked" and e["expected"] and not e.get("relocated"):
        end.setdefault(e["expected"]["word"], e["timeMs"])
words = sorted(end)
ms = lambda t: int(t * 16)
def seg(w):  # samples of word w: from the previous reached word's end to this word's end
    i = words.index(w); lo = end[words[i - 1]] if i else 0
    return ms(lo), ms(end[w])
def cat(*parts):
    r = array.array("h")
    for p in parts: r.extend(p)
    return r
def cut(lo_w, hi_w):  # remove words lo_w..hi_w
    return a[: seg(lo_w)[0]], a[seg(hi_w)[1]:]
mid = words[len(words) // 2]
def at(frac): return words[int(len(words) * frac)]
variants = {}
w = at(0.3); l, r = cut(w, w); variants["omit1"] = cat(l, r)
w = at(0.6); i = words.index(w); l, r = cut(w, words[i + 1]); variants["omit2"] = cat(l, r)
src = at(0.2); dst = at(0.5); variants["add"] = cat(a[: seg(dst)[1]], a[seg(src)[0]: seg(src)[1]], a[seg(dst)[1]:])
dstw = at(0.45); srcw = at(0.8); l, r = cut(dstw, dstw); variants["wrong"] = cat(l, a[seg(srcw)[0]: seg(srcw)[1]], r)
f, t = at(0.25), at(0.4); variants["repeat"] = cat(a[: seg(t)[1]], a[seg(f)[0]: seg(t)[1]], a[seg(t)[1]:])
f, t = at(0.35), at(0.6); l, r = cut(f, t); variants["skip"] = cat(l, r)
f = at(0.5); variants["tail"] = a[: seg(f)[1]]
for k, v in variants.items(): write(f"{outdir}/{prefix}-{k}.wav", v)
print(f"{prefix}: {len(words)} words, wrote {', '.join(variants)}")
