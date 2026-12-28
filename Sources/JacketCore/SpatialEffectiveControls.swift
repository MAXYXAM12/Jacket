import Foundation

/// Effective-value controls shared by SwiftUI settings and regression checks.
///
/// These helpers do not add stored fields. Setters invert the exact product
/// used by `ResidualRouting.Sender` (`mGain = midSend * amount`) so editing an
/// effective slider never hides the other side's current send.
public extension SpatialSettings {
    /// Below Float32 sample precision (~1.19e-7); suppresses 1-ulp division
    /// round-trip churn so UI write-backs never invalidate prepared PCM.
    private static var ambientSendWriteDeadband: Double { 1e-9 }

    /// Mid share of the estimated ambient bus sent away from the front,
    /// before Music Understanding modulation.
    var effectiveAmbientMidSend: Double {
        adaptiveAmbientBlend * next.midSend
    }

    /// Side share of the estimated ambient bus sent away from the front,
    /// before Music Understanding modulation.
    var effectiveAmbientSideSend: Double {
        adaptiveAmbientBlend * next.sideSend
    }

    /// Set effective Mid send in [0, 1] while keeping effective Side send
    /// unchanged. Same-value writes are exact no-ops (no 1-ulp re-preparation),
    /// and non-finite inputs are rejected. At an all-zero target the stored
    /// mid/side ratios are unconstrained and retained for later edits.
    mutating func setEffectiveAmbientMidSend(_ value: Double) {
        guard value.isFinite else { return }
        let target = min(1, max(0, value))
        guard abs(target - effectiveAmbientMidSend) > Self.ambientSendWriteDeadband else { return }
        let other = min(1, max(0, effectiveAmbientSideSend))
        let current = min(1, max(0, adaptiveAmbientBlend))
        let needed = max(target, other)
        // Keep an already-active blend whenever it can hold both ratios. This
        // makes setter order converge to one triple and never drops blend to 0
        // (which would bypass P/A decomposition/refinement entirely).
        let blend = current > 0 && current >= needed ? current : max(current, needed)
        adaptiveAmbientBlend = blend
        guard blend > 0 else { return }
        next.midSend = target / blend
        next.sideSend = other / blend
    }

    /// Set effective Side send in [0, 1] while keeping effective Mid send
    /// unchanged. Same-value writes are exact no-ops.
    mutating func setEffectiveAmbientSideSend(_ value: Double) {
        guard value.isFinite else { return }
        let target = min(1, max(0, value))
        guard abs(target - effectiveAmbientSideSend) > Self.ambientSendWriteDeadband else { return }
        let other = min(1, max(0, effectiveAmbientMidSend))
        let current = min(1, max(0, adaptiveAmbientBlend))
        let needed = max(other, target)
        let blend = current > 0 && current >= needed ? current : max(current, needed)
        adaptiveAmbientBlend = blend
        guard blend > 0 else { return }
        next.midSend = other / blend
        next.sideSend = target / blend
    }
}
