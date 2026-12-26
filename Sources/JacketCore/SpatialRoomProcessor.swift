import Foundation

/// 轻量离线房间处理器：离散早期反射 + Schroeder 晚混响。
/// 瞬态保护只改变进入延迟网络的信号，原始干声始终原样保留。
public enum SpatialRoomProcessor {
    private struct Comb {
        var line: [Double]
        var index = 0
        var feedback: Double
        var damping: Double
        var dampState = 0.0

        mutating func process(_ input: Double) -> Double {
            let output = line[index]
            dampState = output * (1 - damping) + dampState * damping
            line[index] = input + dampState * feedback
            index = (index + 1) % line.count
            return output
        }
    }

    private struct Allpass {
        var line: [Double]
        var index = 0

        mutating func process(_ input: Double) -> Double {
            let buffered = line[index]
            let output = buffered - 0.5 * input
            line[index] = input + output * 0.5
            index = (index + 1) % line.count
            return output
        }
    }

    /// Persistent delay/envelope state for arbitrary sequential blocks; no
    /// allocation proportional to track length. Reinitialize on a discontinuity.
    public struct State {
        private var combs: [Comb]
        private var allpasses: [Allpass]
        private var driven: [Double]
        private var index = 0
        private var slowEnvelope = 0.0
        private let delays: [Int]
        private let tapGains = [1.0, 0.72, 0.49]
        private let earlyGain: Double
        private let lateGain: Double
        private let envelopeRelease: Double
        private let protection: Double
        private let sendLevel: Double
        private let enabled: Bool

        public init(sampleRate: Double, config: SpatialPrepConfig, send: Double, channelVariant: Int = 0) {
            let scale = config.roomPreset.roomScale
            let variantScale = channelVariant == 0 ? 1.0 : 1.037
            let baseDelay = config.earlyDelayMs * 0.001 * sampleRate * scale * variantScale
            delays = [baseDelay, baseDelay * 1.31, baseDelay * 1.83].map { max(1, Int($0.rounded())) }
            driven = [Double](repeating: 0, count: (delays.max() ?? 1) + 1)
            earlyGain = pow(10.0, config.earlyLevelDb / 20.0)
            lateGain = pow(10.0, config.lateLevelDb / 20.0)
            let rt60 = max(0.05, config.lateRt60Seconds * scale)
            let damping = exp(-2.0 * Double.pi * min(config.lateDampingHz, sampleRate * 0.45) / sampleRate)
            combs = [1116, 1188, 1277, 1356].map { base in
                let length = max(8, Int((Double(base) * sampleRate / 44_100.0 * scale * variantScale).rounded()))
                return Comb(line: [Double](repeating: 0, count: length),
                            feedback: pow(10.0, -3.0 * Double(length) / sampleRate / rt60),
                            damping: damping)
            }
            allpasses = [225, 341].map { base in
                Allpass(line: [Double](repeating: 0, count: max(4, Int(Double(base) * sampleRate / 44_100.0 * variantScale))))
            }
            envelopeRelease = exp(-1.0 / (sampleRate * 0.12))
            protection = min(max(config.transientProtection, 0), 1)
            sendLevel = min(max(send, 0), 1)
            enabled = config.roomEnabled && send > 0
        }

        fileprivate mutating func lateSample(_ source: Double) -> Double {
            var late = 0.0
            for comb in combs.indices { late += combs[comb].process(source) }
            late /= Double(combs.count)
            for pass in allpasses.indices { late = allpasses[pass].process(late) }
            return late * lateGain
        }

        public mutating func process(_ dry: Double) -> Double {
            guard enabled else { return dry }
            let magnitude = abs(dry)
            let onset = min(1, max(0, magnitude - slowEnvelope * 1.8) / (magnitude + 1e-9))
            let sendGate = 1.0 - protection * onset
            slowEnvelope = max(magnitude, slowEnvelope * envelopeRelease)
            let source = dry * sendLevel * sendGate
            driven[index] = source
            var early = 0.0
            for tap in delays.indices {
                early += driven[(index + driven.count - delays[tap]) % driven.count] * tapGains[tap]
            }
            index = (index + 1) % driven.count
            return dry + early * earlyGain + lateSample(source)
        }

        public mutating func process(input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>, count: Int) {
            for i in 0..<max(0, count) { output[i] = Float(process(Double(input[i]))) }
        }
    }

    /// Broadband energy decay of the Jacket late network at a fixed reference
    /// rate, before HRTF. A unit wet injection isolates this linear stage.
    public static func measureLateDecay(settings: SpatialSettings) -> RoomDecayMeasurement? {
        var settings = settings
        guard settings.lateRt60Seconds.isFinite, settings.lateDampingHz.isFinite,
              settings.lateLevelDb.isFinite, settings.earlyDelayMs.isFinite else { return nil }
        settings.normalize()
        let config = SpatialPrepConfig(settings: settings)
        let hasSend = config.sideReverbBlend > 0 ||
            (config.layout == .msThree && config.centerReverbBlend > 0)
        guard settings.enabled, config.roomEnabled, hasSend else { return nil }

        let sampleRate = 48_000.0
        let design = max(0.05, config.lateRt60Seconds * config.roomPreset.roomScale)
        // Leave a tail beyond the displayed -70 dB so finite integration
        // does not force a spurious steep slope near that range.
        let frameCount = Int(max(0.5, 2 * design + 0.2) * sampleRate)
        var state = State(sampleRate: sampleRate, config: config, send: 1)
        var energy = [Double](repeating: 0, count: frameCount)
        for frame in energy.indices {
            if frame % 4096 == 0 && Task.isCancelled { return nil }
            let sample = state.lateSample(frame == 0 ? 1 : 0)
            energy[frame] = sample * sample
        }
        return RoomDecayMeasurement.integrate(energy, sampleRate: sampleRate, design: design)
    }

    public static func process(
        input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>, count: Int,
        sampleRate: Double, config: SpatialPrepConfig, send: Double, channelVariant: Int = 0
    ) {
        guard count > 0, sampleRate.isFinite, sampleRate > 0 else { return }
        if !config.roomEnabled || send <= 0 {
            if input != output { output.update(from: input, count: count) }
            return
        }
        var state = State(sampleRate: sampleRate, config: config, send: send, channelVariant: channelVariant)
        state.process(input: input, output: output, count: count)
    }
}
