import Foundation

/// All positions are in input-format PCM frames. Render progress is obtained
/// from the player sample clock, not the delivery time of completion callbacks.
struct LiveBufferControl {
    let block: Int
    init(block: Int) { self.block = block }
    let queueBlocks = 6
    let reserveBlocks = 2
    var targetLead: Int { queueBlocks * block }
    var targetTotal: Int { (queueBlocks + reserveBlocks) * block }
    var scheduled: Int64 = 0
    var completed: Int64 = 0
    private(set) var rendered: Int64 = 0
    private(set) var ppm: Double = 0
    private var integral = 0.0
    private var filteredError = 0.0
    private var lastUpdate: Double?
    var lead: Int { Int(max(0, scheduled - max(completed, rendered))) }
    var drained: Bool { scheduled > 0 && lead == 0 }
    var requestedBlocks: Int {
        min(4, max(0, (targetLead - lead + block - 1) / block))
    }

    mutating func observe(renderedFrames: Int64?) {
        if let renderedFrames { rendered = max(rendered, renderedFrames) }
    }
    mutating func append() -> Int64 {
        scheduled += Int64(block)
        return scheduled
    }
    mutating func complete(through frame: Int64) {
        completed = max(completed, min(scheduled, frame))
    }
    /// PI clock servo, using the whole outstanding PCM budget (capture ring
    /// plus scheduled audio), not the sawtooth fill of the producer ring.
    /// Call only when no DSP batch is in flight and after render has started.
    mutating func update(input: Int, now: Double) {
        defer { lastUpdate = now }
        guard let previous = lastUpdate else { return }
        let dt = min(0.1, max(0, now - previous))
        let error = Double(input + lead - targetTotal) / Double(block)
        let alpha = 1 - exp(-dt / 0.8)
        filteredError += alpha * (error - filteredError)
        let proportional = 1000 * filteredError
        let nextIntegral = min(3000, max(-3000, integral + 65 * filteredError * dt))
        // Avoid accumulating a correction which cannot be applied.
        if abs(proportional + nextIntegral) <= 3000 ||
            (proportional + integral) * filteredError < 0 {
            integral = nextIntegral
        }
        let desired = min(3000, max(-3000, proportional + integral))
        let step = 1500 * dt
        ppm += min(step, max(-step, desired - ppm))
    }
    /// Restart the transport timeline without forgetting the learned clock
    /// bias. Old completion callbacks are fenced by the session's epoch.
    mutating func reprime() {
        scheduled = 0; completed = 0; rendered = 0
        lastUpdate = nil; filteredError = 0; ppm = integral
    }
}
