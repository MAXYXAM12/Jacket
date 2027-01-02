"""R11 synthetic benchmark. No downloads or captured recordings."""
import json,sys,csv
from pathlib import Path
import numpy as np
from scipy.io import wavfile
from scipy.signal import butter,sosfilt
from R9Fixtures import sample,gains,SR
PRESETS = ["CIN-1","CTR-1","CTR-2","EXT-1","EXT-2","FID-1","FID-2","OUT-1"]
CASES = ["same_turn","same_band","drift_turn","drift_cross","turn","cross"]
def manifest():
    for suite,start,n in [("old",773191,16),("fresh",911301,4),("echo",911401,4)]:
        for case in CASES:
            for seed in range(start,start+n):
                yield suite,case,seed,seed==start
    for case in ("mono","wide","bass","phase"):
        for seed in range(911501,911504):
            yield "guard",case,seed,False

def stimuli(suite,case,seed):
    if suite=="guard":
        n=SR*2
        r=np.random.default_rng(seed)
        a=sosfilt(butter(4,[30,420 if case=="bass" else 7100],fs=SR,btype="bandpass",output="sos"),r.normal(size=(n,2)),axis=0)
        a*=.035/a.std()
        if case=="mono": a[:,1]=a[:,0]
        if case=="phase": a[:,1]=-a[:,0]
        x=a.astype("f")
        return x,np.zeros_like(x),np.zeros_like(x),x
    x,p,tr=sample(case,seed)
    if suite=="echo":
        # Test a new nuisance distribution. Three cross-channel reflections
        # plus a correlated low-frequency bed, kept outside the dry target.
        y=sum(tr)
        r=np.random.default_rng(seed+17)
        for d,g in [(379,.23),(831,-.16),(1655,.11)]:
            x[d:]+=g*y[:-d,::-1]
        bass=sosfilt(butter(4,[45,370],fs=SR,btype="bandpass",output="sos"),r.normal(size=len(x)))
        x+=(.012*bass/bass.std())[:,None]
    mono=np.column_stack([(t*gains(p[:,i])).sum(1) for i,t in enumerate(tr)])
    return x,p,mono,x-sum(tr)

def make(root):
    root.mkdir(parents=True,exist_ok=False)
    with (root/"cases.txt").open("w") as f:
        for suite,case,seed,export in manifest():
            key=f"{suite}-{case}-{seed}"
            d=root/key
            d.mkdir()
            print(key,file=f)
            x,p,mono,bg=stimuli(suite,case,seed)
            for tag,a in [("mix",x),("pan",p[::2560]),("mono",mono),("ambient",bg)]:
                a.astype("<f4").tofile(d/tag)
            wavfile.write(d/"mix.wav",SR,x.astype("f"))
            if export: (d/"export").touch()
    print("R11CHECK cases generated",len(list(manifest())))

def power(x):
    return np.sum(x*x)
def err(a,b):
    return np.sqrt(power(a-b)/max(1.e-24,power(b)))
def low(x):
    z=np.fft.rfft(x*np.hanning(len(x))[:,None],axis=0)
    hz=np.fft.rfftfreq(len(x),1/SR)
    return np.sum(abs(z[(hz>=20)&(hz<500)])**2)
def score(root):
    rows=[]
    for suite,case,seed,export in manifest():
        d=root/f"{suite}-{case}-{seed}"
        def get(key):
            a=np.fromfile(d/key,"<f4").reshape(-1,2).astype(float)
            assert np.isfinite(a).all()
            return a
        x=get("mix")
        target=x-get("ambient")
        solver,ctrl,anon,peak,t9,t11=(d/"info").read_text().split(",")
        row=dict(suite=suite,case=case,seed=seed,solver=solver,controls=int(ctrl),anonymous=int(anon),
                 closure=float(peak),sec9=float(t9),sec11=float(t11))
        if suite!="guard":
            row["dryMix"]=err(x,target)
            for name in ["direct"]+PRESETS:
                row["dry"+name]=err(get(name),target)
        y0=get("stereo")
        ref=get("reference")
        y9=get("r9")
        y11=get("r11")
        # Absolute relative waveform error (no fitting) and positive
        # least-squares scalar error. No channel-wise or delay fitting.
        def metrics(label,y):
            row["raw"+label]=err(y,ref)
            g=max(0.,np.sum(y*ref)/max(1e-25,power(y)))
            row["fit"+label]=err(y*g,ref)
            row["gain"+label]=10*np.log10(power(y)/power(ref))
        for label,y in [("stereo",y0),("R9",y9),("R11",y11)]: metrics(label,y)
        row["delta"]=err(y11,y9)
        row["lowBed"]=10*np.log10(low(get("bed"))/low(x))
        row["lowHQ"]=10*np.log10(low(y11)/low(y0))
        row["lowChange"]=10*np.log10(low(y11)/low(y9))
        row["peak11"]=np.max(abs(y11))
        if export:
            for name in PRESETS+["R10","R9","R11"]:
                hz,y=wavfile.read(d/(name+".wav"))
                assert hz==SR and len(y)>=len(x) and y.shape[1]==2 and np.isfinite(y).all()
                y=y.astype(float)[:len(x)]
                if name in ["R9","R11"]:
                    row["check"+name]=np.max(np.abs(y-(y9 if name=="R9" else y11)))
                metrics("app"+name,y)
        assert all(np.isfinite(v) for v in row.values() if not isinstance(v,str))
        rows.append(row)
    keys=list(dict.fromkeys(k for r in rows for k in r))
    with (root/"scores.csv").open("w") as f:
        w=csv.writer(f)
        for row in [keys]+[[format(r[k],".9g") if isinstance(r.get(k),float) else str(r.get(k,"")) for k in keys] for r in rows]:
            w.writerow(row)
            print("R11CSV",",".join(row))
    print("R11CHECK totals",len(rows),sum(bool(r["anonymous"]) for r in rows))
    assert len(rows)==156 and sum("checkR11" in r for r in rows)==18
    assert all(r["closure"]<1e-6 for r in rows)
    assert all(not r["anonymous"] for r in rows if r["suite"]=="guard")
    assert all(r["delta"]<1.e-5 for r in rows if not r["anonymous"])
    assert all(r.get("checkR11",0)<1.e-5 and r.get("checkR9",0)<1.e-5 for r in rows)

if __name__=="__main__":
    {"make":make,"score":score}[sys.argv[1]](Path(sys.argv[2]))

