#!/usr/bin/env python3
"""Rust rule engine against imam.py on randomly damaged recitations: SEED CASES.
Run in an environment with quran-transcript==0.6.4, levenshtein, onnxruntime, numpy and faster-whisper, from a
directory holding hisn/ (a download of HisnLabs/tajweed-v2), uthmani.json ({"s:a": [words]}) and, for the rules, a
tajweed-ref.json."""
import sys,json,random,subprocess,os
sys.path.insert(0,'hisn'); import imam
from quran_transcript import Aya
u=json.load(open('uthmani.json')); keys=list(u)
random.seed(int(sys.argv[1]))
AL='ءبتثجحخدذرزسشصضطظعغفقكلمنهويااۦۥَُِڇں۾ننممَِ'
def mutate(p,words):
    h=list(p)
    for _ in range(random.randrange(0,9)):
        if not h: break
        i=random.randrange(len(h)); k=random.random()
        if k<.2: del h[i:i+random.randrange(1,4)]
        elif k<.35: h[i:i]=[random.choice(AL)]*random.randrange(1,3)
        elif k<.5: h[i]=random.choice(AL)
        elif k<.75:
            j=i
            while j<len(h) and h[j]==h[i]: j+=1
            h[i:j]=[h[i]]*max(0,(j-i)+random.choice([-3,-2,-1,1,2,3]))
        elif k<.82: del h[i:i+random.randrange(4,16)]
        elif k<.9: h[i:i]=h[max(0,i-random.randrange(4,14)):i]
        else: h[i]=random.choice('َُِ')
    return ''.join(h)
cases=[]
while len(cases)<int(sys.argv[2]):
    key=random.choice(keys); W=u[key]
    a=random.randrange(len(W)); b=random.randrange(a+1,min(len(W),a+14)+1)
    base=W[a:b]
    p=imam.expected(base).phonemes
    if b-a>3 and random.random()<.25:   # the reciter stops and restarts
        k=random.randrange(1,b-a); j=max(1,k-random.randrange(0,3))
        p=imam.expected(base[:k]).phonemes+imam.expected(base[j:]).phonemes
    h=mutate(p,base)
    if not h: continue
    pr=[random.choice([1,1,1,1,.9,.8,.65,.5,.25]) for _ in h]
    t=0.0; times=[]
    for i,c in enumerate(h+'x'):
        times.append(round(t,3)); t+=random.choice([.04,.06,.08,.1,.14,.2,.3])
    cases.append(dict(key=key,**{'from':a,'to':b},heard=h,probs=pr,times=times))
B=os.path.expanduser('~/Projects/ii-dusk/dots/.config/quickshell/ii/scripts/quran/ii-tilawa_src/target/release/ii-tilawa')
out=subprocess.run([B,'tajweed','--ref','tajweed-ref.json'],input='\n'.join(json.dumps(c,ensure_ascii=False) for c in cases)+'\n',capture_output=True,text=True)
if out.returncode: print(out.stderr[-2000:])
got=[json.loads(l) for l in out.stdout.splitlines()]
crashed=[];bad=[];nnotes=0;rules=set()
for c,g in zip(cases,got):
    W=u[c['key']][c['from']:c['to']]
    r=imam.recited(W,c['heard'])
    try: res=imam.listen(r,c['heard'],heard_probs=c['probs'],min_prob=.3,min_prob_jali=.7,langs=('en','ar'),heard_times=c['times'])
    except IndexError: crashed.append(c); continue
    want=[(w['index'],[(n['rule'],n['severity'],n['msg']['en'],n['msg']['ar']) for n in w['notes']]) for w in res]
    have=[(w['index'],[(n['rule'],n['severity'],n['en'],n['ar']) for n in w['notes']]) for w in g['words']]
    nnotes+=sum(len(x[1]) for x in want); rules|={n[0] for x in want for n in x[1]}
    if r.phonemes!=g['phonemes'] or want!=have: bad.append((c,r.phonemes,g['phonemes'],want,have))
print("cases",len(cases),"answered",len(got),"remarks",nnotes,"mismatching cases",len(bad),"python crashed",len(crashed))
print("rules seen",sorted(rules))
for c,pw,pg,w,h in bad[:3]:
    print(c['key'],c['from'],c['to'],'ph equal',pw==pg)
    if pw!=pg: print(pw,pg,sep='\n')
    for x,y in zip(w,h):
        if x!=y: print(' py',x,'\n rs',y); break
