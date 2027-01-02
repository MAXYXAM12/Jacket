from concurrent.futures import ProcessPoolExecutor
import os,sys,csv,hashlib
import numpy as np
sys.path.insert(0,'Jacket-Next-Lab-R9')
from bench9 import sample
from collision9 import infer
def evaluate(r):
    x,p,stems=sample(r['case'],int(r['seed']))
    assert hashlib.sha256(x.tobytes()+sum(stems).tobytes()).hexdigest()==r['sha256']
    model,_,path,seen=infer(x)
    t=p[::2560]; assert t.shape==path.shape
    u=np.abs(np.sort(t,axis=1)-np.sort(path,axis=1))*45
    ids=min(abs(path-t).mean(),abs(path-t[:,::-1]).mean())*45
    a,b=np.sort(path,axis=1).T
    return [r['case'],r['seed'],int(model.stats.get('identity_uncertain',False)),u.mean(),np.quantile(u,.95),ids,np.median(b-a),np.quantile(b-a,.1)]
if __name__=="__main__":
    with ProcessPoolExecutor(4) as pool:
        data=list(pool.map(evaluate,list(csv.DictReader(open('Jacket-Next-Lab-R9/v9/holdout.csv')))))
    with open('angle-errors.csv','w') as file:
        w=csv.writer(file);w.writerow('case seed uncertain angular_mae angular_p95 assigned_mae median_gap p10_gap'.split());w.writerows(data)
    import pandas as pd
    d=pd.read_csv('angle-errors.csv')
    print(d.groupby('case').median().to_string())
