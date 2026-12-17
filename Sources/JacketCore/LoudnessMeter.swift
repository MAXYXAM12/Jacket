import Foundation

/// ITU-R BS.1770-4 integrated loudness.
///
/// K-weighting (high-shelf pre-filter + RLB high-pass) followed by 400 ms
/// blocks with 75 % overlap, an absolute -70 LUFS gate and a relative -10 LU
/// gate. Computation is streaming: only one ring buffer of the block length
/// is kept, so whole-track analysis does not allocate another huge array.
public enum LoudnessMeter {
    private struct Biquad {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double

        func process(_ input: Double, state: inout BiquadState) -> Double {
            let output = b0 * input + b1 * state.x1 + b2 * state.x2
                - a1 * state.y1 - a2 * state.y2
            state.x2 = state.x1
            state.x1 = input
            state.y2 = state.y1
            state.y1 = output
            return output
        }
    }

    private struct BiquadState {
        var x1 = 0.0
        var x2 = 0.0
        var y1 = 0.0
        var y2 = 0.0
    }

    private struct LoudnessBlock {
        let energy: Double
        let loudness: Double
    }

    /// Incremental BS.1770 meter. Keeping the filter state, the 400 ms window
    /// and the gated block list across calls lets the audio pipeline analyse
    /// one block at a time instead of materialising the whole track.
    public struct Meter {
        private let windowLength: Int
        private let hop: Int
        private let shelf: Biquad
        private let highPass: Biquad
        private var firstStates: [BiquadState]
        private var secondStates: [BiquadState]
        private var ring: [Double]
        private var windowSum = 0.0
        private var frameIndex = 0
        private var windowsSinceRecompute = 0
        private var blocks: [LoudnessBlock] = []

        public init(channelCount: Int, sampleRate: Double, frameCount: Int) {
            let blockLength = max(64, Int((0.4 * sampleRate).rounded()))
            windowLength = max(1, min(blockLength, max(1, frameCount)))
            hop = max(1, blockLength / 4)
            shelf = LoudnessMeter.highShelf(sampleRate: sampleRate)
            highPass = LoudnessMeter.rlbHighPass(sampleRate: sampleRate)
            firstStates = Array(repeating: BiquadState(), count: max(1, channelCount))
            secondStates = Array(repeating: BiquadState(), count: max(1, channelCount))
            ring = [Double](repeating: 0, count: windowLength)
        }

        public mutating func process(_ channels: [[Double]]) {
            guard let first = channels.first, !first.isEmpty else { return }
            for offset in 0..<first.count {
                var squareSum = 0.0
                for channel in channels.indices {
                    let shelved = shelf.process(
                        channels[channel][offset],
                        state: &firstStates[channel]
                    )
                    let weighted = highPass.process(shelved, state: &secondStates[channel])
                    squareSum += weighted * weighted
                }
                let globalFrame = frameIndex + offset
                let slot = globalFrame % windowLength
                windowSum += squareSum - ring[slot]
                ring[slot] = squareSum

                let windowComplete = globalFrame >= windowLength - 1
                let onHopBoundary = (globalFrame - (windowLength - 1)) % hop == 0
                guard windowComplete, onHopBoundary else { continue }

                // Recompute periodically to keep the incremental sum free of drift.
                if windowsSinceRecompute >= 512 {
                    windowSum = ring.reduce(0.0, +)
                    windowsSinceRecompute = 0
                }
                windowsSinceRecompute += 1

                let energy = max(windowSum / Double(windowLength), 1e-30)
                let loudness = -0.691 + 10 * log10(energy)
                if loudness >= -70 {
                    blocks.append(LoudnessBlock(energy: energy, loudness: loudness))
                }
            }
            frameIndex += first.count
        }

        public func integratedLufs() -> Double {
            guard !blocks.isEmpty else { return -.infinity }
            let total = blocks.reduce(0.0) { $0 + $1.energy }
            let relativeGate = -0.691 + 10 * log10(max(total / Double(blocks.count), 1e-30)) - 10
            let gated = blocks.filter { $0.loudness >= relativeGate }
            guard !gated.isEmpty else { return -.infinity }
            let gatedEnergy = gated.reduce(0.0) { $0 + $1.energy }
            return -0.691 + 10 * log10(max(gatedEnergy / Double(gated.count), 1e-30))
        }
    }

    public static func integratedLufs(
        channels: [[Double]],
        sampleRate: Double
    ) -> Double {
        guard !channels.isEmpty, sampleRate > 0 else { return -.infinity }
        let frameCount = channels[0].count
        guard frameCount > 0 else { return -.infinity }
        var meter = Meter(
            channelCount: channels.count,
            sampleRate: sampleRate,
            frameCount: frameCount
        )
        meter.process(channels)
        return meter.integratedLufs()
    }

    /// RBJ high-shelf equivalent of the BS.1770 K-weighting pre-filter:
    /// +4 dB above ~1.68 kHz, S = 1.
    private static func highShelf(sampleRate: Double) -> Biquad {
        let gainDb = 3.999843853973347
        let f0 = 1681.974450955533
        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2 * Double.pi * f0 / sampleRate
        let cosine = cos(w0)
        let alpha = sin(w0) / 2 * sqrt((A + 1 / A) * (1.0 / 1.0 - 1.0) + 2.0)
        let rootA = sqrt(A)

        let b0 = A * ((A + 1) + (A - 1) * cosine + 2 * rootA * alpha)
        let b1 = -2 * A * ((A - 1) + (A + 1) * cosine)
        let b2 = A * ((A + 1) + (A - 1) * cosine - 2 * rootA * alpha)
        let a0 = (A + 1) - (A - 1) * cosine + 2 * rootA * alpha
        let a1 = 2 * ((A - 1) - (A + 1) * cosine)
        let a2 = (A + 1) - (A - 1) * cosine - 2 * rootA * alpha
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// RLB high-pass at ~38.14 Hz, Q ≈ 0.5.
    private static func rlbHighPass(sampleRate: Double) -> Biquad {
        let f0 = 38.13547087602444
        let q = 0.5003270373238773
        let w0 = 2 * Double.pi * f0 / sampleRate
        let cosine = cos(w0)
        let alpha = sin(w0) / (2 * q)

        let b0 = (1 + cosine) / 2
        let b1 = -(1 + cosine)
        let b2 = (1 + cosine) / 2
        let a0 = 1 + alpha
        let a1 = -2 * cosine
        let a2 = 1 - alpha
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }
}
