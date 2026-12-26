#include "JacketResearch.h"
#include <atomic>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <new>
#include <vector>

namespace {
constexpr int half = 16, phases = 1024, taps = 2 * half;
constexpr double pi = 3.14159265358979323846;
struct Ring {
    const uint32_t capacity;
    std::vector<float> pcm;
    std::vector<double> kernel;
    std::atomic<uint64_t> written{0}, retired{0}, consumed{0}, dropped{0}, captureErrors{0}, signalFrames{0};
    // DSP worker only. Integer position never drifts through loss of double precision.
    uint64_t cursor = 0;
    double fraction = 0;
    explicit Ring(uint32_t c): capacity(c), pcm(size_t(c)*2), kernel(size_t(phases+1)*taps) {
        for (int p=0; p<=phases; ++p) {
            double sum = 0;
            for(int j=0; j<taps; ++j) {
                double x = j-(half-1)-double(p)/phases;
                double s = std::abs(x)<1e-12 ? 1 : std::sin(pi*x)/(pi*x);
                double win = std::abs(x)<half ? 0.42+0.5*std::cos(pi*x/half)+0.08*std::cos(2*pi*x/half) : 0;
                kernel[p*taps+j] = s*win; sum += s*win;
            }
            for(int j=0;j<taps;++j) kernel[p*taps+j] /= sum;
        }
    }
};
}
void *jacketLiveRingCreate(unsigned int capacity) {
    if(capacity<256 || capacity>1048576) return nullptr;
    try {return new Ring(capacity);} catch(...) { return nullptr; }
}
void jacketLiveRingDestroy(void *ring) {delete static_cast<Ring*>(ring);}
namespace {
int pushSamples(Ring &r,const float *left,const float *right,uint32_t stride,uint32_t n) {
    if(!left || !right || !n) return 0;
    auto w=r.written.load(std::memory_order_relaxed);
    auto rd=r.retired.load(std::memory_order_acquire);
    if(n>r.capacity || w-rd+n>r.capacity) {
        r.dropped.fetch_add(n,std::memory_order_relaxed); return 0;
    }
    uint32_t signal=0;
    for(uint32_t i=0;i<n;i++){
        auto j=((w+i)%r.capacity)*2; auto k=size_t(i)*stride;
        float l=std::isfinite(left[k])?left[k]:0, rr=std::isfinite(right[k])?right[k]:0;
        r.pcm[j]=l; r.pcm[j+1]=rr;
        signal += (std::abs(l)>1e-7f || std::abs(rr)>1e-7f);
    }
    r.written.store(w+n,std::memory_order_release);
    if(signal) r.signalFrames.fetch_add(signal,std::memory_order_relaxed);
    return 1;
}
}
int jacketLiveRingPush(void *ring,const float *samples,unsigned int n) {
    if(!samples) return 0;
    return pushSamples(*static_cast<Ring*>(ring),samples,samples+1,2,n);
}
int jacketLiveRingPushPlanar(void *ring,const float *left,const float *right,unsigned int n) {
    return pushSamples(*static_cast<Ring*>(ring),left,right,1,n);
}
unsigned long long jacketLiveRingWritten(void *ring){return static_cast<Ring*>(ring)->written.load(std::memory_order_acquire);}
unsigned long long jacketLiveRingSignalFrames(void *ring){return static_cast<Ring*>(ring)->signalFrames.load(std::memory_order_relaxed);}
unsigned int jacketLiveRingAvailable(void *ring){
    auto &r=*static_cast<Ring*>(ring);
    auto c=r.consumed.load(std::memory_order_acquire);
    auto w=r.written.load(std::memory_order_acquire);
    return uint32_t(w>=c ? std::min<uint64_t>(w-c,r.capacity) : 0);
}
unsigned long long jacketLiveRingDropped(void *ring){return static_cast<Ring*>(ring)->dropped.load(std::memory_order_relaxed);}
void jacketLiveRingMarkCaptureError(void *ring){static_cast<Ring*>(ring)->captureErrors.fetch_add(1,std::memory_order_relaxed);}
unsigned long long jacketLiveRingCaptureErrors(void *ring){return static_cast<Ring*>(ring)->captureErrors.load(std::memory_order_relaxed);}
int jacketLiveRingRead(void *ring,float *l,float *rr,unsigned int n,double ratio){
    auto &r=*static_cast<Ring*>(ring);
    if(!l || !rr || !n || !std::isfinite(ratio) || ratio<0.98 || ratio>1.02) return 0;
    auto w=r.written.load(std::memory_order_acquire);
    auto needed=uint64_t(std::floor(r.fraction+(n-1)*ratio))+half+1;
    if(w<r.cursor || w-r.cursor<needed) return 0;
    for(uint32_t i=0;i<n;i++){
        int p=int(std::llround(r.fraction*phases));
        const double *k=&r.kernel[p*taps]; double a=0,b=0;
        for(int j=0;j<taps;j++){
            int64_t off=j-(half-1);
            if(off<0 && r.cursor<uint64_t(-off)) continue;
            uint64_t index=(off<0?r.cursor-uint64_t(-off):r.cursor+uint64_t(off))%r.capacity*2;
            a+=r.pcm[index]*k[j]; b+=r.pcm[index+1]*k[j];
        }
        l[i]=float(a); rr[i]=float(b);
        r.fraction+=ratio; auto advance=uint64_t(r.fraction); r.cursor+=advance; r.fraction-=advance;
    }
    r.retired.store(r.cursor>half?r.cursor-half:0,std::memory_order_release);
    r.consumed.store(r.cursor,std::memory_order_release);
    return 1;
}
