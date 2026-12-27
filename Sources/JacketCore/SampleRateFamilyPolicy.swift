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
}
