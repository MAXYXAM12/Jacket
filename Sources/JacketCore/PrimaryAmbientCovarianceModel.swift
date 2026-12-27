import Foundation
import JacketResearch

/// Two-channel Hermitian covariance: cross = E[L * conjugate(R)].
/// Shapes and model estimates are independent of an arbitrary overall scale.
public struct StereoCovariance: Sendable {
    public var ll: Double
    public var rr: Double
    public var crossReal: Double
    public var crossImag: Double
    public init(ll: Double, rr: Double, crossReal: Double = 0, crossImag: Double = 0) {
        self.ll = ll; self.rr = rr; self.crossReal = crossReal; self.crossImag = crossImag
    }
    public var trace: Double { ll + rr }
    /// Protect centered, in-phase bins by retaining their original stereo
    /// vector in front. Swap invariant, no modification of the source pan.
    public var centerWeight: Double {
        guard trace > 1e-20 else { return 0 }
        func ramp(_ x: Double) -> Double {
            let t = min(1,max(0,x))
            return t*t*(3-2*t)
        }
        let common = ramp((2 * crossReal / trace - 0.78) / 0.19)
        let centered = ramp((0.22 - abs(ll - rr) / trace) / 0.16)
        return common * centered
    }
    public var coherence: Double {
        let denom = sqrt(max(0, ll * rr))
        return denom > 1e-30 ? min(1, hypot(crossReal, crossImag) / denom) : 0
    }
    public var contrast: Double {
        trace > 1e-30 ? min(1, hypot(ll - rr, 2*hypot(crossReal,crossImag))/trace) : 0
    }
    public func normalized(trace target: Double = 1) -> Self {
        guard trace > 1e-30 else { return .init(ll: target/2, rr: target/2) }
        let g = target / trace
        return .init(ll: ll*g, rr: rr*g, crossReal: crossReal*g, crossImag: crossImag*g)
    }
    public func mixed(with other: Self, amount t: Double) -> Self {
        let w = min(1, max(0, t))
        return .init(ll: (1-w)*ll+w*other.ll, rr: (1-w)*rr+w*other.rr,
                     crossReal: (1-w)*crossReal+w*other.crossReal, crossImag: (1-w)*crossImag+w*other.crossImag)
    }
    /// PSD shape with trace two; bounded condition number makes the
    /// generalized estimator numerically and perceptually less extreme.
    public func regularizedAmbient() -> Self {
        let s = normalized(trace: 2)
        let l = max(0.28,min(1.72,s.ll))
        let r = 2-l
        let limit = 0.30*sqrt(l*r)
        let cross = hypot(s.crossReal,s.crossImag)
        let factor = cross > limit ? limit/cross : 1
        return .init(ll:l,rr:r,crossReal:s.crossReal*factor,crossImag:s.crossImag*factor)
    }
}

/// Model P = rank-one covariance + full-rank ambient shape. The maximum
/// ambient power keeping C_P positive semidefinite is the smaller generalized
/// eigenvalue. MWF is C_P C_X^-1. A scalar alternative minimizes aggregate
/// (both channels) squared error while leaving each bin's stereo ratio intact.
///
/// No external paper code is used. The closed-form 2x2 solver avoids an
/// unstable explicit matrix inverse even as C_X approaches rank one.
public struct PrimaryAmbientCovarianceFilter: Sendable {
    public let ambientAmount: Double // estimated ambient trace / mixture trace
    public let generalizedContrast: Double // normalized generalized eigenvalue gap
    public let llr: Double, lli: Double, lrr: Double, lri: Double
    public let rlr: Double, rli: Double, rrr: Double, rri: Double

    public init(mixture input: StereoCovariance, ambient shape: StereoCovariance,
                imagePreservation: Double = 0) {
        guard input.trace > 1e-20 else {
            ambientAmount = 0; generalizedContrast = 1; llr = 1; lli = 0; lrr = 0; lri = 0
            rlr = 0; rli = 0; rrr = 1; rri = 0; return
        }
        let x = input.normalized(), b = shape.regularizedAmbient()
        let a = x.ll, d = x.rr, c = x.crossReal, e = x.crossImag
        let u = b.ll, v = b.rr, z = b.crossReal, w = b.crossImag
        let detX = max(0,a*d-c*c-e*e)
        let detB = max(1e-12,u*v-z*z-w*w)
        let s = a*v+d*u-2*(c*z+e*w)
        // det(X-lambda B) = detX - lambda*s + lambda²*detB.
        // Stable smaller root, also gives lambda/detX without division.
        let discriminant = max(0,s*s-4*detB*detX)
        // Proportional covariances have a repeated generalized eigenvalue.
        // Avoid turning cancellation roundoff into a spurious foreground.
        let root = discriminant <= 64*Double.ulpOfOne*s*s ? 0 : sqrt(discriminant)
        let denom = s + root
        generalizedContrast = s > 1e-15 ? min(1,max(0,root/s)) : 0
        let ratio = denom > 1e-15 ? 2/denom : 0
        let lambda = max(0,min(0.5,ratio*detX))
        ambientAmount = 2*lambda
        let k = min(1,max(0,imagePreservation))
        let m = 1-k
        let scalar = k*(1-ambientAmount)
        // G = I - (lambda/detX) B adj(X). Matrix entries are complex;
        // unlike ordinary PCA the filter is not generally Hermitian.
        llr = m*(1-ratio*(u*d-z*c-w*e))+scalar
        lli = m*ratio*(w*c-z*e)
        lrr = m*ratio*(u*c-z*a)
        lri = m*ratio*(u*e-w*a)
        rlr = m*ratio*(v*c-z*d)
        rli = m*ratio*(-v*e+w*d)
        rrr = m*(1-ratio*(v*a-z*c-w*e))+scalar
        rri = m*ratio*(z*e-w*c)
    }

    /// Under a two-channel circular complex Gaussian isotropic null with
    /// independent snapshots, normalized squared eigengap has
    /// E[g²] = 1.5/(N+0.5). Overlap/weighted snapshots use an approximate
    /// effective count. This is a bias shrinkage prior, NOT a calibrated
    /// significance test for arbitrary music.
    public func foregroundConfidence(effectiveSamples n: Double, strength: Double) -> Double {
        let g = generalizedContrast
        let bias = min(0.75,1.5/(max(1,n)+0.5))
        let g2 = g*g
        let estimate = g2 > 1e-15 ? sqrt(max(0,(g2-bias)/(g2*(1-bias)))) : 0
        let amount = max(0,min(1,strength))
        return (1-amount)+amount*min(1,estimate)
    }

    public func apply(lr x: Double, li y: Double, rr u: Double, ri v: Double,
                      preserve p: Double = 0, confidence: Double = 1) -> (Double,Double,Double,Double) {
        let keep = max(0,min(1,p)), g = (1-keep)*max(0,min(1,confidence))
        return (
            keep*x + g*(llr*x-lli*y+lrr*u-lri*v),
            keep*y + g*(llr*y+lli*x+lrr*v+lri*u),
            keep*u + g*(rlr*x-rli*y+rrr*u-rri*v),
            keep*v + g*(rlr*y+rli*x+rrr*v+rri*u)
        )
    }
}

extension StereoCovariance {
    @inline(__always)
    func focused(_ p: (Double,Double,Double,Double), hz: Double, attack: Double,
                 strength: Double) -> (Double,Double,Double,Double) {
        guard strength > 0 else { return p }
        let m = jacketFocus(ll,rr,crossReal,crossImag,hz,attack,strength)
        return (m.left*p.0+m.cross*p.2, m.left*p.1+m.cross*p.3,
                m.cross*p.0+m.right*p.2, m.cross*p.1+m.right*p.3)
    }
}
