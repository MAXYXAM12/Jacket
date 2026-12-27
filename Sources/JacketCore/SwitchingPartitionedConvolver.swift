import Foundation

/// Offline/worker reference for seamless FIR changes at block boundaries.
/// A switch is prepared by replaying retained raw history into the new kernel,
/// so a longer target kernel receives earlier input instead of a false zero tail.
/// Switch preparation allocates and can be expensive: never call it in a render callback.
struct SwitchingPartitionedConvolver {
    let blockSize: Int
    let maximumImpulseLength: Int
    private var active: PartitionedFFTConvolver
    private var next: PartitionedFFTConvolver?
    private var history: [Double]
    private var alternate: [Double]
    private var oldest = 0
    private var historyCount = 0
    private let historyCapacity: Int
    private var progressed = 0
    private var fadeSamples = 0

    init?(impulse: [Double], blockSize: Int, maximumImpulseLength: Int) {
        guard (1...1_048_576).contains(maximumImpulseLength),
              impulse.count <= maximumImpulseLength,
              let initial = PartitionedFFTConvolver(impulse: impulse, blockSize: blockSize) else {
            return nil
        }
        self.blockSize = blockSize
        self.maximumImpulseLength = maximumImpulseLength
        active = initial
        historyCapacity = (maximumImpulseLength + blockSize - 2) / blockSize
        history = [Double](repeating: 0, count: historyCapacity * blockSize)
        alternate = [Double](repeating: 0, count: blockSize)
    }

    var isSwitching: Bool { next != nil }

    /// Reject overlapping requests — queue/coalesce them outside this unit.
    /// Preserve exact old and new endpoints with a complementary raised cosine.
    @discardableResult
    mutating func beginSwitch(impulse: [Double], fadeBlocks: Int) -> Bool {
        guard next == nil, impulse.count <= maximumImpulseLength,
              (1...4096).contains(fadeBlocks),
              let fresh = PartitionedFFTConvolver(impulse: impulse, blockSize: blockSize) else { return false }
        var candidate = fresh
        let size = blockSize
        for n in 0..<historyCount {
            let offset = ((oldest + n) % historyCapacity) * size
            let good = history.withUnsafeBufferPointer { buffer in
                let input = UnsafeBufferPointer(rebasing: buffer[offset..<(offset + size)])
                return alternate.withUnsafeMutableBufferPointer { candidate.process(input: input, output: $0) }
            }
            guard good else { return false }
        }
        next = candidate
        progressed = 0
        fadeSamples = fadeBlocks * blockSize
        return true
    }

    /// Input and output must be nonoverlapping. Contract and tail handling are
    /// the same as in PartitionedFFTConvolver. Bad inputs leave both paths unchanged.
    @discardableResult
    mutating func process(input: UnsafeBufferPointer<Double>,
                          output: UnsafeMutableBufferPointer<Double>) -> Bool {
        guard input.count == blockSize, output.count == blockSize,
              input.allSatisfy({ $0.isFinite }) else { return false }
        if next != nil {
            let success = alternate.withUnsafeMutableBufferPointer { next!.process(input: input, output: $0) }
            guard success else { return false }
        }
        guard active.process(input: input, output: output) else { return false }
        if next != nil {
            for i in 0..<blockSize {
                let t = fadeSamples == 1 ? 1 : Double(progressed + i) / Double(fadeSamples - 1)
                let weight = 0.5 - 0.5 * cos(.pi * t)
                output[i] += weight * (alternate[i] - output[i])
            }
            progressed += blockSize
            if progressed == fadeSamples {
                active = next!
                next = nil
            }
        }
        if historyCapacity > 0 {
            let slot = ((oldest + historyCount) % historyCapacity) * blockSize
            for i in 0..<blockSize { history[slot + i] = input[i] }
            if historyCount < historyCapacity { historyCount += 1 }
            else { oldest = (oldest + 1) % historyCapacity }
        }
        return true
    }

    /// Cancel an unfinished switch and retain the last fully selected kernel.
    mutating func reset() {
        next = nil
        active.reset()
        oldest = 0
        historyCount = 0
    }
}
