"""Read a downloaded R11 scores.csv with Python 3, NumPy and pandas."""
import sys
import numpy as np
import pandas as pd
from pathlib import Path
ROOT=Path(__file__).resolve().parent
presets="CIN-1 CTR-1 CTR-2 EXT-1 EXT-2 FID-1 FID-2 OUT-1".split()
d=pd.read_csv(Path(sys.argv[1]) if len(sys.argv)>1 else ROOT/"scores.csv")
assert len(d)==156 and not d.duplicated(["suite","case","seed"]).any()
sets={s:d[d.suite==s] for s in ["old","fresh","echo","guard"]}
old,fresh,echo,guard=sets.values()
app=d[d.checkR11.notna()]
assert len(app)==18 and (app.checkR11<1e-5).all()
assert (d.closure<1e-6).all()
assert (d.loc[d.anonymous==0,"delta"]<1e-5).all()
assert not guard.anonymous.any()
def paired(a,x,y):
    # Positive values favor y. Keep all six correlated conditions together.
    m=a[x].values-a[y].values
    k=np.unique(a.seed)
    groups=[m[a.seed.values==j] for j in k]
    boot=np.random.default_rng(20270103).integers(0,len(k),(10000,len(k)))
    if len(set(map(len,groups)))==1:
        v=np.median(np.array(groups)[boot],axis=(1,2))
    else:
        v=np.array([np.median(np.concatenate([groups[j] for j in b])) for b in boot])
    return [np.median(m),*np.quantile(v,[.025,.975]),(m>1e-6).sum(),(np.abs(m)<=1e-6).sum(),(m< -1e-6).sum()]
def summarize():
    for name,a in sets.items():
        print(name,len(a),"activated",sum(a.anonymous>0))
        if name!="guard":
            print(a[["dryMix","drydirect"]+["dry"+p for p in presets]].median().round(6).to_dict())
            for x,y in [("dryMix","drydirect"),("dryFID-2","drydirect"),("rawR9","rawR11"),("rawstereo","rawR11")]:
                print(x,y,np.round(paired(a,x,y),7))
        print(a[["rawstereo","rawR9","rawR11","fitR9","fitR11","lowHQ","lowChange"]].median().round(6).to_dict())
    print("Exports",app.filter(regex="^(fitapp|rawapp|gainapp|rawstereo|fitstereo)").median().round(6).to_dict())
    print("Max",d[["checkR9","checkR11","peak11","lowHQ","lowBed","lowChange","closure"]].abs().max().to_dict())
    print("Worst by change in error",d.assign(worse=d.rawR11-d.rawR9).nlargest(5,"worse")[["suite","case","seed","worse"]])
if __name__=="__main__":
    summarize()
