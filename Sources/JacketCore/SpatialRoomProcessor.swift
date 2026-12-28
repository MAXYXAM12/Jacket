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

    /// Persistent delay/envelope state for arbitrary sequential blocks; no
    /// allocation proportional to track length. Reinitialize on a discontinuity.
    public struct State {
        private var combs: [Comb]
        private var allpasses: [Allpass]
        private var driven: [Double]
        private var index = 0
        private var slowEnvelope = 0.0
        private let delays: [Int]
        private let tapGains = SpatialRoomProcessor.tapGains
        private let earlyGain: Double
        private let lateGain: Double
        private let envelopeRelease: Double
        private let protection: Double
        private let sendLevel: Double
        private let enabled: Bool

        public init(sampleRate: Double, config: SpatialPrepConfig, send: Double, channelVariant: Int = 0) {
            let scale = config.roomPreset.roomScale
            let variantScale = channelVariant == 0 ? 1.0 : 1.037
            delays = SpatialRoomProcessor.earlyTapDelays(config: config, sampleRate: sampleRate, variant: channelVariant)
            driven = [Double](repeating: 0, count: (delays.max() ?? 1) + 1)
            earlyGain = pow(10.0, config.earlyLevelDb / 20.0)
            lateGain = config.roomLateEnabled ? pow(10.0, config.lateLevelDb / 20.0) : 0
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

        mutating func lateSample(_ source: Double) -> Double {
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
            return dry + early * earlyGain + (lateGain > 0 ? lateSample(source) : 0)
        }

        public mutating func process(input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>, count: Int) {
            for i in 0..<max(0, count) { output[i] = Float(process(Double(input[i]))) }
        }
    }

    /// P/A room is downstream of residual routing. A single owner advances
    /// both delay networks once per sample, including across published spans.
    final class FrontRoom {
        private var left: State
        private var right: State
        init?(rate: Double, config: SpatialPrepConfig) {
            guard config.layout == .adaptive, config.roomEnabled, config.sideReverbBlend > 0 else { return nil }
            left = State(sampleRate:rate, config:config, send:config.sideReverbBlend)
            right = State(sampleRate:rate, config:config, send:config.sideReverbBlend, channelVariant:1)
        }
        func apply(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>,
                   _ span: Range<Int>, cancelled: () -> Bool = {false}) -> Bool {
            for start in stride(from:span.lowerBound,to:span.upperBound,by:4096) {
                if cancelled() { return false }
                let n = min(4096,span.upperBound-start)
                left.process(input:l+start,output:l+start,count:n)
                right.process(input:r+start,output:r+start,count:n)
            }
            return true
        }
    }

    // Late-only network. Original front feeds drive this before the dry
    // centre split. Never feed its output back into the mirror paths.
    final class LateField {
        private var left, right: State
        private let network:DiffuseFDN.Multiband?
        private var sendBudget: LateSendBudget?
        init?(rate:Double, config:SpatialPrepConfig) {
            guard config.separateTail else { return nil }
            sendBudget = config.lateSendBudgetEnabled ? LateSendBudget(rate: rate) : nil
            network=config.fdnEnabled ? .init(rate:rate,config:config) : nil
            left = State(sampleRate:rate,config:config,send:1)
            right = State(sampleRate:rate,config:config,send:1,channelVariant:1)
        }
        func fill(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ bed: AVAudioPCMBuffer?,
                  _ span: Range<Int>, cancelled: () -> Bool = {false}) -> Bool {
            guard let bed, let data = bed.floatChannelData,
                  bed.format.channelCount == (network==nil ? 2:8), span.lowerBound>=0,
                  span.upperBound<=Int(bed.frameLength) else { return false }
            if let network {
                for i in span {
                    if i%4096==0 && cancelled() { return false }
                    let send = source(l[i], r[i])
                    let y = network.sample(send.0, send.1)
                    for c in 0..<8 { data[c][i]=Float(y[c]) }
                }
                return true
            }
            for i in span {
                if i % 8192 == 0 && cancelled() { return false }
                let send = source(l[i], r[i])
                data[0][i] = Float(left.lateSample(send.0))
                data[1][i] = Float(right.lateSample(send.1))
            }
            return true
        }

        private func source(_ l: Float, _ r: Float) -> (Double, Double) {
            sendBudget?.apply(Double(l), Double(r)) ?? (Double(l), Double(r))
        }
    }

    private static let tapGains = [1.0, 0.72, 0.49]
    private static func earlyTapDelays(config: SpatialPrepConfig, sampleRate: Double, variant: Int) -> [Int] {
        let delay = config.earlyDelayMs * 0.001 * sampleRate * config.roomPreset.roomScale * (variant == 0 ? 1 : 1.037)
        return [1.0, 1.31, 1.83].map { max(1, Int((delay * $0).rounded())) }
    }

    /// Actual early taps, relative to unit dry input, before transient gating
    /// and HRTF. Mirror mode uses the same geometric paths as the renderer.
    public struct EarlyTap: Sendable {
        public let milliseconds: Double
        public let gainDb: Double
    }

    public static func earlyTaps(settings: SpatialSettings, side: Int = 0, sampleRate: Double = 48_000) -> [EarlyTap] {
        var s = settings
        s.normalize()
        guard s.enabled, s.effectiveRoomEnabled, !s.usesPhase,
              sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else { return [] }
        let send = s.layout == .msThree && side == 0 ? s.centerReverbBlend : s.sideReverbBlend
        guard send > 0 else { return [] }
        let offset = s.earlyLevelDb + DirectionalRoom.wetTrimDB(s) + 20 * log10(send)
        if s.usesRays {
            return SpatialScene.reflections(s, side: side).filter { $0.gain > 0 }.map {
                EarlyTap(milliseconds: 1000 * ($0.relativeDelaySeconds * sampleRate).rounded() / sampleRate,
                         gainDb: offset + 20 * log10($0.gain))
            }.sorted { $0.milliseconds < $1.milliseconds }
        }
        let config = SpatialPrepConfig(settings: s)
        guard config.roomEnabled else { return [] }
        let delays = earlyTapDelays(config: config, sampleRate: sampleRate, variant: s.layout == .msThree ? 0 : side)
        return zip(delays, tapGains).map {
            EarlyTap(milliseconds: 1000 * Double($0.0) / sampleRate, gainDb: offset + 20 * log10($0.1))
        }
    }

    /// Broadband energy decay of the Jacket late network at a fixed reference
    /// rate, before HRTF. A unit wet injection isolates this linear stage.
    public static func measureLateDecay(settings: SpatialSettings, includeBands: Bool = true) -> RoomDecayMeasurement? {
        var settings = settings
        guard settings.lateRt60Seconds.isFinite, settings.lateDampingHz.isFinite,
              settings.lateLevelDb.isFinite, settings.earlyDelayMs.isFinite else { return nil }
        settings.normalize()
        let config = SpatialPrepConfig(settings: settings)
        let hasSend = config.separateTail || config.sideReverbBlend > 0 ||
            (config.layout == .msThree && config.centerReverbBlend > 0)
        guard settings.enabled, (config.roomEnabled || config.separateTail), config.roomLateEnabled, hasSend else { return nil }

        let sampleRate = 48_000.0
        let design = max(0.05, config.lateRt60Seconds * config.roomPreset.roomScale)
        // Leave a tail beyond the displayed -70 dB so finite integration
        // does not force a spurious steep slope near that range.
        let frameCount = Int(max(0.5, 2 * design + 0.2) * sampleRate)
        var state = State(sampleRate: sampleRate, config: config, send: 1)
        var energy = [Double](repeating: 0, count: frameCount)
        let centers: [Double] = includeBands ? [125, 250, 500, 1000, 2000, 4000, 8000] : []
        let network=config.fdnEnabled ? DiffuseFDN.Multiband(rate:sampleRate,config:config) : nil
        var directional = network.map { _ in DirectionalTailStatistics.Accumulator(sampleRate: sampleRate) }
        let count=network==nil ? 1:8
        var filters = (0..<count).flatMap { _ in centers.map { RoomOctaveFilter(rate:sampleRate,center:$0) } }
        // Sum energy in 1 ms bins to bound the band analysis memory, even
        // at the longest room scale. Broadband remains sample-resolved.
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

    @discardableResult
    public static func process(
        input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>, count: Int,
        sampleRate: Double, config: SpatialPrepConfig, send: Double, channelVariant: Int = 0,
        isCancelled: () -> Bool = { false }
    ) -> Bool {
        guard count > 0, sampleRate.isFinite, sampleRate > 0, !isCancelled() else { return false }
        if !config.roomEnabled || send <= 0 {
            if input != output { output.update(from: input, count: count) }
            return !isCancelled()
        }
        var state = State(sampleRate: sampleRate, config: config, send: send, channelVariant: channelVariant)
        for start in stride(from: 0, to: count, by: 8192) {
            if isCancelled() { return false }
            state.process(input: input + start, output: output + start, count: min(8192, count - start))
        }
        return !isCancelled()
    }
}
