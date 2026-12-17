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
            let output = -input + buffered
            line[index] = input + output * 0.5
            index = (index + 1) % line.count
            return output
        }
    }

    public static func process(
        input: UnsafePointer<Float>,
        output: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        config: SpatialPrepConfig,
        send: Double,
        channelVariant: Int = 0
    ) {
        guard count > 0 else { return }
        if !config.roomEnabled || send <= 0 {
            if input != output {
                output.initialize(from: input, count: count)
            }
            return
        }

        let scale = config.roomPreset.roomScale
        let variantScale = channelVariant == 0 ? 1.0 : 1.037
        let baseDelay = config.earlyDelayMs * 0.001 * sampleRate * scale * variantScale
        let delays = [baseDelay, baseDelay * 1.31, baseDelay * 1.83].map { max(1, Int($0.rounded())) }
        let tapGains = [1.0, 0.72, 0.49]
        let earlyGain = pow(10.0, config.earlyLevelDb / 20.0)
        let lateGain = pow(10.0, config.lateLevelDb / 20.0)
        let rt60 = max(0.05, config.lateRt60Seconds * scale)
        let damping = exp(-2.0 * Double.pi * min(config.lateDampingHz, sampleRate * 0.45) / sampleRate)

        var combs = [1116, 1188, 1277, 1356].map { base -> Comb in
            let length = max(8, Int((Double(base) * sampleRate / 44_100.0 * scale).rounded()))
            let delaySeconds = Double(length) / sampleRate
            return Comb(
                line: [Double](repeating: 0, count: length),
                feedback: pow(10.0, -3.0 * delaySeconds / rt60),
                damping: damping
            )
        }
        var allpasses = [225, 341].map { base in
            Allpass(line: [Double](repeating: 0, count: max(4, Int(Double(base) * sampleRate / 44_100.0))))
        }

        var driven = [Double](repeating: 0, count: count)
        var slowEnvelope = 0.0
        let envelopeRelease = exp(-1.0 / (sampleRate * 0.12))
        let protection = min(max(config.transientProtection, 0), 1)
        let sendLevel = min(max(send, 0), 1)

        for i in 0..<count {
            let dry = Double(input[i])
            let magnitude = abs(dry)
            let onset = min(1, max(0, magnitude - slowEnvelope * 1.8) / (magnitude + 1e-9))
            let sendGate = 1.0 - protection * onset
            slowEnvelope = max(magnitude, slowEnvelope * envelopeRelease)
            let source = dry * sendLevel * sendGate
            driven[i] = source

            var early = 0.0
            for tap in delays.indices where i >= delays[tap] {
                early += driven[i - delays[tap]] * tapGains[tap]
            }

            var late = 0.0
            for comb in combs.indices {
                late += combs[comb].process(source)
            }
            late /= Double(combs.count)
            for pass in allpasses.indices {
                late = allpasses[pass].process(late)
            }
            output[i] = Float(dry + early * earlyGain + late * lateGain)
        }
    }
}
