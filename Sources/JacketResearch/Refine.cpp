#define ACCELERATE_NEW_LAPACK
#include "JacketResearch.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <vector>
#include <utility>
using namespace std;
namespace standardRate {
constexpr int LOGN=11;
#include "Refine.inc"
}
namespace doubleRate {
constexpr int LOGN=12;
#include "Refine.inc"
}
int jacketRefineWindow(const float *l,const float *r,const float *pl,const float *pr,
                       float *al,float *ar,int n,double rate,int stabilizeCenter,double focus,double transientProtection,int useNMF,int useWPE,int protectSustains) {
 return jacketRefineWindowLCR(l,r,pl,pr,al,ar,n,rate,stabilizeCenter,focus,transientProtection,useNMF,useWPE,protectSustains,nullptr);
}
void jacketAllocateCenter(float *left,float *right,float *candidate,int n,double strength) {
 if(!left || !right || !candidate || n<=0 || !isfinite(strength)) return;
 const double gain=clamp(strength,0.,1.);
 for(int i=0;i<n;i++) {
    const float c=float(candidate[i]*gain*M_SQRT2);
    const float shared=float(c*M_SQRT1_2);
    left[i]-=shared; right[i]-=shared; candidate[i]=c;
 }
}
int jacketRefineWindowLCR(const float *l,const float *r,const float *pl,const float *pr,
                       float *al,float *ar,int n,double rate,int stabilizeCenter,double focus,double transientProtection,int useNMF,int useWPE,int protectSustains,float *candidate) {
 return jacketRefineWindowProbe(l,r,pl,pr,al,ar,n,rate,stabilizeCenter,focus,transientProtection,useNMF,useWPE,protectSustains,candidate,nullptr);
}
int jacketRefineWindowProbe(const float *l,const float *r,const float *pl,const float *pr,
                       float *al,float *ar,int n,double rate,int stabilizeCenter,double focus,double transientProtection,int useNMF,int useWPE,int protectSustains,float *candidate,float *stages) {
 if(candidate && !useNMF) return 0;
 if(!l||!r||!pl||!pr||!al||!ar||n<=0||n>524288||!(rate>0)||!isfinite(rate)) return 0;
 // The Swift playback paths bypass this call altogether when both stages are off.
 if (!useNMF && !useWPE) {
   for(int i=0;i<n;i++) {
     al[i]=l[i]-pl[i]; ar[i]=r[i]-pr[i];
     if(!isfinite(al[i])||!isfinite(ar[i])) return 0;
   }
   return 1;
 }
 try { return (rate>65000?doubleRate::process:standardRate::process)(l,r,pl,pr,al,ar,n,stabilizeCenter,rate,focus,transientProtection,useNMF!=0,useWPE!=0,protectSustains!=0,candidate,stages,nullptr,false); }
 catch (...) {return 0;}
}
int jacketRefineWindowContinuous(const float *l,const float *r,const float *pl,const float *pr,
                       float *al,float *ar,int n,double rate,int stabilizeCenter,double focus,double transientProtection,
                       int useNMF,int useWPE,int protectSustains,float *candidate,const float *spatialPrior) {
 if(candidate && !useNMF) return 0;
 if(!l||!r||!pl||!pr||!al||!ar||n<=0||n>524288||!(rate>0)||!isfinite(rate)) return 0;
 if(spatialPrior==nullptr && !useNMF && !useWPE) {
   for(int i=0;i<n;i++) {
     al[i]=l[i]-pl[i]; ar[i]=r[i]-pr[i];
     if(!isfinite(al[i])||!isfinite(ar[i])) return 0;
   }
   return 1;
 }
 try { return (rate>65000?doubleRate::process:standardRate::process)(l,r,pl,pr,al,ar,n,stabilizeCenter,rate,focus,transientProtection,useNMF!=0,useWPE!=0,protectSustains!=0,candidate,nullptr,spatialPrior,true); }
 catch (...) {return 0;}
}
