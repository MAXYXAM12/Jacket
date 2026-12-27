@main enum BoundedPrefetchChecks {
    static func main() {
        var q = BoundedPrefetchQueue<Int>(blockCapacity: 4, frameLimitPerBlock: 1024)!
        precondition(q.maxQueuedFrames == 4096 && q.dequeue() == nil)
        let g = q.generation
        precondition(q.enqueue(generation: g, start: 1, count: 1024, payload: 0) == .discontinuous)
        precondition(q.enqueue(generation: g, start: 0, count: 1025, payload: 0) == .invalidLength)
        // At 96 kHz, 340,000 blocks approximate an hour of audio.
        for i in 0..<340_000 {
            if i >= 4 { precondition(q.dequeue()?.payload == i - 4) }
            precondition(q.enqueue(generation: g, start: i * 1024, count: 1024, payload: i) == .appended)
            precondition(q.count <= 4)
        }
        precondition(q.enqueue(generation: g, start: q.nextFrame, count: 1024, payload: -1) == .full)
        let seekFrame = 48_000
        q.reset(at: seekFrame)
        precondition(q.count == 0 && q.nextFrame == seekFrame && q.dequeue() == nil)
        precondition(q.enqueue(generation: g, start: seekFrame, count: 3, payload: 1) == .stale)
        precondition(q.enqueue(generation: q.generation, start: seekFrame, count: 3, payload: 2) == .appended)
        precondition(q.dequeue()?.frames == seekFrame..<(seekFrame + 3))
        print("Bounded prefetch: 340,000 blocks, capacity, FIFO, seek fence, stale and malformed blocks passed")
    }
}
