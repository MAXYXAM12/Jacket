import Foundation

/// Opt-in, offline probe. No audio, filenames, or identifying metadata are
/// retained. Spectral bands are one-pole splits, not FFT-bin power estimates.
public struct SignalProbe: Sendable {
    public struct Summary: Encodable, Sendable {
        public let plane: String
        public let startFrame: Int
        public let frames: Int
        public let sampleRate: Double
        public let channels: [Channel]
        public let stereoCorrelation: Double?
        public struct Channel: Encodable, Sendable {
            public let meanSquare: Double
            public let peak: Double
            public let invalidSamples: Int
            public let approximateBandMeanSquares: [Double] // <120 / 120–800 / 800–4000 / >4000 Hz
        }
    }

    public private(set) var summaries: [Summary] = []
    public init() {}

    public mutating func append(_ plane: String, rate: Double, frames: Range<Int>,
                                channels: [UnsafePointer<Float>]) {
        guard rate.isFinite, rate >= 8000, !frames.isEmpty, !channels.isEmpty else { return }
        let count = Double(frames.count)
        let weights = [120.0, 800, 4000].map { -expm1(-2 * Double.pi * $0 / rate) }
        var cross = 0.0
        let levels = channels.enumerated().map { channel, data -> Summary.Channel in
            var energy = 0.0, peak = 0.0, invalid = 0
            var low = 0.0, mid = 0.0, high = 0.0
            var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0
            for i in frames {
                let value = Double(data[i])
                let x = value.isFinite ? value : 0
                if !value.isFinite { invalid += 1 }
                peak = max(peak, abs(x))
                energy += x * x
                low += weights[0] * (x - low)
                mid += weights[1] * (x - mid)
                high += weights[2] * (x - high)
                let lower = mid - low, upper = high - mid, top = x - high
                b0 += low * low; b1 += lower * lower; b2 += upper * upper; b3 += top * top
                if channel == 1 && channels.count == 2 {
                    let y = Double(channels[0][i])
                    if y.isFinite { cross += x * y }
                }
            }
            return .init(meanSquare: energy / count, peak: peak, invalidSamples: invalid,
                         approximateBandMeanSquares: [b0/count, b1/count, b2/count, b3/count])
        }
        var correlation: Double?
        if levels.count == 2 {
            let norm = sqrt(levels[0].meanSquare * levels[1].meanSquare)
            if norm > 0 { correlation = min(1, max(-1, (cross/count)/norm)) }
        }
        summaries.append(.init(plane: plane, startFrame: frames.lowerBound, frames: frames.count, sampleRate: rate,
                               channels: levels, stereoCorrelation: correlation))
    }
}
