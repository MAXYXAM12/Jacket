import AVFAudio
import Accelerate
import Foundation

public struct CenterLockMetrics: Sendable, Equatable {
    public var signedOffsetDeg: Double
    public var centerOffsetDeg: Double
    public var centerILDDb: Double
    public var centerITDMicroseconds: Double
    public var staticWorldLockRmsDeg: Double
    public var headDriftRmsDeg: Double
    public var headDriftP95Deg: Double

    public init(signedOffsetDeg: Double = 0, centerOffsetDeg: Double = 0, centerILDDb: Double = 0,
                centerITDMicroseconds: Double = 0, staticWorldLockRmsDeg: Double = 0,
                headDriftRmsDeg: Double = 0, headDriftP95Deg: Double = 0) {
        self.signedOffsetDeg = signedOffsetDeg
        self.centerOffsetDeg = centerOffsetDeg
        self.centerILDDb = centerILDDb
        self.centerITDMicroseconds = centerITDMicroseconds
        self.staticWorldLockRmsDeg = staticWorldLockRmsDeg
        self.headDriftRmsDeg = headDriftRmsDeg
        self.headDriftP95Deg = headDriftP95Deg
    }
}

/// Offline HRTF-based measurement of center phantom-image placement and
/// head-turn drift using interaural level difference (ILD) mapped through a
/// calibrated HRTF HQ point-source ILD-to-azimuth curve. ILD is an energy ratio
/// and stays monotonic and stable on multi-loudspeaker phantom pairs and on short
/// continuous windows where waveform cross-correlation suffers multi-path peaks.
/// Angles: positive = right, negative = left.
@MainActor
public enum CenterLockProbe {

    private struct IldTable {
        var angles: [Double]
        var ilds: [Double] // dB (right minus left), strictly increasing after sorting
    }

    private static var tables: [Double: IldTable] = [:]

    // MARK: - Helpers

    private struct Biquad {
        var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        static func lowPass(rate: Double, hz: Double) -> Biquad {
            let w = 2 * Double.pi * hz / rate, cw = cos(w), sw = sin(w), q = 1.0 / 2.0.squareRoot(), alpha = sw / (2 * q), a0 = 1 + alpha
            return Biquad(b0: (1 - cw) / 2 / a0, b1: (1 - cw) / a0, b2: (1 - cw) / 2 / a0, a1: -2 * cw / a0, a2: (1 - alpha) / a0)
        }
        static func highPass(rate: Double, hz: Double) -> Biquad {
            let w = 2 * Double.pi * hz / rate, cw = cos(w), sw = sin(w), q = 1.0 / 2.0.squareRoot(), alpha = sw / (2 * q), a0 = 1 + alpha
            return Biquad(b0: (1 + cw) / 2 / a0, b1: -(1 + cw) / a0, b2: (1 + cw) / 2 / a0, a1: -2 * cw / a0, a2: (1 - alpha) / a0)
        }
        func run(_ x: [Double]) -> [Double] {
            var out = x, z1 = 0.0, z2 = 0.0
            for i in x.indices {
                let y = b0 * x[i] + z1
                z1 = b1 * x[i] - a1 * y + z2
                z2 = b2 * x[i] - a2 * y
                out[i] = y
            }
            return out
        }
    }

    public nonisolated static func ildDb(_ l: [Double], _ r: [Double]) -> Double {
        var el = 0.0, er = 0.0
        let n = min(l.count, r.count)
        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            guard let lb = lp.baseAddress, let rb = rp.baseAddress else { return }
            vDSP_dotprD(lb, 1, lb, 1, &el, vDSP_Length(n))
            vDSP_dotprD(rb, 1, rb, 1, &er, vDSP_Length(n))
        } }
        return 10 * log10((er + 1e-20) / (el + 1e-20))
    }

    public nonisolated static func bandLimit(_ l: [Double], _ r: [Double], rate: Double,
                                             lowHz: Double = 300, highHz: Double = 4500) -> (l: [Double], r: [Double]) {
        let hp = Biquad.highPass(rate: rate, hz: lowHz)
        let lp = Biquad.lowPass(rate: rate, hz: min(highHz, rate * 0.45))
        func runZeroPhase(_ x: [Double]) -> [Double] {
            Array(lp.run(hp.run(Array(hp.run(x).reversed()))).reversed())
        }
        return (runZeroPhase(l), runZeroPhase(r))
    }

    public nonisolated static func crossCorrelationLagSeconds(filteredL l: [Double], filteredR r: [Double],
                                                              rate: Double, maxLagSeconds: Double = 0.0012) -> Double {
        let n = min(l.count, r.count)
        let maxLag = Int((maxLagSeconds * rate).rounded())
        guard n > 2 * maxLag + 64, maxLag > 0 else { return 0 }
        var prefixL = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefixL[i + 1] = prefixL[i] + l[i] * l[i] }
        let loBase = maxLag, hiBase = n - maxLag
        var sumR = 0.0
        l.withUnsafeBufferPointer { _ in r.withUnsafeBufferPointer { rp in
            vDSP_svesqD(rp.baseAddress! + loBase, 1, &sumR, vDSP_Length(hiBase - loBase))
        } }
        guard sumR > 1e-24 else { return 0 }
        let count = 2 * maxLag + 1
        var corrs = [Double](repeating: 0, count: count)
        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            guard let baseL = lp.baseAddress, let baseR = rp.baseAddress else { return }
            let rStart = baseR + loBase, len = vDSP_Length(hiBase - loBase)
            for k in 0..<count {
                let lag = k - maxLag
                var dot = 0.0
                vDSP_dotprD(baseL + loBase + lag, 1, rStart, 1, &dot, len)
                let eL = max(1e-30, prefixL[hiBase + lag] - prefixL[loBase + lag])
                corrs[k] = dot / (eL * sumR).squareRoot()
            }
        } }
        var bestIdx = 0, bestVal = -Double.infinity
        for i in corrs.indices where corrs[i] > bestVal { bestVal = corrs[i]; bestIdx = i }
        var refined = Double(bestIdx - maxLag)
        if bestIdx > 0 && bestIdx < count - 1 {
            let a = corrs[bestIdx - 1], b = corrs[bestIdx], c = corrs[bestIdx + 1]
            let denom = a - 2 * b + c
            if abs(denom) > 1e-15 { refined += max(-1, min(1, 0.5 * (a - c) / denom)) }
        }
        return refined / rate
    }

    private static func ildTable(rate: Double) throws -> IldTable {
        if let t = tables[rate] { return t }
        let probe = defaultStimulus(rate: rate, durationSeconds: 0.6).left
        var pairs: [(angle: Double, ild: Double)] = []
        var az = -60.0
        while az <= 60.001 {
            let out = try renderReferenceMonoPoint(mono: probe, azimuthDeg: az, listenerYawDeg: 0, rate: rate)
            let l = Array(out.left[Int(0.08 * rate)..<Int(0.5 * rate)])
            let r = Array(out.right[Int(0.08 * rate)..<Int(0.5 * rate)])
            pairs.append((az, ildDb(l, r)))
            az += 2.0
        }
        let zeroIld = pairs.first(where: { abs($0.angle) < 1e-9 })?.ild ?? 0
        pairs = pairs.map { ($0.angle, $0.ild - zeroIld) }.sorted { $0.ild < $1.ild }
        let t = IldTable(angles: pairs.map(\.angle), ilds: pairs.map(\.ild))
        tables[rate] = t
        return t
    }

    private nonisolated static func angleFromIld(_ ild: Double, table: IldTable) -> Double {
        let a = table.angles, v = table.ilds
        if v.isEmpty { return 0 }
        if ild <= v[0] { return max(-70, a[0] + (ild - v[0]) / max(1e-6, v[1] - v[0]) * (a[1] - a[0])) }
        if ild >= v.last! { let n = v.count - 1; return min(70, a[n] + (ild - v[n]) / max(1e-6, v[n] - v[n - 1]) * (a[n] - a[n - 1])) }
        var lo = 0, hi = v.count - 1
        while hi - lo > 1 {
            let m = (lo + hi) / 2
            if v[m] <= ild { lo = m } else { hi = m }
        }
        return a[lo] + (ild - v[lo]) / max(1e-6, v[hi] - v[lo]) * (a[hi] - a[lo])
    }

    // MARK: - Deterministic stimulus and physical head trajectory

    private struct SplitMix64 {
        var state: UInt64
        mutating func nextUnit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(1 << 53)
        }
        mutating func gaussian() -> Double {
            let u1 = max(1e-12, nextUnit()), u2 = nextUnit()
            return (-2.0 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
        }
    }

    private nonisolated static func makeGaussianNoise(count: Int, seed: UInt64) -> [Double] {
        var rng = SplitMix64(state: seed)
        return (0..<count).map { _ in rng.gaussian() }
    }

    /// Symmetric stereo stimulus: correlated vocal-band center `m` plus
    /// anti-symmetric side `s` (`L = m + s, R = m - s`, equal L/R energy by
    /// construction). `sideToMidDb` sets Side/Mid energy ratio in dB.
    public nonisolated static func defaultStimulus(rate: Double = 48_000, durationSeconds: Double = 3.4,
                                                   sideToMidDb: Double = -10) -> (left: [Double], right: [Double]) {
        let n = Int((rate * durationSeconds).rounded())
        let rawM = makeGaussianNoise(count: n, seed: 90210)
        let rawS = makeGaussianNoise(count: n, seed: 90213)
        let hpV = Biquad.highPass(rate: rate, hz: 300), lpV = Biquad.lowPass(rate: rate, hz: 3400)
        let bpS = Biquad.lowPass(rate: rate, hz: 6000), hpS = Biquad.highPass(rate: rate, hz: 350)
        func zeroPhase(_ x: [Double], _ hp: Biquad, _ lp: Biquad) -> [Double] {
            Array(lp.run(hp.run(Array(hp.run(Array(lp.run(x).reversed())).reversed())).reversed()))
        }
        let mF = zeroPhase(rawM, hpV, lpV)
        let sF = zeroPhase(rawS, hpS, bpS)
        var em = 0.0, es = 0.0
        for i in 0..<n { em += mF[i] * mF[i]; es += sF[i] * sF[i] }
        let targetSide = em * pow(10.0, sideToMidDb / 10.0)
        let sScale = em > 1e-20 ? (targetSide / max(es, 1e-20)).squareRoot() : 0
        var l = [Double](repeating: 0, count: n), r = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            let syllabic = 0.75 + 0.25 * sin(2 * Double.pi * 4.1 * t) * (0.8 + 0.2 * sin(2 * Double.pi * 1.3 * t + 0.7))
            let mid = 0.14 * syllabic * mF[i]
            let s = 0.14 * sScale * sF[i]
            l[i] = mid + s
            r[i] = mid - s
        }
        return (l, r)
    }

    public nonisolated static func physicalHeadYawDeg(at t: Double) -> Double {
        guard t > 0 else { return 0 }
        let onset = min(1.0, t / 0.2)
        return onset * (29.0 * sin(2 * Double.pi * 0.45 * t) + 11.0 * sin(2 * Double.pi * 1.05 * t + 0.3) - 11.0 * sin(0.3))
    }

    public nonisolated static func listenerYawTrajectory(settings s: SpatialSettings, sensorRate: Double,
                                                         queryTimes: [Double]) -> [Double] {
        guard !queryTimes.isEmpty else { return [] }
        let step = 1.0 / max(10, sensorRate)
        let maxT = (queryTimes.max() ?? 0) + 2 * step
        let frames = Int((maxT * sensorRate).rounded()) + 4

        var yawFilter = OneEuroFilter(minCutoff: s.oneEuroMinCutoff, beta: s.oneEuroBeta, derivativeCutoff: s.oneEuroDerivativeCutoff)
        yawFilter.reset()
        var prediction = HeadPrediction()
        var smoothedYaw = 0.0
        var hasListenerState = false
        let trackingActive = s.enabled && s.trackingEnabled && !s.manualYawEnabled && s.layout.usesHeadTracking

        func limit(_ v: Double) -> Double {
            s.experiments.softYawLimit ? SpatialSettings.softLimitedYaw(v, limit: s.maxYawDeg) : min(max(v, -s.maxYawDeg), s.maxYawDeg)
        }

        var sampleTimes = [Double](repeating: 0, count: frames)
        var sampleYaws = [Double](repeating: 0, count: frames)
        for k in 0..<frames {
            let t = Double(k) * step
            sampleTimes[k] = t
            let yTrue = physicalHeadYawDeg(at: t)
            if !trackingActive {
                sampleYaws[k] = s.manualYawEnabled ? s.manualYawDeg : 0
                continue
            }
            let scaled = limit(yTrue * s.sensitivity)
            let filtered = limit(yawFilter.filter(scaled, timestamp: t))
            var estimate = filtered
            if s.next.predictionMS > 0 {
                let timing = PoseTiming(captured: t, processing: 0.004, rawYaw: yTrue, reliable: true)
                estimate = prediction.predict(filtered: filtered, timing: timing, now: t, outputDelay: 0.01, limitMS: s.next.predictionMS)
            }
            let targetX = limit(estimate)
            let coeff = SpatialRenderer.motionResponse(s.smoothing, angularError: Double(abs(targetX - smoothedYaw)))
            let factor = Double(hasListenerState ? SpatialRenderer.response(coeff, dt: step) : 1)
            hasListenerState = true
            smoothedYaw += factor * (targetX - smoothedYaw)
            sampleYaws[k] = smoothedYaw
        }

        var out = [Double](repeating: 0, count: queryTimes.count)
        var idx = 0
        for (i, q) in queryTimes.enumerated() {
            while idx + 1 < sampleTimes.count && sampleTimes[idx + 1] <= q { idx += 1 }
            out[i] = sampleYaws[idx]
        }
        return out
    }

    // MARK: - Offline renderers

    public static func renderReferenceMonoPoint(mono: [Double], azimuthDeg: Double, listenerYawDeg: Double,
                                                rate: Double = 48_000) throws -> (left: [Double], right: [Double]) {
        let extra = Int(0.15 * rate)
        let total = ((mono.count + extra + 2047) / 2048) * 2048
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let inBuf = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(total)) else {
            throw SpatialBasisProbeError.render("reference format")
        }
        inBuf.frameLength = AVAudioFrameCount(total)
        if let d = inBuf.floatChannelData {
            for i in 0..<min(mono.count, total) { d[0][i] = Float(mono[i]) }
        }

        let engine = AVAudioEngine()
        defer { engine.stop(); engine.reset() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        let env = AVAudioEnvironmentNode()
        engine.attach(env)
        env.outputType = .headphones
        env.renderingAlgorithm = .HRTFHQ
        env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        env.distanceAttenuationParameters.referenceDistance = 1.5
        env.distanceAttenuationParameters.rolloffFactor = 0
        if #available(macOS 15.0, *) { env.isListenerHeadTrackingEnabled = false }
        env.reverbParameters.enable = false
        engine.connect(env, to: engine.mainMixerNode, format: format)

        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: env, format: monoFmt)
        player.sourceMode = .pointSource
        player.renderingAlgorithm = .HRTFHQ
        player.reverbBlend = 0
        let rad = azimuthDeg * Double.pi / 180
        player.position = AVAudio3DPoint(x: Float(sin(rad) * 1.5), y: 0, z: Float(-cos(rad) * 1.5))
        engine.prepare()
        try engine.start()
        player.scheduleBuffer(inBuf, at: nil, options: [])
        player.play()
        env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: Float(listenerYawDeg), pitch: 0, roll: 0)

        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else {
            throw SpatialBasisProbeError.render("reference out")
        }
        var l = [Double](repeating: 0, count: total), r = [Double](repeating: 0, count: total)
        var offset = 0
        while offset < total {
            let count = AVAudioFrameCount(min(2048, total - offset))
            let status = try engine.renderOffline(count, to: out)
            guard status == .success, let d = out.floatChannelData else {
                throw SpatialBasisProbeError.render("reference renderOffline")
            }
            for i in 0..<Int(count) { l[offset + i] = Double(d[0][i]); r[offset + i] = Double(d[1][i]) }
            offset += Int(count)
        }
        player.stop()
        return (l, r)
    }

    private static func renderBusesWithYaws(channels: SpatialChannels, stereo: AVAudioPCMBuffer, settings s: SpatialSettings,
                                            bodyFrames: Int, blockYaws: [Double], blockFrames: Int) throws -> (left: [Double], right: [Double]) {
        let rate = stereo.format.sampleRate
        let total = ((bodyFrames + blockFrames - 1) / blockFrames) * blockFrames
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
            throw SpatialBasisProbeError.render("bus format")
        }
        var rs = s
        rs.trackingEnabled = false
        rs.outputLimiter = false
        rs.manualYawEnabled = false
        rs.normalize()

        let engine = AVAudioEngine()
        let renderer = SpatialRenderer(engine: engine)
        defer { renderer.stop(); engine.stop(); renderer.disconnect() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(blockFrames))
        renderer.apply(rs)
        try renderer.connect(layout: s.layout, outputFormat: format)
        renderer.setHeadroomGain(1)
        renderer.setAdaptiveAudition(.combined)
        engine.prepare()
        try engine.start()
        try renderer.schedule(channels: channels, stereoBuffer: stereo, layout: s.layout, offset: 0, through: bodyFrames, completion: {})
        renderer.setManualListener(yawDegrees: blockYaws.first ?? 0)
        renderer.play()

        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(blockFrames)) else {
            throw SpatialBasisProbeError.render("bus out")
        }
        var l = [Double](repeating: 0, count: total), r = [Double](repeating: 0, count: total)
        var offset = 0, blockIndex = 0
        while offset < total {
            let count = AVAudioFrameCount(min(blockFrames, total - offset))
            let y = blockYaws.isEmpty ? 0 : blockYaws[min(blockYaws.count - 1, blockIndex)]
            renderer.setManualListener(yawDegrees: y)
            blockIndex += 1
            var renderedOK = false
            for _ in 0..<8 {
                let status = try engine.renderOffline(count, to: out)
                if status == .success { renderedOK = true; break }
                Thread.sleep(forTimeInterval: 0.0005)
            }
            guard renderedOK, let d = out.floatChannelData else {
                throw SpatialBasisProbeError.render("bus renderOffline failed")
            }
            let n = Int(min(out.frameLength, count))
            for i in 0..<n { l[offset + i] = Double(d[0][i]); r[offset + i] = Double(d[1][i]) }
            offset += Int(count)
        }
        renderer.stop()
        return (Array(l.prefix(bodyFrames)), Array(r.prefix(bodyFrames)))
    }

    // MARK: - Public measurement

    /// Computes static center offset at yaw=0, static world-lock RMS over
    /// `staticYaws` (`theta_ear(y) + y` relative to ideal `-y`), and dynamic
    /// head-turn drift relative to each candidate's own static world position
    /// (`thetaWorld(t) = Y_true(t) + theta_ear(t)`).
    public static func measure(settings s: SpatialSettings, rate: Double = 48_000,
                               stimulusL: [Double]? = nil, stimulusR: [Double]? = nil,
                               sensorRate: Double = 60, includeDynamic: Bool = true,
                               staticYaws: [Double] = [-30, -15, 0, 15, 30],
                               isCancelled: () -> Bool = { false }) async throws -> CenterLockMetrics {
        let neededSec = 3.3
        let generated = (stimulusL == nil || stimulusR == nil) ? defaultStimulus(rate: rate, durationSeconds: max(neededSec, Double(stimulusL?.count ?? 0) / rate)) : (left: [], right: [])
        let srcL = stimulusL ?? generated.left, srcR = stimulusR ?? generated.right
        let available = min(srcL.count, srcR.count)
        let dynFrames = min(available, Int((3.2 * rate).rounded()))
        let statFrames = min(dynFrames, Int(1.4 * rate))
        guard statFrames > Int(0.4 * rate) else { return CenterLockMetrics() }

        var prepS = s
        prepS.trackingEnabled = false
        prepS.outputLimiter = false
        prepS.manualYawEnabled = false
        prepS.normalize()

        let table = try ildTable(rate: rate)
        let statA = Int(0.12 * rate), statB = statFrames - Int(0.06 * rate)

        guard s.enabled, s.layout != .crossfeed,
              let ch = SpatialPreprocessor.process(stereo: inBufFactory(srcL, srcR, statFrames, dynFrames, rate: rate), config: SpatialPrepConfig(settings: prepS), tailFrames: 0, isCancelled: isCancelled),
              let stereoBuf = stereoBufferFactory(srcL, srcR, dynFrames, rate: rate) else {
            return CenterLockMetrics()
        }
        // Use stereoBuf (dynFrames) as stereo reference for schedule, and slice ch to statFrames/dynFrames via through.
        guard let statStereo = stereoBufferFactory(srcL, srcR, statFrames, rate: rate) else { return CenterLockMetrics() }

        var earAzByYaw: [Double: Double] = [:]
        var ildAtZero = 0.0, itdAtZeroUs = 0.0
        for y in staticYaws {
            if isCancelled() { break }
            let yaws = [Double](repeating: y, count: (statFrames + 2047) / 2048)
            let out = try renderBusesWithYaws(channels: ch, stereo: statStereo, settings: prepS, bodyFrames: statFrames, blockYaws: yaws, blockFrames: 2048)
            let segL = Array(out.left[statA..<max(statA + 64, statB)]), segR = Array(out.right[statA..<max(statA + 64, statB)])
            let v = ildDb(segL, segR)
            let az = angleFromIld(v, table: table)
            earAzByYaw[y] = az
            if abs(y) < 1e-9 {
                ildAtZero = v
                let f = bandLimit(segL, segR, rate: rate)
                itdAtZeroUs = crossCorrelationLagSeconds(filteredL: f.l, filteredR: f.r, rate: rate) * 1e6
            }
        }
        let signed0 = earAzByYaw[0] ?? 0
        var lockSq: [Double] = []
        for y in staticYaws { if let az = earAzByYaw[y] { lockSq.append(pow(az + y, 2)) } }
        let staticLockRms = lockSq.isEmpty ? 0 : (lockSq.reduce(0, +) / Double(lockSq.count)).squareRoot()

        var driftRms = 0.0, driftP95 = 0.0
        if includeDynamic && dynFrames >= Int(2.0 * rate) {
            let blockFrames = Int((0.01 * rate).rounded())
            let countBlocks = (dynFrames + blockFrames - 1) / blockFrames
            let queryTimes = (0..<countBlocks).map { Double($0) * Double(blockFrames) / rate }
            let blockYaws = listenerYawTrajectory(settings: s, sensorRate: sensorRate, queryTimes: queryTimes)
            let dynOut = try renderBusesWithYaws(channels: ch, stereo: stereoBuf, settings: prepS, bodyFrames: dynFrames, blockYaws: blockYaws, blockFrames: blockFrames)

            let win = Int(0.08 * rate), hop = Int(0.02 * rate)
            var drifts: [Double] = []
            var wStart = Int(0.25 * rate)
            let endLimit = dynOut.left.count - win
            while wStart + win <= endLimit {
                let segL = Array(dynOut.left[wStart..<(wStart + win)]), segR = Array(dynOut.right[wStart..<(wStart + win)])
                let azEar = angleFromIld(ildDb(segL, segR), table: table)
                let tCenter = (Double(wStart) + 0.5 * Double(win)) / rate
                let worldPos = Self.physicalHeadYawDeg(at: tCenter) + azEar
                drifts.append(worldPos - signed0)
                wStart += hop
            }
            if !drifts.isEmpty {
                driftRms = (drifts.map { $0 * $0 }.reduce(0, +) / Double(drifts.count)).squareRoot()
                let absSorted = drifts.map { abs($0) }.sorted()
                driftP95 = absSorted[min(absSorted.count - 1, Int((0.95 * Double(absSorted.count - 1)).rounded()))]
            }
        }

        _ = statA
        return CenterLockMetrics(
            signedOffsetDeg: signed0, centerOffsetDeg: abs(signed0),
            centerILDDb: ildAtZero, centerITDMicroseconds: itdAtZeroUs,
            staticWorldLockRmsDeg: staticLockRms, headDriftRmsDeg: driftRms, headDriftP95Deg: driftP95
        )
    }

    private nonisolated static func inBufFactory(_ l: [Double], _ r: [Double], _ statFrames: Int, _ dynFrames: Int, rate: Double) -> AVAudioPCMBuffer {
        let n = max(statFrames, dynFrames)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { b.floatChannelData![0][i] = Float(l[i]); b.floatChannelData![1][i] = Float(r[i]) }
        return b
    }

    private nonisolated static func stereoBufferFactory(_ l: [Double], _ r: [Double], _ n: Int, rate: Double) -> AVAudioPCMBuffer? {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)
        guard let fmt, let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { b.floatChannelData![0][i] = Float(l[i]); b.floatChannelData![1][i] = Float(r[i]) }
        return b
    }

    // MARK: - Self-tests for automated gates

    /// ILD-based azimuth meter accuracy on pure HRTF HQ point sources.
    public static func pointAngleSelfTest(rate: Double = 48_000) throws -> (maxErrDeg: Double, rmsErrDeg: Double) {
        let table = try ildTable(rate: rate)
        let probe = Array(defaultStimulus(rate: rate, durationSeconds: 0.7, sideToMidDb: -6).left)
        let testAngles: [Double] = [-33.0, -17, -7, -2, 0, 2, 7, 17, 33]
        var errs: [Double] = []
        for az in testAngles {
            let out = try renderReferenceMonoPoint(mono: probe, azimuthDeg: az, listenerYawDeg: 0, rate: rate)
            let segL = Array(out.left[Int(0.1 * rate)..<Int(0.6 * rate)]), segR = Array(out.right[Int(0.1 * rate)..<Int(0.6 * rate)])
            let est = angleFromIld(ildDb(segL, segR), table: table)
            errs.append(est - az)
        }
        return (errs.map { abs($0) }.max() ?? 999, (errs.map { $0 * $0 }.reduce(0, +) / Double(errs.count)).squareRoot())
    }

    /// Verifies that per-block `setManualListener` updates during one offline
    /// render change the HRTF cues and that `thetaWorld = Y_true + theta_ear`
    /// stays near constant when `listenerYaw == Y_true` (perfect tracking) and
    /// swings when `listenerYaw == 0` (tracking off).
    public static func dynamicBlockTrackingSelfTest(rate: Double = 48_000) throws -> (perfectTrackErrRmsDeg: Double, trackingOffDriftRmsDeg: Double) {
        let table = try ildTable(rate: rate)
        let dur = 2.4
        let total = Int(dur * rate)
        let stim = defaultStimulus(rate: rate, durationSeconds: dur + 0.2)
        let azDeg = 12.0
        // Build reference mono point at fixed world az=12 rendered with varying listener yaw in blocks.
        // Render by feeding mono point source directly into environment with per-block listener orientation.
        let blockFrames = 480
        let blockCount = total / blockFrames
        let qTimes = (0..<blockCount).map { Double($0) * Double(blockFrames) / rate }
        let yTrueSeries = qTimes.map { physicalHeadYawDeg(at: $0) }

        func renderPointWithListenerYaws(_ listenerYaws: [Double]) throws -> ([Double], [Double]) {
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
                  let monoFmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return ([], []) }
            let eng = AVAudioEngine()
            defer { eng.stop(); eng.reset() }
            try eng.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: AVAudioFrameCount(blockFrames))
            let env = AVAudioEnvironmentNode()
            eng.attach(env)
            env.outputType = .headphones; env.renderingAlgorithm = .HRTFHQ
            if #available(macOS 15.0, *) { env.isListenerHeadTrackingEnabled = false }
            env.reverbParameters.enable = false
            env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
            env.distanceAttenuationParameters.referenceDistance = 1.5; env.distanceAttenuationParameters.rolloffFactor = 0
            eng.connect(env, to: eng.mainMixerNode, format: fmt)
            eng.prepare(); try eng.start()
            let src = Array(stim.left.prefix(total))
            let b = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(total))!
            b.frameLength = AVAudioFrameCount(total)
            for i in 0..<total { b.floatChannelData![0][i] = Float(src[i]) }
            let p = AVAudioPlayerNode()
            eng.attach(p); eng.connect(p, to: env, format: monoFmt)
            p.sourceMode = .pointSource; p.renderingAlgorithm = .HRTFHQ; p.reverbBlend = 0
            let rad = azDeg * Double.pi / 180
            p.position = AVAudio3DPoint(x: Float(sin(rad) * 1.5), y: 0, z: Float(-cos(rad) * 1.5))
            p.scheduleBuffer(b, at: nil, options: []); p.play()
            env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: Float(listenerYaws.first ?? 0), pitch: 0, roll: 0)
            var l: [Double] = [], r: [Double] = []
            l.reserveCapacity(total); r.reserveCapacity(total)
            for bi in 0..<blockCount {
                env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: Float(listenerYaws[bi]), pitch: 0, roll: 0)
                let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(blockFrames))!
                _ = try eng.renderOffline(AVAudioFrameCount(blockFrames), to: out)
                for i in 0..<Int(out.frameLength) { l.append(Double(out.floatChannelData![0][i])); r.append(Double(out.floatChannelData![1][i])) }
            }
            return (Array(l.prefix(total)), Array(r.prefix(total)))
        }

        func worldAngles(_ pair: ([Double], [Double])) -> [Double] {
            var out: [Double] = []
            let win = Int(0.1 * rate)
            var start = Int(0.2 * rate)
            while start + win <= total - win {
                let segL = Array(pair.0[start..<(start + win)]), segR = Array(pair.1[start..<(start + win)])
                let azEar = angleFromIld(ildDb(segL, segR), table: table)
                let tC = (Double(start) + 0.5 * Double(win)) / rate
                out.append(azEar + Self.physicalHeadYawDeg(at: tC))
                start += Int(0.05 * rate)
            }
            return out
        }

        let trackedPair = try renderPointWithListenerYaws(yTrueSeries)
        let offPair = try renderPointWithListenerYaws([Double](repeating: 0, count: blockCount))
        let waTrack = worldAngles(trackedPair), waOff = worldAngles(offPair)
        // World target is azDeg (12°); perfect tracking keeps world estimate near azDeg.
        let perfectErr = sqrt(waTrack.map { pow($0 - azDeg, 2) }.reduce(0, +) / Double(max(1, waTrack.count)))
        let offMean = waOff.reduce(0, +) / Double(max(1, waOff.count))
        let offRms = sqrt(waOff.map { pow($0 - offMean, 2) }.reduce(0, +) / Double(max(1, waOff.count)))
        return (perfectErr, offRms)
    }
}
