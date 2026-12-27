import Foundation

/// A full binaural room impulse response already contains the measured source
/// direction, ear transfer and room. This offline kernel builder picks exactly
/// one provenance; it cannot accidentally layer synthetic room FX onto a BRIR.
public enum BinauralRoomKernelReference {
    public struct StereoIR: Sendable {
        public let left, right: [Double]
        public let sampleRate: Double

        public init(left: [Double], right: [Double], sampleRate: Double) {
            self.left = left
            self.right = right
            self.sampleRate = sampleRate
        }
    }

    public enum Source: Sendable {
        case dryHRIR(StereoIR)
        case measuredBRIR(StereoIR)
    }
    public enum Invalid: Error { case response, sampleRate }

    public struct Result: Sendable {
        public let impulse: StereoIR
        public let includesRoom: Bool
        /// Only compensation delay, not fixture/source/acoustic or block latency.
        public let compensationDelayFrames: Int
    }

    /// HpTF must use the same sample rate and acoustic reference as the supplied
    /// kernel. Correction is a final per-ear FIR, with its common latency exposed.
    public static func prepare(_ source: Source,
                               compensation: HeadphoneCompensationReference.Pair? = nil,
                               compensationSampleRate: Double? = nil) throws -> Result {
        let input: StereoIR, includesRoom: Bool
        switch source {
        case .dryHRIR(let ir): input = ir; includesRoom = false
        case .measuredBRIR(let ir): input = ir; includesRoom = true
        }
        guard input.sampleRate.isFinite, (8000...384000).contains(input.sampleRate) else {
            throw Invalid.sampleRate
        }
        guard input.left.count == input.right.count, (1...1_048_320).contains(input.left.count),
              input.left.allSatisfy({ $0.isFinite && abs($0) <= 32 }),
              input.right.allSatisfy({ $0.isFinite && abs($0) <= 32 }) else { throw Invalid.response }
        guard let compensation else {
            return Result(impulse: input, includesRoom: includesRoom, compensationDelayFrames: 0)
        }
        guard let compensationSampleRate, compensationSampleRate.isFinite,
              abs(compensationSampleRate - input.sampleRate) < 0.01 else { throw Invalid.sampleRate }

        // One-time offline cascade; FIR is at most 257 taps. This applies the
        // same result as headphone compensation after rendering to each ear,
        // without adding a second independently scheduled transport.
        func cascade(_ ear: [Double], _ eq: [Double]) -> [Double] {
            var samples = [Double](repeating: 0, count: ear.count + eq.count - 1)
            for j in eq.indices where eq[j] != 0 {
                for i in ear.indices { samples[i + j] += ear[i] * eq[j] }
            }
            return samples
        }
        return Result(impulse: StereoIR(left: cascade(input.left, compensation.left),
                                       right: cascade(input.right, compensation.right), sampleRate: input.sampleRate),
                      includesRoom: includesRoom, compensationDelayFrames: compensation.delayFrames)
    }
}
