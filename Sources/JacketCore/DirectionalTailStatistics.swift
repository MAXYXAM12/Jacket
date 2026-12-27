import Foundation

/// Time and energy statistics of the eight independent FDN output sends.
/// These are pre-HRTF transmission channels, not left and right ears.
public struct DirectionalTailStatistics: Sendable {
    public struct Direction: Sendable {
        public let azimuthDegrees: Double
        public let energyFraction: Double
    }

    public let directions: [Direction]
    public let leftRightBalanceDB: Double?
    public let meanAbsolutePairCorrelation: Double?
    /// Active pooled tap samples (> −60 dB in amplitude relative to peak)
    /// in the first 80 ms after onset. Not a normalized Gaussian echo density.
    public let earlyOccupancy: Double?

    /// Incremental; stores only the initial occupancy window, not the tail.
    struct Accumulator {
        private var energy = SIMD8<Double>.zero
        private var pairCross = SIMD4<Double>.zero
        private var onsetWindow: [SIMD8<Double>] = []
        private let limit: Int
        private var peak = 0.0

        init(sampleRate: Double) {
            limit = Int((0.08 * sampleRate).rounded())
            onsetWindow.reserveCapacity(limit)
        }

        mutating func append(_ taps: SIMD8<Double>) {
            energy += taps * taps
            for pair in 0..<4 { pairCross[pair] += taps[2 * pair] * taps[2 * pair + 1] }
            var instantaneousPeak = 0.0
            for i in 0..<8 { instantaneousPeak = max(instantaneousPeak, abs(taps[i])) }
            if (instantaneousPeak > 1e-15 || !onsetWindow.isEmpty) && onsetWindow.count < limit {
                onsetWindow.append(taps)
            }
            peak = max(peak, instantaneousPeak)
        }

        func finish(angles: [Double]) -> DirectionalTailStatistics? {
            let total = energy.sum()
            guard angles.count == 8, total.isFinite, total > 1e-20, peak.isFinite else { return nil }
            var left = 0.0, right = 0.0, correlation = 0.0, pairs = 0
            let directions = angles.enumerated().map { i, a in
                if a < 0 { left += energy[i] } else { right += energy[i] }
                return Direction(azimuthDegrees: a, energyFraction: energy[i] / total)
            }
            for pair in 0..<4 {
                let p = energy[2 * pair], q = energy[2 * pair + 1]
                guard min(p, q) > total * 1e-12 else { continue }
                correlation += min(1, abs(pairCross[pair]) / (sqrt(p) * sqrt(q)))
                pairs += 1
            }
            var active = 0
            let threshold = peak * 0.001
            for frame in onsetWindow {
                for i in 0..<8 where abs(frame[i]) > threshold { active += 1 }
            }
            return DirectionalTailStatistics(directions: directions,
                leftRightBalanceDB: min(left, right) > 0 ? 10 * (log10(left) - log10(right)) : nil,
                meanAbsolutePairCorrelation: pairs > 0 ? correlation / Double(pairs) : nil,
                earlyOccupancy: limit > 0 && onsetWindow.count == limit ? Double(active) / Double(limit * 8) : nil)
        }
    }
}
