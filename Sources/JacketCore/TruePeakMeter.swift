import Accelerate
import Foundation

/// Four-phase windowed-sinc interpolation, with state across arbitrary block
/// boundaries. Includes original sample peaks and zero-extended FIR tails.
/// Based on the oversampling principle in ITU-R BS.1770 Annex 2; this is not a
/// certified implementation of the recommendation's specific reference filter.
public struct TruePeakMeter {
    private static let taps = 32
    private static let phases: [[Double]] = (1...3).map { phase in
        let fractional = Double(phase) / 4
        let center = Double(taps / 2 - 1) + fractional
        let coefficients = (0..<taps).map { i -> Double in
            let x = Double(i) - center
            let sinc = abs(x) < 1e-12 ? 1 : sin(.pi * x) / (.pi * x)
            let radius = Double(taps) / 2
            let window = abs(x) >= radius ? 0 : 0.42 + 0.5 * cos(.pi * x / radius) + 0.08 * cos(2 * .pi * x / radius)
            return sinc * window
        }
        let sum = coefficients.reduce(0, +)
        return coefficients.map { $0 / sum }
    }
    private var history = [Double](repeating: 0, count: taps * 2)
    private var writeIndex = 0
    public private(set) var peak = 0.0

    public init() {}

    public mutating func append(_ samples: UnsafeBufferPointer<Double>) {
        guard !samples.isEmpty else { return }
        let taps = Self.taps
        // Use a duplicate ring so the chronological convolution window is contiguous.
        history.withUnsafeMutableBufferPointer { history in
            guard let base = history.baseAddress else { return }
            for sample in samples {
                base[writeIndex] = sample
                base[writeIndex + taps] = sample
                writeIndex = (writeIndex + 1) % taps
                peak = max(peak, abs(sample))
                let window = base.advanced(by: writeIndex)
                for phase in Self.phases {
                    var value = 0.0
                    phase.withUnsafeBufferPointer {
                        vDSP_dotprD(window, 1, $0.baseAddress!, 1, &value, vDSP_Length(taps))
                    }
                    peak = max(peak, abs(value))
                }
            }
        }
    }

    public mutating func append(_ samples: [Double]) {
        samples.withUnsafeBufferPointer { append($0) }
    }

    /// Does not change the ongoing meter state, so temporary readouts are safe.
    public func finishedPeak() -> Double {
        var copy = self
        copy.append([Double](repeating: 0, count: Self.taps))
        return copy.peak
    }
}
