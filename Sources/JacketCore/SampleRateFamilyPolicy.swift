/// Pure part of the output-rate policy. Device support is checked separately
/// by the route owner; these answers never imply that a DAC accepted a rate.
public enum SampleRateFamilyPolicy {
    public static let idleRate = 96_000.0

    public static func target(sourceRate: Double, factor: Int = 2) -> Double {
        guard sourceRate.isFinite, sourceRate > 0 else { return idleRate }
        // Invalid factors must never produce zero, negative, or absurd rates.
        guard [1, 2, 4].contains(factor) else { return sourceRate }
        if abs(sourceRate - 44_100) < 1 { return 44_100 * Double(factor) }
        if abs(sourceRate - 48_000) < 1 { return 48_000 * Double(factor) }
        return sourceRate
    }

    public static func canUseFixed96(_ sourceRate: Double) -> Bool {
        [44_100.0, 48_000, 88_200, 96_000, 176_400, 192_000].contains {
            abs(sourceRate - $0) < 0.5
        }
    }

    public enum ClockFamily: String, Codable, Sendable {
        case family44
        case family48
        case other
    }

    public static func family(of sourceRate: Double) -> ClockFamily {
        guard sourceRate.isFinite, sourceRate > 0 else { return .other }
        let family44Rates = [22_050.0, 44_100, 88_200, 176_400, 352_800]
        if family44Rates.contains(where: { abs(sourceRate - $0) <= 1 }) { return .family44 }
        let family48Rates = [24_000.0, 48_000, 96_000, 192_000, 384_000]
        if family48Rates.contains(where: { abs(sourceRate - $0) <= 1 }) { return .family48 }
        return .other
    }
}
