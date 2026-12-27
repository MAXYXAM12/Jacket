import Foundation

/// Bounds speculative preparation lead during interactive playback without
/// holding a lock on an audio render callback. The actual playback cursor or
/// a seek target feeds this separately; cancellation is checked while waiting.
public final class StreamingDecodeGate: @unchecked Sendable {
    public let leadSeconds: Double
    private let condition = NSCondition()
    private var cursor = 0.0

    public init(leadSeconds: Double = 24) {
        self.leadSeconds = leadSeconds.isFinite ? min(120,max(4,leadSeconds)) : 24
    }

    public func orient(to time: Double) {
        guard time.isFinite else { return }
        condition.lock()
        cursor = max(0,time)
        condition.signal()
        condition.unlock()
    }

    public func permitsPreparation(at time: Double) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        condition.lock()
        defer { condition.unlock() }
        return time <= cursor + leadSeconds
    }

    func awaitPermission(at time: Double, cancelled: () -> Bool) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        condition.lock()
        defer { condition.unlock() }
        while time > cursor + leadSeconds {
            if cancelled() { return false }
            _ = condition.wait(until: Date(timeIntervalSinceNow:0.05))
        }
        return !cancelled()
    }
}
