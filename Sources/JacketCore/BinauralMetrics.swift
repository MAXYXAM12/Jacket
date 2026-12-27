import Foundation

/// Measurements of an already-rendered binaural signal. These are diagnostics,
/// not a quality score. Lag is positive when the right waveform is delayed.
public struct BinauralMetrics: Sendable {
    public let ildDb: Double
    public let itdSeconds: Double?
    public let iacc: Double

    public static func measure(left: [Double], right: [Double], sampleRate: Double,
                               maximumLagSeconds: Double = 0.001) -> BinauralMetrics? {
        guard left.count == right.count, !left.isEmpty, sampleRate.isFinite, sampleRate > 0,
              maximumLagSeconds.isFinite, maximumLagSeconds >= 0 else { return nil }
        let n = left.count
        let leftPower = left.reduce(0) { $0 + $1*$1 }
        let rightPower = right.reduce(0) { $0 + $1*$1 }
        guard leftPower.isFinite, rightPower.isFinite, leftPower > 1e-20, rightPower > 1e-20 else { return nil }
        let maxLag = min(n-1, Int(min(Double(n-1), sampleRate * maximumLagSeconds)))
        let energy = sqrt(leftPower) * sqrt(rightPower)
        var best = -1.0
        var bestPositive = -1.0, positiveLag = 0
        for lag in -maxLag...maxLag {
            let begin = max(0, -lag), end = min(n, n-lag)
            var cross = 0.0
            for i in begin..<end { cross += left[i] * right[i+lag] }
            let correlation = cross / energy
            best = max(best, abs(correlation))
            if correlation > bestPositive { bestPositive = correlation; positiveLag = lag }
        }
        return BinauralMetrics(ildDb: 10 * (log10(leftPower) - log10(rightPower)),
            itdSeconds: bestPositive > 0.5 ? Double(positiveLag)/sampleRate : nil,
            iacc: min(1, max(0, best)))
    }

    /// Direct-to-reverberant ratio from explicit, aligned direct/wet impulse
    /// responses. Do not infer DRR from two channels of a music recording.
    public static func drrDb(direct: [Double], reverberant: [Double]) -> Double? {
        let d = direct.reduce(0) { $0 + $1*$1 }
        let r = reverberant.reduce(0) { $0 + $1*$1 }
        guard d > 0, r > 0, d.isFinite, r.isFinite else { return nil }
        return 10 * (log10(d) - log10(r))
    }
}
