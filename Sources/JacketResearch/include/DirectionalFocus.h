#pragma once
#include <math.h>

// Real principal-axis projector, used once at the last P/A estimate.
// Return a symmetric contraction I - g(I - vv^T). The complex primary
// keeps its component along v, the residual receives the complement.
// No per-bin state, allocation, or change of FFT size / latency.
typedef struct { double left, cross, right; } JacketFocusMatrix;
static inline double jacketRamp(double v) {
    v = fmin(1., fmax(0.,v));
    return v*v*(3.-2.*v);
}
static inline JacketFocusMatrix jacketFocus(double ll, double rr, double cr, double ci,
                                           double hz, double attack, double strength) {
    const JacketFocusMatrix identity = {1.,0.,1.};
    const double t = ll+rr;
    if (!(strength>0 && t>1e-20 && hz>90 && hz<8500 && cr>0)) return identity;
    const double d = (ll-rr)/t, c = 2.*cr/t, q = 2.*ci/t;
    // Reject single coherent sources (including delayed stereo), strong
    // quadrature, hard pans, and bins without a reliable common direction.
    const double spread = 1.-d*d-c*c-q*q;
    if (c<=0.82 || spread<=0.0002 || spread>=0.24 || fabs(q)>=0.45) return identity;
    // A substantial second eigenvalue can represent two nearby sources.
    // Back off smoothly instead of collapsing both onto the louder one.
    const double reliability = jacketRamp((c-.82)/.12) * jacketRamp((spread-.0002)/.018)
                             * jacketRamp((.24-spread)/.11)
                             * jacketRamp((.45-fabs(q))/.33);
    const double band = jacketRamp((hz-90.)/110.) * jacketRamp((8500.-hz)/5000.);
    const double g = .90*fmin(1.,strength)*band*reliability*(1.-jacketRamp(attack));
    const double gap = sqrt(d*d+c*c);
    const JacketFocusMatrix m = {1.-.5*g*(1.-d/gap), .5*g*c/gap, 1.-.5*g*(1.+d/gap)};
    return m;
}
