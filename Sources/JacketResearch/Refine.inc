using C=complex<double>;
using Vec=vector<double>;
const int N=1<<LOGN, F=N/2+1, H=N/4;
constexpr double eps=1e-17;
struct Pair {
 C l{},r{};
 Pair operator+(Pair y)const{return {l+y.l,r+y.r};}
 Pair operator-(Pair y)const{return {l-y.l,r-y.r};}
 Pair operator*(C x)const{return {l*x,r*x};}
 double e()const{return norm(l)+norm(r);}
 Pair ms()const{return {(l+r)*M_SQRT1_2,(l-r)*M_SQRT1_2};}
};
using Track=vector<Pair>;
struct Analysis {
 int n,t;
 Vec w,real,imag;
 FFTSetupD plan;
 Analysis(int length):n(length),t((n+N-H+H-1)/H),w(N),real(N),imag(N),plan(vDSP_create_fftsetupD(LOGN,kFFTRadix2)){
    if(!plan) throw std::bad_alloc();
    for(int i=0;i<N;++i)w[i]=sin(M_PI*i/N);
 }
 ~Analysis(){vDSP_destroy_fftsetupD(plan);}
 Track stft(const Track &x) {
   Track out(F*t);DSPDoubleSplitComplex v{real.data(),imag.data()};
   for(int m=0;m<t;m++)for(int ch=0;ch<2;ch++){
    int j=m*H-N+H;
    for(int i=0;i<N;i++,j++){real[i]=(j>=0&&j<n?(ch?x[j].r:x[j].l).real()*w[i]:0);imag[i]=0;}
    vDSP_fft_zipD(plan,&v,1,LOGN,FFT_FORWARD);
    for(int k=0;k<F;k++)(ch?out[m*F+k].r:out[m*F+k].l)=C(real[k],imag[k]);
   }
   return out;
 }
 Track istft(const Track &x) {
    Track y(n);DSPDoubleSplitComplex v{real.data(),imag.data()};
    for(int m=0;m<t;m++)for(int ch=0;ch<2;ch++){
      for(int k=0;k<F;k++){
        C z=ch?x[m*F+k].r:x[m*F+k].l;
        real[k]=z.real();imag[k]=k&&k<F-1?z.imag():0;
        if(k&&k<F-1){real[N-k]=real[k];imag[N-k]=-imag[k];}
      }
      vDSP_fft_zipD(plan,&v,1,LOGN,FFT_INVERSE);
      int j=m*H-N+H;
      for(int i=0;i<N;i++,j++)if(j>=0&&j<n)(ch?y[j].r:y[j].l)+=real[i]*w[i]/(2*N);
    }
    return y;
 }
};
struct Cov {
 double a=0,b=0;C c{};
 void add(Pair x,double w=1){a+=w*norm(x.l);b+=w*norm(x.r);c+=w*x.l*conj(x.r);}
 double tr()const{return a+b;}
 double contrast()const{return hypot(a-b,2*abs(c))/(tr()+eps);}
 Pair mul(Pair x)const{return {a*x.l+c*x.r,conj(c)*x.l+b*x.r};}
 Cov inv()const{double d=max(1e-48,a*b-norm(c));return {b/d,a/d,-c/d};}
};
C dot(Pair a,Pair b){return conj(a.l)*b.l+conj(a.r)*b.r;}
Track blend(const Track&x,const Track&y,double w){
 Track z(x.size());for(int i=0;i<(int)x.size();i++)z[i]=x[i]*(1-w)+y[i]*w;return z;
}
// Two-channel delayed weighted prediction error, per-bin batch least squares.
// Re-estimate variance using the previous residual. Diagonal loading stabilizes rank-deficient inputs.
Track wpe(const Track&x,int steps){
 const int D=4,K=5,M=2*K,skip=D+K-1;
 int t=int(x.size())/F;Track out=x;
 for(int k=0;k<F;k++) {
   double power=0;for(int m=0;m<t;m++)power+=x[m*F+k].e();
   if(power<1e-13)continue;
   vector<array<C,M>> z(t);
   for(int m=skip;m<t;m++)for(int j=0;j<K;j++){auto y=x[(m-D-j)*F+k];z[m][2*j]=y.l;z[m][2*j+1]=y.r;}
   for(int it=0;it<steps;it++){
    C a[M][M]{};Pair b[M]{};
    for(int m=skip;m<t;m++){
      int i=m*F+k;
      double wt=1./max(power*1e-4/t,out[i].e());
      for(int r=0;r<M;r++){
        C u=conj(z[m][r])*wt;
        b[r]=b[r]+x[i]*u;
        for(int j=0;j<=r;j++)a[r][j]+=u*z[m][j];
      }
    }
    double reg=0;for(int j=0;j<M;j++)reg+=a[j][j].real();
    // Accelerate complex Cholesky. LAPACK expects column-major storage.
    __LAPACK_int dim=M, count=2, info=0;
    C A[M*M]{}, B[2*M]{};
    for(int r=0;r<M;r++){
      for(int j=0;j<=r;j++)A[r+j*M]=a[r][j];
      A[r+r*M]+=max(eps,reg*0.001/M);
      B[r]=b[r].l; B[r+M]=b[r].r;
    }
    char uplo='L';
    zposv_(&uplo,&dim,&count,reinterpret_cast<__LAPACK_double_complex*>(A),&dim,
           reinterpret_cast<__LAPACK_double_complex*>(B),&dim,&info);
    if(info!=0) break;
    for(int j=0;j<M;j++) b[j]={B[j],B[j+M]};
    for(int m=skip;m<t;m++){
      Pair e=x[m*F+k];
      for(int j=0;j<M;j++)e=e-b[j]*z[m][j];
      out[m*F+k]=e;
    }
   }
 }
 return out;
}
// Low-rank nonnegative spectral prior. Multiplicative IS-divergence updates,
// initialized with differently emphasized intervals. A soft regularizer, not exact EM.
void nmf(Vec& v,int t){
 constexpr int K=4;
 vector<array<double,K>> w(F),h(t);
 for(int m=0;m<t;m++)for(int j=0;j<K;j++)h[m][j]=0.15+0.85*(m*K/t==j);
 cblas_dgemm(CblasRowMajor,CblasTrans,CblasNoTrans,F,K,t,1.0/t,
             v.data(),F,h.front().data(),K,0,w.front().data(),K);
 for(int step=0;step<3;step++){
  for(int axis=0;axis<2;axis++){
   auto& z=axis?w:h;
   vector<array<double,K>> up(z.size()),down(z.size());
   for(int m=0;m<t;m++)for(int f=0;f<F;f++){
    double g=eps;
    for(int j=0;j<K;j++)g+=w[f][j]*h[m][j];
    int a=axis?f:m;
    for(int j=0;j<K;j++){
     double d=(axis?h[m][j]:w[f][j])/g;
     up[a][j]+=d*v[m*F+f]/g; down[a][j]+=d;
    }
   }
   for(int a=0;a<(int)z.size();a++)for(int j=0;j<K;j++)z[a][j]*=sqrt((eps+up[a][j])/(eps+down[a][j]));
  }
 }
 for(int m=0;m<t;m++)for(int f=0;f<F;f++){
    double g=eps;for(int j=0;j<K;j++)g+=w[f][j]*h[m][j];
    double& p=v[m*F+f];p=pow(max(eps,p),0.72)*pow(g,0.28);
 }
}
Cov operator+(Cov x,Cov y){return {x.a+y.a,x.b+y.b,x.c+y.c};}
Cov operator*(Cov x,double y){return {x.a*y,x.b*y,x.c*y};}
double prod(Cov x,Cov y){return x.a*y.a+x.b*y.b+2*real(x.c*conj(y.c));}
Cov sandwich(Cov a,Cov b){
 Pair l=a.mul(b.mul({a.a,conj(a.c)})),r=a.mul(b.mul({a.c,a.b}));
 return {l.l.real(),r.r.real(),r.l};
}
Cov normShape(Cov c){return c*(1./max(eps,c.tr()));}
// Local complex Gaussian model for left, center, right and diffuse populations.
// Latent variable for each is a two-channel complex image. Full posterior second moments.
void em(const Track&x,const Track&seed,bool lowrank,auto emit){
 constexpr int J=4;
 int n=int(x.size()),t=n/F;
 array<Cov,J> init{{{0.97,0.03,0.12},{0.5,0.5,0.485},{0.03,0.97,0.12},{0.5,0.5,0}}};
 array<vector<Cov>,J> R;
 array<Vec,J> v;
 for(int j=0;j<J;j++){R[j].assign(F,init[j]);v[j].resize(n);}
 for(int i=0;i<n;i++){
   auto p=seed[i];double e=p.e(),a=(x[i]-p).e(),fl=1.e-4*(a+e)+eps;
   double pan=(norm(p.r)-norm(p.l))/(e+eps);
   v[0][i]=e*(0.025+max(0.,-pan))+fl;
   v[2][i]=e*(0.025+max(0.,pan))+fl;
   v[1][i]=e*(1.025-abs(pan))+fl;
   v[3][i]=a+fl;
 }
 Track y(n);
 for(int it=0;it<=5;it++){
  double cost=0;
  for(int f=0;f<F;f++){
   array<Cov,J> total{},inverse;
   for(int j=0;j<J;j++)inverse[j]=R[j][f].inv();
   for(int m=0;m<t;m++){
    int i=m*F+f;Cov mix{eps,eps,0};
    for(int j=0;j<J;j++)mix=mix+R[j][f]*v[j][i];
    Cov inv=mix.inv(); Pair z=inv.mul(x[i]);
    cost+=log(max(1e-48,mix.a*mix.b-norm(mix.c)))+dot(x[i],z).real();
    y[i]=x[i]-R[3][f].mul(z)*v[3][i];
    if(it==5)continue;
    for(int j=0;j<J;j++){
      Cov c=R[j][f]*v[j][i];
      Cov post=c+sandwich(c,inv)*(-1.);
      post.add(c.mul(z));
      double updated=max(eps,0.5*prod(inverse[j],post));
      v[j][i]=updated;
      total[j]=total[j]+post*(1./updated);
    }
   }
   if(it<5)for(int j=0;j<J;j++){
      Cov c=total[j]*(1./t);
      if(c.tr()<1e-9)continue;
      // Small shrinkage anchors class identities, including at silent frequencies.
      double weight=j==3?0.14:0.045;
      R[j][f]=normShape(c)*(1-weight)+init[j]*weight;
      for(int m=0;m<t;m++)v[j][m*F+f]*=c.tr();
   }
  }
  if(it==0||it==1||it==3||it==5)emit(it,y,cost/n);
  if(lowrank&&it<5)for(auto& power:v)nmf(power,t);
 }
}
// Restrict the predictor to directions and TF cells with foreground support.
// Orthogonal, sign-reversed and very uncertain estimates receive less subtraction.
Track subtractLate(const Track&X,const Track&P,const Track&W,double strength){
 int t=int(X.size())/F;Track y(X.size());
 for(int i=0;i<(int)X.size();i++){
    double px=0,xx=eps,dd=eps,pd=0;
    for(int k=max(-3,-(i/F));k<=min(3,t-1-i/F);k++){
      int j=i+k*F;auto z=X[j]-W[j];double u=4-abs(k);
      px+=u*dot(P[j],X[j]).real();xx+=u*X[j].e();dd+=u*z.e();pd+=u*dot(P[j],z).real();
    }
    double support=clamp(px/xx,0.,1.);
    double predict=clamp(pd/dd,0.,1.);
    double w=strength*support*predict;
    y[i]=P[i]-(X[i]-W[i])*w;
 }
 return y;
}

int process(const float *l,const float *r,const float *pl,const float *pr,
            float *al,float *ar,int n,int stabilizeCenter) {
 Analysis fft(n);
 Track input(n),seed(n);
 for(int i=0;i<n;i++){ input[i]={l[i],r[i]}; seed[i]={pl[i],pr[i]}; }
 auto x=fft.stft(input),p=fft.stft(seed);
 auto w=wpe(x,3);
 Track combo;
 em(x,p,true,[&](int step,const Track& y,double){
   if(step==5)combo=blend(p,y,0.5);
 });
 auto direct=subtractLate(x,combo,w,0.4);
 if(stabilizeCenter) {
   // Use local covariance, not a single sample or a track-wide balance.
   auto ramp=[](double t) { t=min(1.,max(0.,t)); return t*t*(3-2*t); };
   for(int i=0;i<int(x.size());i++){
     double ll=0,rr=0,cr=0;
     for(int j=-3;j<=3;j++){
       int k=i+j*F;
       if(k<0 || k>=int(x.size()))continue;
       ll+=norm(x[k].l);rr+=norm(x[k].r);cr+=real(x[k].l*conj(x[k].r));
     }
     if(ll+rr<=1e-20)continue;
     double keep=ramp((2*cr/(ll+rr)-0.78)/0.19)*ramp((0.22-abs(ll-rr)/(ll+rr))/0.16);
     direct[i]=direct[i]+(x[i]-direct[i])*keep;
   }
 }
 auto result=fft.istft(direct);
 for(int i=0;i<n;i++){
   al[i]=l[i]-result[i].l.real(); ar[i]=r[i]-result[i].r.real();
   if(!isfinite(al[i]) || !isfinite(ar[i]))return 0;
 }
 return 1;
}
