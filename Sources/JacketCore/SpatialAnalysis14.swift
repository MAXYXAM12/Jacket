import Foundation
import Accelerate

/// Additional analysis windows only. All estimates share the center of
/// the synthesis frame, even at the beginning and end of a track.
final class MultiResolutionAnalysis {
    private final class Band {
        let size:Int, bins:Int, logN:vDSP_Length
        let plan:FFTSetupD
        let window:[Double]
        var l:[Double], r:[Double]
        // Only a short ring of outer products is retained for long windows.
        private var keys:[Int]
        private var spectra:[SIMD4<Double>]
        private let hop:Int
        var sum:[SIMD4<Double>]
        init?(size:Int, upperHz:Double, rate:Double,hop:Int) {
            self.hop=hop
            let slots=max(1,size/(2*hop)+1)
            keys = .init(repeating:Int.min,count:slots)
            self.size=size
            bins=min(size/2+1,Int(ceil(upperHz*Double(size)/rate))+2)
            logN=vDSP_Length(size.trailingZeroBitCount)
            guard let p=vDSP_create_fftsetupD(logN,FFTRadix(kFFTRadix2)) else { return nil }
            plan=p
            window=(0..<size).map { 0.5-0.5*cos(2*Double.pi*Double($0)/Double(size)) }
            l = .init(repeating:0,count:size); r=l
            spectra = .init(repeating:.zero,count:slots*bins)
            sum = .init(repeating:.zero,count:bins)
        }
        deinit { vDSP_destroy_fftsetupD(plan) }
        private func transform(_ a:inout [Double],_ b:inout [Double]) {
            a.withUnsafeMutableBufferPointer { x in b.withUnsafeMutableBufferPointer { y in
                var pair=DSPDoubleSplitComplex(realp:x.baseAddress!,imagp:y.baseAddress!)
                vDSP_fft_zipD(plan,&pair,1,logN,FFTDirection(FFT_FORWARD))
            }}
        }
        func read(center:Int,left:UnsafePointer<Float>,right:UnsafePointer<Float>,count:Int) {
            for k in 0..<bins { sum[k] = .zero }
            // Centered short-time averages suppress rank-one bias from a
            // single FFT. All weights are nonnegative to preserve PSD.
            let shift=size/4
            for step in -1...1 {
                let start=center-size/2+step*shift
                if start >= count || start+size <= 0 { continue }
                let slot=((start/hop)%keys.count+keys.count)%keys.count
                let index=slot*bins
                let weight=step==0 ? 2.0:1.0
                if keys[slot]==start {
                    for i in 0..<bins { sum[i]+=spectra[index+i]*weight }
                    continue
                }
                keys[slot]=start
                for i in 0..<size {
                    let j=start+i
                    if j>=0 && j<count {
                        l[i]=Double(left[j])*window[i]; r[i]=Double(right[j])*window[i]
                    } else { l[i]=0; r[i]=0 }
                }
                // Pack L+jR. Recover both real spectra by conjugate symmetry.
                transform(&l,&r)
                for i in 0..<bins {
                    let j=i==0 ? 0:size-i
                    let a=(l[i]+l[j])*0.5,b=(r[i]-r[j])*0.5
                    let c=(r[i]+r[j])*0.5,d=(l[j]-l[i])*0.5
                    let v=SIMD4(a*a+b*b,c*c+d*d,a*c+b*d,b*c-a*d)
                    spectra[index+i]=v
                    sum[i] += v*weight
                }
            }
        }
        func estimate(_ bin:Double)->StereoCovariance {
            let i=min(bins-1,Int(bin)), j=min(i+1,bins-1)
            let t=min(1,bin-Double(i))
            let v=sum[i]*(1-t)+sum[j]*t
            return StereoCovariance(ll:v[0],rr:v[1],crossReal:v[2],crossImag:v[3])
        }
    }
    private let low,mid,high:Band
    init?(rate:Double,n:Int) {
        guard let l=Band(size:4*n,upperHz:230,rate:rate,hop:n/4),
              let m=Band(size:2*n,upperHz:860,rate:rate,hop:n/4),
              let h=Band(size:n/4,upperHz:rate/2,rate:rate,hop:n/4) else { return nil }
        low=l; mid=m; high=h
    }
    func read(center:Int,left:UnsafePointer<Float>,right:UnsafePointer<Float>,count:Int) {
        for b in [low,mid,high] { b.read(center:center,left:left,right:right,count:count) }
    }
    func blend(_ base:StereoCovariance,k:Int,hz:Double,onset:Double)->StereoCovariance {
        func ramp(_ t:Double)->Double {
            let x=max(0,min(1,t)); return x*x*(3-2*x)
        }
        var result=base
        if hz<850 {
            let rise=ramp((hz-135)/90)
            let a=low.estimate(Double(k*4)), b=mid.estimate(Double(k*2))
            let weight=0.55*(1-ramp((hz-550)/300))*(1-0.95*onset)
            let v=a.normalized().mixed(with:b.normalized(),amount:rise)
            if (1-rise)*a.trace+rise*b.trace>1e-16 { result=base.mixed(with:v,amount:weight) }
        } else if hz>2800 {
            let q=high.estimate(Double(k)/4)
            let weight=(0.36+0.3*onset)*ramp((hz-2800)/1400)
            if q.trace>1e-16 { result=base.mixed(with:q.normalized(),amount:weight) }
        }
        return result
    }
}

/// Positive Hermitian minimum-displacement map between two 2x2 PSD
/// covariance matrices. The desired output preserves diagonal powers and
/// contracts complex coherence. Limit the movement on ill-conditioned bins.
public struct SpatialCovarianceMap {
    public let left,right,re,im:Double
    public init(_ input:StereoCovariance,amount:Double) {
        let x=input.normalized()
        let a=x.ll,b=x.rr,c=x.crossReal,d=x.crossImag
        let e=c*c+d*d, det=a*b-e
        let w=max(0,min(1,amount))
        guard input.trace>1e-18,det>1e-5,w>0,e>1e-12 else {
            left=1;right=1;re=0;im=0;return
        }
        let t=1-w
        let s=sqrt(max(0,(a*b-t*t*e)/det))
        let denom=sqrt(a*a+b*b+2*t*e+2*s*det)
        let l=(a+s*b)/denom-1, r=(b+s*a)/denom-1
        let f=(t-s)/denom
        let norm=abs(0.5*(l+r))+hypot(0.5*(l-r),f*sqrt(e))
        let limit=min(1,0.22/max(1e-18,norm))
        left=1+limit*l; right=1+limit*r; re=limit*f*c; im=limit*f*d
    }
    public func apply(_ x:SIMD4<Double>)->SIMD4<Double> {
        SIMD4(left*x[0]+re*x[2]-im*x[3],left*x[1]+re*x[3]+im*x[2],
              right*x[2]+re*x[0]+im*x[1],right*x[3]+re*x[1]-im*x[0])
    }
}

extension StereoCovariance {
    /// Derive residual covariance from two weighted, orthogonal inputs,
    /// applying the same local linear filter as the real samples. Use the
    /// original residual as the diffuse feed, never inject synthetic noise.
    func allocateSpatially(filter:PrimaryAmbientCovarianceFilter, input x:SIMD4<Double>,
                           keep:Double, confidence:Double, hz:Double, attack:Double,
                           focus:Double, amount:Double)->(Double,Double,Double,Double) {
        func primary(_ v:SIMD4<Double>)->(Double,Double,Double,Double) {
            focused(filter.apply(lr:v[0],li:v[1],rr:v[2],ri:v[3],preserve:keep,confidence:confidence),
                    hz:hz,attack:attack,strength:focus)
        }
        let p=primary(x)
        guard amount>0,hz>85,hz<17500,keep<0.999,contrast<0.999,
              min(ll,rr)>0.005,trace>1e-20 else { return p }
        func residue(_ v:SIMD4<Double>)->SIMD4<Double> {
            let z=primary(v)
            return v-SIMD4(z.0,z.1,z.2,z.3)
        }
        // Symmetric square root commutes with L/R swaps.
        let q=sqrt(max(0,ll*rr-crossReal*crossReal-crossImag*crossImag))
        let k=1/sqrt(trace+2*q)
        let a=residue(SIMD4(ll+q,0,crossReal,-crossImag)*k)
        let b=residue(SIMD4(crossReal,crossImag,rr+q,0)*k)
        func outer(_ v:SIMD4<Double>)->SIMD4<Double> {
            SIMD4(v[0]*v[0]+v[1]*v[1],v[2]*v[2]+v[3]*v[3],
                  v[0]*v[2]+v[1]*v[3],v[1]*v[2]-v[0]*v[3])
        }
        let v=outer(a)+outer(b)
        let residual=StereoCovariance(ll:v[0],rr:v[1],crossReal:v[2],crossImag:v[3])
        let band=min(1,(hz-85)/140)*min(1,(17500-hz)/5500)
        let evidence=4*contrast*(1-contrast)
        let weight=0.65*amount*band*evidence*(1-keep)*(1-attack)*(0.45+0.55*confidence)
        let map=SpatialCovarianceMap(residual,amount:weight)
        let y=x-map.apply(x-SIMD4(p.0,p.1,p.2,p.3))
        return (y[0],y[1],y[2],y[3])
    }
}
