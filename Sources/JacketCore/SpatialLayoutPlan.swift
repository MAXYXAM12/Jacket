import Foundation

/// UI and renderer share the same active layout. Inactive preferences are
/// retained when switching analysis model, renderer or room.
public enum FrontLayout: String, CaseIterable, Sendable {
    case pair = "双音箱"
    case center = "独立中置"
    case five = "五方向"
    public var displayTitle: String {
        switch self {
        case .pair: return "双音箱（原声像优先）"
        case .center: return "稳定中央"
        case .five: return "宽声场（实验）"
        }
    }
}

public extension SpatialSettings {
    var hasPA: Bool { enabled && layout == .adaptive && adaptiveAmbientBlend > 0 }
    var hasModel: Bool { hasPA && primaryAmbientAlgorithm == .covarianceModel }
    /// P2 uses a calibrated coherence-dependent mask. Its user control acts
    /// only on downstream focus and send covariance. Allow recovery from p=1.
    var canAdjustPAImage: Bool {
        guard hasModel else { return false }
        guard effectiveModelVersion == SpatialModelVersion.paramWiener else { return true }
        return primaryImagePreservation >= 1 || (next.refinement != .off && directionalFocus > 0)
            || (next.directionalSendCovarianceEnabled && effectiveAmbient == .multiband
                && next.diffusionAmount > 0 && next.covarianceStrength > 0)
    }
    var canUseDirectionalSendCovariance: Bool {
        hasModel && effectiveAmbient == .multiband && next.diffusionAmount > 0 && primaryImagePreservation < 1
    }
    var usesDirectionalSendCovariance: Bool {
        canUseDirectionalSendCovariance && next.directionalSendCovarianceEnabled
    }
    var frontLayout: FrontLayout {
        usesFiveDirections ? .five : usesIndependentCenter ? .center : .pair
    }
    mutating func chooseFront(_ choice: FrontLayout) {
        guard choice == .pair || (hasModel && !usesPhase) else { return }
        next.fiveDirections = choice == .five
        next.independentCenter = choice == .center
        if choice == .center {
            next.nmfEnabled = true
            if next.centerAllocation == 0 { next.centerAllocation = 0.5 }
        }
    }
    var frontAngle: Double { layout == .speakerNatural ? 32 : sideAzimuthDeg }
    var frontAzimuths: [Double] {
        guard enabled && layout.hasPointSources else { return [] }
        let a = frontAngle
        if usesFiveDirections { return [-a,a,0,-a/2,a/2] }
        if layout == .msThree || usesIndependentCenter { return [-a,a,0] }
        return [-a,a]
    }
    /// Fixed inner point pair used by four-point ambient diffusion routes.
    static let secondaryAmbientPointAzimuthDeg = 65.0

    /// Index order of the actual mono ambient routes; independent of UI activity.
    func ambientPointAzimuth(_ index: Int) -> Double {
        (index % 2 == 0 ? -1 : 1) * (index < 2 ? next.ambientAngle : Self.secondaryAmbientPointAzimuthDeg)
    }
    var ambientAzimuths: [Double] {
        guard hasPA && (next.midSend > 0 || next.sideSend > 0) else { return [] }
        let pair = (0..<2).map(ambientPointAzimuth)
        switch effectiveAmbient {
        case .bed,.quad: return []
        case .points: return pair
        case .diffuse: return (0..<4).map(ambientPointAzimuth)
        case .multiband: return next.diffusionAmount > 0 ? (0..<4).map(ambientPointAzimuth) : pair
        }
    }
    var roomLabel: String {
        guard enabled && effectiveRoomEnabled else { return "关闭" }
        if !hasArtificialRoomWetSignal { return "无湿声" }
        if usesPhase { return next.lateEnabled ? "PHASE ER + LR" : "PHASE ER" }
        switch effectiveRoomEngine {
        case .calibrated:
            if sideReverbBlend == 0 { return next.lateEnabled ? "仅晚场" : "无发送" }
            if !next.lateEnabled { return "仅早反射" }
            return next.fdnEnabled ? "镜像 + FDN" : "分频镜像"
        case .apple: return "Apple Reverb"
        case .jacket: return next.lateEnabled ? "Jacket ER + LR" : "Jacket ER"
        case .rays: return next.lateEnabled ? "镜像 + Apple" : "仅镜像"
        }
    }
}

public extension SpatialSettings {
    /// Steady-state response of SpatialPreprocessor's offline M/S split.
    /// A forward/backward Butterworth pair has amplitude |H|². Each
    /// subsequent low pass acts only on the previous stage's residual.
    func sideResponseDb(at frequency: Double, rate: Double = 48_000) -> Double {
        guard rate > 0, frequency >= 0, frequency < rate / 2 else { return -120 }
        let f = tan(.pi * frequency / rate)
        func low(_ cutoff: Double) -> Double {
            guard cutoff > 0, cutoff < rate / 2 else { return 1 }
            return 1 / (1 + pow(f / tan(.pi * cutoff / rate), 4))
        }
        func gain(_ db: Double) -> Double { pow(10, db / 20) }
        let a = low(bassMonoHz), b = low(sideMidCrossoverHz), c = low(effectiveSideHighCrossoverHz)
        let upper = c * gain(sideUpperMidGainDb) + (1 - c) * gain(sideHighGainDb)
        let lower = b * gain(sideMidGainDb) + (1 - b) * upper
        let total = a * (bassMonoEnabled ? 0 : gain(sideLowGainDb)) + (1 - a) * lower
        return 20 * log10(max(1e-6, sideGain * total))
    }
}
