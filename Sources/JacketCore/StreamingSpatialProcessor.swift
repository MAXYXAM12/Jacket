import Foundation

/// Causal spatial preparation reference for continuous streams. States persist
/// across arbitrary block boundaries. The offline zero-phase path remains the
/// default for M/S until the audio transport is converted to block scheduling.
/// Call on a DSP worker; arrays returned by process() allocate memory.
public struct StreamingSpatialProcessor {
    private struct LowPass {
        let coefficient: Double
        var state = 0.0
        init(rate: Double, cutoff: Double) {
            coefficient = 1 - exp(-2 * .pi * max(1, min(cutoff, rate * 0.45)) / rate)
        }
        mutating func process(_ x: Double) -> Double {
            state += coefficient * (x - state)
            return state
        }
    }

    public let config: SpatialPrepConfig
    private var low: LowPass
    private var mid: LowPass
    private var highMid: LowPass
    private var crossfeed: CrossfeedProcessor
    private var firstRoom: SpatialRoomProcessor.State
    private var secondRoom: SpatialRoomProcessor.State
    private let gains: [Double]

    public init(sampleRate: Double, config: SpatialPrepConfig) {
        precondition(sampleRate.isFinite && sampleRate > 0)
        self.config = config
        low = LowPass(rate: sampleRate, cutoff: config.bassMonoHz)
        mid = LowPass(rate: sampleRate, cutoff: config.sideMidCrossoverHz)
        highMid = LowPass(rate: sampleRate, cutoff: config.hfSoftenFcHz)
        crossfeed = CrossfeedProcessor(sampleRate: sampleRate, cutoffHz: config.naturalCutoffHz,
            delayMs: config.naturalDelayMs, gainDb: config.naturalCrossfeedDb,
            compensateCenter: config.layout == .crossfeed)
        firstRoom = .init(sampleRate: sampleRate, config: config,
                          send: config.layout == .msThree ? config.centerReverbBlend : config.sideReverbBlend)
        secondRoom = .init(sampleRate: sampleRate, config: config,
                           send: config.sideReverbBlend, channelVariant: 1)
        gains = [config.bassMonoEnabled ? 0 : pow(10, config.sideLowGainDb / 20),
                 pow(10, config.sideMidGainDb / 20), pow(10, config.sideUpperMidGainDb / 20),
                 pow(10, config.sideHighGainDb / 20)]
    }

    /// Returns three (M/S/-S) or two (stereo) channels. Adaptive STFT is not
    /// yet a supported streaming layout; returns nil rather than silently changing mode.
    public mutating func process(left: [Float], right: [Float]) -> [[Float]]? {
        guard left.count == right.count, config.layout != .adaptive else { return nil }
        let count = left.count
        var a = [Float](repeating: 0, count: count), b = a
        var third = config.layout == .msThree ? a : []
        for i in 0..<count {
            let l = Double(left[i]), r = Double(right[i])
            switch config.layout {
            case .msThree:
                let m = (l + r) * 0.5
                let s = (l - r) * 0.5
                let band0 = low.process(s)
                let band1 = mid.process(s - band0)
                let band2 = highMid.process(s - band0 - band1)
                let band3 = s - band0 - band1 - band2
                let enhanced = (band0 * gains[0] + band1 * gains[1] + band2 * gains[2] + band3 * gains[3]) * config.sideGain
                a[i] = Float(firstRoom.process(m * config.centerGain))
                b[i] = Float(secondRoom.process(enhanced))
                third[i] = -b[i]
            case .speakerNatural:
                let x = crossfeed.process(left: l, right: r)
                a[i] = Float(firstRoom.process(x.left)); b[i] = Float(secondRoom.process(x.right))
            case .crossfeed:
                let x = crossfeed.process(left: l, right: r)
                a[i] = Float(x.left); b[i] = Float(x.right)
            case .stereoMonitor:
                a[i] = left[i]; b[i] = right[i]
            case .directStereo, .ambienceBed:
                a[i] = Float(firstRoom.process(l)); b[i] = Float(secondRoom.process(r))
            case .adaptive:
                return nil
            }
        }
        return config.layout == .msThree ? [a, b, third] : [a, b]
    }
}
