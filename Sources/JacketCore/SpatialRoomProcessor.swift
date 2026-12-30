import Foundation
import AVFAudio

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

    /// Persistent late-field delay network for arbitrary sequential blocks.
    public final class State {
        private var combs: [Comb]
        private var allpasses: [Allpass]
        private let lateGain: Double

        public init(sampleRate: Double, config: SpatialPrepConfig, send: Double, channelVariant: Int = 0) {
            let scale = config.roomPreset.roomScale
            let variantScale = channelVariant == 0 ? 1.0 : 1.037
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
        }

        public func lateSample(_ source: Double) -> Double {
            var late = 0.0
            for comb in combs.indices { late += combs[comb].process(source) }
            late /= Double(combs.count)
            for pass in allpasses.indices { late = allpasses[pass].process(late) }
            return late * lateGain
        }
    }

    /// Independent late field for the calibrated room. Original front feeds
    /// drive this before the centre split; never fed back into mirror paths.
    final class LateField {
        private var left, right: State
        private let network: DiffuseFDN.Multiband?
        init?(rate: Double, config: SpatialPrepConfig) {
            guard config.separateTail else { return nil }
            network = config.fdnEnabled ? .init(rate: rate, config: config) : nil
            left = State(sampleRate: rate, config: config, send: 1)
            right = State(sampleRate: rate, config: config, send: 1, channelVariant: 1)
        }
        func fill(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ bed: AVAudioPCMBuffer?,
                  _ span: Range<Int>, cancelled: () -> Bool = { false }) -> Bool {
            guard let bed, let data = bed.floatChannelData,
                  bed.format.channelCount == (network == nil ? 2 : 8), span.lowerBound >= 0,
                  span.upperBound <= Int(bed.frameLength) else { return false }
            if let network {
                for i in span {
                    if i % 4096 == 0 && cancelled() { return false }
                    let y = network.sample(Double(l[i]), Double(r[i]))
                    for c in 0..<8 { data[c][i] = Float(y[c]) }
                }
                return true
            }
            for i in span {
                if i % 8192 == 0 && cancelled() { return false }
                data[0][i] = Float(left.lateSample(Double(l[i])))
                data[1][i] = Float(right.lateSample(Double(r[i])))
            }
            return true
        }
    }

    public struct EarlyTap: Sendable {
        public let milliseconds: Double
        public let gainDb: Double
    }

    public static func earlyTaps(settings: SpatialSettings, side: Int = 0, sampleRate: Double = 48_000) -> [EarlyTap] {
        var s = settings
        s.normalize()
        guard s.enabled, s.usesCalibratedRoom, (0...2).contains(side),
              sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else { return [] }
        let send = s.sideReverbBlend
        guard send > 0 else { return [] }
        let offset = s.earlyLevelDb + 20 * log10(send)
        return SpatialScene.reflections(s, side: side).filter { $0.gain > 0 }.map {
            EarlyTap(milliseconds: 1000 * ($0.relativeDelaySeconds * sampleRate).rounded() / sampleRate,
                     gainDb: offset + 20 * log10($0.gain))
        }.sorted { $0.milliseconds < $1.milliseconds }
    }

    /// Broadband energy decay of the calibrated late network at 48 kHz.
    public static func measureLateDecay(settings: SpatialSettings, includeBands: Bool = true) -> RoomDecayMeasurement? {
        var settings = settings
        guard settings.lateRt60Seconds.isFinite, settings.lateDampingHz.isFinite,
              settings.lateLevelDb.isFinite else { return nil }
        settings.normalize()
        let config = SpatialPrepConfig(settings: settings)
        guard settings.enabled, config.separateTail, settings.next.lateEnabled else { return nil }

        let sampleRate = 48_000.0
        let design = max(0.05, config.lateRt60Seconds * config.roomPreset.roomScale)
        let frameCount = Int(max(0.5, 2 * design + 0.2) * sampleRate)
        var state = State(sampleRate: sampleRate, config: config, send: 1)
        var energy = [Double](repeating: 0, count: frameCount)
        let centers: [Double] = includeBands ? [125, 250, 500, 1000, 2000, 4000, 8000] : []
        let network = config.fdnEnabled ? DiffuseFDN.Multiband(rate: sampleRate, config: config) : nil
        var directional = network.map { _ in DirectionalTailStatistics.Accumulator(sampleRate: sampleRate) }
        let count = network == nil ? 1 : 8
        var filters = (0..<count).flatMap { _ in centers.map { RoomOctaveFilter(rate: sampleRate, center: $0) } }
        let binWidth = 48
        var bandEnergy = centers.map { _ in [Double](repeating: 0, count: (frameCount + binWidth - 1) / binWidth) }
        for frame in energy.indices {
            if frame % 4096 == 0 && Task.isCancelled { return nil }
            let input = frame == 0 ? 1.0:0.0
            let taps = network?.sample(input,0)
            if let taps { directional?.append(taps) }
            for channel in 0..<count {
                let sample=taps?[channel] ?? state.lateSample(input)
                energy[frame]+=sample*sample
                for i in centers.indices {
                    let filtered=filters[channel*centers.count+i].sample(sample)
                    bandEnergy[i][frame/binWidth]+=filtered*filtered
                }
            }
        }
        guard let overall = RoomDecayMeasurement.integrate(energy, sampleRate: sampleRate, design: design) else { return nil }
        var bands: [RoomDecayMeasurement.Band] = []
        for (i, center) in centers.enumerated() {
            if Task.isCancelled { return nil }
            let result = RoomDecayMeasurement.integrate(bandEnergy[i], sampleRate: sampleRate / Double(binWidth), design: design)
            bands.append(.init(centerHz: center, rt60FromT20: result?.rt60FromT20))
        }
        return .init(seconds: overall.seconds, energyDb: overall.energyDb,
                     designRT60: design, rt60FromT20: overall.rt60FromT20,
                     rt60FromT30: overall.rt60FromT30, bands: bands,
                     directionalTail: directional?.finish(angles: DiffuseFDN.Multiband.angles))
    }

}
