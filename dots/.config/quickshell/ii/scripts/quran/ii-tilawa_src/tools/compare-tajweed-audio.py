#!/usr/bin/env python3
"""Rust features and decoding against inference.py on stretches of recorded takes.
Run in an environment with quran-transcript==0.6.4, levenshtein, onnxruntime, numpy and faster-whisper, from a
directory holding hisn/ (a download of HisnLabs/tajweed-v2), uthmani.json ({"s:a": [words]}) and, for the rules, a
tajweed-ref.json."""
import sys,json,subprocess,os,wave,numpy as np
sys.path.insert(0,'hisn'); import inference
T=os.environ.get("TAKES","takes")+"/"
B=os.path.expanduser('~/Projects/ii-dusk/dots/.config/quickshell/ii/scripts/quran/ii-tilawa_src/target/release/ii-tilawa')
same=0;n=0
for name,a,b in (("kursi-tail",0,14),("kursi-tail",17.5,27.9),("kursi-wrong",17.5,29.8),("kursi-omit1",17.5,29.8),("fatihaf-wrong",0,25),("fatihaf-tail",3,9.7)):
    with wave.open(T+name+".wav") as f: x=np.frombuffer(f.readframes(f.getnframes()),'<i2').astype(np.float32)/32768
    h,_,_=inference.hear(x[int(a*16000):int(b*16000)],'hafs','onnx/model-fp32.onnx')
    o=subprocess.run([B,'tajweed','--ref','tajweed-ref.json','--model','hisn/onnx/model-fp32.onnx','--wav',T+name+".wav",'--surah','2','--ayah','255','--start',str(a),'--end',str(b)],capture_output=True,text=True)
    g=json.loads(o.stdout)['heard']; n+=1; same+=g==h
    print(name,a,b,'same' if g==h else 'DIFF', o.stderr.strip(), len(h))
    if g!=h: print(h,g,sep='\n')
print(same,'/',n)
