"""Synthetic pre-HRTF tests. Known primary seed, not a model of listening quality."""
import csv, ctypes as ct, sys
import numpy as np
lib = ct.CDLL(sys.argv[1])
vec = np.ctypeslib.ndpointer(dtype=np.float32, ndim=1, flags="C_CONTIGUOUS")
I,D = ct.c_int,ct.c_double
plain,split,allocate=lib.jacketRefineWindow,lib.jacketRefineWindowLCR,lib.jacketAllocateCenter
plain.argtypes=[vec]*6+[I,D,I,D,D,I,I,I]
split.argtypes=plain.argtypes+[vec]
allocate.argtypes=[vec]*3+[I,D]
allocate.restype=None
def rms(x):
    return np.sqrt(np.mean(x.astype(float)**2))
def tone(x,hz,t):
    sl=slice(len(t)//4,3*len(t)//4)
    return 2*np.mean(x[sl]*np.exp(-2j*np.pi*hz*t[sl]))
def fixtures(rate):
    t=np.arange(int(rate*.4))/rate
    def sin(hz): return .13*np.sin(2*np.pi*hz*t)
    a,b,c=sin(480),sin(860),sin(1230)
    z=a*0
    rng=np.random.default_rng(2411)
    hiss=rng.normal(size=(2,len(t)))*.017
    pan=np.linspace(-1,1,len(t))
    yield 'silence',[z,z]
    yield 'mono',[a,a]
    yield 'anti',[a,-a]
    yield 'hard_L',[a,z]
    yield 'hard_R',[z,b]
    yield 'offset',[a,.70*a]
    yield 'quadrature',[a,.13*np.cos(2*np.pi*480*t)]
    yield 'bass',[sin(60),sin(60)]
    yield 'two_sides',[b,c]
    yield 'three',[a+b,a+c]
    yield 'close_pair',[a,sin(490)]
    yield 'near_3Hz',[a,sin(483)]
    yield 'near_5Hz',[a,sin(485)]
    yield 'near_20Hz',[a,sin(500)]
    yield 'offset_near',[a,.92*a]
    yield 'sweep',[a*(1-pan),a*(1+pan)]
    yield 'noise',hiss
    yield 'impulse',[np.eye(1,len(t),len(t)//2)[0]*.3]*2
def test(x,rate,wpe,compare):
    out=np.empty_like(x)
    center=np.empty_like(x[0])
    args=[*x,*x,*out,len(center),rate,1,.7735,.90,1,wpe,0]
    assert split(*args,center)==1
    if compare:
        check=out.copy()
        assert plain(*args)==1 and np.array_equal(check,out)
    return out,center
if __name__ == "__main__":
    writer=csv.writer(sys.stdout,lineterminator='\n')
    writer.writerow('Hz fixture wpe extracted_fraction fold_peak C480_ratio phase_deg side_leakage_ratio symmetry_peak max_step'.split())
    for rate in (44100,48000,88200,96000):
     for name,channels in fixtures(rate):
      x=np.ascontiguousarray(channels,dtype=np.float32)
      t=np.arange(x.shape[1])/rate
      for wpe in (0,1):
        y,m=test(x,rate,wpe,name in ('three','mono','noise'))
        err=''
        if name in ('three','sweep','noise','close_pair'):
            yr,mr=test(x[::-1].copy(),rate,wpe,False)
            err=max(np.max(abs(m-mr)),np.max(abs(y-yr[::-1])))
            assert err<2e-6,(rate,name,wpe,err)
        # Mimic F's mid and side sends. L/R + ambient must reconstruct the input.
        mid=(y[0]+y[1])*.06
        side=(y[0]-y[1])*.225
        ambient=np.array([mid+side,mid-side])
        front=x-ambient
        peak=0.
        for gain in (0.,.35,.65,1.):
            f=front.copy(); center=m.copy()
            allocate(*f,center,len(t),gain)
            assert np.isfinite(center).all()
            if not gain: assert np.array_equal(f,front) and not center.any()
            fold=np.max(abs(f+center*np.float32(2**-.5)+ambient-x))
            peak=max(peak,fold)
            assert fold<2e-6,(name,fold)
        fraction=rms(m)/max(rms(x),1e-12)
        ratio=phase=leak=''
        if name in ('three','mono'):
            z=tone(m,480,t)/tone(x[0],480,t)
            ratio=abs(z);phase=np.angle(z,deg=True)
            leak=max(abs(tone(m,h,t)) for h in (860,1230))/.13
        writer.writerow([rate,name,wpe,fraction,peak,ratio,phase,leak,err,np.max(abs(np.diff(m)))])
        if name in ('anti','hard_L','hard_R','silence','offset'): assert fraction<1e-6
        if name=='mono': assert .90<ratio<1.01 and abs(phase)<1
        if name=='three': assert ratio>.80 and leak<.025 and abs(phase)<2
        if name in ('close_pair','impulse','two_sides','quadrature','noise'): assert fraction<.02,(rate,name,wpe,fraction)
        if name=='offset_near': assert fraction<.35,(rate,name,wpe,fraction)
        if name=='bass': assert fraction<.03
    print("PASS LCR 4 rates x 18 scenes x 2 refinement modes x 4 allocations",file=sys.stderr)
