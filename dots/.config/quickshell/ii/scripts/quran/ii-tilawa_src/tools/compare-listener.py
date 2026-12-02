import json,sys,math,collections
def load(p): return [json.loads(l) for l in open(p) if l.strip()]
a,b=load(sys.argv[1]),load(sys.argv[2])
assert len(a)==len(b),(len(a),len(b))
mx=collections.defaultdict(float); bad=collections.Counter()
def num(name,x,y,logp=False):
    if len(x)!=len(y): bad[name+":len"]+=1; return
    for u,v in zip(x,y):
        d=abs(math.exp(u)-math.exp(v)) if logp else abs(u-v)
        mx[name]=max(mx[name],d)
for i,(x,y) in enumerate(zip(a,b)):
    if (x is None)!=(y is None): bad["null-mismatch"]+=1; continue
    if x is None: continue
    px=[(p["p"],p["start"],p["end"]) for p in x["phonemes"]]; py=[(p["p"],p["start"],p["end"]) for p in y["phonemes"]]
    if px!=py: bad["phonemes"]+=1; print("phoneme diff chunk",i,px,py)
    for p,q in zip(x["phonemes"],y["phonemes"]): mx["phoneme.conf"]=max(mx["phoneme.conf"],abs(p["conf"]-q["conf"]))
    X,Y=x["posteriors"],y["posteriors"]
    if X["ids"]!=Y["ids"]: bad["post.ids"]+=1
    if (X["startFrame"],X["nFrames"])!=(Y["startFrame"],Y["nFrames"]): bad["post.span"]+=1
    num("post.probs",X["probs"],Y["probs"])
    hx,hy=x["heads"],y["heads"]
    if (hx["startFrame"],hx["nFrames"])!=(hy["startFrame"],hy["nFrames"]): bad["heads.span"]+=1
    num("heads.inter1(prob)",hx["inter1"],hy["inter1"],True); num("heads.snr(dB)",hx["snr"],hy["snr"])
    ax,ay=hx["aux"],hy["aux"]
    if (ax["startFrame"],ax["nFrames"])!=(ay["startFrame"],ay["nFrames"]): bad["aux.span"]+=1
    num("aux.timing(prob)",ax["timing"],ay["timing"],True)
    for k in ("gem","boundary","conf"): num("aux."+k,ax[k],ay[k])
print("structural mismatches:",dict(bad) or "none")
for k,v in sorted(mx.items()): print(f"  max diff {k}: {v:.5f}")
