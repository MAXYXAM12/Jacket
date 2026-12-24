#define ACCELERATE_NEW_LAPACK
#include "JacketResearch.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <vector>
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
                       float *al,float *ar,int n,double rate,int stabilizeCenter) {
 if(!l||!r||!pl||!pr||!al||!ar||n<=0||n>524288||!(rate>0)) return 0;
 try { return (rate>65000?doubleRate::process:standardRate::process)(l,r,pl,pr,al,ar,n,stabilizeCenter); }
 catch (...) {return 0;}
}
