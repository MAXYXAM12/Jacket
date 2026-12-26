import Foundation

public struct RoomDecayMeasurement: Sendable {
    public let seconds: [Double]
    public let energyDb: [Double]
    public let designRT60: Double
    /// Extrapolated 60 dB decay using a least-squares fit from -5 to -25 dB.
    public let rt60FromT20: Double?

    static func integrate(
        _ squaredImpulse: [Double], sampleRate: Double, design: Double
    ) -> Self? {
        var tail = squaredImpulse
        var total = 0.0
        for i in tail.indices.reversed() {
            total += tail[i]
            tail[i] = total
        }
        guard total.isFinite, total > 0 else { return nil }

        func level(_ i: Int) -> Double { 10 * log10(max(1e-12, tail[i] / total)) }
        let fitStart = tail.firstIndex { $0 <= total * pow(10, -0.5) }
        let fitEnd = tail.firstIndex { $0 <= total * pow(10, -2.5) }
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

        var rt60: Double?
        if let a = fitStart, let b = fitEnd, b - a >= 16 {
            let count = Double(b - a + 1)
            let center = Double(a + b) / 2
            var yy = 0.0, y = 0.0, xy = 0.0, xx = 0.0
            for i in a...b {
                let t = (Double(i) - center) / sampleRate
                let db = level(i)
                xx += t * t
                xy += t * db
                yy += db * db
                y += db
            }
            let variance = yy - y * y / count
            if xx > 0, variance > 0, xy < 0, xy * xy / (xx * variance) >= 0.95 {
                rt60 = -60 * xx / xy
            }
        }
        return Self(seconds: times, energyDb: levels, designRT60: design, rt60FromT20: rt60)
    }
}
