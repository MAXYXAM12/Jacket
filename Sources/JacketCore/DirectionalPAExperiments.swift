import Foundation

/// Opt-in calibration of actual point-send pairs. Keeps the primary and
/// pre-render P+A plane unchanged. The bounded positive matrix preserves
/// pair powers at its estimate; it does not promise post-HRTF width.
public struct DirectionalSendCovariance {
    private struct Pair {
        // (left variance, right variance, real cross covariance).
        var estimate = SIMD3<Double>(repeating: 0)
        var current = SIMD3<Double>(1,1,0)
        var target = SIMD3<Double>(1,1,0)
        mutating func push(_ l: Float, _ r: Float, alpha: Double, slew: Double,
                           strength: Double, update: Bool) -> SIMD2<Float> {
            let x = Double(l), y = Double(r)
            if !x.isFinite || !y.isFinite { return SIMD2(l,r) }
            estimate += alpha * (SIMD3(x*x,y*y,x*y) - estimate)
            if update {
                target = DirectionalSendCovariance.calibrate(estimate,strength:strength)
            }
            current += slew * (target-current)
            return SIMD2(Float(current[0]*x+current[2]*y),Float(current[1]*y+current[2]*x))
        }
    }

    private var near = Pair(), far = Pair()
    private let alpha, slew, strength: Double
    private var counter = 0
    public init(rate: Double, strength: Double) {
        let rate = rate.isFinite && rate > 0 ? rate : 48_000
        alpha = -expm1(-1/(0.125*rate))
        slew = -expm1(-1/(0.035*rate))
        self.strength = strength.isFinite ? min(1,max(0,strength)) : 0
    }

    public mutating func process(_ x: SIMD4<Float>) -> SIMD4<Float> {
        guard strength > 0 else { return x }
        counter = (counter+1) % 128
        let a = near.push(x[0],x[1],alpha:alpha,slew:slew,strength:strength,update:counter==0)
        let b = far.push(x[2],x[3],alpha:alpha,slew:slew,strength:strength,update:counter==0)
        return SIMD4(a[0],a[1],b[0],b[1])
    }

    public static func transformed(_ c: SIMD3<Double>, by m: SIMD3<Double>) -> SIMD3<Double> {
        let (a,b,k) = (c[0],c[1],c[2])
        let (l,r,z) = (m[0],m[1],m[2])
        let zz = z*z
        return SIMD3(l*l*a+zz*b+2*l*z*k, zz*a+r*r*b+2*r*z*k,
                     l*z*a+z*r*b+(l*r+zz)*k)
    }

    public static func calibrate(_ c: SIMD3<Double>, strength: Double) -> SIMD3<Double> {
        let identity = SIMD3<Double>(1,1,0)
        guard strength.isFinite, strength > 0,
              c[0].isFinite,c[1].isFinite,c[2].isFinite else { return identity }
        let sum = c[0]+c[1]
        guard sum > 1e-14, min(c[0],c[1]) > 0.04*sum else { return identity }
        let p = c/sum
        let (a,b,k) = (p[0],p[1],p[2])
        let det = a*b-k*k, rho = abs(k)/sqrt(a*b)
        guard det > 1e-5, rho > 0.12, rho < 0.94 else { return identity }
        // Contract magnitude gently without flattening the input image.
        let shrink = 0.24 * min(1,strength) * min(1,(0.94-rho)/0.20)
        let u = 1-shrink
        let s = sqrt((a*b-u*u*k*k)/det)
        let d = sqrt(a*a+b*b+2*u*k*k+2*s*det)
        let full = SIMD3((a+s*b)/d,(b+s*a)/d,(u-s)*k/d)
        let delta = full-identity
        let norm = abs(0.5*(delta[0]+delta[1]))+hypot(0.5*(delta[0]-delta[1]),delta[2])
        let m = identity + min(1,0.10/max(norm,1e-12))*delta
        let y = transformed(p,by:m)
        guard y[0] > 0, y[1] > 0, abs(y[0]-a) <= 0.01*a, abs(y[1]-b) <= 0.01*b,
              abs(y[2])/sqrt(y[0]*y[1]) < rho-1e-3 else { return identity }
        return m
    }
}

/// Laboratory-only five-angle allocation with a fixed complementary stereo
/// fold. Not a source separator or a wired five-node binaural renderer.
public enum FiveDirectionPrimary {
    public static let angles: [Double] = [-60,-30,0,30,60]

    public struct Sends {
        public let farLeft, leftMid, center, rightMid, farRight: Double
        public var stereo: SIMD2<Double> {
            SIMD2(farLeft+0.75*leftMid+0.50*center+0.25*rightMid,
                  farRight+0.25*leftMid+0.50*center+0.75*rightMid)
        }
    }

    public static func allocate(_ x: SIMD2<Double>, pan: Double, confidence: Double) -> Sends {
        let pass = Sends(farLeft:x[0],leftMid:0,center:0,rightMid:0,farRight:x[1])
        guard pan.isFinite,confidence.isFinite,confidence > 0.2, x[0].isFinite,x[1].isFinite,
              x[0]*x[1] > 0 else { return pass }
        let position = max(-1,min(1,pan))*2
        let lo = Int(floor(position))
        var shares = SIMD3<Double>(repeating:0)
        // The two adjacent candidates receive continuous gains; at ±60° the
        // nominal share belongs to its existing outer stereo node.
        let part = min(1,max(0,position-Double(lo)))
        if (-1...1).contains(lo) { shares[lo+1] += (1-part) }
        if (-1...1).contains(lo+1) { shares[lo+2] += part }
        let a = shares[0], b = shares[1], c = shares[2]
        let foldL = 0.75*a+0.50*b+0.25*c
        let foldR = 0.25*a+0.50*b+0.75*c
        let budget = min(abs(x[0])/max(1e-12,foldL),abs(x[1])/max(1e-12,foldR))
        // Charge interior sends against available same-sign dry samples.
        // Limit by confidence; no opposite-sign compensation is introduced.
        let gate = 0.60 * min(1,max(0,(confidence-0.2)/0.8))
        let signed = (x[0] < 0 ? -1.0 : 1.0)*gate*budget
        return Sends(farLeft:x[0]-signed*foldL,leftMid:signed*a,center:signed*b,
                     rightMid:signed*c,farRight:x[1]-signed*foldR)
    }
}

/// Offline/debug accounting of how much proposed residual is retained.
public struct PrimaryAmbientEvidenceSummary: Encodable {
    public private(set) var frames = 0
    public private(set) var proposedEnergy = 0.0
    public private(set) var retainedEnergy = 0.0
    public var retention: Double? { proposedEnergy > 0 ? retainedEnergy/proposedEnergy : nil }
    public init() {}
    public mutating func append(proposed: SIMD4<Double>, send: Double) {
        let e = proposed[0]*proposed[0]+proposed[1]*proposed[1]+proposed[2]*proposed[2]+proposed[3]*proposed[3]
        guard send.isFinite, e.isFinite else { return }
        let w = min(1,max(0,send))
        frames += 1
        proposedEnergy += e
        retainedEnergy += e*w*w
    }
}
