"""Offline refinement regression. Synthetic signals only, no HRTF or music files."""
import sys, csv, ctypes as ct, numpy as np
from pathlib import Path
vec = np.ctypeslib.ndpointer(dtype=np.float32, ndim=1, flags="C_CONTIGUOUS")
def bind(path, old=False):
    f=ct.CDLL(str(Path(path).resolve())).jacketRefineWindow
    f.argtypes=[vec]*6+[ct.c_int,ct.c_double,ct.c_int,ct.c_double,ct.c_double]+([] if old else [ct.c_int]*3)
    f.restype=ct.c_int
    return f
new=bind(sys.argv[1])
old=bind(sys.argv[2],True) if len(sys.argv)>2 else None
def run(f,inp,seed,rate,mode,protect=1,focus=.85*(1-.30**2)):
    out=np.empty_like(inp)
    args=[*inp,*seed,*out,inp.shape[1],rate,protect,focus,.9]
    if f is new: args.extend([mode&1,(mode>>1)&1,(mode>>2)&1])
    if f(*args)!=1 or not np.isfinite(out).all(): raise RuntimeError('bad output')
    return out
def rms(x): return np.sqrt(np.mean(np.square(x,dtype=np.float64)))
def db(delta,ref): return round(20*np.log10(max(1e-12,rms(delta)/max(1e-12,rms(ref)))),4)
def fixtures(rate):
    n=int(.65*rate)+17
    t=np.arange(n)/rate
    rng=np.random.default_rng(130)
    env=np.clip(t/.01,0,1)*np.exp(-1.2*t)
    h=env*sum(.11*np.sin(2*np.pi*231.7*k*t)/k for k in range(1,7))
    tone=np.array([h,.45*h])
    clicks=np.zeros_like(t)
    clicks[::int(.093*rate)]=.28
    z=rng.normal(size=n)
    a=np.array([.13*z,.05*z])
    bed=rng.normal(size=(2,n))*.025
    echo=np.zeros_like(a)
    for j in range(1,7):
        k=int((.061*j+.0013*(j%3))*rate)
        echo[:,k:]+=.38*.7**(j-1)*a[::(-1 if j%2 else 1),:-k]
    yield 'silence',tone*0,tone*0,tone*0
    yield 'mono',np.array([h,h]),np.array([h,h]),np.array([h,h])
    yield 'dry_harmonic',tone,tone,tone
    yield 'impulses',np.array([clicks,-.3*clicks]),np.array([clicks,-.3*clicks]),np.array([clicks,-.3*clicks])
    yield 'reflections',a+echo+bed,a+.48*echo+.12*bed,a
    yield 'overlap',tone+tone[::-1]*.4+bed,tone+tone[::-1]*.4+.25*bed,tone+tone[::-1]*.4
    # One instrument stops; delayed, spectrally similar reflections continue.
    dry=tone*np.minimum(1.,np.maximum(0.,(.29-t)/.015))
    tail=np.zeros_like(dry)
    for j in range(1,14):
        k=int((.034*j+.001*j%0.0035)*rate)
        tail[:,k:]+=.35*.86**(j-1)*dry[::(-1 if j%2 else 1),:-k]
    yield 'tonal_tail',dry+tail,dry+.65*tail,dry
    # Independent pitched sources with different envelopes and asymmetric panning.
    b=.085*np.sin(2*np.pi*(325*t+17*t*t))*np.sin(5*np.pi*t)**2
    mixed=tone+np.array([.27*b,b])
    yield 'duet',mixed+bed,mixed+.28*bed,mixed
writer=csv.writer(sys.stdout,lineterminator='\n')
writer.writerow(['rate','fixture','mode','relative_dry_error_db_floor_-240','residual_rms','reconstruction_peak','legacy_peak_delta','late_front_vs_input_db_after_310ms','attack_error_db_first_60ms'])
for rate in [44100,48000,88200,96000]:
    for name,x,p,truth in fixtures(rate):
        x,p,truth=[np.ascontiguousarray(y,dtype=np.float32) for y in [x,p,truth]]
        outputs=[]
        for m,label in zip([0,1,2,3,6,7],['base','nmf','wpe','both','wpe_guard','both_guard']):
            a=run(new,x,p,rate,m)
            if not m: assert np.array_equal(a,x-p)
            if name=='silence': assert not a.any()
            if name=='mono': assert np.max(abs(a))<1e-6
            if name=='overlap':
                mirror=run(new,x[::-1].copy(),p[::-1].copy(),rate,m)
                assert np.max(abs(a-mirror[::-1]))<2e-6
            delta=''
            if m==3 and old:
                delta=float(np.max(abs(a-run(old,x,p,rate,m))))
                assert delta<1e-7
            front=x-a
            err=float(np.max(abs(front+a-x)))
            assert err<1e-6
            late=slice(int(rate*.31),None)
            attack=slice(None,int(rate*.06))
            tail_db=db(front[:,late],x[:,late]) if name=='tonal_tail' else ''
            attack_db=db((front-truth)[:,attack],truth[:,attack]) if name!='silence' else ''
            writer.writerow([rate,name,label,db(front-truth,truth),float(rms(a)),err,delta,tail_db,attack_db])
            outputs.append(a)
        if name=='dry_harmonic':
            for j in (2,3): assert rms(outputs[j+2])<.35*rms(outputs[j])
        if name=='reflections':
            for j in (2,3): assert rms(outputs[j+2]-outputs[j])<.02*rms(x)
            assert all(rms(outputs[i]-outputs[j])>1e-6 for i in range(4) for j in range(i))
print('PASS  4 rates × 8 fixtures × 6 conditions',file=sys.stderr)
