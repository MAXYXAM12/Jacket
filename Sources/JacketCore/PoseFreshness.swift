/// Tracks sensor delivery after calibration; no dependency on sample timing
/// or orientation sign. Expiry is one-shot until the next valid pose.
public struct PoseFreshness: Sendable {
    private var latest: Double?
    public private(set) var expired = false
    public init() {}
    public mutating func receive(at now: Double) {
        guard now.isFinite, now >= 0, latest.map({ now >= $0 }) ?? true else { return }
        latest = now
        expired = false
    }
    public mutating func expireIfNeeded(at now: Double) -> Bool {
        guard !expired, let latest, now.isFinite, now - latest >= 0.65 else { return false }
        expired = true
        return true
    }
}
