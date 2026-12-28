import Foundation

/// E6 pure parametric mapping math (calibration-informed, default OFF via
/// `SpatialPrepConfig.parametricScene`). All matrices are orthonormal by
/// construction so total stereo power is preserved independent of pan angle.
public enum ParametricSpatial {
    public static let busCount = 5

    /// Constant-power tangent/sine pair weights on the 5 bus positions
    /// `[-1, -0.5, 0, 0.5, 1]`. Basis vector has L2 norm 1.
    public static func constantPowerBasis(position u: Double) -> [Double] {
        let positions = [-1.0, -0.5, 0.0, 0.5, 1.0]
        let clamped = min(1, max(-1, u))
        if clamped <= positions[0] { return [1, 0, 0, 0, 0] }
        if clamped >= positions[4] { return [0, 0, 0, 0, 1] }
        for i in 0..<4 where clamped <= positions[i+1] {
            let f = (clamped - positions[i])/(positions[i+1] - positions[i])
            var out = [Double](repeating: 0, count: 5)
            out[i] = cos(.pi/2*f)
            out[i+1] = sin(.pi/2*f)
            return out
        }
        return [0, 0, 1, 0, 0]
    }

    /// Compute just the first two columns of the previous Householder product.
    /// The target positions are 1.44 apart and each interpolation kernel has
    /// radius 0.5. Their supports are disjoint, including the outer anchors.
    /// Bus order: outer L/R, center, inner L/R. Lanes 5...7 remain zero.
    static func frontColumns(pan: Double, confidence: Double) -> (SIMD8<Double>, SIMD8<Double>) {
        let p = min(1, max(-1, pan.isFinite ? pan : 0))
        let rho = min(1, max(0, confidence.isFinite ? confidence : 1))
        let outer = 0.25 + 0.65*rho
        func column(_ pos: Double, _ edge: Int, _ inner: Int) -> SIMD8<Double> {
            var v = SIMD8<Double>.zero
            let u = min(1, abs(pos))
            let theta = Double.pi * (u >= 0.5 ? 1 - u : u)
            v[u >= 0.5 ? edge : 2] = cos(theta)*(1 - outer)
            v[inner] = sin(theta)*(1 - outer)
            v[edge] += outer
            return v / sqrt((v*v).sum())
        }
        return (column(-0.72 + 0.62*p, 0, 3), column(0.72 + 0.62*p, 1, 4))
    }

    public static func frontMatrix(pan: Double, confidence: Double) -> [[Double]] {
        let (l, r) = frontColumns(pan: pan, confidence: confidence)
        return (0..<busCount).map { [l[$0], r[$0]] }
    }

    /// Target ambient coherence derived from diffusion amount (0..1):
    /// higher diffusion -> lower residual inter-channel correlation target.
    public static func targetCoherence(diffusionAmount: Double) -> Double {
        let d = min(1, max(0, diffusionAmount.isFinite ? diffusionAmount : 0.8))
        return min(0.94, max(0.06, 0.92 - 0.84*d))
    }

    /// Pairwise swap equivariance: the two Mid components are even under
    /// L/R exchange, the two Side components are odd. Only rotate like parity.
    public static func ambientBranches(left: Double, right: Double,
                                       decorrelatedL: Double, decorrelatedR: Double,
                                       targetCoherence gamma: Double) -> SIMD4<Double> {
        let g = min(0.99, max(0.02, gamma.isFinite ? gamma : 0.5))
        let mid = (left + right)*0.7071067811865476
        let side = (left - right)*0.7071067811865476
        let ds = (decorrelatedL - decorrelatedR)*0.7071067811865476
        let dsSum = (decorrelatedL + decorrelatedR)*0.7071067811865476
        let phi = (1 - g)*(Double.pi/2)
        // Orthogonal 3D rotation on [side, ds, dsSum] (all decorrelated input
        // degrees of freedom retained, none discarded).
        let a = cos(phi)*side + sin(phi)*ds
        let b = -sin(phi)*side + cos(phi)*ds
        let w0 = a
        let w1 = dsSum
        let w2 = b
        // Expand onto normalized Hadamard basis h0=(M,M,M,M), h1=(M,-M,M,-M),
        // h2=(M,M,-M,-M), h3=(M,-M,-M,M): Mid stays purely on h0.
        return SIMD4(mid + w0 + w1 + w2,
                     mid - w0 + w1 - w2,
                     mid + w0 - w1 - w2,
                     mid - w0 - w1 + w2)*0.5
    }
}
