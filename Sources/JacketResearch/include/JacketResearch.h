#pragma once
#include "DirectionalFocus.h"
#ifdef __cplusplus
extern "C" {
#endif
// In-place, full-rank weighted least squares for FIR design. Returns 1 on success.
int jacketSolveFIR(double *a, double *b, int rows, int cols, double *work, int capacity);

// Blend a covariance seed with a regularized spatial EM estimate, then
// conservatively subtract late energy. Bounded independent analysis windows.
int jacketRefineWindow(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate, int stabilizeCenter,
    double focus, double transientProtection, int useNMF, int useWPE, int protectSustains);
// Same ambient result as jacketRefineWindow. The optional mono candidate is
// unscaled and must travel through the same crossfade as the residual.
// Optional planar foreground snapshots [post-EM L,R, post-WPE L,R], 4*length floats.
int jacketRefineWindowProbe(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate, int stabilizeCenter,
    double focus, double transientProtection, int useNMF, int useWPE, int protectSustains, float *candidate, float *stages);
int jacketRefineWindowLCR(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate, int stabilizeCenter,
    double focus, double transientProtection, int useNMF, int useWPE, int protectSustains, float *candidate);
// E3 continuous refinement: spatial-posterior NMF activation init and label anchor
// plus harmonic-prior WPE modulation. `spatialPrior` has 4 floats (L, C, R, diffuse)
// per C++ STFT frame m = 0..t-1, t = (length + N - 1) / H with N = 2048 (rate<=65000)
// else 4096 and H = N/4. Pass NULL to disable prior hinting.
int jacketRefineWindowContinuous(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate, int stabilizeCenter,
    double focus, double transientProtection, int useNMF, int useWPE, int protectSustains,
    float *candidate, const float *spatialPrior);
// Final front order is L,R,C. Fold C down with 1/sqrt(2) on each side.
void jacketAllocateCenter(float *left,float *right,float *candidate,int length,double strength);
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif
// Single producer (CoreAudio callback), single consumer (DSP worker).
void *jacketLiveRingCreate(unsigned int capacity);
void jacketLiveRingDestroy(void *ring);
int jacketLiveRingPush(void *ring, const float *interleaved, unsigned int frames);
int jacketLiveRingPushPlanar(void *ring, const float *left, const float *right, unsigned int frames);
unsigned long long jacketLiveRingWritten(void *ring);
unsigned long long jacketLiveRingSignalFrames(void *ring);
unsigned int jacketLiveRingAvailable(void *ring);
unsigned long long jacketLiveRingDropped(void *ring);
void jacketLiveRingMarkCaptureError(void *ring);
unsigned long long jacketLiveRingCaptureErrors(void *ring);
// Symmetric windowed-sinc fractional resampling. False means no progress.
int jacketLiveRingRead(void *ring, float *left, float *right, unsigned int frames, double ratio);
#ifdef __cplusplus
}
#endif
