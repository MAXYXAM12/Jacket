import Foundation

/// Editable shortcuts, not another layer of stored settings. The advanced
/// control and its shortcut edit the same requested value.
public enum SpatialQuickControl: String, CaseIterable, Identifiable, Sendable {
    case primary, diffusion, distance, reflections, late, transient
    public var id: Self { self }

    public var title: String {
        switch self {
        case .primary: "声像保真"
        case .diffusion: "环境扩散"
        case .distance: "声源距离"
        case .reflections: "早反射"
        case .late: "晚期空间"
        case .transient: "主声瞬态保留"
        }
    }

    public var parameter: String {
        switch self {
        case .primary: "P/A 分解 → 声像保真"
        case .diffusion: "声场 → 总体扩散量"
        case .distance: "声场 → 声源基准半径"
        case .reflections: "房间 → 早期反射电平"
        case .late: "房间 → 晚混响电平"
        case .transient: "P/A 分解 → 瞬态保留"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .distance: 0.3...5
        case .reflections, .late: -60...0
        default: 0...1
        }
    }
    public var step: Double {
        switch self {
        case .distance: 0.05
        case .reflections, .late: 0.5
        default: 0.01
        }
    }
    public var unit: String {
        switch self {
        case .distance: " m"
        case .reflections, .late: " dB"
        default: ""
        }
    }

    private var key: WritableKeyPath<SpatialSettings, Double> {
        switch self {
        case .primary: \.primaryImagePreservation
        case .diffusion: \.next.diffusionAmount
        case .distance: \.speakerRadiusMeters
        case .reflections: \.earlyLevelDb
        case .late: \.lateLevelDb
        case .transient: \.primaryTransientProtection
        }
    }

    public func value(in settings: SpatialSettings) -> Double { settings[keyPath: key] }

    /// Evaluate requested settings against the same effective local processing
    /// configuration as the renderer. Live input has its own capability rules.
    public func isActive(in settings: SpatialSettings, effective: SpatialPrepConfig) -> Bool {
        guard settings.enabled else { return false }
        let pa = settings.layout == .adaptive && effective.adaptiveAmbientBlend > 0
        switch self {
        case .primary: return pa && effective.primaryAmbientAlgorithm == .covarianceModel
        case .diffusion: return pa && effective.ambient == .multiband
        case .distance: return settings.layout.hasPointSources
        case .reflections:
            guard (settings.usesRays || effective.roomEnabled) else { return false }
            // In M/S, Mid keeps its own reverb send and still reads earlyLevelDb.
            return settings.sideReverbBlend > 0 ||
                (settings.layout == .msThree && settings.centerReverbBlend > 0)
        case .late:
            if effective.separateTail { return true }
            // lateLevelDb also sets Apple Reverb's wet level, and is used by Mid room in M/S.
            guard settings.effectiveRoomEnabled && !settings.usesPhase,
                  settings.next.room == .jacket || settings.next.room == .apple else { return false }
            return settings.sideReverbBlend > 0 ||
                (settings.layout == .msThree && settings.centerReverbBlend > 0)
        case .transient: return pa && effective.primaryAmbientAlgorithm != .classic
        }
    }

    public func set(_ value: Double, in settings: inout SpatialSettings) {
        guard value.isFinite else { return }
        let mapped = min(range.upperBound, max(range.lowerBound, value))
        guard mapped != self.value(in: settings) else { return }
        settings[keyPath: key] = mapped
    }

    /// Restore only this control; editing a shortcut must not undo unrelated
    /// changes made in the advanced panels.
    public func restore(from original: SpatialSettings, in settings: inout SpatialSettings) {
        if self == .diffusion {
            settings.next.restoreDiffusionAmount(from: original.next)
        } else {
            settings[keyPath: key] = original[keyPath: key]
        }
    }
}
