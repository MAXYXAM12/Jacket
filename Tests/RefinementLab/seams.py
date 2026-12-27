"""Replay the 384/344/40-hop macOS publication geometry on a synthetic track.
This exercises the compiled DSP and a Python model of Swift commit boundaries.
"""
import sys, csv
import numpy as np
from lcr import test, rms, allocate
writer=csv.writer(sys.stdout,lineterminator='\n')
writer.writerow(['rate','count','prefix_end','max_fold_error','max_join_step','mono_C_RMS_difference_dB','suffix_length'])
for rate,hop in [(48000,512),(96000,1024)]:
    length,step,overlap=384*hop,344*hop,40*hop
    n=length+step+17
    t=np.arange(n)/rate
    a=.12*np.sin(2*np.pi*480*t)
    x=np.array([a+.06*np.sin(2*np.pi*h*t) for h in (860,1230)],dtype=np.float32)
    y=np.full_like(x,np.nan)
    c=np.full(n,np.nan,dtype=np.float32)
    published=[]
    for first in range(0,n,step):
        last=min(n,first+length)
        out,mid=test(x[:,first:last].copy(),rate,1,False)
        end=last if last==n else first+step
        old=overlap if first else 0
        if old:
            w=(.5-.5*np.cos(np.pi*np.arange(old)/overlap)).astype(np.float32)
            idx=slice(first,first+old)
            c[idx]+=w*(mid[:old]-c[idx])
            y[:,idx]+=w*(out[:,:old]-y[:,idx])
        c[first+old:last]=mid[old:]
        y[:,first+old:last]=out[:,old:]
        published.append(c[first:end].copy())
        if last==n: break
    assert np.array_equal(np.concatenate(published),c)
    f=x-y
    allocate(*f,c,n,.65)
    error=np.max(abs(f+c*np.float32(2**-.5)+y-x))
    # Compare the stable common tone's amplitude inside and before the seam.
    sl=slice(step,step+overlap)
    ref=slice(step-overlap,step)
    jump=max(abs(c[k]-c[k-1]) for k in (step,step+overlap,2*step))
    delta=20*np.log10(rms(c[sl])/rms(c[ref]))
    writer.writerow([rate,n,step,error,jump,delta,n-2*step])
    assert error<2e-6 and jump<.015 and abs(delta)<.15
print('PASS overlap reconstruction, synthetic centre amplitude and prefix stability',file=sys.stderr)
