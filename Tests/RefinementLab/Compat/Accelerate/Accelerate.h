// Linux-only test adapter. Never included by the macOS package.
// Use serial FFTW complex transforms (both directions unscaled), BLAS and LAPACK.
#pragma once
#include <complex>
#include <vector>
using __LAPACK_int = int;
using __LAPACK_double_complex = std::complex<double>;
extern "C" {
void zposv_(char*,int*,int*,std::complex<double>*,int*,std::complex<double>*,int*,int*);
void cblas_dgemm(int,int,int,int,int,int,double,const double*,int,const double*,int,double,double*,int);
using Sample=double[2];
struct fftw_plan_s;
using fftw_plan=fftw_plan_s*;
fftw_plan fftw_plan_dft_1d(int,Sample*,Sample*,int,unsigned);
void fftw_destroy_plan(fftw_plan);
void fftw_execute(fftw_plan);
}
constexpr int CblasRowMajor=101,CblasNoTrans=111,CblasTrans=112;
constexpr int kFFTRadix2=2, FFT_FORWARD=-1, FFT_INVERSE=1;
struct DSPDoubleSplitComplex {double *realp,*imagp;};
struct SerialPlan {
    std::vector<std::complex<double>> samples;
    fftw_plan f,b;
    explicit SerialPlan(int n) : samples(n) {
        Sample *p=reinterpret_cast<Sample*>(samples.data());
        f=fftw_plan_dft_1d(n,p,p,-1,64);
        b=fftw_plan_dft_1d(n,p,p,1,64);
        if(!f || !b) throw std::bad_alloc();
    }
    ~SerialPlan() { fftw_destroy_plan(f); fftw_destroy_plan(b); }
};
using FFTSetupD=SerialPlan*;
inline FFTSetupD vDSP_create_fftsetupD(int logn,int) {return new SerialPlan(1<<logn);}
inline void vDSP_destroy_fftsetupD(FFTSetupD p) {delete p;}
inline void vDSP_fft_zipD(FFTSetupD p,DSPDoubleSplitComplex* x,int,int logn,int direction) {
    const int n=1<<logn;
    for(int i=0;i<n;++i) p->samples[i]={x->realp[i],x->imagp[i]};
    fftw_execute(direction==FFT_FORWARD?p->f:p->b);
    for(int i=0;i<n;++i){x->realp[i]=p->samples[i].real();x->imagp[i]=p->samples[i].imag();}
}
