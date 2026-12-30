import Accelerate
import AVFAudio
import Foundation

private struct LabRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xD1B54A32D192ED03 : seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    mutating func uniform01() -> Double { Double((next() >> 11) & ((1 << 53) - 1)) / 9_007_199_254_740_992.0 }
    mutating func gaussian() -> Double {
        let u1 = max(1e-12, uniform01()), u2 = uniform01()
        return (-2.0 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

private struct LabStem {
    var mono: [Double]
    var az: Double
    var name: String
}

private struct LabMusicFixture {
    var inputL: [Double]
    var inputR: [Double]
    var bodyFrames: Int
    var sampleRate: Double
    var stems: [LabStem]
    var ambientL: [Double]
    var ambientR: [Double]
}

private struct LabBasisSet {
    var azimuths: [Double]
    var left: [[Double]]
    var right: [[Double]]
    var gram: [[Double]]
    var winStart: Int
    var winCount: Int
}

@MainActor
public enum SpatialBinauralLab {
    public enum LabError: LocalizedError {
        case unavailable(String)
        case render(String)

        public var errorDescription: String? {
            switch self {
            case .unavailable(let m), .render(let m): return m
            }
        }
    }

    public nonisolated static let basisAzimuths: [Double] = [-120, -90, -60, -40, -25, -12, 0, 12, 25, 40, 60, 90, 120]

    private struct WrapNoiseFixture {
        var noiseL: [Double]
        var noiseR: [Double]
        var inL: [Double]
        var inR: [Double]
        var bodyFrames: Int
        var stimStart: Int
    }

    private static var basisCache: [String: LabBasisSet] = [:]
    private static var musicCache: [String: LabMusicFixture] = [:]
    private static var referenceCache: [String: (left: [Double], right: [Double])] = [:]
    private static var wrapNoiseCache: [Int: WrapNoiseFixture] = [:]

    private static func wrapNoise(rate: Double) -> WrapNoiseFixture {
        let key = Int(rate.rounded())
        if let hit = wrapNoiseCache[key] { return hit }
        var rngL = LabRNG(seed: 0x77A9_2026_1122)
        var rngR = LabRNG(seed: 0x33B1_2026_5544)
        let stimStart = 4096
        let noiseCount = Int(0.36 * rate)
        var noiseL = [Double](repeating: 0, count: noiseCount), noiseR = [Double](repeating: 0, count: noiseCount)
        for i in 0..<noiseCount {
            noiseL[i] = rngL.gaussian() * 0.2
            noiseR[i] = rngR.gaussian() * 0.2
        }
        var l = [Double](repeating: 0, count: stimStart + noiseCount), r = l
        for i in 0..<noiseCount { l[stimStart + i] = noiseL[i]; r[stimStart + i] = noiseR[i] }
        let fx = WrapNoiseFixture(noiseL: noiseL, noiseR: noiseR, inL: l, inR: r, bodyFrames: l.count, stimStart: stimStart)
        wrapNoiseCache[key] = fx
        return fx
    }

    /// Cross-correlation Wiener estimate of binaural IR from mono white-noise excitation.
    /// Lag `lagStart + m` corresponds to `h[m]` relative to stimulus onset.
    private nonisolated static func crossCorrelatedIR(y: [Double], noise: [Double], stimStart: Int, lagStart: Int, lagCount: Int) -> [Double] {
        var h = [Double](repeating: 0, count: lagCount)
        guard noise.count > 64, !y.isEmpty else { return h }
        noise.withUnsafeBufferPointer { np in
            y.withUnsafeBufferPointer { yp in
                guard let nBase = np.baseAddress, let yBase = yp.baseAddress else { return }
                for m in 0..<lagCount {
                    let tau = lagStart + m
                    let i0 = max(0, -tau)
                    let i1 = min(noise.count, y.count - stimStart - tau)
                    guard i1 - i0 > 64 else { continue }
                    let len = vDSP_Length(i1 - i0)
                    var nE = 0.0
                    vDSP_svesqD(nBase + i0, 1, &nE, len)
                    var dot = 0.0
                    vDSP_dotprD(nBase + i0, 1, yBase + stimStart + tau + i0, 1, &dot, len)
                    h[m] = nE > 1e-30 ? dot / nE : 0
                }
            }
        }
        return h
    }

    // MARK: - Pure math helpers

    /// Projected cyclic coordinate descent for `min 1/2 w'G w - b'w` subject to `w >= 0`.
    public nonisolated static func solveNNLS(gram g: [[Double]], vector b: [Double], sweeps: Int = 250) -> [Double] {
        let n = min(b.count, g.count)
        guard n > 0 else { return [] }
        var w = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let diag = max(1e-18, g[i][i])
            w[i] = max(0, b[i] / diag)
        }
        let count = max(1, min(2000, sweeps))
        for _ in 0..<count {
            for i in 0..<n {
                guard i < g[i].count else { continue }
                var gw = 0.0
                for j in 0..<n where j < g[i].count { gw += g[i][j] * w[j] }
                let diag = max(1e-18, g[i][i])
                let next = max(0.0, w[i] - (gw - b[i]) / diag)
                w[i] = next.isFinite ? next : 0
            }
        }
        return w
    }

    public nonisolated static func centroidAzimuth(weights w: [Double], azimuths az: [Double]) -> (centroid: Double, sum: Double) {
        var s = 0.0, num = 0.0
        for i in 0..<min(w.count, az.count) where w[i] > 0 {
            s += w[i]
            num += w[i] * az[i]
        }
        return (s > 1e-18 ? num / s : 0, s)
    }

    private nonisolated static func dot(_ a: [Double], _ b: [Double]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var s = 0.0
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                for i in 0..<n { s += ap[i] * bp[i] }
            }
        }
        return s
    }

    nonisolated static func energyRange(_ x: [Double], _ lo: Int, _ hi: Int) -> Double {
        let a = max(0, min(x.count, lo)), b = max(a, min(x.count, hi))
        guard b > a else { return 0 }
        var s = 0.0
        for i in a..<b { s += x[i] * x[i] }
        return s
    }

    private nonisolated static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard v.isFinite else { return lo }
        return min(hi, max(lo, v))
    }

    // MARK: - Buffers and offline SpatialRenderer graph rendering

    private static func makeMonoBuffer(_ samples: [Double], rate: Double, frames: Int) -> AVAudioPCMBuffer? {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)), let d = b.floatChannelData
        else { return nil }
        b.frameLength = AVAudioFrameCount(frames)
        d[0].update(repeating: 0, count: frames)
        let n = min(frames, samples.count)
        for i in 0..<n { d[0][i] = Float(samples[i]) }
        return b
    }

    private static func makeStereoBuffer(_ l: [Double], _ r: [Double], rate: Double, frames: Int) -> AVAudioPCMBuffer? {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)), let d = b.floatChannelData
        else { return nil }
        b.frameLength = AVAudioFrameCount(frames)
        d[0].update(repeating: 0, count: frames)
        d[1].update(repeating: 0, count: frames)
        let nl = min(frames, l.count), nr = min(frames, r.count)
        for i in 0..<nl { d[0][i] = Float(l[i]) }
        for i in 0..<nr { d[1][i] = Float(r[i]) }
        return b
    }

    nonisolated private static func toDouble(_ buf: AVAudioPCMBuffer, channel: Int, frames: Int) -> [Double] {
        guard let d = buf.floatChannelData, frames > 0 else { return [Double](repeating: 0, count: max(0, frames)) }
        let ch = min(Int(buf.format.channelCount) - 1, max(0, channel))
        let n = min(frames, Int(buf.frameLength))
        var out = [Double](repeating: 0, count: frames)
        for i in 0..<n { out[i] = Double(d[ch][i]) }
        return out
    }

    /// Renders complete spatial buses (including `lateBed`, `routed`, rays, Apple Reverb and limiter)
    /// through a fresh offline manual-rendering `SpatialRenderer`. Stops and disconnects on exit.
    static func renderGraph(
        channels: SpatialChannels?,
        stereo: AVAudioPCMBuffer,
        layout: SpatialLayout,
        settings settingsIn: SpatialSettings,
        frames: Int,
        headroomGain: Float,
        yawDeg: Double,
        nonfinite: inout Int,
        isCancelled: () -> Bool = { false },
        stereoBed: Bool = false
    ) async throws -> (left: [Double], right: [Double]) {
        guard AppleCapabilities.spatialMixer else { throw LabError.unavailable("当前系统未提供 Spatial Mixer") }
        let rate = stereo.format.sampleRate
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
            throw LabError.render("无法创建输出格式")
        }
        var s = settingsIn
        s.trackingEnabled = false
        s.normalize()

        var engine: AVAudioEngine? = AVAudioEngine()
        var renderer: SpatialRenderer? = SpatialRenderer(engine: engine!)
        defer {
            renderer?.stop()
            engine?.stop()
            renderer?.disconnect()
            engine?.reset()
            renderer = nil
            engine = nil
        }
        guard let engine, let renderer else { throw LabError.render("engine 创建失败") }
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
            renderer.apply(s)
            try renderer.connect(layout: layout, outputFormat: format, stereoBed: stereoBed)
            renderer.setHeadroomGain(max(0, min(1, headroomGain)))
            renderer.setAdaptiveAudition(.combined)
            engine.prepare()
            try engine.start()
            try renderer.schedule(channels: channels, stereoBuffer: stereo, layout: layout, offset: 0, completion: {})
            renderer.setManualListener(yawDegrees: yawDeg)
            renderer.play()
        } catch {
            throw LabError.render("图调度失败：\(error.localizedDescription)")
        }
        guard renderer.isConnected else {
            throw LabError.render("空间图未处于离线双耳状态：\(renderer.graphEvidence)")
        }
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else { throw LabError.render("输出缓冲分配失败") }

        var l = [Double](repeating: 0, count: frames), r = [Double](repeating: 0, count: frames)
        var offset = 0
        var blockIndex = 0
        while offset < frames {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            let want = AVAudioFrameCount(min(2048, frames - offset))
            var rendered = false
            for _ in 0..<8 {
                let status = try engine.renderOffline(want, to: out)
                switch status {
                case .success:
                    guard out.frameLength == want else { throw LabError.render("离线输出帧数不完整 \(out.frameLength) != \(want)") }
                    rendered = true
                case .cannotDoInCurrentContext:
                    await Task.yield()
                case .insufficientDataFromInputNode, .error:
                    throw LabError.render("离线渲染状态异常：\(status.rawValue)")
                @unknown default:
                    throw LabError.render("未知离线渲染状态：\(status.rawValue)")
                }
                if rendered { break }
            }
            guard rendered, let d = out.floatChannelData else { throw LabError.render("离线渲染多次重试仍不可用") }
            for i in 0..<Int(want) {
                let lv = Double(d[0][i]), rv = Double(d[1][i])
                if !lv.isFinite { nonfinite += 1 }
                if !rv.isFinite { nonfinite += 1 }
                l[offset + i] = lv.isFinite ? lv : 0
                r[offset + i] = rv.isFinite ? rv : 0
            }
            offset += Int(want)
            blockIndex += 1
            if blockIndex % 16 == 0 { await Task.yield() }
        }
        return (l, r)
    }

    private struct PipelineRenderResult {
        var left: [Double]
        var right: [Double]
        var channels: SpatialChannels?
        var nonfinite: Int
    }

    @MainActor
    private static func runPipelineAndRender(
        settings sIn: SpatialSettings,
        inputL: [Double],
        inputR: [Double],
        bodyFrames: Int,
        tailFramesRequested: Int,
        sampleRate: Double,
        peakProtection: Bool,
        ceilingDb: Double,
        linearIR: Bool,
        isCancelled: @escaping () -> Bool
    ) async throws -> PipelineRenderResult {
        var s = sIn
        s.trackingEnabled = false
        s.normalize()
        let rate = sampleRate
        let total = ((bodyFrames + tailFramesRequested + 2047) / 2048) * 2048
        let tail = max(0, total - bodyFrames)
        guard let inBuf = makeStereoBuffer(inputL, inputR, rate: rate, frames: total) else {
            throw LabError.render("输入缓冲分配失败")
        }

        guard s.enabled else {
            var rawL = [Double](repeating: 0, count: total), rawR = [Double](repeating: 0, count: total)
            for i in 0..<bodyFrames { rawL[i] = inputL[i]; rawR[i] = inputR[i] }
            return PipelineRenderResult(left: rawL, right: rawR, channels: nil, nonfinite: 0)
        }

        let cfg = SpatialPrepConfig(settings: s)
        guard let ch = SpatialPreprocessor.process(stereo: inBuf, config: cfg, tailFrames: tail, isCancelled: isCancelled) else {
            throw LabError.render("SpatialPreprocessor 返回空（可能被取消或缓冲异常）")
        }
        let headroomGain: Float = (peakProtection && !linearIR) ? SpatialHeadroom.gain(channels: ch, original: inBuf, ceilingDb: ceilingDb, programFrames: bodyFrames) : 1.0

        if s.layout == .crossfeed {
            let stereoBuf = ch.stereoBuffer ?? inBuf
            let rawL = toDouble(stereoBuf, channel: 0, frames: total)
            let rawR = toDouble(stereoBuf, channel: 1, frames: total)
            var l = [Double](repeating: 0, count: total), r = [Double](repeating: 0, count: total)
            var nonfinite = 0
            for i in 0..<total {
                let lv = rawL[i] * Double(headroomGain), rv = rawR[i] * Double(headroomGain)
                if !lv.isFinite { nonfinite += 1 }
                if !rv.isFinite { nonfinite += 1 }
                l[i] = lv.isFinite ? lv : 0
                r[i] = rv.isFinite ? rv : 0
            }
            return PipelineRenderResult(left: l, right: r, channels: ch, nonfinite: nonfinite)
        }

        var nonfinite = 0
        let out = try await renderGraph(
            channels: ch, stereo: inBuf, layout: s.layout, settings: s,
            frames: total, headroomGain: headroomGain,
            yawDeg: s.manualYawEnabled ? s.manualYawDeg : 0,
            nonfinite: &nonfinite, isCancelled: isCancelled
        )
        return PipelineRenderResult(left: out.left, right: out.right, channels: ch, nonfinite: nonfinite)
    }

    // MARK: - Deterministic music fixture and clean physical reference

    private nonisolated static func panWithITD(_ mono: [Double], azDeg: Double, rate: Double) -> (l: [Double], r: [Double]) {
        let p = max(-1.0, min(1.0, azDeg / 90.0))
        let angle = (p + 1.0) * Double.pi / 4.0
        let gL = cos(angle), gR = sin(angle)
        let itdSec = max(-0.0006, min(0.0006, (azDeg / 30.0) * 0.0004))
        let lD = max(0, -itdSec) * rate
        let rD = max(0, itdSec) * rate
        func delayed(_ gain: Double, _ d: Double) -> [Double] {
            let base = Int(d.rounded(.down)), frac = d - Double(base)
            var out = [Double](repeating: 0, count: mono.count)
            for i in 0..<mono.count {
                let i0 = i - base
                let v0 = i0 >= 0 ? mono[i0] : 0
                let v1 = i0 - 1 >= 0 ? mono[i0 - 1] : 0
                out[i] = gain * (v0 * (1 - frac) + v1 * frac)
            }
            return out
        }
        return (delayed(gL, lD), delayed(gR, rD))
    }

    private static func buildMusicFixture(sampleRate: Double) -> LabMusicFixture {
        let rate = sampleRate
        let n = Int(3.6 * rate)
        var rng = LabRNG(seed: 0xBEEF_2026_1229)

        var vocal = [Double](repeating: 0, count: n)
        var ph = 0.0, f0S = 164.0
        let f0Notes = [146.83, 164.81, 196.0, 220.0, 196.0, 164.81, 174.61, 164.81]
        for i in 0..<n {
            let t = Double(i) / rate
            let target = f0Notes[min(f0Notes.count - 1, Int(t / 0.45))]
            f0S += 0.002 * (target - f0S)
            let f0 = f0S + 3.5 * sin(2 * Double.pi * 5.4 * t)
            ph += 2 * Double.pi * f0 / rate
            var v = 0.0
            for h in 1...14 {
                let hf = Double(h) * f0
                let form = exp(-pow((hf - 560) / 170, 2)) + 0.65 * exp(-pow((hf - 1420) / 240, 2)) + 0.35 * exp(-pow((hf - 2600) / 360, 2)) + 0.2
                v += form * sin(Double(h) * ph) / pow(Double(h), 0.55)
            }
            let syll = pow(0.5 + 0.5 * sin(2 * Double.pi * 3.0 * t), 1.6)
            vocal[i] = v * syll * 0.24 + rng.gaussian() * 0.002 * syll
        }

        var pluck = [Double](repeating: 0, count: n)
        let pNotes = [329.63, 392.0, 440.0, 523.25, 440.0, 392.0, 329.63, 293.66, 329.63, 392.0, 440.0, 587.33]
        let pSeg = 3.6 / Double(pNotes.count)
        for i in 0..<n {
            let t = Double(i) / rate
            let idx = min(pNotes.count - 1, Int(t / pSeg))
            let local = t - Double(idx) * pSeg
            let f = pNotes[idx]
            let env = exp(-local * 8.0) * (1 - exp(-local * 700))
            pluck[i] = (sin(2 * Double.pi * f * local) + 0.45 * sin(4 * Double.pi * f * local) + 0.22 * sin(6 * Double.pi * f * local)) * env * 0.26
        }

        var string = [Double](repeating: 0, count: n)
        var sph = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            let f = 246.94 + 2.5 * sin(2 * Double.pi * 0.7 * t) + 2.0 * sin(2 * Double.pi * 4.5 * t)
            sph += 2 * Double.pi * f / rate
            let env = 0.45 + 0.4 * sin(2 * Double.pi * 0.8 * t + 0.3) + 0.15 * sin(2 * Double.pi * 1.7 * t)
            string[i] = (sin(sph) * 0.65 + sin(2 * sph) * 0.22 + sin(3 * sph) * 0.12 + sin(4 * sph) * 0.06) * env * 0.2
        }

        var perc = [Double](repeating: 0, count: n)
        let percPeriod = 0.3
        for i in 0..<n {
            let t = Double(i) / rate
            let local = t.truncatingRemainder(dividingBy: percPeriod)
            let env = exp(-local * 90) * (1 - exp(-local * 1500))
            perc[i] = (0.6 * sin(2 * Double.pi * 1180 * local) + 0.4 * sin(2 * Double.pi * 2450 * local) + 0.25 * rng.gaussian()) * env * 0.22
        }

        var bass = [Double](repeating: 0, count: n)
        let bNotes = [65.41, 65.41, 73.42, 82.41, 98.0, 82.41, 73.42, 65.41]
        let bSeg = 3.6 / Double(bNotes.count)
        for i in 0..<n {
            let t = Double(i) / rate
            let idx = min(bNotes.count - 1, Int(t / bSeg))
            let local = t - Double(idx) * bSeg
            let f = bNotes[idx]
            let env = (1 - exp(-local * 150)) * exp(-local * 3.5)
            bass[i] = (sin(2 * Double.pi * f * local) + 0.3 * sin(4 * Double.pi * f * local)) * env * 0.32
        }

        var stems = [
            LabStem(mono: vocal, az: 0, name: "vocal"),
            LabStem(mono: pluck, az: -28, name: "pluck"),
            LabStem(mono: string, az: 32, name: "string"),
            LabStem(mono: perc, az: -12, name: "perc"),
            LabStem(mono: bass, az: 4, name: "bass"),
        ]

        var dryL = [Double](repeating: 0, count: n), dryR = [Double](repeating: 0, count: n)
        for st in stems {
            let (l, r) = panWithITD(st.mono, azDeg: st.az, rate: rate)
            for i in 0..<n { dryL[i] += l[i]; dryR[i] += r[i] }
        }
        let dryE = SpatialSignalDSP.energy(dryL) + SpatialSignalDSP.energy(dryR)
        var ambL = [Double](repeating: 0, count: n), ambR = [Double](repeating: 0, count: n)
        var l1 = 0.0, r1 = 0.0
        let aCoef = 1 - exp(-2 * Double.pi * 6000 / rate)
        for i in 0..<n {
            l1 += aCoef * (rng.gaussian() - l1)
            r1 += aCoef * (rng.gaussian() - r1)
            ambL[i] = l1
            ambR[i] = r1
        }
        let ambE = SpatialSignalDSP.energy(ambL) + SpatialSignalDSP.energy(ambR)
        let ambScale = ambE > 1e-20 ? sqrt(dryE * pow(10, -5.0 / 10.0) / ambE) : 0
        for i in 0..<n { ambL[i] *= ambScale; ambR[i] *= ambScale }

        var mixL = [Double](repeating: 0, count: n), mixR = [Double](repeating: 0, count: n)
        for i in 0..<n { mixL[i] = dryL[i] + ambL[i]; mixR[i] = dryR[i] + ambR[i] }
        var meterL = TruePeakMeter(), meterR = TruePeakMeter()
        meterL.append(mixL); meterR.append(mixR)
        let tp = max(meterL.finishedPeak(), meterR.finishedPeak(), 1e-12)
        let inScale = pow(10.0, -14.0 / 20.0) / tp

        for i in 0..<n {
            mixL[i] *= inScale; mixR[i] *= inScale
            ambL[i] *= inScale; ambR[i] *= inScale
        }
        for k in stems.indices { stems[k].mono = stems[k].mono.map { $0 * inScale } }
        return LabMusicFixture(inputL: mixL, inputR: mixR, bodyFrames: n, sampleRate: rate, stems: stems, ambientL: ambL, ambientR: ambR)
    }

    private static func musicFixture(rate: Double) -> LabMusicFixture {
        let key = "\(Int(rate.rounded()))"
        if let hit = musicCache[key] { return hit }
        let fx = buildMusicFixture(sampleRate: rate)
        musicCache[key] = fx
        return fx
    }

    private static func cleanReferenceSettings(layout: SpatialLayout, backend: SpatialBackend) -> SpatialSettings {
        var s = SpatialCalibration.cleanSettings(layout: layout, backend: backend)
        s.next.backend = backend
        s.outputLimiter = false
        s.roomEnabledAcrossLayouts = false
        s.trackingEnabled = false
        s.manualYawEnabled = false
        s.manualYawDeg = 0
        s.normalize()
        return s
    }

    private static func referenceBinaural(rate: Double, backend: SpatialBackend, fixture: LabMusicFixture) async throws -> (left: [Double], right: [Double]) {
        let be: SpatialBackend = .hrtfHQ
        let key = "\(Int(rate.rounded()))|\(be.rawValue)"
        if let hit = referenceCache[key] { return hit }
        let tailFrames = Int(1.2 * rate)
        let total = ((fixture.bodyFrames + tailFrames + 2047) / 2048) * 2048
        var nonfinite = 0
        var refL = [Double](repeating: 0, count: total), refR = [Double](repeating: 0, count: total)

        for st in fixture.stems {
            var s = cleanReferenceSettings(layout: .directStereo, backend: be)
            s.sideAzimuthDeg = abs(st.az)
            s.normalize()
            let zeros = [Double](repeating: 0, count: total)
            let b0 = makeMonoBuffer(st.az <= 0 ? st.mono : zeros, rate: rate, frames: total)!
            let b1 = makeMonoBuffer(st.az > 0 ? st.mono : zeros, rate: rate, frames: total)!
            let bed = makeStereoBuffer([], [], rate: rate, frames: total)!
            let ch = SpatialChannels(layout: .directStereo, buffers: [b0, b1], monoFormat: b0.format, stereoBuffer: bed)
            let out = try await renderGraph(channels: ch, stereo: bed, layout: .directStereo, settings: s, frames: total, headroomGain: 1, yawDeg: 0, nonfinite: &nonfinite)
            for i in 0..<total { refL[i] += out.left[i]; refR[i] += out.right[i] }
        }

        do {
            let s = cleanReferenceSettings(layout: .directStereo, backend: be)
            let ambBed = makeStereoBuffer(fixture.ambientL, fixture.ambientR, rate: rate, frames: total)!
            let ch = SpatialChannels(layout: .directStereo, buffers: [], monoFormat: nil, stereoBuffer: ambBed)
            let out = try await renderGraph(channels: ch, stereo: ambBed, layout: .directStereo, settings: s, frames: total, headroomGain: 1, yawDeg: 0, nonfinite: &nonfinite, stereoBed: true)
            for i in 0..<total { refL[i] += out.left[i]; refR[i] += out.right[i] }
        }

        guard nonfinite == 0 else { throw LabError.render("参考双耳渲染出现非有限采样") }
        referenceCache[key] = (refL, refR)
        return (refL, refR)
    }

    // MARK: - Basis Gram cache for NNLS direction estimation

    private static func basisSet(rate: Double, backend: SpatialBackend, start: Int, winCount: Int) async throws -> LabBasisSet {
        let be: SpatialBackend = .hrtfHQ
        let winStart = max(0, start - 128)
        let key = "\(Int(rate.rounded()))|\(be.rawValue)|\(winStart)|\(winCount)"
        if let hit = basisCache[key] { return hit }

        let renderFrames = ((winStart + winCount + 2047) / 2048) * 2048
        var bL = [[Double]](), bR = [[Double]]()
        var nonfinite = 0
        let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

        for az in basisAzimuths {
            let pair: (left: [Double], right: [Double])
            if abs(az) <= 90 {
                var s = cleanReferenceSettings(layout: .directStereo, backend: be)
                s.sideAzimuthDeg = abs(az)
                s.speakerRadiusMeters = 1.5
                s.distanceReferenceMeters = 1.5
                s.distanceRolloffFactor = 1.0
                s.normalize()
                var l0 = [Double](repeating: 0, count: renderFrames), r0 = [Double](repeating: 0, count: renderFrames)
                if az <= 0 { l0[start] = 0.25 } else { r0[start] = 0.25 }
                let b0 = makeMonoBuffer(l0, rate: rate, frames: renderFrames)!
                let b1 = makeMonoBuffer(r0, rate: rate, frames: renderFrames)!
                let bed = makeStereoBuffer([], [], rate: rate, frames: renderFrames)!
                let ch = SpatialChannels(layout: .directStereo, buffers: [b0, b1], monoFormat: monoFmt, stereoBuffer: bed)
                pair = try await renderGraph(channels: ch, stereo: bed, layout: .directStereo, settings: s, frames: renderFrames, headroomGain: 1, yawDeg: 0, nonfinite: &nonfinite)
            } else {
                var s = cleanReferenceSettings(layout: .adaptive, backend: be)
                s.adaptiveAmbientBlend = 1
                s.next.ambient = .points
                s.next.ambientAngle = abs(az)
                s.speakerRadiusMeters = 1.5
                s.distanceReferenceMeters = 1.5
                s.distanceRolloffFactor = 1.0
                s.normalize()
                let silent = [Double](repeating: 0, count: renderFrames)
                var rl = silent, rr = silent
                if az < 0 { rl[start] = 0.25 } else { rr[start] = 0.25 }
                let fl = makeMonoBuffer(silent, rate: rate, frames: renderFrames)!
                let fr = makeMonoBuffer(silent, rate: rate, frames: renderFrames)!
                let rlB = makeMonoBuffer(rl, rate: rate, frames: renderFrames)!
                let rrB = makeMonoBuffer(rr, rate: rate, frames: renderFrames)!
                let bed = makeStereoBuffer([], [], rate: rate, frames: renderFrames)!
                let ch = SpatialChannels(layout: .adaptive, buffers: [fl, fr], monoFormat: monoFmt, stereoBuffer: bed, routed: [rlB, rrB])
                pair = try await renderGraph(channels: ch, stereo: bed, layout: .adaptive, settings: s, frames: renderFrames, headroomGain: 1, yawDeg: 0, nonfinite: &nonfinite)
            }
            bL.append(Array(pair.left[winStart..<winStart + winCount]))
            bR.append(Array(pair.right[winStart..<winStart + winCount]))
        }
        guard nonfinite == 0, bL.count == basisAzimuths.count, bL.allSatisfy({ $0.count == winCount }) else {
            throw LabError.render("方向基 IR 渲染不完整")
        }
        var gram = [[Double]](repeating: [Double](repeating: 0, count: bL.count), count: bL.count)
        for i in 0..<bL.count {
            for j in i..<bL.count {
                let g = dot(bL[i], bL[j]) + dot(bR[i], bR[j])
                gram[i][j] = g
                gram[j][i] = g
            }
        }
        let set = LabBasisSet(azimuths: basisAzimuths, left: bL, right: bR, gram: gram, winStart: winStart, winCount: winCount)
        basisCache[key] = set
        return set
    }

    nonisolated private static func projectWeights(yL: [Double], yR: [Double], basis: LabBasisSet) -> [Double] {
        let n = basis.azimuths.count
        var b = [Double](repeating: 0, count: n)
        for j in 0..<n {
            b[j] = dot(basis.left[j], yL) + dot(basis.right[j], yR)
        }
        return solveNNLS(gram: basis.gram, vector: b, sweeps: 250)
    }

    // MARK: - Public batch evaluation entry point

    public static func evaluate(
        _ inputs: [SpatialCandidateInput],
        weights: SpatialScoreWeights,
        goal: SpatialLabGoal,
        sampleRate: Double,
        backend: SpatialBackend,
        useAppleBinaural: Bool,
        devSeedOffset: UInt64 = 0,
        isCancelled: @escaping () -> Bool = { false },
        perCandidate: (@Sendable (Int, Int, Double) -> Void)? = nil
    ) async throws -> [SpatialCandidateEvalOutcome] {
        var outcomes: [SpatialCandidateEvalOutcome] = []
        outcomes.reserveCapacity(inputs.count)
        var bestScore = 0.0

        for (idx, input) in inputs.enumerated() {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            let outcome = await evaluateOne(
                input: input, weights: weights, goal: goal, sampleRate: sampleRate,
                backend: backend, useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset,
                isCancelled: isCancelled
            )
            if let r = outcome.result, r.scores.safetyGatePassed {
                bestScore = max(bestScore, r.scores.weightedScore(weights: weights))
            }
            outcomes.append(outcome)
            perCandidate?(idx + 1, inputs.count, bestScore)
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return outcomes
    }

    private struct EvalContext {
        var peakProtection: Bool
        var ceilingDb: Double
        var normalization: Bool
        var upsampling: Bool
        var factor: Int
        var srcMode: SRCMode
        var renderBackend: SpatialBackend
    }

    private static func failedOutcome(for input: SpatialCandidateInput, error: Error, ctx: EvalContext, notesPrefix: [String] = []) -> SpatialCandidateEvalOutcome {
        let m = SpatialMetricVector()
        var checks = SpatialPresetLinter.check(input.settings, peakProtection: ctx.peakProtection)
        let errText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        checks.append(SpatialStaticCheck(id: "eval-render-failure", severity: .error, title: "离线双耳评测未完成：\(errText)", detail: "该候选在离线渲染阶段抛出错误，已标记安全门未通过，不影响同批其它候选。", suggestion: "检查该预设的房间/后端/几何参数组合。"))
        let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: input.settings.hasPA, staticChecks: checks)
        var notes = notesPrefix
        notes.append("评测失败（安全门未通过）：\(errText)")
        let c = SpatialEvaluatedCandidate(
            id: input.id, label: input.label, settings: input.settings, preset: input.preset,
            metrics: m, scores: scores, staticChecks: checks,
            dspSummary: input.settings.signalPath, notes: notes
        )
        return SpatialCandidateEvalOutcome(candidateID: input.id, result: c, errorMessage: errText)
    }

    private static func evaluateOne(
        input: SpatialCandidateInput,
        weights: SpatialScoreWeights,
        goal: SpatialLabGoal,
        sampleRate: Double,
        backend: SpatialBackend,
        useAppleBinaural: Bool,
        devSeedOffset: UInt64,
        isCancelled: @escaping () -> Bool
    ) async -> SpatialCandidateEvalOutcome {
        var s = input.settings
        s.normalize()
        let storedBackend = s.next.backend
        let renderBackend: SpatialBackend = .hrtfHQ
        s.next.backend = renderBackend
        s.normalize()

        let p = input.preset
        let ctx = EvalContext(
            peakProtection: p?.peakProtection ?? true,
            ceilingDb: p?.ceilingDB ?? -1.0,
            normalization: p?.normalization ?? false,
            upsampling: p?.upsampling ?? true,
            factor: p?.factor ?? 2,
            srcMode: p?.converter ?? .jacket,
            renderBackend: renderBackend
        )

        var notes: [String] = []
        if storedBackend != renderBackend {
            notes.append("离线评测统一渲染后端：\(renderBackend.rawValue)（预设存储后端 \(storedBackend.rawValue)）。")
        }
        if backend == .phase || storedBackend == .phase {
            notes.append("PHASE 为实时输出后端，离线双耳渲染与评分使用 HRTF HQ 代理（非 PHASE 实测分数）。")
        }

        let hasPA = s.hasPA
        if !hasPA {
            notes.append("非自适应方案：分离项按立体声串音隔离度评估")
        }

        let pa = await Task.detached(priority: .userInitiated) {
            SpatialBenchmark.paMetrics(for: s, sampleRate: sampleRate, devSeedOffset: devSeedOffset, shortStage1: false)
        }.value

        let canRunBinaural = useAppleBinaural && AppleCapabilities.spatialMixer
        if !canRunBinaural {
            let est = SpatialBenchmark.evaluateStage1PreHRTF(s, peakProtection: ctx.peakProtection, sampleRate: sampleRate, weights: weights, goal: goal, devSeedOffset: devSeedOffset)
            var m = est.metrics
            if hasPA {
                m.primarySdrDb = pa.primarySdrDb
                m.ambientSdrDb = pa.ambientSdrDb
                m.meanSdrDb = pa.meanSdrDb
                m.primarySiSdrDb = pa.primarySiSdrDb
                m.ambientSiSdrDb = pa.ambientSiSdrDb
                m.meanSiSdrDb = pa.meanSiSdrDb
                m.ambientIntoPrimaryDb = pa.ambientIntoPrimaryDb
                m.primaryIntoAmbientDb = pa.primaryIntoAmbientDb
                m.dsrDb = pa.dsrDb
                m.ambientToFrontLeakDb = pa.ambientToFrontLeakDb
                m.dryToAmbientLeakDb = pa.dryToAmbientLeakDb
                m.ambientSendCompleteness = hasPA ? 0.5 * (min(max(s.effectiveAmbientMidSend, 0), 1) + min(max(s.effectiveAmbientSideSend, 0), 1)) : 1
                m.processingRatio = pa.processingRatio
            }
            m.paClosureMaxAbs = max(m.paClosureMaxAbs, pa.paClosureMaxAbs)
            let checks = SpatialPresetLinter.check(s, peakProtection: ctx.peakProtection, normalization: ctx.normalization, ceilingDb: ctx.ceilingDb, upsampling: ctx.upsampling, factor: ctx.factor, srcMode: ctx.srcMode)
            let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: hasPA, staticChecks: checks)
            if !useAppleBinaural {
                notes.append("按请求未启用 Apple 双耳渲染（useAppleBinaural=false）：本结果为 Stage 1 纯 CPU + 解析代理指标，非双耳图实测。")
            } else {
                notes.append("Spatial Mixer 组件不可用：回退 Stage 1 纯 CPU + 解析代理指标。")
            }
            let c = SpatialEvaluatedCandidate(id: input.id, label: input.label, settings: input.settings, preset: input.preset, metrics: m, scores: scores, staticChecks: checks, dspSummary: s.signalPath, notes: notes)
            return SpatialCandidateEvalOutcome(candidateID: input.id, result: c, errorMessage: nil)
        }

        do {
            let m = try await measureFullBinaural(s: s, sampleRate: sampleRate, devSeedOffset: devSeedOffset, pa: pa, ctx: ctx, notes: &notes, isCancelled: isCancelled)
            let checks = SpatialPresetLinter.check(s, peakProtection: ctx.peakProtection, normalization: ctx.normalization, ceilingDb: ctx.ceilingDb, upsampling: ctx.upsampling, factor: ctx.factor, srcMode: ctx.srcMode)
            let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: hasPA, staticChecks: checks)
            notes.append("真实 Apple Spatial Mixer 离线渲染（\(renderBackend.rawValue)）；IR 探针在线性条件（限幅关、余量增益 1）测量，连续音乐带候选限幅与空间余量设置。")
            let c = SpatialEvaluatedCandidate(id: input.id, label: input.label, settings: input.settings, preset: input.preset, metrics: m, scores: scores, staticChecks: checks, dspSummary: s.signalPath, notes: notes)
            return SpatialCandidateEvalOutcome(candidateID: input.id, result: c, errorMessage: nil)
        } catch {
            return failedOutcome(for: input, error: error, ctx: ctx, notesPrefix: notes)
        }
    }

    private static func measureFullBinaural(
        s: SpatialSettings,
        sampleRate rate: Double,
        devSeedOffset: UInt64,
        pa: SpatialPAMetrics,
        ctx: EvalContext,
        notes: inout [String],
        isCancelled: @escaping () -> Bool
    ) async throws -> SpatialMetricVector {
        let be = ctx.renderBackend
        var m = SpatialMetricVector()

        m.primarySdrDb = pa.isApplicable ? pa.primarySdrDb : 0
        m.ambientSdrDb = pa.isApplicable ? pa.ambientSdrDb : 0
        m.meanSdrDb = pa.isApplicable ? pa.meanSdrDb : 0
        m.primarySiSdrDb = pa.isApplicable ? pa.primarySiSdrDb : 0
        m.ambientSiSdrDb = pa.isApplicable ? pa.ambientSiSdrDb : 0
        m.meanSiSdrDb = pa.isApplicable ? pa.meanSiSdrDb : 0
        m.ambientIntoPrimaryDb = pa.isApplicable ? pa.ambientIntoPrimaryDb : 0
        m.primaryIntoAmbientDb = pa.isApplicable ? pa.primaryIntoAmbientDb : 0
        m.dsrDb = pa.isApplicable ? pa.dsrDb : 0
        m.ambientToFrontLeakDb = pa.isApplicable ? pa.ambientToFrontLeakDb : 0
        m.dryToAmbientLeakDb = pa.isApplicable ? pa.dryToAmbientLeakDb : 0
        m.ambientSendCompleteness = s.hasPA ? 0.5 * (min(max(s.effectiveAmbientMidSend, 0), 1) + min(max(s.effectiveAmbientSideSend, 0), 1)) : 1
        m.paClosureMaxAbs = pa.paClosureMaxAbs
        m.processingRatio = pa.processingRatio

        // A. Continuous music render and loudness-matched timbre metrics.
        let fixture = musicFixture(rate: rate)
        let body = fixture.bodyFrames
        let tailReq = s.effectiveRoomEnabled ? Int(0.95 * rate) : Int(0.4 * rate)
        let musicRender = try await runPipelineAndRender(
            settings: s, inputL: fixture.inputL, inputR: fixture.inputR,
            bodyFrames: body, tailFramesRequested: tailReq, sampleRate: rate,
            peakProtection: ctx.peakProtection, ceilingDb: ctx.ceilingDb,
            linearIR: false, isCancelled: isCancelled
        )
        var nonfinite = musicRender.nonfinite
        let rawL = musicRender.left, rawR = musicRender.right
        var tpL = TruePeakMeter(), tpR = TruePeakMeter()
        tpL.append(rawL); tpR.append(rawR)
        m.truePeakDbTP = 20 * log10(max(tpL.finishedPeak(), tpR.finishedPeak(), 1e-12))

        let ref = try await referenceBinaural(rate: rate, backend: be, fixture: fixture)
        let anLo = Int(0.15 * rate), anHi = min(body, min(rawL.count, ref.left.count))
        let cWinL = Array(rawL[anLo..<max(anLo + 1, anHi)]), cWinR = Array(rawR[anLo..<max(anLo + 1, anHi)])
        let rWinL = Array(ref.left[anLo..<max(anLo + 1, anHi)]), rWinR = Array(ref.right[anLo..<max(anLo + 1, anHi)])
        let candLUFS = LoudnessMeter.integratedLufs(channels: [cWinL, cWinR], sampleRate: rate)
        let refLUFS = LoudnessMeter.integratedLufs(channels: [rWinL, rWinR], sampleRate: rate)
        let musicIacc: Double
        if candLUFS.isFinite, refLUFS.isFinite {
            m.absLoudnessTrimDb = abs(refLUFS - candLUFS)
            let gain = clamp(pow(10.0, (refLUFS - candLUFS) / 20.0), 0.03, 30.0)
            let mL = cWinL.map { $0 * gain }, mR = cWinR.map { $0 * gain }
            measureTimbre(mL: mL, mR: mR, rL: rWinL, rR: rWinR, rate: rate, m: &m)
            m.monoLossDb = SpatialBenchmark.monoLossDb(left: mL, right: mR)
            musicIacc = SpatialSignalDSP.iacc(mL, mR, maxLagSeconds: 0.001, sampleRate: rate)
        } else {
            notes.append("响度测量出现非有限值，频响与等响指标按未匹配增益计算。")
            measureTimbre(mL: cWinL, mR: cWinR, rL: rWinL, rR: rWinR, rate: rate, m: &m)
            m.monoLossDb = SpatialBenchmark.monoLossDb(left: cWinL, right: cWinR)
            m.absLoudnessTrimDb = 0
            musicIacc = SpatialSignalDSP.iacc(cWinL, cWinR, maxLagSeconds: 0.001, sampleRate: rate)
        }

        func msEnergyRatioDb(_ l: [Double], _ r: [Double]) -> Double {
            var em = 0.0, es = 0.0
            let n = min(l.count, r.count)
            for i in 0..<n { let mid = 0.5 * (l[i] + r[i]), side = 0.5 * (l[i] - r[i]); em += mid * mid; es += side * side }
            return 10 * log10((es + 1e-20) / (em + 1e-20))
        }
        let candSm = msEnergyRatioDb(cWinL, cWinR)
        let refSm = msEnergyRatioDb(rWinL, rWinR)
        m.sideMidVsRefDb = candSm - refSm
        m.centerWidthNarrowDb = max(0, refSm - candSm)
        let cl = try await CenterLockProbe.measure(settings: s, rate: rate, isCancelled: isCancelled)
        m.centerOffsetDeg = cl.centerOffsetDeg
        m.centerSignedOffsetDeg = cl.signedOffsetDeg
        m.staticWorldLockRmsDeg = cl.staticWorldLockRmsDeg
        m.headDriftRmsDeg = cl.headDriftRmsDeg
        m.headDriftP95Deg = cl.headDriftP95Deg
        notes.append(String(format: "中心结像探针（HRTF HQ 离线 + 60Hz 传感器滤波链轨迹）：静态偏角 %+.2f°（ITD 互相关参考 %.0fµs），头位 -30°…+30° 世界锁定 RMS %.2f°，动态转头声像漂移 RMS %.2f° / P95 %.2f°（漂移按 0–3.2 s 合成头动轨迹模拟，实际转头大小与速度不同会成比例变化）；Side/Mid 相对参考 %+.2f dB。", cl.signedOffsetDeg, cl.centerITDMicroseconds, cl.staticWorldLockRmsDeg, cl.headDriftRmsDeg, cl.headDriftP95Deg, m.sideMidVsRefDb))

        // B1. Room + wrap IR probe (candidate full settings, linear output).
        var roomS = s
        roomS.outputLimiter = false
        roomS.normalize()
        let irStart = 4096
        let irBody = irStart + Int(0.05 * rate)
        let irTail = Int(0.78 * rate)
        var pulseL = [Double](repeating: 0, count: irBody), pulseR = [Double](repeating: 0, count: irBody)
        pulseL[irStart] = 0.25; pulseR[irStart] = 0.25
        let roomIR = try await runPipelineAndRender(
            settings: roomS, inputL: pulseL, inputR: pulseR, bodyFrames: irBody,
            tailFramesRequested: irTail, sampleRate: rate, peakProtection: false,
            ceilingDb: ctx.ceilingDb, linearIR: true, isCancelled: isCancelled
        )
        nonfinite += roomIR.nonfinite
        let rL = roomIR.left, rR = roomIR.right
        let irCount = rL.count
        let searchEnd = min(irCount, irStart + Int(0.02 * rate))
        let winPeak = (irStart..<max(irStart + 1, searchEnd)).map { max(abs(rL[$0]), abs(rR[$0])) }.max() ?? 0
        var onset = irStart
        if winPeak > 1e-12 {
            for i in irStart..<max(irStart + 1, searchEnd) where max(abs(rL[i]), abs(rR[i])) >= winPeak * 0.1 {
                onset = i
                break
            }
        }
        let eDir = energyBetween(rL, rR, onset, rate: rate, aMs: -0.5, bMs: 5)
        let eEarly = energyBetween(rL, rR, onset, rate: rate, aMs: 5, bMs: 80)
        let eLate = energyBetween(rL, rR, onset, rate: rate, aMs: 80, bMs: 640)
        let eLateIacc = energyBetween(rL, rR, onset, rate: rate, aMs: 80, bMs: 350)
        if eDir > 1e-20, eEarly + eLate > 1e-24 {
            m.drrDb = clamp(10 * log10(eDir / max(1e-24, eEarly + eLate)), -30, 40)
            m.c80Db = clamp(10 * log10(max(1e-24, eDir + eEarly) / max(1e-24, eLate)), -20, 40)
            m.rt60Seconds = schroederRT60(l: rL, r: rR, onset: onset, sampleRate: rate)
        } else {
            m.drrDb = 40
            m.c80Db = 40
            m.rt60Seconds = nil
        }
        let proxy = PostHRTFProxies.analyze(left: rL, right: rR, sampleRate: rate, impulseStartSample: onset)
        m.earlyIacc = clamp(proxy.earlyIacc80ms, 0, 1)
        let lateFloor = eDir * pow(10.0, -60.0 / 10.0)
        let irLateIacc: Double
        if eLateIacc > max(1e-20, lateFloor), proxy.lateIacc500To4k.isFinite {
            irLateIacc = clamp(proxy.lateIacc500To4k, 0, 1)
        } else {
            irLateIacc = 0.95
        }
        m.lateIacc = clamp(0.6 * irLateIacc + 0.4 * musicIacc, 0, 1)

        let winCount = max(64, Int(0.08 * rate))
        let basis = try await basisSet(rate: rate, backend: be, start: irStart, winCount: winCount)
        let winHi = basis.winStart + basis.winCount

        // Wrap-around: independent stereo white-noise burst through candidate's FULL pipeline (nonzero Side
        // excites P/A ambient paths), per-input MIMO binaural IRs recovered by cross-correlation (vDSP), then
        // stereo NNLS projection of each input's ear-IR pair onto time-domain HRTF basis IRs; weights summed.
        do {
            let wrapFx = wrapNoise(rate: rate)
            var wrapS = s
            wrapS.outputLimiter = false
            wrapS.normalize()
            let wrapRender = try await runPipelineAndRender(
                settings: wrapS, inputL: wrapFx.inL, inputR: wrapFx.inR, bodyFrames: wrapFx.bodyFrames,
                tailFramesRequested: Int(0.12 * rate), sampleRate: rate, peakProtection: false,
                ceilingDb: ctx.ceilingDb, linearIR: true, isCancelled: isCancelled
            )
            nonfinite += wrapRender.nonfinite
            let lagStart = basis.winStart - irStart
            let hLL = crossCorrelatedIR(y: wrapRender.left, noise: wrapFx.noiseL, stimStart: wrapFx.stimStart, lagStart: lagStart, lagCount: basis.winCount)
            let hRL = crossCorrelatedIR(y: wrapRender.right, noise: wrapFx.noiseL, stimStart: wrapFx.stimStart, lagStart: lagStart, lagCount: basis.winCount)
            let hLR = crossCorrelatedIR(y: wrapRender.left, noise: wrapFx.noiseR, stimStart: wrapFx.stimStart, lagStart: lagStart, lagCount: basis.winCount)
            let hRR = crossCorrelatedIR(y: wrapRender.right, noise: wrapFx.noiseR, stimStart: wrapFx.stimStart, lagStart: lagStart, lagCount: basis.winCount)
            let wFromL = projectWeights(yL: hLL, yR: hRL, basis: basis)
            let wFromR = projectWeights(yL: hLR, yR: hRR, basis: basis)
            let wWrap = (0..<wFromL.count).map { wFromL[$0] + wFromR[$0] }
            let sumW = wWrap.reduce(0, +)
            if sumW > 1e-14 {
                var sideMass = 0.0
                for j in 0..<min(wWrap.count, basis.azimuths.count) where abs(basis.azimuths[j]) >= 45 {
                    sideMass += max(0, wWrap[j])
                }
                m.wrapAroundFraction = clamp(sideMass / sumW, 0, 1)
            } else {
                m.wrapAroundFraction = 0
            }
        }

        // B2. Clean front localization & channel geometry probes (room off copy, limiter off).
        var cleanS = s
        cleanS.roomEnabledAcrossLayouts = false
        cleanS.erEnabled = false
        cleanS.next.adaptiveRoom = false
        cleanS.outputLimiter = false
        cleanS.normalize()

        let probeOffset: Double = devSeedOffset == 0 ? 0 : 4.5
        let alpha = max(0, probeOffset) * Double.pi / 180.0 * 0.9
        let crossGain = sin(alpha) * 0.25, directGain = cos(alpha) * 0.25

        var lInL = [Double](repeating: 0, count: irBody), lInR = [Double](repeating: 0, count: irBody)
        lInL[irStart] = directGain; lInR[irStart] = crossGain
        let cleanLIR = try await runPipelineAndRender(
            settings: cleanS, inputL: lInL, inputR: lInR, bodyFrames: irBody,
            tailFramesRequested: Int(0.2 * rate), sampleRate: rate, peakProtection: false,
            ceilingDb: ctx.ceilingDb, linearIR: true, isCancelled: isCancelled
        )
        nonfinite += cleanLIR.nonfinite

        var rInL = [Double](repeating: 0, count: irBody), rInR = [Double](repeating: 0, count: irBody)
        rInL[irStart] = crossGain; rInR[irStart] = directGain
        let cleanRIR = try await runPipelineAndRender(
            settings: cleanS, inputL: rInL, inputR: rInR, bodyFrames: irBody,
            tailFramesRequested: Int(0.2 * rate), sampleRate: rate, peakProtection: false,
            ceilingDb: ctx.ceilingDb, linearIR: true, isCancelled: isCancelled
        )
        nonfinite += cleanRIR.nonfinite

        let expectedLeftAz = -s.frontAngle + probeOffset
        let expectedRightAz = s.frontAngle + probeOffset
        let clL = cleanLIR.left, crL = cleanLIR.right, clR = cleanRIR.left, crR = cleanRIR.right
        if basis.winStart < min(winHi, min(clL.count, clR.count)) {
            let hiSafe = min(min(clL.count, clR.count), min(winHi, min(clR.count, crR.count)))
            if basis.winStart < hiSafe {
                let wL = projectWeights(yL: Array(clL[basis.winStart..<hiSafe]), yR: Array(crL[basis.winStart..<hiSafe]), basis: basis)
                let wR = projectWeights(yL: Array(clR[basis.winStart..<hiSafe]), yR: Array(crR[basis.winStart..<hiSafe]), basis: basis)
                let centL = centroidAzimuth(weights: wL, azimuths: basis.azimuths)
                let centR = centroidAzimuth(weights: wR, azimuths: basis.azimuths)
                if centL.sum > 1e-12, centR.sum > 1e-12 {
                    m.azimuthErrorDeg = clamp(0.5 * (abs(centL.centroid - expectedLeftAz) + abs(centR.centroid - expectedRightAz)), 0, 90)
                } else {
                    m.azimuthErrorDeg = 25
                }
                m.imagingFocusRatio = clamp(0.5 * (focusFraction(w: wL, az: basis.azimuths, target: expectedLeftAz, halfWidth: 15) + focusFraction(w: wR, az: basis.azimuths, target: expectedRightAz, halfWidth: 15)), 0, 1)
            }
        }

        let winLenDirect = max(64, Int(0.02 * rate))
        m.frontIldSpanDb = abs(ildInEarlyWindow(l: clL, r: crL, start: irStart, len: winLenDirect, rate: rate)) + abs(ildInEarlyWindow(l: clR, r: crR, start: irStart, len: winLenDirect, rate: rate))

        var monoIn = [Double](repeating: 0, count: irBody)
        monoIn[irStart] = 0.25
        let centerIR = try await runPipelineAndRender(
            settings: cleanS, inputL: monoIn, inputR: monoIn, bodyFrames: irBody,
            tailFramesRequested: Int(0.2 * rate), sampleRate: rate, peakProtection: false,
            ceilingDb: ctx.ceilingDb, linearIR: true, isCancelled: isCancelled
        )
        nonfinite += centerIR.nonfinite
        m.centerIldAbsDb = abs(ildInEarlyWindow(l: centerIR.left, r: centerIR.right, start: irStart, len: winLenDirect, rate: rate))

        m.stereoIsolationDb = computeStereoIsolation(s: s, leftIR: cleanLIR, rightIR: cleanRIR, irStart: irStart, earWindowLen: Int(0.06 * rate))

        m.nonfiniteSamples = nonfinite
        if nonfinite > 0 {
            notes.append("渲染输出检测到 \(nonfinite) 个非有限采样。")
        }
        notes.append(String(format: "NNLS 基 %d 向（-120°…120°），时域窗 [%d,%d)（80 ms）；期望左 %.1f° / 右 %.1f°；lateIacc=%.3f（0.6×IR晚场 %.3f [>−60dB能量门, 否则0.95] + 0.4×音乐IACC %.3f）；wrap=%.3f（独立 L/R 白噪声刺激 MIMO 互相关 IR 投影至 HRTF 基 NNLS 中 |az|≥45° 权重占比）。", basis.azimuths.count, basis.winStart, basis.winStart + basis.winCount, expectedLeftAz, expectedRightAz, m.lateIacc, irLateIacc, musicIacc, m.wrapAroundFraction))
        return m
    }

    nonisolated private static func focusFraction(w: [Double], az: [Double], target: Double, halfWidth: Double) -> Double {
        var sum = 0.0, inside = 0.0
        for i in 0..<min(w.count, az.count) where w[i] > 0 {
            sum += w[i]
            if abs(az[i] - target) <= halfWidth { inside += w[i] }
        }
        return sum > 1e-12 ? inside / sum : 0
    }

    nonisolated private static func energyBetween(_ l: [Double], _ r: [Double], _ onset: Int, rate: Double, aMs: Double, bMs: Double) -> Double {
        let a = max(0, min(l.count, onset + Int(aMs / 1000.0 * rate)))
        let b = max(a, min(l.count, onset + Int(bMs / 1000.0 * rate)))
        return energyRange(l, a, b) + energyRange(r, a, b)
    }

    nonisolated private static func schroederRT60(l: [Double], r: [Double], onset: Int, sampleRate: Double) -> Double? {
        let tailEnd = min(l.count, onset + Int(0.65 * sampleRate))
        guard tailEnd - onset > 64 else { return nil }
        var back = [Double](repeating: 0, count: tailEnd - onset)
        var acc = 0.0
        for i in stride(from: back.count - 1, through: 0, by: -1) {
            let idx = onset + i
            acc += l[idx] * l[idx] + r[idx] * r[idx]
            back[i] = acc
        }
        guard let e0 = back.first, e0 > 1e-24 else { return nil }
        var times = [Double](), levels = [Double]()
        let strideSamples = max(1, Int(0.005 * sampleRate))
        for i in stride(from: 0, to: back.count, by: strideSamples) {
            let db = 10 * log10(max(1e-30, back[i] / e0))
            if db <= -5 && db >= -25 {
                times.append(Double(i) / sampleRate)
                levels.append(db)
            }
        }
        guard times.count >= 8, let tFirst = times.first, let tLast = times.last, tLast - tFirst >= 0.05 else { return nil }
        let mt = times.reduce(0, +) / Double(times.count), ml = levels.reduce(0, +) / Double(levels.count)
        var num = 0.0, den = 0.0
        for i in times.indices { num += (times[i] - mt) * (levels[i] - ml); den += (times[i] - mt) * (times[i] - mt) }
        guard den > 1e-12 else { return nil }
        let slope = num / den
        guard slope < -1 else { return nil }
        return min(12, max(0.05, -60 / slope))
    }

    nonisolated private static func ildInEarlyWindow(l: [Double], r: [Double], start: Int, len: Int, rate: Double) -> Double {
        let lo0 = max(0, start)
        let searchEnd = min(l.count, lo0 + Int(0.01 * rate))
        guard searchEnd > lo0 else { return 0 }
        var peak = 0.0
        for i in lo0..<searchEnd { peak = max(peak, max(abs(l[i]), abs(r[i]))) }
        var lo = lo0
        if peak > 1e-12 {
            for i in lo0..<searchEnd where max(abs(l[i]), abs(r[i])) >= peak * 0.05 {
                lo = max(0, i - Int(0.0005 * rate))
                break
            }
        }
        let hi = min(l.count, lo + len)
        guard hi - lo >= 16 else { return 0 }
        let eL = energyRange(l, lo, hi), eR = energyRange(r, lo, hi)
        guard eL > 1e-20, eR > 1e-20 else { return eL > eR ? 30 : -30 }
        let m = BinauralMetrics.measure(left: Array(l[lo..<hi]), right: Array(r[lo..<hi]), sampleRate: rate, maximumLagSeconds: 0.001)
        return m?.ildDb ?? (10 * log10(eL / eR))
    }

    nonisolated private static func computeStereoIsolation(s: SpatialSettings, leftIR: PipelineRenderResult, rightIR: PipelineRenderResult, irStart: Int, earWindowLen: Int) -> Double {
        if s.layout == .crossfeed, let rb = leftIR.channels?.stereoBuffer, let rr = rightIR.channels?.stereoBuffer {
            let aL = toDouble(rb, channel: 0, frames: Int(rb.frameLength))
            let aR = toDouble(rb, channel: 1, frames: Int(rb.frameLength))
            let bL = toDouble(rr, channel: 0, frames: Int(rr.frameLength))
            let bR = toDouble(rr, channel: 1, frames: Int(rr.frameLength))
            let span = earWindowLen * 3
            let iso1 = 10 * log10(max(1e-20, energyRange(aL, irStart, irStart + span)) / max(1e-20, energyRange(aR, irStart, irStart + span)))
            let iso2 = 10 * log10(max(1e-20, energyRange(bR, irStart, irStart + span)) / max(1e-20, energyRange(bL, irStart, irStart + span)))
            return clamp(0.5 * (iso1 + iso2), 0, 70)
        }

        if (s.layout == .directStereo || s.layout == .adaptive), let chL = leftIR.channels, let chR = rightIR.channels,
           chL.buffers.count == 2, chR.buffers.count == 2 {
            let l0 = toDouble(chL.buffers[0], channel: 0, frames: Int(chL.buffers[0].frameLength))
            let l1 = toDouble(chL.buffers[1], channel: 0, frames: Int(chL.buffers[1].frameLength))
            let r0 = toDouble(chR.buffers[0], channel: 0, frames: Int(chR.buffers[0].frameLength))
            let r1 = toDouble(chR.buffers[1], channel: 0, frames: Int(chR.buffers[1].frameLength))
            let n = Int(chL.buffers[0].frameLength)
            let iso1 = 10 * log10(max(1e-24, energyRange(l0, 0, n)) / max(1e-24, energyRange(l1, 0, n)))
            let iso2 = 10 * log10(max(1e-24, energyRange(r1, 0, n)) / max(1e-24, energyRange(r0, 0, n)))
            return clamp(0.5 * (iso1 + iso2), 0, 70)
        }

        let earIso1 = earIsolation(l: leftIR.left, r: leftIR.right, start: irStart, len: earWindowLen, leftDesired: true)
        let earIso2 = earIsolation(l: rightIR.left, r: rightIR.right, start: irStart, len: earWindowLen, leftDesired: false)
        return clamp(0.5 * (earIso1 + earIso2), 0, 70)
    }

    nonisolated private static func earIsolation(l: [Double], r: [Double], start: Int, len: Int, leftDesired: Bool) -> Double {
        let eL = energyRange(l, start, start + len), eR = energyRange(r, start, start + len)
        let desired = leftDesired ? eL : eR, cross = leftDesired ? eR : eL
        return 10 * log10(max(1e-20, desired) / max(1e-20, cross))
    }

    private static func measureTimbre(mL: [Double], mR: [Double], rL: [Double], rR: [Double], rate: Double, m: inout SpatialMetricVector) {
        let upper = min(12000.0, rate * 0.42)
        var grid: [Double] = []
        var k = 0
        while true {
            let f = 250.0 * pow(2.0, Double(k) / 6.0)
            if f > upper || grid.count > 120 { break }
            grid.append(f)
            k += 1
        }
        let cL = PostHRTFProxies.smoothedSpectrumDb(mL, sampleRate: rate, gridHz: grid)
        let cR = PostHRTFProxies.smoothedSpectrumDb(mR, sampleRate: rate, gridHz: grid)
        let sL = PostHRTFProxies.smoothedSpectrumDb(rL, sampleRate: rate, gridHz: grid)
        let sR = PostHRTFProxies.smoothedSpectrumDb(rR, sampleRate: rate, gridHz: grid)
        var diffs: [Double] = []
        var trebleSum = 0.0, trebleCount = 0
        for i in grid.indices {
            diffs.append(0.5 * (abs(cL[i] - sL[i]) + abs(cR[i] - sR[i])))
            if grid[i] >= 8000 && grid[i] <= upper {
                trebleSum += 0.5 * ((cL[i] - sL[i]) + (cR[i] - sR[i]))
                trebleCount += 1
            }
        }
        m.spectrumErrorDb = diffs.isEmpty ? 0 : diffs.reduce(0, +) / Double(diffs.count)
        let sorted = diffs.sorted()
        if !sorted.isEmpty {
            let pos = 0.9 * Double(sorted.count - 1)
            let lo = Int(pos.rounded(.down)), hi = min(sorted.count - 1, lo + 1)
            m.spectrumP90ErrorDb = sorted[lo] + (pos - Double(lo)) * (sorted[hi] - sorted[lo])
            m.spectrumMaxErrorDb = sorted.last ?? 0
        }
        m.trebleChangeDb = trebleCount > 0 ? trebleSum / Double(trebleCount) : 0

        let proxyC = PostHRTFProxies.analyze(left: mL, right: mR, sampleRate: rate)
        let proxyR = PostHRTFProxies.analyze(left: rL, right: rR, sampleRate: rate)
        m.combResidualDb = proxyC.combResidualDb
        let iaccC = SpatialSignalDSP.iacc(mL, mR, maxLagSeconds: 0.001, sampleRate: rate)
        let iaccR = SpatialSignalDSP.iacc(rL, rR, maxLagSeconds: 0.001, sampleRate: rate)
        m.musicIaccShift = abs(iaccC - iaccR)
        m.deepestNotchDb = proxyC.deepestNotchDb
        m.slopeErrorDbPerOct = abs(proxyC.broadbandSlopeDbPerOctave - proxyR.broadbandSlopeDbPerOctave)

        let win = max(64, Int(0.04 * rate)), hop = max(32, win / 2)
        var wins: [(energy: Double, start: Int)] = []
        var i = 0
        while i + win <= rL.count {
            wins.append((energy: energyRange(rL, i, i + win) + energyRange(rR, i, i + win), start: i))
            i += hop
        }
        wins.sort { $0.energy > $1.energy }
        var chosen: [Int] = []
        for w in wins {
            if chosen.contains(where: { abs($0 - w.start) < win }) { continue }
            chosen.append(w.start)
            if chosen.count >= 8 { break }
        }
        func avgCrest(_ l: [Double], _ r: [Double]) -> Double {
            guard !chosen.isEmpty else { return 0 }
            var sum = 0.0
            for st in chosen {
                var pk = 0.0, e = 0.0
                for j in st..<min(l.count, st + win) {
                    pk = max(pk, max(abs(l[j]), abs(r[j])))
                    e += l[j] * l[j] + r[j] * r[j]
                }
                let rms = sqrt(e / Double(2 * win))
                let c = 20 * log10(max(1e-12, pk) / max(1e-12, rms))
                sum += c.isFinite ? c : 0
            }
            return sum / Double(chosen.count)
        }
        m.transientCrestLossDb = clamp(avgCrest(rL, rR) - avgCrest(mL, mR), -20, 30)
    }
}

public extension SpatialBenchmark {
    /// Non-isolated convenience wrapper hopping to `@MainActor` `SpatialBinauralLab.evaluate`.
    nonisolated static func evaluate(
        _ inputs: [SpatialCandidateInput],
        weights: SpatialScoreWeights,
        goal: SpatialLabGoal,
        sampleRate: Double,
        backend: SpatialBackend,
        useAppleBinaural: Bool,
        devSeedOffset: UInt64 = 0,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        perCandidate: (@Sendable (Int, Int, Double) -> Void)? = nil
    ) async throws -> [SpatialCandidateEvalOutcome] {
        try await SpatialBinauralLab.evaluate(
            inputs, weights: weights, goal: goal, sampleRate: sampleRate, backend: backend,
            useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset, isCancelled: isCancelled, perCandidate: perCandidate
        )
    }
}
