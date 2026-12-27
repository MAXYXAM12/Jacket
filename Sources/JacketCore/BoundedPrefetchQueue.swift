/// 0.15d reference scheduler for the preparation/control side (never inside
/// an audio callback). Consumers must release scheduled payloads on completion.
/// Slots do not grow with track length; each payload must respect the frame cap.
public struct BoundedPrefetchQueue<Payload> {
    public enum Offer: Equatable { case appended, stale, full, discontinuous, invalidLength }
    public struct Block {
        public let generation: UInt64
        public let frames: Range<Int>
        public let payload: Payload
    }

    public private(set) var generation: UInt64 = 0
    public private(set) var nextFrame = 0
    public private(set) var count = 0
    public let frameLimitPerBlock: Int
    private var slots: [Block?]
    private var head = 0

    public init?(blockCapacity: Int, frameLimitPerBlock: Int) {
        guard (1...1024).contains(blockCapacity), frameLimitPerBlock > 0,
              frameLimitPerBlock <= Int.max / blockCapacity else { return nil }
        self.frameLimitPerBlock = frameLimitPerBlock
        self.slots = .init(repeating: nil, count: blockCapacity)
    }

    public var maxQueuedFrames: Int { slots.count * frameLimitPerBlock }

    /// Seek/route/stop fence, drops all published-but-not-scheduled audio.
    /// Already scheduled audio belongs to the transport and must be cleared
    /// by it. The producer must rebuild DSP history before sending here.
    public mutating func reset(at frame: Int) {
        generation &+= 1
        nextFrame = max(0, frame)
        for i in slots.indices { slots[i] = nil }
        head = 0
        count = 0
    }

    public mutating func enqueue(generation requested: UInt64, start: Int, count frames: Int,
                                 payload: Payload) -> Offer {
        guard requested == generation else { return .stale }
        guard frames > 0, frames <= frameLimitPerBlock else { return .invalidLength }
        guard start == nextFrame else { return .discontinuous }
        let (end, overflow) = start.addingReportingOverflow(frames)
        guard !overflow else { return .invalidLength }
        guard count < slots.count else { return .full }
        slots[(head + count) % slots.count] = Block(generation: requested, frames: start..<end, payload: payload)
        nextFrame = end
        count += 1
        return .appended
    }

    public mutating func dequeue() -> Block? {
        guard count > 0 else { return nil }
        let item = slots[head]
        slots[head] = nil
        head = (head + 1) % slots.count
        count -= 1
        return item
    }
}
