#pragma once
#ifdef __cplusplus
extern "C" {
#endif
// Blend a covariance seed with a regularized spatial EM estimate, then
// conservatively subtract late energy. Bounded independent analysis windows.
int jacketRefineWindow(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate);
#ifdef __cplusplus
}
#endif
