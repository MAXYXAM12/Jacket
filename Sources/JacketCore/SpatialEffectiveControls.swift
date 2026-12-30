import Foundation

/// Effective-value controls shared by SwiftUI settings and regression checks.
///
/// These helpers do not add stored fields. Setters invert the exact product
/// used by `ResidualRouting.Sender` (`mGain = midSend * amount`) so editing an
/// effective slider never hides the other side's current send and never lowers
/// the user's global `adaptiveAmbientBlend` multiplier.
public extension SpatialSettings {
    /// Below Float32 round-trip churn (~1e-13 > a few Double ulps, well below 1e-12):
    /// suppresses division/multiplication round-trip writes so exact or fixed-point
    /// write-backs stay bit-identical on stored fields.
    private static var ambientSendWriteDeadband: Double { 1e-13 }

    /// Mid share of the estimated ambient bus sent away from the front
    /// (pure P/A effective send, no external modulation).
    var effectiveAmbientMidSend: Double {
        adaptiveAmbientBlend * next.midSend
    }

    /// Side share of the estimated ambient bus sent away from the front
    /// (pure P/A effective send, no external modulation).
    var effectiveAmbientSideSend: Double {
        adaptiveAmbientBlend * next.sideSend
    }

    /// Set effective Mid send in [0, 1] while keeping effective Side send and
    /// `adaptiveAmbientBlend` unchanged whenever `blend` can express the ratio
    /// (`blend >= target`). Only raises `blend` (never lowers it) when `target`
    /// exceeds the current `blend`, rescaling stored Side so its effective send
    /// stays constant. Un-bypasses `blend == 0` only when target > 0.
    mutating func setEffectiveAmbientMidSend(_ value: Double) {
        guard value.isFinite else { return }
        let target = min(1, max(0, value))
        let curEffM = effectiveAmbientMidSend
        let curEffS = effectiveAmbientSideSend
        guard abs(target - curEffM) > Self.ambientSendWriteDeadband else { return }
        let b0 = min(1, max(0, adaptiveAmbientBlend))
        let bNew = min(1, max(b0, target))
        guard bNew > 0 else { return }
        adaptiveAmbientBlend = bNew
        next.midSend = min(1, max(0, target / bNew))
        next.sideSend = min(1, max(0, curEffS / bNew))
    }

    /// Set effective Side send in [0, 1] while keeping effective Mid send and
    /// `adaptiveAmbientBlend` unchanged whenever `blend` can express the ratio.
    /// Mirrors `setEffectiveAmbientMidSend`.
    mutating func setEffectiveAmbientSideSend(_ value: Double) {
        guard value.isFinite else { return }
        let target = min(1, max(0, value))
        let curEffM = effectiveAmbientMidSend
        let curEffS = effectiveAmbientSideSend
        guard abs(target - curEffS) > Self.ambientSendWriteDeadband else { return }
        let b0 = min(1, max(0, adaptiveAmbientBlend))
        let bNew = min(1, max(b0, target))
        guard bNew > 0 else { return }
        adaptiveAmbientBlend = bNew
        next.midSend = min(1, max(0, curEffM / bNew))
        next.sideSend = min(1, max(0, target / bNew))
    }
}
