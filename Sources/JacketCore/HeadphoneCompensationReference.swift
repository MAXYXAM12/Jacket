import Foundation

/// Offline, linear-phase HpTF magnitude correction. Supply measured and target
/// amplitudes on the same uniformly spaced DC…Nyquist grid and reference plane.
/// Missing or nearly missing response is left alone rather than inverted.
public enum HeadphoneCompensationReference {
    public enum Invalid: Error { case grid, parameters }
    public struct Pair: Sendable {
        public let left: [Double]
        public let right: [Double]
        public var delayFrames: Int { left.count / 2 }
    }

    public static func design(left: [Double], right: [Double], target: [Double],
                              halfLength: Int = 32, maxBoostDB: Double = 4,
                              maxCutDB: Double = 8, regularization: Double = 0.12) throws -> Pair {
        guard halfLength >= 1, halfLength <= 128, maxBoostDB.isFinite, (0...12).contains(maxBoostDB),
              maxCutDB.isFinite, (0...24).contains(maxCutDB),
              regularization.isFinite, (0.001...1).contains(regularization)
        else { throw Invalid.parameters }
        guard target.count <= 4097, target.count > halfLength + 1,
              left.count == target.count, right.count == target.count,
              [left, right, target].allSatisfy({ $0.allSatisfy({ $0.isFinite && (0...32).contains($0) }) })
        else { throw Invalid.grid }
        let floorGain = pow(10, -maxCutDB / 20), ceilingGain = pow(10, maxBoostDB / 20)
        let ridge = regularization * regularization
        let n = target.count - 1
        func kernel(_ measured: [Double]) -> [Double] {
            // Ridge regularized toward unity, not zero: at m=0, g=1.
            let g = zip(measured, target).map { m, t in
                min(ceilingGain, max(floorGain, (m * t + ridge) / (m * m + ridge)))
            }
            let order = Double(halfLength + 1)
            var h = [Double](repeating: 0, count: 2 * halfLength + 1)
            for k in 0...halfLength {
                var sum = g[0] + (k.isMultiple(of: 2) ? 1 : -1) * g[n]
                for j in 1..<n {
                    sum += 2 * g[j] * cos(.pi * Double(j * k) / Double(n))
                }
                // Fejér taper: a nonnegative, normalized smoother of the
                // gridded gain, so bounds survive frequency interpolation.
                let tap = sum / Double(2 * n) * (1 - Double(k) / order)
                h[halfLength - k] = tap
                h[halfLength + k] = tap
            }
            return h
        }
        return Pair(left: kernel(left), right: kernel(right))
    }
}
