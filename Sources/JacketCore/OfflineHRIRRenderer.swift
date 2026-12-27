import Foundation

/// Four fixed, causal convolution paths for two virtual speakers to two ears.
/// Used during local preparation, never inside a device render callback.
public struct OfflineHRIRRenderer {
    private var ll: PartitionedFFTConvolver
    private var lr: PartitionedFFTConvolver
    private var rl: PartitionedFFTConvolver
    private var rr: PartitionedFFTConvolver
    let blockSize: Int

    let tailFrames: Int

    public init(dataset: SOFAHRIRReference, left: SIMD3<Double>, right: SIMD3<Double>, blockSize: Int = 256) throws {
        try self.init(reference: .hrir(dataset), left: left, right: right, blockSize: blockSize)
    }

    public init(reference: ReferenceBinauralDataset, left: SIMD3<Double>, right: SIMD3<Double>,
                headphone: ReferenceBinauralDataset.HeadphoneProfile? = nil, blockSize: Int = 256) throws {
        let k = try reference.kernels(left:left,right:right,compensation:headphone)
        guard let ll = PartitionedFFTConvolver(impulse:k.0,blockSize:blockSize),
              let lr = PartitionedFFTConvolver(impulse:k.1,blockSize:blockSize),
              let rl = PartitionedFFTConvolver(impulse:k.2,blockSize:blockSize),
              let rr = PartitionedFFTConvolver(impulse:k.3,blockSize:blockSize)
        else { throw SOFAHRIRReference.Invalid.samples }
        self.ll = ll; self.lr = lr; self.rl = rl; self.rr = rr
        self.blockSize = blockSize
        self.tailFrames = max(max(k.0.count,k.1.count), max(k.2.count,k.3.count)) - 1
    }

    public mutating func process(left: [Double], right: [Double], outputs: inout [[Double]]) -> Bool {
        guard left.count == blockSize, right.count == blockSize,
              left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite),
              outputs.count == 4, outputs.allSatisfy({ $0.count == blockSize }) else { return false }
        return left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                outputs[0].withUnsafeMutableBufferPointer { ll.process(input: l, output: $0) }
                && outputs[1].withUnsafeMutableBufferPointer { lr.process(input: l, output: $0) }
                && outputs[2].withUnsafeMutableBufferPointer { rl.process(input: r, output: $0) }
                && outputs[3].withUnsafeMutableBufferPointer { rr.process(input: r, output: $0) }
            }
        }
    }
}
