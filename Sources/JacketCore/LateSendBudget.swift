import Foundation

/// Optional excitation-only control for synthetic LR. A common stereo-linked
/// gain reduces 120–800 Hz send, not the direct path or an existing tail.
struct LateSendBudget {
    private var lowerL = 0.0, upperL = 0.0, lowerR = 0.0, upperR = 0.0
    private var envelope = 0.0
    private let low, high, attack, release: Double

    init(rate: Double) {
        low = -expm1(-2 * .pi * 120 / rate)
        high = -expm1(-2 * .pi * 800 / rate)
        attack = -expm1(-1 / (rate * 0.025))
        release = -expm1(-1 / (rate * 0.18))
    }

    mutating func apply(_ left: Double, _ right: Double) -> (Double, Double) {
        lowerL += low * (left - lowerL); upperL += high * (left - upperL)
        lowerR += low * (right - lowerR); upperR += high * (right - upperR)
        let midL = upperL - lowerL, midR = upperR - lowerR
        let level = (midL * midL + midR * midR) * 0.5
        envelope += (level > envelope ? attack : release) * (level - envelope)
        let amount = min(1, max(0, (sqrt(envelope) - 0.018) / 0.16))
        let reduction = 0.25 * amount * amount * (3 - 2 * amount)
        return (left - reduction * midL, right - reduction * midR)
    }
}
