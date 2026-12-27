import Foundation

/// Optional excitation-only control for synthetic LR. A common stereo-linked
/// gain reduces 120–800 Hz send, not the direct path or an existing tail.
struct LateSendBudget {
    private var lowerL = 0.0, upperL = 0.0, lowerR = 0.0, upperR = 0.0
    private var envelope = 0.0, fast = 0.0, transient = 0.0
    private let rise, recovery: Double
    private let low, high, attack, release: Double

    init(rate: Double) {
        rise = -expm1(-1 / (rate * 0.004))
        recovery = -expm1(-1 / (rate * 0.075))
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
        // A short attack can be masked before the 25 ms detector has risen.
        // Limit the extra duck to 10%, then release into the sustained budget.
        fast += rise * (level - fast)
        let onset = min(1,max(0,(fast - 1.6 * envelope) / (fast + 0.001)))
        transient += (onset > transient ? rise : recovery) * (onset - transient)
        let reduction = min(0.30,0.25 * amount * amount * (3 - 2 * amount) + 0.10 * transient)
        return (left - reduction * midL, right - reduction * midR)
    }
}
