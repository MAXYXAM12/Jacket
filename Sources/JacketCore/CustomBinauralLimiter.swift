import Foundation

/// Final sample-peak protection for locally prepared binaural PCM. A single
/// stereo-linked gain preserves the instantaneous L/R ratio; an immediate
/// attack catches transients, followed by a sample-rate-invariant release.
/// This is not a true-peak meter or the Apple effect.
struct CustomBinauralLimiter {
    private let recovery: Double
    private var current = 1.0
    private let ceiling: Double

    init(sampleRate: Double, ceiling: Double) {
        self.ceiling = ceiling
        recovery = exp(-1 / (sampleRate * 0.050))
    }

    mutating func gain(forPeak peak: Double) -> Double {
        let limit = peak > ceiling ? ceiling / peak : 1
        current = min(limit, 1 - (1 - current) * recovery)
        return current
    }
}
