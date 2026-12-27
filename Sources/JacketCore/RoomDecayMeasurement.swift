import Foundation

public struct RoomDecayMeasurement: Sendable {
    public let seconds: [Double]
    public let energyDb: [Double]
    public let designRT60: Double
    /// Extrapolated 60 dB decay using a least-squares fit from -5 to -25 dB.
    public let rt60FromT20: Double?
    /// Longer fit over -5 to -35 dB; nil for short/nonlinear decays.
    public let rt60FromT30: Double?
    public struct Band: Sendable {
        public let centerHz: Double
        public let rt60FromT20: Double?
    }
    public let bands: [Band]
    public let directionalTail: DirectionalTailStatistics?

    init(seconds: [Double], energyDb: [Double], designRT60: Double,
         rt60FromT20: Double?, rt60FromT30: Double?, bands: [Band] = [],
         directionalTail: DirectionalTailStatistics? = nil) {
        self.seconds = seconds; self.energyDb = energyDb; self.designRT60 = designRT60
        self.rt60FromT20 = rt60FromT20; self.rt60FromT30 = rt60FromT30; self.bands = bands
        self.directionalTail = directionalTail
    }

    /// EDT of the complete energy response, not the separate late network.
    /// A fit dominated by a sharp onset (including a dry HRIR) is not accepted.
    public static func earlyDecay(_ squaredImpulse: [Double], sampleRate: Double) -> Double? {
        guard let tail = integratedEnergy(squaredImpulse, sampleRate: sampleRate) else { return nil }
        return fittedDecay(tail, sampleRate: sampleRate, from: 0, to: -10, minimumSeconds: 0.005)
    }

    private static func integratedEnergy(_ squaredImpulse: [Double], sampleRate: Double) -> [Double]? {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        var tail = squaredImpulse
        var total = 0.0
        for i in tail.indices.reversed() {
            if i % 4096 == 0 && Task.isCancelled { return nil }
            guard tail[i].isFinite, tail[i] >= 0 else { return nil }
            total += tail[i]
            tail[i] = total
        }
        return total.isFinite && total > 0 ? tail : nil
    }

    /// Fit a fully observed part of the Schroeder curve. Reject large jumps
    /// through the thresholds and discontinuities inside the fit, rather than
    /// interpolating a slope through an isolated impulse or a truncated tail.
    private static func fittedDecay(_ tail: [Double], sampleRate: Double,
                                    from startDB: Double, to endDB: Double,
                                    minimumSeconds: Double = 0.001) -> Double? {
        let total = tail[0]
        let start = total * pow(10, startDB / 10)
        let end = total * pow(10, endDB / 10)
        guard let a = tail.firstIndex(where: { $0 <= start }),
              let b = tail.firstIndex(where: { $0 <= end }),
              b - a >= 16, b < tail.count - 1, tail[b] > 0,
              Double(b - a) / sampleRate >= minimumSeconds else { return nil }
        let center = Double(a) + 0.5 * Double(b - a)
        var yy = 0.0, y = 0.0, xy = 0.0, xx = 0.0
        var previous = startDB
        let maximumStep = (startDB - endDB) * 0.4
        for i in a...b {
            let t = (Double(i) - center) / sampleRate
            let db = 10 * log10(tail[i] / total)
            guard previous - db <= maximumStep else { return nil }
            previous = db
            xx += t * t; xy += t * db; yy += db * db; y += db
        }
        let n = Double(b - a + 1)
        let variance = yy - y * y / n
        guard xx > 0, variance > 0, xy < 0, xy * xy / (xx * variance) >= 0.95 else { return nil }
        let seconds = -60 * xx / xy
        return seconds.isFinite ? seconds : nil
    }

    static func integrate(
        _ squaredImpulse: [Double], sampleRate: Double, design: Double
    ) -> Self? {
        guard let tail = integratedEnergy(squaredImpulse, sampleRate: sampleRate) else { return nil }
        let total = tail[0]
        func level(_ i: Int) -> Double { 10 * log10(max(1e-12, tail[i] / total)) }
        let displayEnd = tail.firstIndex { $0 <= total * 1e-7 } ?? tail.count - 1
        // Keep the plotted resolution independent of the simulated duration.
        let step = max(1, displayEnd / 800)
        var times: [Double] = []
        var levels: [Double] = []
        for i in stride(from: 0, through: displayEnd, by: step) {
            times.append(Double(i) / sampleRate)
            levels.append(level(i))
        }
        if displayEnd % step != 0 {
            times.append(Double(displayEnd) / sampleRate)
            levels.append(level(displayEnd))
        }

        return Self(seconds: times, energyDb: levels, designRT60: design,
                    rt60FromT20: fittedDecay(tail, sampleRate: sampleRate, from: -5, to: -25),
                    rt60FromT30: fittedDecay(tail, sampleRate: sampleRate, from: -5, to: -35))
    }
}

/// Analysis-only fourth-order Butterworth high/low pass cascade. The actual
/// room output is untouched. The energy integration uses the filtered impulse,
/// not an assumed exponential or a closed-form estimate of the comb feedback.
struct RoomOctaveFilter {
    struct Section {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = 0.0, z2 = 0.0
        init(rate: Double, cutoff: Double, q: Double, highpass: Bool) {
            let w = 2 * Double.pi * cutoff / rate
            let c = cos(w), alpha = sin(w) / (2 * q), norm = 1 / (1 + alpha)
            b0 = (highpass ? (1 + c) : (1 - c)) * 0.5 * norm
            b1 = (highpass ? -2 : 2) * b0; b2 = b0
            a1 = -2 * c * norm; a2 = (1 - alpha) * norm
        }
        mutating func sample(_ x: Double) -> Double {
            let y = b0*x + z1
            z1 = b1*x - a1*y + z2
            z2 = b2*x - a2*y
            return y
        }
    }
    var sections: [Section]
    init(rate: Double, center: Double) {
        let q = [0.541196100146197, 1.306562964876377]
        sections = q.map { Section(rate: rate, cutoff: center / sqrt(2), q: $0, highpass: true) }
                 + q.map { Section(rate: rate, cutoff: center * sqrt(2), q: $0, highpass: false) }
    }
    mutating func sample(_ input: Double) -> Double {
        var x = input
        for i in sections.indices { x = sections[i].sample(x) }
        return x
    }
}
