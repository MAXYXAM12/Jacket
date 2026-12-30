import Foundation
import Accelerate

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
