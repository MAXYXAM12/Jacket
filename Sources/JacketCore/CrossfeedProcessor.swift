import Foundation

/// Causal stateful crossfeed. One instance per continuous stereo stream.
/// Integer and fractional delays use zero history before the first sample.
public struct CrossfeedProcessor {
    private var leftState = 0.0
    private var rightState = 0.0
    private var leftDelay: [Double]
    private var rightDelay: [Double]
    private var index = 0
    private let coefficient: Double
    private let whole: Int
    private let fraction: Double
    private let gain: Double
    private let normalization: Double

    public init(sampleRate: Double, cutoffHz: Double, delayMs: Double, gainDb: Double,
                compensateCenter: Bool = false) {
        precondition(sampleRate.isFinite && sampleRate > 0)
        let cutoff = min(sampleRate * 0.45, max(0, cutoffHz))
        coefficient = 1 - exp(-2 * .pi * cutoff / sampleRate)
        let delay = max(0, delayMs * 0.001 * sampleRate)
        whole = Int(delay)
        fraction = delay - Double(whole)
        gain = pow(10, gainDb / 20)
        normalization = compensateCenter ? 1 / (1 + gain) : 1
        leftDelay = [Double](repeating: 0, count: whole + 2)
        rightDelay = leftDelay
    }

    public mutating func process(left: Double, right: Double) -> (left: Double, right: Double) {
        leftState += coefficient * (left - leftState)
        rightState += coefficient * (right - rightState)
        leftDelay[index] = leftState
        rightDelay[index] = rightState
        let count = leftDelay.count
        let recent = (index + count - whole) % count
        let older = (recent + count - 1) % count
        let delayedL = (1 - fraction) * leftDelay[recent] + fraction * leftDelay[older]
        let delayedR = (1 - fraction) * rightDelay[recent] + fraction * rightDelay[older]
        index = (index + 1) % count
        return ((left + gain * delayedR) * normalization, (right + gain * delayedL) * normalization)
    }
}
