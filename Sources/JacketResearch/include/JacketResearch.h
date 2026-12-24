#pragma once
#ifdef __cplusplus
extern "C" {
#endif
// In-place, full-rank weighted least squares for FIR design. Returns 1 on success.
int jacketSolveFIR(double *a, double *b, int rows, int cols, double *work, int capacity);

// Blend a covariance seed with a regularized spatial EM estimate, then
// conservatively subtract late energy. Bounded independent analysis windows.
int jacketRefineWindow(const float *left, const float *right, const float *seedL,
    const float *seedR, float *residualL, float *residualR, int length, double rate, int stabilizeCenter);
#ifdef __cplusplus
}
#endif
