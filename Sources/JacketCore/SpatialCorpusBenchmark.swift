import AVFAudio
import Accelerate
import Foundation

// MARK: - Public contracts for realistic local-library multi-stage evaluation

public struct SpatialCorpusAudioEntry: Codable, Equatable, Sendable {
    public var id: String
    public var path: String
    public var stratum: String
    public var collectionGroup: String
    public var rmsDb: Double
    public var crestDb: Double
    public var stereoCorrelation: Double
    public var sideMidDb: Double
    public var centroidProxyHz: Double
    public var onsetRatePerSec: Double
    public var sourceDurationSeconds: Double
    public var cachedFrames: Int

    public init(id: String, path: String, stratum: String, collectionGroup: String, rmsDb: Double, crestDb: Double,
                stereoCorrelation: Double, sideMidDb: Double, centroidProxyHz: Double, onsetRatePerSec: Double,
                sourceDurationSeconds: Double, cachedFrames: Int) {
        self.id = id
        self.path = path
        self.stratum = stratum
        self.collectionGroup = collectionGroup
        self.rmsDb = rmsDb
        self.crestDb = crestDb
        self.stereoCorrelation = stereoCorrelation
        self.sideMidDb = sideMidDb
        self.centroidProxyHz = centroidProxyHz
        self.onsetRatePerSec = onsetRatePerSec
        self.sourceDurationSeconds = sourceDurationSeconds
        self.cachedFrames = cachedFrames
    }
}

public struct SpatialCorpusSuiteSpec: Codable, Sendable {
    public var name: String
    public var seed: UInt64
    public var sceneCount: Int
    public var minBodySeconds: Double
    public var maxBodySeconds: Double
    public var allowedEntryIndices: [Int]
    public var kindFilter: [String]?

    public init(name: String, seed: UInt64, sceneCount: Int, minBodySeconds: Double = 12, maxBodySeconds: Double = 18, allowedEntryIndices: [Int], kindFilter: [String]? = nil) {
        self.name = name
        self.seed = seed
        self.sceneCount = sceneCount
        self.minBodySeconds = minBodySeconds
        self.maxBodySeconds = maxBodySeconds
        self.allowedEntryIndices = allowedEntryIndices
        self.kindFilter = kindFilter
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.seed = try c.decode(UInt64.self, forKey: .seed)
        self.sceneCount = try c.decode(Int.self, forKey: .sceneCount)
        self.minBodySeconds = try c.decode(Double.self, forKey: .minBodySeconds)
        self.maxBodySeconds = try c.decode(Double.self, forKey: .maxBodySeconds)
        self.allowedEntryIndices = try c.decode([Int].self, forKey: .allowedEntryIndices)
        self.kindFilter = try c.decodeIfPresent([String].self, forKey: .kindFilter)
    }
}

public struct SpatialStageCandidate: Codable, Sendable {
    public var id: String
    public var label: String
    public var stage: String
    public var settings: SpatialSettings
    public var peakProtection: Bool
    public var ceilingDb: Double
    public var outputLimiter: Bool
    public var preset: ListeningPreset?

    public init(id: String, label: String, stage: String, settings: SpatialSettings, peakProtection: Bool = false, ceilingDb: Double = -1.0, outputLimiter: Bool = false, preset: ListeningPreset? = nil) {
        self.id = id
        self.label = label
        self.stage = stage
        self.settings = settings
        self.peakProtection = peakProtection
        self.ceilingDb = ceilingDb
        self.outputLimiter = outputLimiter
        self.preset = preset
    }

    public init(preset: ListeningPreset, stage: String = "preset", id: String? = nil, overridePeakProtection: Bool? = nil, overrideOutputLimiter: Bool? = nil) {
        self.id = id ?? preset.name
        self.label = preset.name
        self.stage = stage
        self.settings = preset.spatial
        self.peakProtection = overridePeakProtection ?? preset.peakProtection
        self.ceilingDb = preset.ceilingDB
        self.outputLimiter = overrideOutputLimiter ?? preset.spatial.outputLimiter
        self.preset = preset
    }
}

public struct SpatialCorpusJob: Codable, Sendable {
    public var schemaVersion: Int
    public var entries: [SpatialCorpusAudioEntry]
    public var cacheDir: String
    public var suite: SpatialCorpusSuiteSpec
    public var candidates: [SpatialStageCandidate]
    public var shardIndex: Int
    public var shardCount: Int

    public init(entries: [SpatialCorpusAudioEntry], cacheDir: String, suite: SpatialCorpusSuiteSpec, candidates: [SpatialStageCandidate], shardIndex: Int = 0, shardCount: Int = 1) {
        self.schemaVersion = 1
        self.entries = entries
        self.cacheDir = cacheDir
        self.suite = suite
        self.candidates = candidates
        self.shardIndex = shardIndex
        self.shardCount = shardCount
    }
}

public struct SpatialDecomposerMetrics: Codable, Sendable {
    public var applicable: Bool = false
    public var pSiSdrDb: Double = 0
    public var aSiSdrDb: Double = 0
    public var pRawSdrDb: Double = 0
    public var aRawSdrDb: Double = 0
    public var lsrAPChannelDb: Double = 0
    public var lsrPAChannelDb: Double = 0
    public var lsrSideAPDb: Double = 0
    public var lsrSidePADb: Double = 0
    public var pSpecShapeErrDb: Double = 0
    public var purityFrontToAmbDb: Double = 0
    public var purityAmbToFrontDb: Double = 0
    public var closureMaxAbs: Double = 0
    public var procSeconds: Double = 0

    public init() {}
}

public struct SpatialSceneEvalRecord: Codable, Sendable {
    public var sceneID: String
    public var sceneIndex: Int
    public var sceneKind: String
    public var ambientModel: String
    public var stratumHint: String
    public var parMeasuredDb: Double
    public var rt60Seconds: Double
    public var bodySeconds: Double
    public var candidateID: String
    public var candidateLabel: String
    public var stage: String
    public var outputDomain: String
    public var decomposer: SpatialDecomposerMetrics?

    public var binauralSiSdrDb: Double = 0
    public var midFidelitySnrDb: Double = 0
    public var sideFidelitySnrDb: Double = 0
    public var specShapeErrDb: Double = 0
    public var earSpecErrDb: Double = 0
    public var ildSpecErrDb: Double = 0
    public var irDrrDb: Double = 0
    public var irC80Db: Double = 0
    public var irLateIacc: Double = 0
    public var combRippleDb: Double = 0
    public var bandTiltSpreadDb: Double = 0
    public var iaccOut: Double = 0
    public var iaccRef: Double = 0
    public var iaccDelta: Double = 0
    public var sideMidDeltaVsRefDb: Double = 0
    public var monoFoldDb: Double = 0
    public var crestChangeDb: Double = 0
    public var pumpingRatioDb: Double = 0
    public var seamContrastDeltaDb: Double = 0
    public var truePeakDbTP: Double = -120
    public var loudnessOffsetVsRefDb: Double = 0
    public var absLoudnessTrimDb: Double = 0
    public var nonfiniteSamples: Int = 0
    public var staticErrorCount: Int = 0
    public var safetyPassed: Bool = false
    public var prepSeconds: Double = 0
    public var renderSeconds: Double = 0
    public var prepCpuSeconds: Double = 0
    public var renderCpuSeconds: Double = 0
    public var audioSeconds: Double = 0
}

public struct SpatialCorpusPrepareRequest: Codable, Sendable {
    public var roots: [String]
    public var cacheDir: String
    public var candidateScanCount: Int
    public var devCount: Int
    public var heldoutCount: Int
    public var segmentSeconds: Double
    public var seed: UInt64
    public var minDurationSeconds: Double

    public init(roots: [String], cacheDir: String, candidateScanCount: Int = 720, devCount: Int = 96, heldoutCount: Int = 64, segmentSeconds: Double = 26.0, seed: UInt64 = 20261229, minDurationSeconds: Double = 60) {
        self.roots = roots
        self.cacheDir = cacheDir
        self.candidateScanCount = candidateScanCount
        self.devCount = devCount
        self.heldoutCount = heldoutCount
        self.segmentSeconds = segmentSeconds
        self.seed = seed
        self.minDurationSeconds = minDurationSeconds
    }
}

public struct SpatialCorpusManifest: Codable, Sendable {
    public var seed: UInt64
    public var segmentSeconds: Double
    public var devIDs: [String]
    public var heldoutIDs: [String]
    public var entries: [SpatialCorpusAudioEntry]
}

// MARK: - Deterministic RNG

public struct SpatialCorpusRNG: Sendable {
    public private(set) var state: UInt64

    public init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }

    public mutating func nextU64() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    public mutating func uniform01() -> Double {
        Double((nextU64() >> 11) & 0x1FFFFFFFFFFFFF) / 9007199254740992.0
    }

    public mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * uniform01() }

    public mutating func int(_ lower: Int, _ upper: Int) -> Int {
        guard upper > lower else { return lower }
        return lower + Int(nextU64() % UInt64(upper - lower + 1))
    }

    public mutating func gaussian() -> Double {
        let u1 = max(1e-12, uniform01()), u2 = uniform01()
        return (-2.0 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }

    public mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            let j = int(0, i)
            array.swapAt(i, j)
        }
    }
}

// MARK: - DSP and metric helpers

public enum SpatialCorpusDSP {
    public static func finite(_ v: Double, _ fallback: Double = 0) -> Double { v.isFinite ? v : fallback }

    public static func cpuTimeSeconds() -> Double {
        var ru = rusage()
        getrusage(0, &ru)
        let u = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
        let s = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
        return u + s
    }

    public static func dot(_ a: [Double], _ b: [Double]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var s = 0.0
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                vDSP_dotprD(ap.baseAddress!, 1, bp.baseAddress!, 1, &s, vDSP_Length(n))
            }
        }
        return s
    }

    public static func energy(_ x: [Double]) -> Double { dot(x, x) }

    public static func slice(_ x: [Double], from lo: Int, to hi: Int) -> [Double] {
        let l = max(0, min(x.count, lo)), h = max(l, min(x.count, hi))
        return Array(x[l..<h])
    }

    public static func padTo(_ x: [Double], _ count: Int) -> [Double] {
        if x.count >= count { return Array(x.prefix(count)) }
        var out = x
        out.append(contentsOf: [Double](repeating: 0, count: count - x.count))
        return out
    }

    public static func stereoEnergy(_ l: [Double], _ r: [Double]) -> Double { energy(l) + energy(r) }

    private final class LinearFFTPlanCache: @unchecked Sendable {
        static let shared = LinearFFTPlanCache()
        private let lock = NSLock()
        private var plans: [Int: FFTSetupD] = [:]
        func plan(forLog2n log2n: vDSP_Length) -> FFTSetupD? {
            let key = Int(log2n)
            lock.lock()
            defer { lock.unlock() }
            if let hit = plans[key] { return hit }
            guard let made = vDSP_create_fftsetupD(log2n, Int32(FFT_FORWARD)) else { return nil }
            plans[key] = made
            return made
        }
    }

    public static func linearConvolution(_ x: [Double], _ h: [Double]) -> [Double] {
        guard !x.isEmpty, !h.isEmpty else { return [] }
        let outCount = x.count + h.count - 1
        var nfft = 1
        while nfft < outCount { nfft *= 2 }
        let log2n = vDSP_Length(Int(log2(Double(nfft))))
        guard let setup = LinearFFTPlanCache.shared.plan(forLog2n: log2n) else { return [Double](repeating: 0, count: outCount) }
        var xr = [Double](repeating: 0, count: nfft), xi = [Double](repeating: 0, count: nfft)
        var hr = [Double](repeating: 0, count: nfft), hi = [Double](repeating: 0, count: nfft)
        for i in 0..<x.count { xr[i] = x[i] }
        for i in 0..<h.count { hr[i] = h[i] }
        xr.withUnsafeMutableBufferPointer { rp in xi.withUnsafeMutableBufferPointer { ip in
            var s = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            vDSP_fft_zipD(setup, &s, 1, log2n, Int32(FFT_FORWARD))
        } }
        hr.withUnsafeMutableBufferPointer { rp in hi.withUnsafeMutableBufferPointer { ip in
            var s = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            vDSP_fft_zipD(setup, &s, 1, log2n, Int32(FFT_FORWARD))
        } }
        for i in 0..<nfft {
            let ar = xr[i], ai = xi[i], br = hr[i], bi = hi[i]
            xr[i] = ar * br - ai * bi
            xi[i] = ar * bi + ai * br
        }
        xr.withUnsafeMutableBufferPointer { rp in xi.withUnsafeMutableBufferPointer { ip in
            var s = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            vDSP_fft_zipD(setup, &s, 1, log2n, Int32(FFT_INVERSE))
        } }
        var out = [Double](repeating: 0, count: outCount)
        let inv = 1.0 / Double(nfft)
        for i in 0..<outCount { out[i] = xr[i] * inv }
        return out
    }

    public static func convPrefix(_ x: [Double], _ h: [Double], length: Int) -> [Double] {
        padTo(linearConvolution(x, h), length)
    }

    public static func makeRoomIR(rt60: Double, preDelayMs: Double, hfDampHz: Double, coherence: Double, rate: Double, rng: inout SpatialCorpusRNG) -> (l: [Double], r: [Double]) {
        let len = Int(min(2.6, max(0.25, rt60 * 1.1)) * rate)
        let a = sqrt(min(1, max(0, coherence)))
        let b = sqrt(max(0, 1 - coherence))
        let lpCoef = 1 - exp(-2 * Double.pi * min(12000, max(800, hfDampHz)) / rate)
        var l = [Double](repeating: 0, count: len), r = [Double](repeating: 0, count: len)
        var lp1L = 0.0, lp1R = 0.0, lp2L = 0.0, lp2R = 0.0
        for i in 0..<len {
            let t = Double(i) / rate
            let env = exp(-6.9078 * t / rt60)
            let s = rng.gaussian(), uL = rng.gaussian(), uR = rng.gaussian()
            let nL = a * s + b * uL, nR = a * s + b * uR
            lp1L += lpCoef * (nL - lp1L); lp1R += lpCoef * (nR - lp1R)
            lp2L += lpCoef * (lp1L - lp2L); lp2R += lpCoef * (lp1R - lp2R)
            l[i] = lp2L * env
            r[i] = lp2R * env
        }
        // Simple DC/high-pass first difference blend removal
        var prevL = l.first ?? 0, prevR = r.first ?? 0
        for i in 0..<len {
            let curL = l[i], curR = r[i]
            l[i] = curL - prevL * 0.96
            r[i] = curR - prevR * 0.96
            prevL = curL; prevR = curR
        }
        let pre = Int(preDelayMs / 1000.0 * rate)
        for i in 0..<min(len, pre) { l[i] = 0; r[i] = 0 }
        let tapCount = 5
        for t in 0..<tapCount {
            let msL = rng.range(preDelayMs + 6, 95)
            let msR = rng.range(preDelayMs + 6, 95)
            let iL = Int(msL / 1000.0 * rate), iR = Int(msR / 1000.0 * rate)
            let g = rng.range(0.14, 0.38) * (rng.uniform01() < 0.5 ? -1 : 1) * pow(0.85, Double(t))
            if iL < len { l[iL] += g }
            if iR < len { r[iR] += g * rng.range(0.7, 1.3) }
        }
        let el = sqrt(max(1e-30, energy(l))), er = sqrt(max(1e-30, energy(r)))
        for i in 0..<len { l[i] /= el; r[i] /= er }
        return (l, r)
    }

    public static func panMono(_ mono: [Double], azDeg: Double, rate: Double) -> (l: [Double], r: [Double]) {
        let p = max(-1, min(1, azDeg / 90.0))
        let angle = (p + 1) * Double.pi / 4.0
        let gL = cos(angle), gR = sin(angle)
        let itdSec = max(-0.0006, min(0.0006, (azDeg / 30.0) * 0.0004))
        let lD = max(0, -itdSec) * rate, rD = max(0, itdSec) * rate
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

    public static func rawSdr(estL: [Double], estR: [Double], refL: [Double], refR: [Double]) -> Double {
        var e = 0.0, err = 0.0
        for i in 0..<min(estL.count, refL.count) {
            e += refL[i] * refL[i] + refR[i] * refR[i]
            let dl = refL[i] - estL[i], dr = refR[i] - estR[i]
            err += dl * dl + dr * dr
        }
        return finite(10 * log10(max(1e-30, e) / max(1e-30, err)), -60)
    }

    /// Common (non-polarity-flipping) lag and non-negative stereo scalar alignment.
    public static func bestCommonLag(estL: [Double], estR: [Double], refL: [Double], refR: [Double], lo: Int, hi: Int, maxLag: Int) -> Int {
        let t0 = max(maxLag, lo), t1 = min(min(estL.count, refL.count) - maxLag, hi - maxLag)
        guard t1 - t0 > 1024 else { return 0 }
        let strideLen = t1 - t0
        func score(_ lag: Int) -> Double {
            var cross = 0.0, ee = 0.0
            for i in 0..<strideLen {
                let e = estL[t0 + i + lag], f = estR[t0 + i + lag]
                cross += e * refL[t0 + i] + f * refR[t0 + i]
                ee += e * e + f * f
            }
            return cross / max(1e-30, ee.squareRoot())
        }
        var bestL = 0, bestS = -Double.infinity
        var l = -maxLag
        while l <= maxLag {
            let s = score(l)
            if s > bestS { bestS = s; bestL = l }
            l += 8
        }
        for cand in max(-maxLag, bestL - 7)...min(maxLag, bestL + 7) {
            let s = score(cand)
            if s > bestS { bestS = s; bestL = cand }
        }
        return bestL
    }

    public static func siSdrAtLag(estL: [Double], estR: [Double], refL: [Double], refR: [Double], lo: Int, hi: Int, lag: Int) -> Double {
        let start = lo, end = min(hi, min(estL.count - max(0, lag), refL.count))
        guard end - start > 256 else { return -60 }
        var ee = 0.0, cross = 0.0, targetE = 0.0, errE = 0.0
        for i in start..<end {
            let el = estL[i + lag], er = estR[i + lag]
            ee += el * el + er * er
            cross += el * refL[i] + er * refR[i]
        }
        let alpha = max(0, cross / max(1e-30, ee))
        for i in start..<end {
            let tl = alpha * estL[i + lag], tr = alpha * estR[i + lag]
            targetE += tl * tl + tr * tr
            let dl = refL[i] - tl, dr = refR[i] - tr
            errE += dl * dl + dr * dr
        }
        return finite(10 * log10(max(1e-30, targetE) / max(1e-30, errE)), -60)
    }

    public static func monoAligned(estL: [Double], estR: [Double], lo: Int, hi: Int, lag: Int, gain: Double, side: Bool) -> [Double] {
        let start = max(lo, -lag)
        let end = min(hi, estL.count - max(0, lag), estR.count - max(0, lag))
        guard end > start else { return [] }
        let n = end - start
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let l = estL[start + i + lag], r = estR[start + i + lag]
            out[i] = side ? gain * (l - r) * 0.5 : gain * (l + r) * 0.5
        }
        return out
    }

    public static func monoResidualSnR(estMono: [Double], refMono: [Double]) -> Double {
        let n = min(estMono.count, refMono.count)
        guard n > 64 else { return -60 }
        var re = 0.0, ee = 0.0
        for i in 0..<n {
            let d = refMono[i] - estMono[i]
            re += refMono[i] * refMono[i]
            ee += d * d
        }
        return finite(10 * log10(max(1e-30, re) / max(1e-30, ee)), -60)
    }

    private static func gramParts(est: [Double], target: [Double], leak: [Double]) -> (targetE: Double, leakE: Double, resE: Double) {
        let n = min(est.count, min(target.count, leak.count))
        guard n > 64 else { return (0, 0, 0) }
        let e = slice(est, from: 0, to: n), t = slice(target, from: 0, to: n), l = slice(leak, from: 0, to: n)
        let gTT = energy(t), gLL = energy(l), gTL = dot(t, l)
        let bT = dot(e, t), bL = dot(e, l)
        let det = max(1e-30, gTT * gLL - gTL * gTL)
        let u = (gLL * bT - gTL * bL) / det
        let beta = (gTT * bL - gTL * bT) / det
        var resE = 0.0
        for i in 0..<n {
            let r = e[i] - u * t[i] - beta * l[i]
            resE += r * r
        }
        return (u * u * gTT, beta * beta * gLL, resE)
    }

    public static func perChannelLSR(estL: [Double], estR: [Double], leakL: [Double], leakR: [Double], targetL: [Double], targetR: [Double]) -> Double {
        let l = gramParts(est: estL, target: targetL, leak: leakL)
        let r = gramParts(est: estR, target: targetR, leak: leakR)
        return finite(10 * log10(max(1e-30, l.leakE + r.leakE) / max(1e-30, l.targetE + r.targetE)), -80)
    }

    public static func sideLSR(estL: [Double], estR: [Double], leakL: [Double], leakR: [Double], targetL: [Double], targetR: [Double]) -> Double {
        let se = zip(estL, estR).map { ($0 - $1) * 0.5 }
        let sl = zip(leakL, leakR).map { ($0 - $1) * 0.5 }
        let st = zip(targetL, targetR).map { ($0 - $1) * 0.5 }
        let g = gramParts(est: se, target: st, leak: sl)
        return finite(10 * log10(max(1e-30, g.leakE) / max(1e-30, g.targetE)), -80)
    }

    private static func bandSpectrumDb(l: [Double], r: [Double], bands: Int, rate: Double) -> [Double] {
        let nfft = 4096, hop = 1024, log2n = vDSP_Length(12)
        let count = min(l.count, r.count)
        guard count >= nfft, let setup = vDSP_create_fftsetupD(log2n, Int32(FFT_FORWARD)) else { return [Double](repeating: 0, count: bands) }
        defer { vDSP_destroy_fftsetupD(setup) }
        var win = [Double](repeating: 0, count: nfft)
        vDSP_hann_windowD(&win, vDSP_Length(nfft), Int32(vDSP_HANN_NORM))
        var acc = [Double](repeating: 0, count: nfft / 2)
        var pos = 0
        let binHz = rate / Double(nfft)
        while pos + nfft <= count {
            var fullRe = [Double](repeating: 0, count: nfft), fullIm = [Double](repeating: 0, count: nfft)
            for i in 0..<nfft { fullRe[i] = (l[pos + i] + r[pos + i]) * win[i] }
            fullRe.withUnsafeMutableBufferPointer { rp in fullIm.withUnsafeMutableBufferPointer { ip in
                var sp = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zipD(setup, &sp, 1, log2n, Int32(FFT_FORWARD))
            } }
            for k in 0..<nfft / 2 { acc[k] += fullRe[k] * fullRe[k] + fullIm[k] * fullIm[k] }
            pos += hop
        }
        let fMin = 50.0, fMax = min(16000.0, rate * 0.45)
        var out = [Double](repeating: 0, count: bands)
        for b in 0..<bands {
            let f0 = fMin * pow(fMax / fMin, Double(b) / Double(bands))
            let f1 = fMin * pow(fMax / fMin, Double(b + 1) / Double(bands))
            let k0 = max(1, Int(floor(f0 / binHz)))
            let k1 = min(nfft / 2 - 1, max(k0, Int(ceil(f1 / binHz))))
            var e = 0.0
            for k in k0...k1 { e += acc[k] }
            out[b] = 10 * log10(max(1e-30, e))
        }
        return out
    }

    public static func spectrumMetrics(estL: [Double], estR: [Double], refL: [Double], refR: [Double], rate: Double, bands: Int = 24) -> (shapeErrDb: Double, combRippleDb: Double, tiltSpreadDb: Double) {
        let c = bandSpectrumDb(l: estL, r: estR, bands: bands, rate: rate)
        let r = bandSpectrumDb(l: refL, r: refR, bands: bands, rate: rate)
        guard c.count == bands, r.count == bands, bands >= 8 else { return (0, 0, 0) }
        let mc = c.reduce(0, +) / Double(bands), mr = r.reduce(0, +) / Double(bands)
        var cn = [Double](repeating: 0, count: bands), rn = [Double](repeating: 0, count: bands), d = [Double](repeating: 0, count: bands)
        var shapeErr = 0.0
        for i in 0..<bands {
            cn[i] = c[i] - mc; rn[i] = r[i] - mr
            d[i] = cn[i] - rn[i]
            shapeErr += abs(d[i])
        }
        shapeErr /= Double(bands)
        var rip = 0.0, cnt = 0
        for b in 2..<(bands - 2) {
            let sm = (d[b - 2] + 2 * d[b - 1] + 3 * d[b] + 2 * d[b + 1] + d[b + 2]) / 9.0
            let res = d[b] - sm
            rip += res * res; cnt += 1
        }
        let ripple = cnt > 0 ? sqrt(rip / Double(cnt)) : 0
        let fMin = 50.0, fMax = min(16000.0, rate * 0.45)
        func groupBias(_ fa: Double, _ fb: Double) -> Double {
            var s = 0.0, n = 0
            for b in 0..<bands {
                let f0 = fMin * pow(fMax / fMin, Double(b) / Double(bands))
                let f1 = fMin * pow(fMax / fMin, Double(b + 1) / Double(bands))
                if f0 >= fa && f1 <= fb { s += d[b]; n += 1 }
            }
            return n > 0 ? s / Double(n) : 0
        }
        let groups = [groupBias(50, 140), groupBias(140, 500), groupBias(500, 2000), groupBias(2000, 6000), groupBias(6000, 14000)]
        let tilt = (groups.max() ?? 0) - (groups.min() ?? 0)
        return (finite(shapeErr), finite(ripple), finite(tilt))
    }

    public static func sideMidDb(l: [Double], r: [Double]) -> Double {
        var eM = 0.0, eS = 0.0
        for i in 0..<min(l.count, r.count) {
            let m = (l[i] + r[i]) * 0.5, s = (l[i] - r[i]) * 0.5
            eM += m * m; eS += s * s
        }
        return finite(10 * log10(max(1e-30, eS) / max(1e-30, eM)), -60)
    }

    private static func singleChannelBandsDb(x: [Double], bands: Int, rate: Double) -> [Double] {
        let nfft = 4096, hop = 1024, log2n = vDSP_Length(12)
        guard x.count >= nfft, let setup = vDSP_create_fftsetupD(log2n, Int32(FFT_FORWARD)) else { return [Double](repeating: 0, count: bands) }
        defer { vDSP_destroy_fftsetupD(setup) }
        var win = [Double](repeating: 0, count: nfft)
        vDSP_hann_windowD(&win, vDSP_Length(nfft), Int32(vDSP_HANN_NORM))
        var acc = [Double](repeating: 0, count: nfft / 2)
        var pos = 0
        let binHz = rate / Double(nfft)
        while pos + nfft <= x.count {
            var fullRe = [Double](repeating: 0, count: nfft), fullIm = [Double](repeating: 0, count: nfft)
            for i in 0..<nfft { fullRe[i] = x[pos + i] * win[i] }
            fullRe.withUnsafeMutableBufferPointer { rp in fullIm.withUnsafeMutableBufferPointer { ip in
                var sp = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zipD(setup, &sp, 1, log2n, Int32(FFT_FORWARD))
            } }
            for k in 0..<nfft / 2 { acc[k] += fullRe[k] * fullRe[k] + fullIm[k] * fullIm[k] }
            pos += hop
        }
        let fMin = 50.0, fMax = min(16000.0, rate * 0.45)
        var out = [Double](repeating: 0, count: bands)
        for b in 0..<bands {
            let f0 = fMin * pow(fMax / fMin, Double(b) / Double(bands))
            let f1 = fMin * pow(fMax / fMin, Double(b + 1) / Double(bands))
            let k0 = max(1, Int(floor(f0 / binHz)))
            let k1 = min(nfft / 2 - 1, max(k0, Int(ceil(f1 / binHz))))
            var e = 0.0
            for k in k0...k1 { e += acc[k] }
            out[b] = 10 * log10(max(1e-30, e))
        }
        return out
    }

    public static func earAndIldMetrics(estL: [Double], estR: [Double], refL: [Double], refR: [Double], rate: Double) -> (earErr: Double, ildErr: Double) {
        let bands = 24
        let cl = singleChannelBandsDb(x: estL, bands: bands, rate: rate)
        let cr = singleChannelBandsDb(x: estR, bands: bands, rate: rate)
        let rl = singleChannelBandsDb(x: refL, bands: bands, rate: rate)
        let rr = singleChannelBandsDb(x: refR, bands: bands, rate: rate)
        let mcl = cl.reduce(0, +) / Double(bands), mcr = cr.reduce(0, +) / Double(bands)
        let mrl = rl.reduce(0, +) / Double(bands), mrr = rr.reduce(0, +) / Double(bands)
        var lErr = 0.0, rErr = 0.0, ildErr = 0.0
        for i in 0..<bands {
            lErr += abs((cl[i] - mcl) - (rl[i] - mrl))
            rErr += abs((cr[i] - mcr) - (rr[i] - mrr))
            ildErr += abs((cl[i] - cr[i]) - (rl[i] - rr[i]))
        }
        return (finite(0.5 * (lErr + rErr) / Double(bands)), finite(ildErr / Double(bands)))
    }

    public static func monoFoldDb(l: [Double], r: [Double]) -> Double {
        let n = min(l.count, r.count)
        guard n > 64 else { return 0 }
        var cross = 0.0, pL = 0.0, pR = 0.0
        for i in 0..<n { cross += l[i] * r[i]; pL += l[i] * l[i]; pR += r[i] * r[i] }
        guard pL > 1e-24, pR > 1e-24 else { return 0 }
        let rho = max(-1, min(1, cross / (pL * pR).squareRoot()))
        return finite(10 * log10(max(1e-6, 1 + rho)), -60)
    }

    public static func crestDb(l: [Double], r: [Double]) -> Double {
        let n = max(1, min(l.count, r.count))
        var pk = 0.0, e = 0.0
        for i in 0..<n { pk = max(pk, max(abs(l[i]), abs(r[i]))); e += l[i] * l[i] + r[i] * r[i] }
        let rms = sqrt(e / Double(2 * n))
        return pk > 0 && rms > 1e-15 ? finite(20 * log10(pk / rms), 0) : 0
    }

    public static func pumpingRatioDb(candL: [Double], candR: [Double], refL: [Double], refR: [Double], rate: Double) -> Double {
        let block = Int(0.05 * rate)
        func detrended(_ l: [Double], _ r: [Double]) -> [Double] {
            var db = [Double]()
            var pos = 0
            while pos + block <= min(l.count, r.count) {
                var e = 0.0
                for i in pos..<(pos + block) { e += l[i] * l[i] + r[i] * r[i] }
                db.append(10 * log10(max(1e-30, e / Double(2 * block))))
                pos += block
            }
            guard db.count > 32 else { return [Double](repeating: 0, count: db.count) }
            var out = [Double](repeating: 0, count: db.count)
            for j in 15..<(db.count - 15) {
                var s = 0.0
                for k in (j - 10)...(j + 10) { s += db[k] }
                out[j] = db[j] - s / 21.0
            }
            return Array(out[15..<(db.count - 15)])
        }
        let c = detrended(candL, candR), r = detrended(refL, refR)
        return finite(10 * log10(max(1e-12, energy(c)) / max(1e-12, energy(r))), 0)
    }

    public static func seamContrastDb(l: [Double], r: [Double], rate: Double, lo: Int, hi: Int) -> Double {
        // Matches ResidualRouting.refine step = 344 * 512 at 48 kHz (scaled by rate/48000).
        let hop = rate > 65000 ? 1024.0 : 512.0
        let stepSec = (344.0 * hop) / rate
        let blk = Int(0.01 * rate)
        let loAligned = (lo / blk) * blk
        let hiAligned = min(hi, l.count, r.count)
        guard hiAligned - loAligned > 3 * blk else { return 0 }
        var envDb: [Double] = []
        var pos = loAligned
        while pos + blk <= hiAligned {
            var e = 0.0
            for i in pos..<(pos + blk) {
                let m = (l[i] + r[i]) * 0.5
                e += m * m
            }
            envDb.append(10 * log10(max(1e-20, e / Double(blk))))
            pos += blk
        }
        guard envDb.count > 20 else { return 0 }
        var jumps = [Double](repeating: 0, count: envDb.count)
        for j in 1..<envDb.count { jumps[j] = abs(envDb[j] - envDb[j - 1]) }
        var boundaryVals = [Double](), controlVals = [Double]()
        var k = 1
        while true {
            let tSec = Double(k) * stepSec
            let sample = loAligned + Int((tSec * rate).rounded())
            if sample + 3 * blk >= hiAligned { break }
            let idx = (sample - loAligned) / blk
            if idx >= 2 && idx + 2 < jumps.count {
                boundaryVals.append((jumps[idx - 1] + jumps[idx] + jumps[idx + 1]) / 3.0)
            }
            let ctrlSample = loAligned + Int(((tSec + 0.5 * stepSec) * rate).rounded())
            let cIdx = (ctrlSample - loAligned) / blk
            if cIdx >= 2 && cIdx + 2 < jumps.count {
                controlVals.append((jumps[cIdx - 1] + jumps[cIdx] + jumps[cIdx + 1]) / 3.0)
            }
            k += 1
        }
        guard !boundaryVals.isEmpty, !controlVals.isEmpty else { return 0 }
        return finite(boundaryVals.reduce(0, +) / Double(boundaryVals.count) - controlVals.reduce(0, +) / Double(controlVals.count), 0)
    }

    public static func rmsScaleToTarget(l: inout [Double], r: inout [Double], lo: Int, hi: Int, targetPowerDb: Double) {
        let a = slice(l, from: lo, to: hi), b = slice(r, from: lo, to: hi)
        let n = max(1, a.count)
        let p = stereoEnergy(a, b) / Double(n)
        guard p > 1e-30 else { return }
        let target = pow(10.0, targetPowerDb / 10.0)
        let g = sqrt(target / p)
        for i in l.indices { l[i] *= g }
        for i in r.indices { r[i] *= g }
    }

    public static func monoRmsNormalize(_ x: inout [Double], targetRmsDb: Double) {
        let e = energy(x) / Double(max(1, x.count))
        guard e > 1e-30 else { return }
        let g = pow(10.0, targetRmsDb / 20.0) / sqrt(e)
        for i in x.indices { x[i] *= g }
    }

    public static func makeStereoBuffer(_ l: [Double], _ r: [Double], rate: Double, frames: Int) -> AVAudioPCMBuffer? {
        guard frames > 0, let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)), let d = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            d[0][i] = i < l.count ? Float(l[i]) : 0
            d[1][i] = i < r.count ? Float(r[i]) : 0
        }
        return b
    }

    public static func readPlanarFloat32Slice(url: URL, totalFrames: Int, start: Int, count: Int) -> (l: [Double], r: [Double])? {
        guard start >= 0, count > 0, start + count <= totalFrames,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let neededBytes = totalFrames * 2 * 4
        guard data.count >= neededBytes else { return nil }
        var l = [Double](repeating: 0, count: count), r = [Double](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let fl = raw.loadUnaligned(fromByteOffset: (start + i) * 4, as: Float.self)
                let fr = raw.loadUnaligned(fromByteOffset: (totalFrames + start + i) * 4, as: Float.self)
                l[i] = Double(fl); r[i] = Double(fr)
            }
        }
        return (l, r)
    }

    public static func writePlanarFloat32(l: [Double], r: [Double], to url: URL) throws {
        let n = min(l.count, r.count)
        var data = Data(count: n * 2 * 4)
        data.withUnsafeMutableBytes { raw in
            for i in 0..<n {
                raw.storeBytes(of: Float(l[i]), toByteOffset: i * 4, as: Float.self)
                raw.storeBytes(of: Float(r[i]), toByteOffset: (n + i) * 4, as: Float.self)
            }
        }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Deterministic scene specification generation (shard-count invariant)

public enum SpatialCorpusSceneGenerator {
    public static func makeSpec(index: Int, suite: SpatialCorpusSuiteSpec, entryCount: Int) -> SpatialCorpusSceneSpec {
        var rng = SpatialCorpusRNG(seed: suite.seed ^ (UInt64(index) &* 0x9E3779B97F4A7C15 &+ 0xD1B54A32D192ED03))
        let pool = suite.allowedEntryIndices.filter { $0 >= 0 && $0 < entryCount }
        let safePool = pool.isEmpty ? Array(0..<max(1, entryCount)) : pool

        let kindRoll = rng.uniform01()
        var kind: String
        if kindRoll < 0.64 { kind = "mix" }
        else if kindRoll < 0.76 { kind = "dryOnly" }
        else if kindRoll < 0.89 { kind = "ambientOnly" }
        else { kind = "directMaster" }
        if let kf = suite.kindFilter, !kf.isEmpty, !kf.contains(kind) {
            kind = kf[index % kf.count]
        }

        let minBody = max(6, min(suite.minBodySeconds, 22))
        let maxBody = max(minBody, min(suite.maxBodySeconds, 23.5))
        let bodySec = (rng.range(minBody, maxBody) * 2).rounded() / 2.0
        let maxOffset = max(0.0, 26.0 - bodySec - 0.1)
        let windowOffset = rng.range(0, maxOffset)

        func pickDistinct(_ n: Int) -> [Int] {
            var copy = safePool
            rng.shuffle(&copy)
            return Array(copy.prefix(min(n, copy.count)))
        }

        var stemIdx: [Int] = []
        var stemSrc: [String] = []
        var azimuths: [Double] = []
        var gainsDb: [Double] = []
        var par = 0.0
        var ambModel = "dryRoomTail"
        var widthScale = 1.0

        if kind == "directMaster" {
            let e = safePool[rng.int(0, safePool.count - 1)]
            stemIdx = [e]
            stemSrc = ["stereo"]
            widthScale = exp(rng.range(log(0.3), log(1.8)))
        } else {
            let c = rng.uniform01()
            let k = kind == "ambientOnly" ? 0 : (c < 0.15 ? 1 : (c < 0.65 ? 2 : 3))
            if k > 0 {
                let chosen = pickDistinct(k)
                stemIdx = chosen
                for _ in 0..<k {
                    let sr = rng.uniform01()
                    stemSrc.append(sr < 0.5 ? "mid" : (sr < 0.75 ? "L" : "R"))
                    gainsDb.append(rng.range(-4.0, 4.0))
                }
                // Azimuths: integer degrees in [-72, 72], 35% include a close pair (12–22° apart).
                if k >= 2 && rng.uniform01() < 0.35 {
                    let closeSep = Double(rng.int(12, 22)) * (rng.uniform01() < 0.5 ? -1 : 1)
                    let baseAz = rng.int(-50, 50)
                    var azs = [Double]()
                    let a1 = Double(max(-72, min(72, baseAz)))
                    let a2raw = Double(baseAz) + closeSep
                    let a2 = Double(max(-72, min(72, a2raw)))
                    azs.append(a1); azs.append(a2)
                    while azs.count < k {
                        let cand = Double(rng.int(-70, 70))
                        if azs.allSatisfy({ abs($0 - cand) >= 8 }) { azs.append(cand) }
                        else if azs.count >= k { break }
                    }
                    while azs.count < k { azs.append(Double(rng.int(-70, 70))) }
                    rng.shuffle(&azs)
                    azimuths = azs
                } else if k >= 1 {
                    var azs: [Double] = []
                    var tries = 0
                    while azs.count < k && tries < 200 {
                        tries += 1
                        let cand = Double(rng.int(-70, 70))
                        if azs.allSatisfy({ abs($0 - cand) >= 10 }) { azs.append(cand) }
                    }
                    while azs.count < k { azs.append(Double(rng.int(-65, 65))) }
                    azimuths = azs
                }
            }
            if kind == "mix" {
                par = rng.range(-3.0, 9.0)
            } else if kind == "dryOnly" {
                par = 60
            } else if kind == "ambientOnly" {
                par = -60
            }
            let am = rng.uniform01()
            if kind == "ambientOnly" {
                ambModel = am < 0.6 ? "independentMusicReverb" : "coherentDiffuseBed"
            } else {
                ambModel = am < 0.42 ? "dryRoomTail" : (am < 0.77 ? "independentMusicReverb" : "coherentDiffuseBed")
            }
        }

        let rt60 = exp(rng.range(log(0.3), log(2.3)))
        let preDelay = rng.range(12, 40)
        let damp = rng.range(3800, 8500)
        let coh = rng.range(0.1, 0.65)
        let nonStemPool = safePool.filter { !stemIdx.contains($0) }
        let ambIdx = nonStemPool.isEmpty ? (safePool.first ?? 0) : nonStemPool[rng.int(0, nonStemPool.count - 1)]
        let tag = "\(kind) k=\(azimuths.count) az=\(azimuths.map { String(format: "%+.0f", $0) }.joined(separator: ",")) par=\(String(format: "%+.1f", par)) rt=\(String(format: "%.2f", rt60)) \(ambModel)"
        return SpatialCorpusSceneSpec(
            sceneIndex: index, sceneID: String(format: "%@-%04d", suite.name, index), kind: kind,
            seed: rng.nextU64(), stemEntryIndices: stemIdx, ambienceEntryIndex: ambIdx,
            stemMonoSource: stemSrc, stemAzimuths: azimuths, stemGainsDb: gainsDb,
            bodySeconds: bodySec, windowOffsetSec: windowOffset, parDb: par, ambientModel: ambModel,
            rt60Seconds: rt60, preDelayMs: preDelay, hfDampHz: damp, ambientCoherence: coh,
            widthScale: widthScale, tag: tag
        )
    }
}

public struct SpatialCorpusSceneSpec: Codable, Sendable {
    public var sceneIndex: Int
    public var sceneID: String
    public var kind: String
    public var seed: UInt64
    public var stemEntryIndices: [Int]
    public var ambienceEntryIndex: Int
    public var stemMonoSource: [String]
    public var stemAzimuths: [Double]
    public var stemGainsDb: [Double]
    public var bodySeconds: Double
    public var windowOffsetSec: Double
    public var parDb: Double
    public var ambientModel: String
    public var rt60Seconds: Double
    public var preDelayMs: Double
    public var hfDampHz: Double
    public var ambientCoherence: Double
    public var widthScale: Double
    public var tag: String
}

// MARK: - Reference kernel bank & full production-chain offline renderer

public struct SpatialReferenceKernelBank: Sendable {
    public var rate: Double
    /// Left-front source impulse responses for sideAzimuthDeg = key (0...90). Both ears included.
    public var leftSourceHRIR: [Int: (earL: [Double], earR: [Double])]
    /// Right-front source impulse responses for sideAzimuthDeg = key (0...90).
    public var rightSourceHRIR: [Int: (earL: [Double], earR: [Double])]
    /// Clean `.ambienceBed` stereo response from input L channel to ears.
    public var bedFromL: (earL: [Double], earR: [Double])
    /// Clean `.ambienceBed` stereo response from input R channel to ears.
    public var bedFromR: (earL: [Double], earR: [Double])
    public var hrirCheckSnrDb: Double
    public var bedCheckSnrDb: Double

    public func hrir(azDeg: Double) -> (earL: [Double], earR: [Double]) {
        let a = min(90, max(0, Int(azDeg.rounded())))
        if azDeg <= 0 { return leftSourceHRIR[a] ?? leftSourceHRIR[0]! }
        return rightSourceHRIR[a] ?? rightSourceHRIR[0]!
    }
}

public struct SpatialChainRenderOutput {
    public var l: [Double]
    public var r: [Double]
    public var channels: SpatialChannels?
    public var prepSeconds: Double
    public var renderSeconds: Double
    public var prepCpuSeconds: Double = 0
    public var renderCpuSeconds: Double = 0
    public var nonfinite: Int
    public var domain: String
}

@MainActor
public final class SpatialCorpusRenderEngine {
    public let rate: Double
    public private(set) var bank: SpatialReferenceKernelBank?

    public init(rate: Double = 48_000) {
        self.rate = rate
    }

    private static func cleanDirectSettings(azimuth: Double) -> SpatialSettings {
        var s = SpatialCalibration.cleanSettings(layout: .directStereo, backend: .hrtfHQ)
        s.next.backend = .hrtfHQ
        s.sideAzimuthDeg = azimuth
        s.sideGain = 1.0
        s.centerGain = 1.0
        s.sideLowGainDb = 0; s.sideMidGainDb = 0; s.sideHighGainDb = 0; s.sideUpperMidGainDb = 0
        s.sideReverbBlend = 0; s.centerReverbBlend = 0
        s.erEnabled = false
        s.roomEnabledAcrossLayouts = false
        s.next.lateEnabled = false
        s.next.adaptiveRoom = false
        s.outputLimiter = false
        s.distanceRolloffFactor = 0
        s.speakerRadiusMeters = 1.5
        s.distanceReferenceMeters = 1.5
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = 0
        s.normalize()
        return s
    }

    private static func cleanBedSettings() -> SpatialSettings {
        var s = SpatialCalibration.cleanSettings(layout: .ambienceBed, backend: .hrtfHQ)
        s.next.backend = .hrtfHQ
        s.next.ambient = .bed
        s.sideGain = 1.0
        s.centerGain = 1.0
        s.sideLowGainDb = 0; s.sideMidGainDb = 0; s.sideHighGainDb = 0; s.sideUpperMidGainDb = 0
        s.sideReverbBlend = 0; s.centerReverbBlend = 0
        s.erEnabled = false
        s.roomEnabledAcrossLayouts = false
        s.next.lateEnabled = false
        s.next.adaptiveRoom = false
        s.outputLimiter = false
        s.distanceRolloffFactor = 0
        s.speakerRadiusMeters = 1.5
        s.distanceReferenceMeters = 1.5
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = 0
        s.normalize()
        return s
    }

    private static func onsetIndex(l: [Double], r: [Double], start: Int, searchCount: Int) -> Int {
        let end = min(l.count, start + searchCount)
        guard start < end else { return start }
        var pk = 0.0
        for i in start..<end { pk = max(pk, max(abs(l[i]), abs(r[i]))) }
        guard pk > 1e-12 else { return start }
        for i in start..<end where max(abs(l[i]), abs(r[i])) >= pk * 0.1 { return i }
        return start
    }

    public func prepareReferenceBank() throws -> SpatialReferenceKernelBank {
        if let bank { return bank }
        let rate = self.rate
        let irStart = 1024
        let tailPad = 2048
        let frames = ((irStart + 4096 + tailPad + 2047) / 2048) * 2048
        var leftBank: [Int: (earL: [Double], earR: [Double])] = [:]
        var rightBank: [Int: (earL: [Double], earR: [Double])] = [:]

        // Uniform crop at irStart preserves absolute HRTF group delay / ITD across all azimuths.
        for a in 0...90 {
            let settings = Self.cleanDirectSettings(azimuth: Double(a))
            if a == 0 {
                var lIn = [Float](repeating: 0, count: frames), rIn = [Float](repeating: 0, count: frames)
                lIn[irStart] = 0.5; rIn[irStart] = 0.5
                let out = try SpatialCalibration.render(front: [lIn, rIn], stereo: nil, settings: settings, frames: frames, rate: rate, yawDeg: 0)
                let pair = (earL: Array(out.left[irStart..<(irStart + 2400)]), earR: Array(out.right[irStart..<(irStart + 2400)]))
                leftBank[a] = pair
                rightBank[a] = pair
                continue
            }
            var lOne = [Float](repeating: 0, count: frames), rOne = [Float](repeating: 0, count: frames)
            lOne[irStart] = 1.0
            let outL = try SpatialCalibration.render(front: [lOne, [Float](repeating: 0, count: frames)], stereo: nil, settings: settings, frames: frames, rate: rate, yawDeg: 0)
            rOne[irStart] = 1.0
            let outR = try SpatialCalibration.render(front: [[Float](repeating: 0, count: frames), rOne], stereo: nil, settings: settings, frames: frames, rate: rate, yawDeg: 0)
            leftBank[a] = (earL: Array(outL.left[irStart..<(irStart + 2400)]), earR: Array(outL.right[irStart..<(irStart + 2400)]))
            rightBank[a] = (earL: Array(outR.left[irStart..<(irStart + 2400)]), earR: Array(outR.right[irStart..<(irStart + 2400)]))
        }

        let bedSettings = Self.cleanBedSettings()
        let bedFrames = ((irStart + 8192 + tailPad + 2047) / 2048) * 2048
        var sL = [Float](repeating: 0, count: bedFrames)
        let zL = [Float](repeating: 0, count: bedFrames)
        sL[irStart] = 1.0
        let bedOutL = try SpatialCalibration.render(front: [], stereo: (sL, zL), settings: bedSettings, frames: bedFrames, rate: rate, yawDeg: 0)
        var sR = [Float](repeating: 0, count: bedFrames)
        sR[irStart] = 1.0
        let bedOutR = try SpatialCalibration.render(front: [], stereo: (zL, sR), settings: bedSettings, frames: bedFrames, rate: rate, yawDeg: 0)
        let bedWin = 4096
        let bedFromL = (earL: Array(bedOutL.left[irStart..<(irStart + bedWin)]), earR: Array(bedOutL.right[irStart..<(irStart + bedWin)]))
        let bedFromR = (earL: Array(bedOutR.left[irStart..<(irStart + bedWin)]), earR: Array(bedOutR.right[irStart..<(irStart + bedWin)]))

        // Self-check 1: unit HRIR convolution at az=-23 (from leftSourceHRIR[23]) vs direct render of same noise.
        var testRng = SpatialCorpusRNG(seed: 0x77AA_1234)
        let stimLen = Int(0.5 * rate)
        var stim = [Double](repeating: 0, count: stimLen)
        for i in 0..<stimLen { stim[i] = testRng.gaussian() * 0.2 }
        let testSettingsL = Self.cleanDirectSettings(azimuth: 23)
        let testFrames = ((stimLen + 8192 + 2047) / 2048) * 2048
        let zerosF = [Float](repeating: 0, count: testFrames)
        let directOut = try SpatialCalibration.render(front: [stim.map { Float($0) }, zerosF], stereo: nil, settings: testSettingsL, frames: testFrames, rate: rate, yawDeg: 0)
        let span = stimLen + 1500
        let refL = Array(directOut.left[0..<span])
        let refR = Array(directOut.right[0..<span])
        let hL = leftBank[23]!
        let convL = SpatialCorpusDSP.convPrefix(stim, hL.earL, length: span)
        let convR = SpatialCorpusDSP.convPrefix(stim, hL.earR, length: span)
        let snrLeft = SpatialCorpusDSP.rawSdr(estL: convL, estR: convR, refL: refL, refR: refR)

        // Also verify right-side bank at +31°.
        let testSettingsR = Self.cleanDirectSettings(azimuth: 31)
        let directOutR = try SpatialCalibration.render(front: [zerosF, stim.map { Float($0) }], stereo: nil, settings: testSettingsR, frames: testFrames, rate: rate, yawDeg: 0)
        let hR = rightBank[31]!
        let convRL = SpatialCorpusDSP.convPrefix(stim, hR.earL, length: span)
        let convRR = SpatialCorpusDSP.convPrefix(stim, hR.earR, length: span)
        let snrRight = SpatialCorpusDSP.rawSdr(estL: convRL, estR: convRR, refL: Array(directOutR.left[0..<span]), refR: Array(directOutR.right[0..<span]))
        let hrirSnr = min(snrLeft, snrRight)

        // Self-check 2: bed MIMO convolution vs direct stereo bed render.
        var nL = [Double](repeating: 0, count: stimLen), nR = [Double](repeating: 0, count: stimLen)
        for i in 0..<stimLen { nL[i] = testRng.gaussian() * 0.15; nR[i] = testRng.gaussian() * 0.15 }
        let directBed = try SpatialCalibration.render(front: [], stereo: (nL.map { Float($0) }, nR.map { Float($0) }), settings: bedSettings, frames: testFrames, rate: rate, yawDeg: 0)
        let bRefL = Array(directBed.left[0..<span])
        let bRefR = Array(directBed.right[0..<span])
        var bConvL = SpatialCorpusDSP.convPrefix(nL, bedFromL.earL, length: span)
        var bConvR = SpatialCorpusDSP.convPrefix(nL, bedFromL.earR, length: span)
        let b2L = SpatialCorpusDSP.convPrefix(nR, bedFromR.earL, length: span)
        let b2R = SpatialCorpusDSP.convPrefix(nR, bedFromR.earR, length: span)
        for i in 0..<span { bConvL[i] += b2L[i]; bConvR[i] += b2R[i] }
        let bedSnr = SpatialCorpusDSP.rawSdr(estL: bConvL, estR: bConvR, refL: bRefL, refR: bRefR)

        let built = SpatialReferenceKernelBank(rate: rate, leftSourceHRIR: leftBank, rightSourceHRIR: rightBank,
                                               bedFromL: bedFromL, bedFromR: bedFromR,
                                               hrirCheckSnrDb: hrirSnr, bedCheckSnrDb: bedSnr)
        bank = built
        return built
    }

    public static func renderGraphOffline(
        channels: SpatialChannels,
        stereo: AVAudioPCMBuffer,
        layout: SpatialLayout,
        settings settingsIn: SpatialSettings,
        frames: Int,
        headroomGain: Float,
        yawDeg: Double
    ) async throws -> (l: [Double], r: [Double], nonfinite: Int) {
        guard layout != .crossfeed else { throw NSError(domain: "SpatialCorpus", code: 21) }
        let rate = stereo.format.sampleRate
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        var s = settingsIn
        s.trackingEnabled = false
        if s.usesPhase { s.next.backend = .hrtfHQ }
        s.normalize()

        var engine: AVAudioEngine? = AVAudioEngine()
        var renderer: SpatialRenderer? = SpatialRenderer(engine: engine!)
        defer {
            renderer?.stop(); engine?.stop(); renderer?.disconnect(); engine?.reset()
            renderer = nil; engine = nil
        }
        guard let eng = engine, let rend = renderer else { throw NSError(domain: "SpatialCorpus", code: 22) }
        try eng.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        rend.apply(s)
        try rend.connect(layout: layout, outputFormat: format)
        rend.setHeadroomGain(max(0, min(1, headroomGain)))
        rend.setAdaptiveAudition(.combined)
        eng.prepare()
        try eng.start()
        try rend.schedule(channels: channels, stereoBuffer: stereo, layout: layout, offset: 0, completion: {})
        rend.setManualListener(yawDegrees: yawDeg)
        rend.play()
        guard rend.isConnected else { throw NSError(domain: "SpatialCorpus", code: 23) }

        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else { throw NSError(domain: "SpatialCorpus", code: 24) }
        var l = [Double](repeating: 0, count: frames), r = [Double](repeating: 0, count: frames)
        var offset = 0, nonfinite = 0
        while offset < frames {
            let want = AVAudioFrameCount(min(2048, frames - offset))
            var rendered = false
            for _ in 0..<8 {
                let status = try eng.renderOffline(want, to: out)
                switch status {
                case .success:
                    guard out.frameLength == want else { throw NSError(domain: "SpatialCorpus", code: 25) }
                    rendered = true
                case .cannotDoInCurrentContext:
                    try? await Task.sleep(nanoseconds: 500_000)
                    continue
                case .insufficientDataFromInputNode, .error:
                    throw NSError(domain: "SpatialCorpus", code: 26)
                @unknown default:
                    throw NSError(domain: "SpatialCorpus", code: 27)
                }
                if rendered { break }
            }
            guard rendered, let d = out.floatChannelData else { throw NSError(domain: "SpatialCorpus", code: 28) }
            for i in 0..<Int(want) {
                let lv = Double(d[0][i]), rv = Double(d[1][i])
                if !lv.isFinite { nonfinite += 1 }
                if !rv.isFinite { nonfinite += 1 }
                l[offset + i] = lv.isFinite ? lv : 0
                r[offset + i] = rv.isFinite ? rv : 0
            }
            offset += Int(want)
        }
        return (l, r, nonfinite)
    }

    /// Mirrors AudioPipeline (non-streaming) + SpatialWAVExport rendering path.
    public func renderFullChain(candidate: SpatialStageCandidate, inputL: [Double], inputR: [Double], bodyFrames: Int, tailFrames: Int) async throws -> SpatialChainRenderOutput {
        var s = candidate.settings
        s.trackingEnabled = false
        s.manualYawEnabled = false
        if s.usesPhase || s.next.backend == .phase { s.next.backend = .hrtfHQ }
        s.outputLimiter = candidate.outputLimiter
        s.normalize()
        let rate = self.rate
        let total = ((bodyFrames + tailFrames + 2047) / 2048) * 2048
        guard let inBuf = SpatialCorpusDSP.makeStereoBuffer(inputL, inputR, rate: rate, frames: total) else {
            throw NSError(domain: "SpatialCorpus", code: 30)
        }

        if !s.enabled {
            var l = [Double](repeating: 0, count: total), r = [Double](repeating: 0, count: total)
            for i in 0..<min(bodyFrames, inputL.count) { l[i] = inputL[i]; r[i] = inputR[i] }
            return SpatialChainRenderOutput(l: l, r: r, channels: nil, prepSeconds: 0, renderSeconds: 0, nonfinite: 0, domain: "speakerFeed")
        }

        let t0 = ProcessInfo.processInfo.systemUptime
        let c0 = SpatialCorpusDSP.cpuTimeSeconds()
        let cfg = SpatialPrepConfig(settings: s)
        guard let ch = SpatialPreprocessor.process(stereo: inBuf, config: cfg, music: MusicGuidance(), tailFrames: tailFrames) else {
            throw NSError(domain: "SpatialCorpus", code: 31, userInfo: [NSLocalizedDescriptionKey: "SpatialPreprocessor nil for \(candidate.id)"])
        }
        let prepSec = ProcessInfo.processInfo.systemUptime - t0
        let prepCpu = SpatialCorpusDSP.cpuTimeSeconds() - c0
        let headroomGain: Float = candidate.peakProtection
            ? SpatialHeadroom.gain(channels: ch, original: inBuf, ceilingDb: candidate.ceilingDb, programFrames: bodyFrames)
            : 1.0

        if s.layout == .crossfeed {
            let src = ch.stereoBuffer ?? inBuf
            var l = [Double](repeating: 0, count: total), r = [Double](repeating: 0, count: total)
            var nonfinite = 0
            if let d = src.floatChannelData {
                for i in 0..<total {
                    let lv = Double(d[0][i]) * Double(headroomGain), rv = Double(d[1][i]) * Double(headroomGain)
                    if !lv.isFinite { nonfinite += 1 }; if !rv.isFinite { nonfinite += 1 }
                    l[i] = lv.isFinite ? lv : 0; r[i] = rv.isFinite ? rv : 0
                }
            }
            var out0 = SpatialChainRenderOutput(l: l, r: r, channels: ch, prepSeconds: prepSec, renderSeconds: 0, nonfinite: nonfinite, domain: "speakerFeed")
            out0.prepCpuSeconds = prepCpu
            return out0
        }

        let t1 = ProcessInfo.processInfo.systemUptime
        let rc0 = SpatialCorpusDSP.cpuTimeSeconds()
        let out = try await Self.renderGraphOffline(channels: ch, stereo: inBuf, layout: s.layout, settings: s, frames: total,
                                                    headroomGain: headroomGain, yawDeg: 0)
        let renderSec = ProcessInfo.processInfo.systemUptime - t1
        let renderCpu = SpatialCorpusDSP.cpuTimeSeconds() - rc0
        var outRes = SpatialChainRenderOutput(l: out.l, r: out.r, channels: ch, prepSeconds: prepSec, renderSeconds: renderSec,
                                              nonfinite: out.nonfinite, domain: "binauralHRTF")
        outRes.prepCpuSeconds = prepCpu
        outRes.renderCpuSeconds = renderCpu
        return outRes
    }
}

// MARK: - Materialized scene & evaluator

public struct SpatialMaterializedScene: Sendable {
    public var spec: SpatialCorpusSceneSpec
    public var xL: [Double], xR: [Double]
    public var pL: [Double], pR: [Double]
    public var aL: [Double], aR: [Double]
    public var refL: [Double], refR: [Double]
    public var inputDomainRefL: [Double], inputDomainRefR: [Double]
    public var bodyFrames: Int
    public var totalFrames: Int
    public var lo: Int
    public var hi: Int
    public var parMeasuredDb: Double
    public var stratumHint: String
}

public final class SpatialCorpusEvaluator {
    public let renderer: SpatialCorpusRenderEngine
    public let entries: [SpatialCorpusAudioEntry]
    public let cacheDir: String
    public let rate: Double
    private var decompCache: [String: SpatialDecomposerMetrics] = [:]
    private var roomIrCache: [String: (drr: Double, c80: Double, lateIacc: Double)] = [:]
    public let jobSeed: UInt64

    public init(renderer: SpatialCorpusRenderEngine, entries: [SpatialCorpusAudioEntry], cacheDir: String, jobSeed: UInt64) {
        self.renderer = renderer
        self.entries = entries
        self.cacheDir = cacheDir
        self.rate = renderer.rate
        self.jobSeed = jobSeed
    }

    private func entrySlice(_ entryIdx: Int, offsetSec: Double, count: Int) -> (l: [Double], r: [Double]) {
        guard entryIdx >= 0 && entryIdx < entries.count else { return ([Double](repeating: 0, count: count), [Double](repeating: 0, count: count)) }
        let e = entries[entryIdx]
        let maxStart = max(0, e.cachedFrames - count)
        let start = max(0, min(maxStart, Int((offsetSec * rate).rounded())))
        let url = URL(fileURLWithPath: cacheDir).appendingPathComponent("\(e.id).f32")
        return SpatialCorpusDSP.readPlanarFloat32Slice(url: url, totalFrames: e.cachedFrames, start: start, count: count)
            ?? ([Double](repeating: 0, count: count), [Double](repeating: 0, count: count))
    }

    private static func coherentNoise(count: Int, coherence: Double, lpHz: Double, rate: Double, rng: inout SpatialCorpusRNG) -> (l: [Double], r: [Double]) {
        let a = sqrt(min(1, max(0, coherence))), b = sqrt(max(0, 1 - coherence))
        let lp = 1 - exp(-2 * Double.pi * lpHz / rate)
        var l = [Double](repeating: 0, count: count), r = [Double](repeating: 0, count: count)
        var f1L = 0.0, f1R = 0.0, f2L = 0.0, f2R = 0.0
        for i in 0..<count {
            let s = rng.gaussian(), uL = rng.gaussian(), uR = rng.gaussian()
            let nL = a * s + b * uL, nR = a * s + b * uR
            f1L += lp * (nL - f1L); f1R += lp * (nR - f1R)
            f2L += lp * (f1L - f2L); f2R += lp * (f1R - f2R)
            l[i] = f2L; r[i] = f2R
        }
        SpatialCorpusDSP.rmsScaleToTarget(l: &l, r: &r, lo: 0, hi: count, targetPowerDb: -23)
        return (l, r)
    }

    private static func optimalGainAtLag(estL: [Double], estR: [Double], refL: [Double], refR: [Double], lo: Int, hi: Int, lag: Int) -> Double {
        let end = min(hi, estL.count - max(0, lag), refL.count)
        guard end - lo > 64 else { return 1 }
        var ee = 0.0, cross = 0.0
        for i in lo..<end {
            let el = estL[i + lag], er = estR[i + lag]
            ee += el * el + er * er
            cross += el * refL[i] + er * refR[i]
        }
        return ee > 1e-30 ? max(0, cross / ee) : 1
    }

    public func materialize(spec: SpatialCorpusSceneSpec, bank: SpatialReferenceKernelBank) -> SpatialMaterializedScene {
        let rate = self.rate
        let body = Int((spec.bodySeconds * rate).rounded())
        let tail = Int(1.2 * rate)
        let total = ((body + tail + 2047) / 2048) * 2048
        let lo = Int(2.5 * rate)
        let hi = max(lo + 4096, body - Int(0.2 * rate))

        var pL = [Double](repeating: 0, count: total), pR = [Double](repeating: 0, count: total)
        var scaledStemMonos = [[Double]]()
        var stratumHint = "多声源混合"

        if spec.kind == "directMaster" {
            let eIdx = spec.stemEntryIndices.first ?? 0
            let s = entrySlice(eIdx, offsetSec: spec.windowOffsetSec, count: body)
            var inL = SpatialCorpusDSP.padTo(s.l, total), inR = SpatialCorpusDSP.padTo(s.r, total)
            SpatialCorpusDSP.rmsScaleToTarget(l: &inL, r: &inR, lo: lo, hi: hi, targetPowerDb: -23)
            for i in 0..<body {
                let m = 0.5 * (inL[i] + inR[i]), sd = 0.5 * (inL[i] - inR[i]) * spec.widthScale
                pL[i] = m + sd; pR[i] = m - sd
            }
            _ = inL; _ = inR
            stratumHint = eIdx >= 0 && eIdx < entries.count ? entries[eIdx].stratum : "未知"
        } else {
            for k in 0..<spec.stemEntryIndices.count {
                let eIdx = spec.stemEntryIndices[k]
                let s = entrySlice(eIdx, offsetSec: spec.windowOffsetSec, count: body)
                let srcKind = k < spec.stemMonoSource.count ? spec.stemMonoSource[k] : "mid"
                var mono = [Double](repeating: 0, count: body)
                for i in 0..<body {
                    if srcKind == "L" { mono[i] = s.l[i] }
                    else if srcKind == "R" { mono[i] = s.r[i] }
                    else { mono[i] = 0.5 * (s.l[i] + s.r[i]) }
                }
                let gDb = k < spec.stemGainsDb.count ? spec.stemGainsDb[k] : 0
                let g = pow(10.0, gDb / 20.0)
                for i in mono.indices { mono[i] *= g }
                let az = k < spec.stemAzimuths.count ? spec.stemAzimuths[k] : 0
                let panned = SpatialCorpusDSP.panMono(mono, azDeg: az, rate: rate)
                for i in 0..<body { pL[i] += panned.l[i]; pR[i] += panned.r[i] }
                scaledStemMonos.append(mono)
            }
            // Scale P_true in analysis window to target stereo mean-square power, keeping per-stem ratios.
            let pE = SpatialCorpusDSP.stereoEnergy(Array(pL[lo..<hi]), Array(pR[lo..<hi]))
            let targetEP = Double(hi - lo) * pow(10.0, -23.0 / 10.0)
            let pScale = pE > 1e-30 ? sqrt(targetEP / pE) : 1.0
            for i in pL.indices { pL[i] *= pScale; pR[i] *= pScale }
            scaledStemMonos = scaledStemMonos.map { $0.map { $0 * pScale } }
            if spec.kind != "ambientOnly", spec.stemEntryIndices.count == 1, let e0 = spec.stemEntryIndices.first, e0 < entries.count {
                stratumHint = entries[e0].stratum
            } else if spec.kind == "ambientOnly" {
                stratumHint = "纯环境刺激"
            }
        }

        var aL = [Double](repeating: 0, count: total), aR = [Double](repeating: 0, count: total)
        if spec.kind != "dryOnly" && spec.kind != "directMaster" {
            var rawAL = [Double](repeating: 0, count: total), rawAR = [Double](repeating: 0, count: total)
            var irRng = SpatialCorpusRNG(seed: spec.seed ^ 0xAABB_1122_3344_5566)
            switch spec.ambientModel {
            case "coherentDiffuseBed":
                let nz = Self.coherentNoise(count: body, coherence: spec.ambientCoherence, lpHz: 5500, rate: rate, rng: &irRng)
                for i in 0..<body { rawAL[i] = nz.l[i]; rawAR[i] = nz.r[i] }
            default:
                let ir = SpatialCorpusDSP.makeRoomIR(rt60: spec.rt60Seconds, preDelayMs: spec.preDelayMs, hfDampHz: spec.hfDampHz, coherence: spec.ambientCoherence, rate: rate, rng: &irRng)
                let srcL: [Double], srcR: [Double]
                if spec.ambientModel == "dryRoomTail" {
                    srcL = SpatialCorpusDSP.slice(pL, from: 0, to: body)
                    srcR = SpatialCorpusDSP.slice(pR, from: 0, to: body)
                } else {
                    let maxOff = max(0.0, 26.0 - spec.bodySeconds - 0.1)
                    let ambOff = (spec.windowOffsetSec + 7.3).truncatingRemainder(dividingBy: max(0.1, maxOff))
                    let ambSlice = entrySlice(spec.ambienceEntryIndex, offsetSec: ambOff, count: body)
                    srcL = ambSlice.l; srcR = ambSlice.r
                }
                let wL = SpatialCorpusDSP.linearConvolution(srcL, ir.l)
                let wR = SpatialCorpusDSP.linearConvolution(srcR, ir.r)
                let cL = SpatialCorpusDSP.linearConvolution(srcR, ir.l)
                let cR = SpatialCorpusDSP.linearConvolution(srcL, ir.r)
                for i in 0..<min(body, wL.count) {
                    rawAL[i] = wL[i] + 0.2 * (i < cL.count ? cL[i] : 0)
                    rawAR[i] = wR[i] + 0.2 * (i < cR.count ? cR[i] : 0)
                }
            }
            // Scale ambient to exact PAR relative to P_true on analysis window (or absolute target on ambientOnly).
            let aE = SpatialCorpusDSP.stereoEnergy(Array(rawAL[lo..<hi]), Array(rawAR[lo..<hi]))
            let targetEA: Double
            if spec.kind == "ambientOnly" {
                targetEA = Double(hi - lo) * pow(10.0, -23.0 / 10.0)
            } else {
                let pE = SpatialCorpusDSP.stereoEnergy(Array(pL[lo..<hi]), Array(pR[lo..<hi]))
                targetEA = pE / pow(10.0, spec.parDb / 10.0)
            }
            let aScale = aE > 1e-30 ? sqrt(targetEA / aE) : 0
            for i in 0..<body { aL[i] = rawAL[i] * aScale; aR[i] = rawAR[i] * aScale }
        }

        // Truncate programme to [0, body) with zero tail frames, matching preprocessor tailFrames contract.
        for i in body..<total { pL[i] = 0; pR[i] = 0; aL[i] = 0; aR[i] = 0 }
        var xL = [Double](repeating: 0, count: total), xR = [Double](repeating: 0, count: total)
        for i in 0..<total { xL[i] = pL[i] + aL[i]; xR[i] = pR[i] + aR[i] }
        var peak = 0.0
        for i in 0..<body { peak = max(peak, abs(xL[i]), abs(xR[i])) }
        let guardGain = peak > 0.85 ? 0.85 / peak : 1.0
        if guardGain != 1.0 {
            for i in 0..<total { xL[i] *= guardGain; xR[i] *= guardGain; pL[i] *= guardGain; pR[i] *= guardGain; aL[i] *= guardGain; aR[i] *= guardGain }
            scaledStemMonos = scaledStemMonos.map { $0.map { $0 * guardGain } }
        }

        var refL = [Double](repeating: 0, count: total), refR = [Double](repeating: 0, count: total)
        func addMonoRef(_ monoBody: [Double], hrir: (earL: [Double], earR: [Double])) {
            let cL = SpatialCorpusDSP.convPrefix(monoBody, hrir.earL, length: total)
            let cR = SpatialCorpusDSP.convPrefix(monoBody, hrir.earR, length: total)
            for i in 0..<total { refL[i] += cL[i]; refR[i] += cR[i] }
        }
        func addBedRef() {
            let aLBody = SpatialCorpusDSP.slice(aL, from: 0, to: body)
            let aRBody = SpatialCorpusDSP.slice(aR, from: 0, to: body)
            let cLL = SpatialCorpusDSP.linearConvolution(aLBody, bank.bedFromL.earL)
            let cLR = SpatialCorpusDSP.linearConvolution(aLBody, bank.bedFromL.earR)
            let cRL = SpatialCorpusDSP.linearConvolution(aRBody, bank.bedFromR.earL)
            let cRR = SpatialCorpusDSP.linearConvolution(aRBody, bank.bedFromR.earR)
            for i in 0..<total {
                refL[i] += (i < cLL.count ? cLL[i] : 0) + (i < cRL.count ? cRL[i] : 0)
                refR[i] += (i < cLR.count ? cLR[i] : 0) + (i < cRR.count ? cRR[i] : 0)
            }
        }

        if spec.kind == "directMaster" {
            let inL = SpatialCorpusDSP.slice(xL, from: 0, to: body)
            let inR = SpatialCorpusDSP.slice(xR, from: 0, to: body)
            let hL = bank.hrir(azDeg: -30), hR = bank.hrir(azDeg: 30)
            let cLL = SpatialCorpusDSP.linearConvolution(inL, hL.earL)
            let cLR = SpatialCorpusDSP.linearConvolution(inL, hL.earR)
            let cRL = SpatialCorpusDSP.linearConvolution(inR, hR.earL)
            let cRR = SpatialCorpusDSP.linearConvolution(inR, hR.earR)
            for i in 0..<total {
                refL[i] = (i < cLL.count ? cLL[i] : 0) + (i < cRL.count ? cRL[i] : 0)
                refR[i] = (i < cLR.count ? cLR[i] : 0) + (i < cRR.count ? cRR[i] : 0)
            }
        } else {
            if spec.kind == "mix" || spec.kind == "dryOnly" {
                for k in 0..<scaledStemMonos.count {
                    let az = k < spec.stemAzimuths.count ? spec.stemAzimuths[k] : 0
                    addMonoRef(scaledStemMonos[k], hrir: bank.hrir(azDeg: az))
                }
            }
            if spec.kind == "mix" || spec.kind == "ambientOnly" { addBedRef() }
        }

        let ep = SpatialCorpusDSP.stereoEnergy(Array(pL[lo..<hi]), Array(pR[lo..<hi]))
        let ea = SpatialCorpusDSP.stereoEnergy(Array(aL[lo..<hi]), Array(aR[lo..<hi]))
        let parMeasured: Double
        if spec.kind == "directMaster" {
            parMeasured = SpatialCorpusDSP.sideMidDb(l: Array(pL[lo..<hi]), r: Array(pR[lo..<hi]))
        } else {
            parMeasured = 10 * log10(max(1e-30, ep) / max(1e-30, ea))
        }

        let inRefL = xL
        let inRefR = xR
        return SpatialMaterializedScene(
            spec: spec, xL: xL, xR: xR, pL: pL, pR: pR, aL: aL, aR: aR, refL: refL, refR: refR,
            inputDomainRefL: inRefL, inputDomainRefR: inRefR,
            bodyFrames: body, totalFrames: total, lo: lo, hi: hi,
            parMeasuredDb: SpatialCorpusDSP.finite(parMeasured, 0), stratumHint: stratumHint
        )
    }


    private func decomposerMetrics(candidate: SpatialStageCandidate, sNorm: SpatialSettings, scene: SpatialMaterializedScene, inputBodyBuf: AVAudioPCMBuffer) -> SpatialDecomposerMetrics? {
        guard sNorm.hasPA else { return nil }
        let key = "\(jobSeed)|\(scene.spec.sceneIndex)|\(SpatialBenchmark.extractionFingerprint(for: sNorm))"
        if let hit = decompCache[key] { return hit }
        var out = SpatialDecomposerMetrics()
        guard let ex = SpatialBenchmark.extractPA(settings: sNorm, stereo: inputBodyBuf) else {
            out.closureMaxAbs = 1 // mark invalid if extraction fails
            decompCache[key] = out
            return out
        }
        let lo = scene.lo, hi = scene.hi
        let pTL = SpatialCorpusDSP.slice(scene.pL, from: lo, to: hi), pTR = SpatialCorpusDSP.slice(scene.pR, from: lo, to: hi)
        let aTL = SpatialCorpusDSP.slice(scene.aL, from: lo, to: hi), aTR = SpatialCorpusDSP.slice(scene.aR, from: lo, to: hi)
        let pEL = SpatialCorpusDSP.slice(ex.pL, from: lo, to: hi), pER = SpatialCorpusDSP.slice(ex.pR, from: lo, to: hi)
        let aEL = SpatialCorpusDSP.slice(ex.aL, from: lo, to: hi), aER = SpatialCorpusDSP.slice(ex.aR, from: lo, to: hi)
        let xEL = SpatialCorpusDSP.slice(scene.xL, from: lo, to: hi), xER = SpatialCorpusDSP.slice(scene.xR, from: lo, to: hi)

        out.applicable = true
        out.closureMaxAbs = SpatialCorpusDSP.finite(ex.closureMaxAbs, 0)
        out.procSeconds = SpatialCorpusDSP.finite(ex.processingSeconds, 0)
        if scene.spec.kind == "mix" || scene.spec.kind == "synth" {
            out.pSiSdrDb = SpatialCorpusDSP.siSdrAtLag(estL: pEL, estR: pER, refL: pTL, refR: pTR, lo: 0, hi: pTL.count, lag: 0)
            out.aSiSdrDb = SpatialCorpusDSP.siSdrAtLag(estL: aEL, estR: aER, refL: aTL, refR: aTR, lo: 0, hi: aTL.count, lag: 0)
            out.pRawSdrDb = SpatialCorpusDSP.rawSdr(estL: pEL, estR: pER, refL: pTL, refR: pTR)
            out.aRawSdrDb = SpatialCorpusDSP.rawSdr(estL: aEL, estR: aER, refL: aTL, refR: aTR)
            out.lsrAPChannelDb = SpatialCorpusDSP.perChannelLSR(estL: pEL, estR: pER, leakL: aTL, leakR: aTR, targetL: pTL, targetR: pTR)
            out.lsrPAChannelDb = SpatialCorpusDSP.perChannelLSR(estL: aEL, estR: aER, leakL: pTL, leakR: pTR, targetL: aTL, targetR: aTR)
            out.lsrSideAPDb = SpatialCorpusDSP.sideLSR(estL: pEL, estR: pER, leakL: aTL, leakR: aTR, targetL: pTL, targetR: pTR)
            out.lsrSidePADb = SpatialCorpusDSP.sideLSR(estL: aEL, estR: aER, leakL: pTL, leakR: pTR, targetL: aTL, targetR: aTR)
            out.pSpecShapeErrDb = SpatialCorpusDSP.spectrumMetrics(estL: pEL, estR: pER, refL: pTL, refR: pTR, rate: rate, bands: 20).shapeErrDb
        } else if scene.spec.kind == "dryOnly" {
            out.purityFrontToAmbDb = SpatialCorpusDSP.finite(10 * log10(max(1e-30, SpatialCorpusDSP.stereoEnergy(aEL, aER)) / max(1e-30, SpatialCorpusDSP.stereoEnergy(xEL, xER))), -60)
        } else if scene.spec.kind == "ambientOnly" {
            out.purityAmbToFrontDb = SpatialCorpusDSP.finite(10 * log10(max(1e-30, SpatialCorpusDSP.stereoEnergy(pEL, pER)) / max(1e-30, SpatialCorpusDSP.stereoEnergy(xEL, xER))), -60)
        }
        decompCache[key] = out
        return out
    }

    private func roomIrMetrics(candidate: SpatialStageCandidate) async throws -> (drr: Double, c80: Double, lateIacc: Double) {
        if let hit = roomIrCache[candidate.id] { return hit }
        var linear = candidate
        linear.peakProtection = false
        linear.outputLimiter = false
        linear.settings.outputLimiter = false
        linear.settings.roomEnabledAcrossLayouts = candidate.settings.roomEnabledAcrossLayouts
        let rate = self.rate
        let irStart = 4096
        let body = irStart + Int(0.05 * rate)
        let tail = Int(0.9 * rate)
        var pulseL = [Double](repeating: 0, count: body), pulseR = [Double](repeating: 0, count: body)
        pulseL[irStart] = 0.25; pulseR[irStart] = 0.25
        let res = try await renderer.renderFullChain(candidate: linear, inputL: pulseL, inputR: pulseR, bodyFrames: body, tailFrames: tail)
        let l = res.l, r = res.r
        guard !l.isEmpty else { return (0, 0, 1) }
        let searchEnd = min(l.count, irStart + Int(0.02 * rate))
        let winPeak = (irStart..<max(irStart + 1, searchEnd)).map { max(abs(l[$0]), abs(r[$0])) }.max() ?? 0
        var onset = irStart
        if winPeak > 1e-12 {
            for i in irStart..<max(irStart + 1, searchEnd) where max(abs(l[i]), abs(r[i])) >= winPeak * 0.1 { onset = i; break }
        }
        func eng(_ aMs: Double, _ bMs: Double) -> Double {
            let a = max(0, min(l.count, onset + Int(aMs / 1000.0 * rate)))
            let b = max(a, min(l.count, onset + Int(bMs / 1000.0 * rate)))
            var e = 0.0
            for i in a..<b { e += l[i] * l[i] + r[i] * r[i] }
            return e
        }
        let eDir = eng(-0.5, 5), eEarly = eng(5, 80), eLate = eng(80, 640)
        let drr: Double = eDir > 1e-20 && (eEarly + eLate) > 1e-24 ? min(40, max(-30, 10 * log10(eDir / max(1e-24, eEarly + eLate)))) : 40
        let c80: Double = eDir + eEarly > 1e-24 ? min(40, max(-20, 10 * log10(max(1e-24, eDir + eEarly) / max(1e-24, eLate)))) : 40
        let proxy = PostHRTFProxies.analyze(left: l, right: r, sampleRate: rate, impulseStartSample: onset)
        let lateIacc = proxy.lateIacc500To4k.isFinite ? min(1, max(0, proxy.lateIacc500To4k)) : 1
        let out = (drr, c80, lateIacc)
        roomIrCache[candidate.id] = out
        return out
    }

    public func evaluate(candidate: SpatialStageCandidate, scene: SpatialMaterializedScene) async throws -> SpatialSceneEvalRecord {
        var s = candidate.settings
        s.trackingEnabled = false
        s.manualYawEnabled = false
        if s.usesPhase || s.next.backend == .phase { s.next.backend = .hrtfHQ }
        s.normalize()

        var rec = SpatialSceneEvalRecord(
            sceneID: scene.spec.sceneID, sceneIndex: scene.spec.sceneIndex, sceneKind: scene.spec.kind,
            ambientModel: scene.spec.ambientModel, stratumHint: scene.stratumHint,
            parMeasuredDb: scene.parMeasuredDb, rt60Seconds: scene.spec.rt60Seconds, bodySeconds: scene.spec.bodySeconds,
            candidateID: candidate.id, candidateLabel: candidate.label, stage: candidate.stage,
            outputDomain: "binauralHRTF", decomposer: nil
        )

        let inputBodyBuf = SpatialCorpusDSP.makeStereoBuffer(scene.xL, scene.xR, rate: rate, frames: scene.bodyFrames)!
        rec.decomposer = decomposerMetrics(candidate: candidate, sNorm: s, scene: scene, inputBodyBuf: inputBodyBuf)

        let roomIR = try await roomIrMetrics(candidate: candidate)
        rec.irDrrDb = SpatialCorpusDSP.finite(roomIR.drr, 40)
        rec.irC80Db = SpatialCorpusDSP.finite(roomIR.c80, 40)
        rec.irLateIacc = SpatialCorpusDSP.finite(roomIR.lateIacc, 1)
        let out = try await renderer.renderFullChain(candidate: candidate, inputL: scene.xL, inputR: scene.xR, bodyFrames: scene.bodyFrames, tailFrames: Int(1.2 * rate))
        rec.outputDomain = out.domain
        rec.prepSeconds = SpatialCorpusDSP.finite(out.prepSeconds)
        rec.prepCpuSeconds = SpatialCorpusDSP.finite(out.prepCpuSeconds)
        rec.renderSeconds = SpatialCorpusDSP.finite(out.renderSeconds)
        rec.renderCpuSeconds = SpatialCorpusDSP.finite(out.renderCpuSeconds)
        rec.audioSeconds = scene.spec.bodySeconds
        rec.nonfiniteSamples = out.nonfinite

        let lo = scene.lo, hi = scene.hi
        let staticChecks = SpatialPresetLinter.check(s, peakProtection: candidate.peakProtection, normalization: false, ceilingDb: candidate.ceilingDb)
        rec.staticErrorCount = staticChecks.filter { $0.severity == .error }.count

        var tpL = TruePeakMeter(), tpR = TruePeakMeter()
        tpL.append(out.l); tpR.append(out.r)
        rec.truePeakDbTP = SpatialCorpusDSP.finite(20 * log10(max(tpL.finishedPeak(), tpR.finishedPeak(), 1e-12)), -120)

        var closureOK = true
        if s.hasPA, let d = rec.decomposer { closureOK = d.closureMaxAbs < 1e-3 }

        if out.domain == "binauralHRTF" {
            let cW_L = SpatialCorpusDSP.slice(out.l, from: lo, to: hi), cW_R = SpatialCorpusDSP.slice(out.r, from: lo, to: hi)
            let rW_L = SpatialCorpusDSP.slice(scene.refL, from: lo, to: hi), rW_R = SpatialCorpusDSP.slice(scene.refR, from: lo, to: hi)
            let cLUFS = LoudnessMeter.integratedLufs(channels: [cW_L, cW_R], sampleRate: rate)
            let rLUFS = LoudnessMeter.integratedLufs(channels: [rW_L, rW_R], sampleRate: rate)
            let cLUFSv = cLUFS.isFinite ? cLUFS : -80, rLUFSv = rLUFS.isFinite ? rLUFS : -80
            rec.loudnessOffsetVsRefDb = SpatialCorpusDSP.finite(cLUFSv - rLUFSv, 0)
            rec.absLoudnessTrimDb = SpatialCorpusDSP.finite(abs(cLUFSv - rLUFSv), 0)
            let g = pow(10.0, (rLUFSv - cLUFSv) / 20.0)
            let mL = cW_L.map { $0 * g }, mR = cW_R.map { $0 * g }

            let lag = SpatialCorpusDSP.bestCommonLag(estL: out.l, estR: out.r, refL: scene.refL, refR: scene.refR, lo: lo, hi: hi, maxLag: 512)
            rec.binauralSiSdrDb = SpatialCorpusDSP.siSdrAtLag(estL: out.l, estR: out.r, refL: scene.refL, refR: scene.refR, lo: lo, hi: hi, lag: lag)
            let alpha = Self.optimalGainAtLag(estL: out.l, estR: out.r, refL: scene.refL, refR: scene.refR, lo: lo, hi: hi, lag: lag)
            let cm = SpatialCorpusDSP.monoAligned(estL: out.l, estR: out.r, lo: lo, hi: hi, lag: lag, gain: alpha, side: false)
            let cs = SpatialCorpusDSP.monoAligned(estL: out.l, estR: out.r, lo: lo, hi: hi, lag: lag, gain: alpha, side: true)
            var rMid = [Double](repeating: 0, count: cm.count), rSide = [Double](repeating: 0, count: cm.count)
            for i in 0..<cm.count {
                let idx = min(scene.refL.count - 1, lo + i)
                rMid[i] = 0.5 * (scene.refL[idx] + scene.refR[idx])
                rSide[i] = 0.5 * (scene.refL[idx] - scene.refR[idx])
            }
            rec.midFidelitySnrDb = SpatialCorpusDSP.monoResidualSnR(estMono: cm, refMono: rMid)
            rec.sideFidelitySnrDb = SpatialCorpusDSP.monoResidualSnR(estMono: cs, refMono: rSide)

            let sm = SpatialCorpusDSP.spectrumMetrics(estL: mL, estR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.specShapeErrDb = sm.shapeErrDb
            let eild = SpatialCorpusDSP.earAndIldMetrics(estL: mL, estR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.earSpecErrDb = eild.earErr
            rec.ildSpecErrDb = eild.ildErr
            rec.combRippleDb = sm.combRippleDb
            rec.bandTiltSpreadDb = sm.tiltSpreadDb
            rec.iaccOut = SpatialCorpusDSP.finite(SpatialSignalDSP.iacc(mL, mR, maxLagSeconds: 0.001, sampleRate: rate))
            rec.iaccRef = SpatialCorpusDSP.finite(SpatialSignalDSP.iacc(rW_L, rW_R, maxLagSeconds: 0.001, sampleRate: rate))
            rec.iaccDelta = SpatialCorpusDSP.finite(rec.iaccOut - rec.iaccRef)
            rec.sideMidDeltaVsRefDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.sideMidDb(l: mL, r: mR) - SpatialCorpusDSP.sideMidDb(l: rW_L, r: rW_R))
            rec.monoFoldDb = SpatialCorpusDSP.monoFoldDb(l: cW_L, r: cW_R)
            rec.crestChangeDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.crestDb(l: cW_L, r: cW_R) - SpatialCorpusDSP.crestDb(l: rW_L, r: rW_R))
            rec.pumpingRatioDb = SpatialCorpusDSP.pumpingRatioDb(candL: mL, candR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.seamContrastDeltaDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.seamContrastDb(l: out.l, r: out.r, rate: rate, lo: lo, hi: hi) - SpatialCorpusDSP.seamContrastDb(l: scene.refL, r: scene.refR, rate: rate, lo: lo, hi: hi))

            let loudOK = cLUFS.isFinite && rLUFS.isFinite && abs(rec.loudnessOffsetVsRefDb) < 60
            rec.safetyPassed = out.nonfinite == 0 && rec.staticErrorCount == 0 && rec.monoFoldDb > -18.0 && closureOK && loudOK
        } else {
            // speakerFeed (crossfeed or spatial-off passthrough): compare against input stereo speaker-feed reference.
            let cW_L = SpatialCorpusDSP.slice(out.l, from: lo, to: hi), cW_R = SpatialCorpusDSP.slice(out.r, from: lo, to: hi)
            let rW_L = SpatialCorpusDSP.slice(scene.inputDomainRefL, from: lo, to: hi), rW_R = SpatialCorpusDSP.slice(scene.inputDomainRefR, from: lo, to: hi)
            let cLUFS = LoudnessMeter.integratedLufs(channels: [cW_L, cW_R], sampleRate: rate)
            let rLUFS = LoudnessMeter.integratedLufs(channels: [rW_L, rW_R], sampleRate: rate)
            let cLUFSv = cLUFS.isFinite ? cLUFS : -80, rLUFSv = rLUFS.isFinite ? rLUFS : -80
            rec.loudnessOffsetVsRefDb = SpatialCorpusDSP.finite(cLUFSv - rLUFSv, 0)
            rec.absLoudnessTrimDb = SpatialCorpusDSP.finite(abs(cLUFSv - rLUFSv), 0)
            let g = pow(10.0, (rLUFSv - cLUFSv) / 20.0)
            let mL = cW_L.map { $0 * g }, mR = cW_R.map { $0 * g }
            rec.binauralSiSdrDb = SpatialCorpusDSP.siSdrAtLag(estL: out.l, estR: out.r, refL: scene.inputDomainRefL, refR: scene.inputDomainRefR, lo: lo, hi: hi, lag: 0)
            rec.midFidelitySnrDb = rec.binauralSiSdrDb
            rec.sideFidelitySnrDb = rec.binauralSiSdrDb
            let sm = SpatialCorpusDSP.spectrumMetrics(estL: mL, estR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.specShapeErrDb = sm.shapeErrDb
            let eild = SpatialCorpusDSP.earAndIldMetrics(estL: mL, estR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.earSpecErrDb = eild.earErr
            rec.ildSpecErrDb = eild.ildErr
            rec.combRippleDb = sm.combRippleDb
            rec.bandTiltSpreadDb = sm.tiltSpreadDb
            rec.iaccOut = SpatialCorpusDSP.finite(SpatialSignalDSP.iacc(mL, mR, maxLagSeconds: 0.001, sampleRate: rate))
            rec.iaccRef = SpatialCorpusDSP.finite(SpatialSignalDSP.iacc(rW_L, rW_R, maxLagSeconds: 0.001, sampleRate: rate))
            rec.iaccDelta = SpatialCorpusDSP.finite(rec.iaccOut - rec.iaccRef)
            rec.sideMidDeltaVsRefDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.sideMidDb(l: mL, r: mR) - SpatialCorpusDSP.sideMidDb(l: rW_L, r: rW_R))
            rec.monoFoldDb = SpatialCorpusDSP.monoFoldDb(l: cW_L, r: cW_R)
            rec.crestChangeDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.crestDb(l: cW_L, r: cW_R) - SpatialCorpusDSP.crestDb(l: rW_L, r: rW_R))
            rec.pumpingRatioDb = SpatialCorpusDSP.pumpingRatioDb(candL: mL, candR: mR, refL: rW_L, refR: rW_R, rate: rate)
            rec.seamContrastDeltaDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.seamContrastDb(l: out.l, r: out.r, rate: rate, lo: lo, hi: hi) - SpatialCorpusDSP.seamContrastDb(l: scene.inputDomainRefL, r: scene.inputDomainRefR, rate: rate, lo: lo, hi: hi))

            let loudOK = cLUFS.isFinite && rLUFS.isFinite && abs(rec.loudnessOffsetVsRefDb) < 60
            rec.safetyPassed = out.nonfinite == 0 && rec.staticErrorCount == 0 && rec.monoFoldDb > -18.0 && closureOK && loudOK
        }
        return rec
    }
}

// MARK: - Public runner

public enum SpatialCorpusBenchmark {
    @MainActor
    public static func runShard(job: SpatialCorpusJob, progress: ((Int, Int, String) -> Void)? = nil) async throws -> [SpatialSceneEvalRecord] {
        guard job.shardCount >= 1, job.shardIndex >= 0, job.shardIndex < job.shardCount else {
            throw NSError(domain: "SpatialCorpus", code: 40, userInfo: [NSLocalizedDescriptionKey: "invalid shard index"])
        }
        let engine = SpatialCorpusRenderEngine(rate: 48_000)
        let bank = try engine.prepareReferenceBank()
        print(String(format: "REF_BANK_SELF_CHECK hrirSnr=%.2f dB bedSnr=%.2f dB", bank.hrirCheckSnrDb, bank.bedCheckSnrDb))
        let evaluator = SpatialCorpusEvaluator(renderer: engine, entries: job.entries, cacheDir: job.cacheDir, jobSeed: job.suite.seed)
        let shardScenes = (0..<job.suite.sceneCount).filter { $0 % job.shardCount == job.shardIndex }
        let totalSteps = shardScenes.count * max(1, job.candidates.count)
        var done = 0
        var results: [SpatialSceneEvalRecord] = []
        results.reserveCapacity(totalSteps)
        for sIdx in shardScenes {
            let spec = SpatialCorpusSceneGenerator.makeSpec(index: sIdx, suite: job.suite, entryCount: job.entries.count)
            let mat = evaluator.materialize(spec: spec, bank: bank)
            for cand in job.candidates {
                let r = try await evaluator.evaluate(candidate: cand, scene: mat)
                results.append(r)
                done += 1
                if done % 5 == 0 || done == totalSteps { progress?(done, totalSteps, "\(spec.sceneID) · \(cand.id)") }
            }
        }
        return results
    }
}

// MARK: - Local library stratified sampler & segment cache builder

public enum SpatialCorpusLibrarySampler {
    private struct Probe {
        var url: URL
        var durationSeconds: Double
        var rmsDb: Double
        var crestDb: Double
        var rho: Double
        var sideMidDb: Double
        var centroidHz: Double
        var onsetRate: Double
        var subRatio: Double
        var group: String
    }

    private final class PointerBox: @unchecked Sendable {
        let ptr: UnsafeMutablePointer<Probe?>
        init(_ ptr: UnsafeMutablePointer<Probe?>) { self.ptr = ptr }
    }

    public static func decodeStereoSlice(url: URL, startSeconds: Double, durationSeconds: Double, targetRate: Double = 48_000) throws -> (l: [Double], r: [Double], durationSeconds: Double) {
        let af = try AVAudioFile(forReading: url)
        let srcRate = af.processingFormat.sampleRate
        guard srcRate > 0, af.length > 0 else { throw NSError(domain: "SpatialCorpusSampler", code: 1) }
        let srcDuration = Double(af.length) / srcRate
        let clampedStart = max(0, min(max(0, srcDuration - durationSeconds), startSeconds))
        let startFrame = AVAudioFramePosition((clampedStart * srcRate).rounded(.down))
        let wantSrc = AVAudioFrameCount(max(1, Int((durationSeconds * srcRate).rounded())))
        let maxAvailable = AVAudioFrameCount(max(0, af.length - startFrame))
        let readCount = min(wantSrc, maxAvailable)
        guard readCount > 0, startFrame < af.length else { throw NSError(domain: "SpatialCorpusSampler", code: 2) }
        af.framePosition = startFrame

        guard let stereoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: srcRate, channels: 2, interleaved: false),
              let srcBuf = AVAudioPCMBuffer(pcmFormat: stereoFmt, frameCapacity: readCount) else {
            throw NSError(domain: "SpatialCorpusSampler", code: 3)
        }
        try af.read(into: srcBuf, frameCount: readCount)
        let nSrc = Int(srcBuf.frameLength)
        guard nSrc > 0, let sd = srcBuf.floatChannelData else { throw NSError(domain: "SpatialCorpusSampler", code: 4) }

        if abs(srcRate - targetRate) < 1 {
            var l = [Double](repeating: 0, count: nSrc), r = [Double](repeating: 0, count: nSrc)
            for i in 0..<nSrc { l[i] = Double(sd[0][i]); r[i] = Double(sd[1][i]) }
            return (l, r, Double(nSrc) / targetRate)
        }

        guard let targetFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 2, interleaved: false),
              let converter = AVAudioConverter(from: stereoFmt, to: targetFmt) else {
            throw NSError(domain: "SpatialCorpusSampler", code: 5)
        }
        let outCap = AVAudioFrameCount(Double(nSrc) * targetRate / srcRate) + 4096
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: outCap) else { throw NSError(domain: "SpatialCorpusSampler", code: 6) }
        var err: NSError?
        var supplied = false
        let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
            if supplied {
                outStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return srcBuf
        }
        guard status != .error, outBuf.frameLength > 0, let od = outBuf.floatChannelData else {
            throw err ?? NSError(domain: "SpatialCorpusSampler", code: 7)
        }
        let nOut = Int(outBuf.frameLength)
        var l = [Double](repeating: 0, count: nOut), r = [Double](repeating: 0, count: nOut)
        for i in 0..<nOut { l[i] = Double(od[0][i]); r[i] = Double(od[1][i]) }
        return (l, r, Double(nOut) / targetRate)
    }

    private static func acousticMetrics(l: [Double], r: [Double], rate: Double) -> (rmsDb: Double, crestDb: Double, rho: Double, sideMidDb: Double, centroidHz: Double, onsetRate: Double, subRatio: Double) {
        let n = max(1, min(l.count, r.count))
        var eL = 0.0, eR = 0.0, cross = 0.0
        for i in 0..<n { eL += l[i] * l[i]; eR += r[i] * r[i]; cross += l[i] * r[i] }
        let rms = sqrt((eL + eR) / Double(2 * n))
        let rmsDb = 20 * log10(max(1e-12, rms))
        let rho = (eL > 1e-20 && eR > 1e-20) ? max(-1, min(1, cross / sqrt(eL * eR))) : 1
        let sideMid = SpatialCorpusDSP.sideMidDb(l: l, r: r)
        let crest = SpatialCorpusDSP.crestDb(l: l, r: r)

        // True spectral centroid & <120 Hz sub ratio via 4096-point Hann STFT.
        let nfft = 4096, hop = 2048, log2n = vDSP_Length(12)
        var centroid = 1200.0, subRatio = 0.1
        if n >= nfft, let setup = vDSP_create_fftsetupD(log2n, Int32(FFT_FORWARD)) {
            defer { vDSP_destroy_fftsetupD(setup) }
            var win = [Double](repeating: 0, count: nfft)
            vDSP_hann_windowD(&win, vDSP_Length(nfft), Int32(vDSP_HANN_NORM))
            var sumP = [Double](repeating: 0, count: nfft / 2)
            var pos = 0, frames = 0
            let binHz = rate / Double(nfft)
            while pos + nfft <= n {
                var re = [Double](repeating: 0, count: nfft), im = [Double](repeating: 0, count: nfft)
                for i in 0..<nfft { re[i] = (l[pos + i] + r[pos + i]) * 0.5 * win[i] }
                re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
                    var sp = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    vDSP_fft_zipD(setup, &sp, 1, log2n, Int32(FFT_FORWARD))
                } }
                for k in 1..<(nfft / 2) {
                    let f = Double(k) * binHz
                    if f >= 40 && f <= 16000 { sumP[k] += re[k] * re[k] + im[k] * im[k] }
                }
                frames += 1
                pos += hop
            }
            _ = frames
            var totP = 0.0, num = 0.0, subP = 0.0
            for k in 1..<(nfft / 2) {
                let f = Double(k) * binHz
                if f >= 40 && f <= 16000 {
                    totP += sumP[k]
                    num += f * sumP[k]
                    if f < 120 { subP += sumP[k] }
                }
            }
            if totP > 1e-20 { centroid = num / totP; subRatio = subP / totP }
        }

        // Percussive transient rate from high-passed (>2.4 kHz) 20 ms block energy.
        let hpAlpha = exp(-2 * Double.pi * 2400.0 / rate)
        var lpL = 0.0, lpR = 0.0
        var hpL = [Double](repeating: 0, count: n), hpR = [Double](repeating: 0, count: n)
        for i in 0..<n {
            lpL += (1 - hpAlpha) * (l[i] - lpL)
            lpR += (1 - hpAlpha) * (r[i] - lpR)
            hpL[i] = l[i] - lpL
            hpR[i] = r[i] - lpR
        }
        let block = Int(0.02 * rate)
        var prevDb = -120.0, jumps = 0, blocks = 0, pos2 = 0
        while pos2 + block <= n {
            var e = 0.0
            for i in pos2..<(pos2 + block) { e += hpL[i] * hpL[i] + hpR[i] * hpR[i] }
            let db = 10 * log10(max(1e-20, e / Double(block)))
            if blocks > 0 && db - prevDb > 3.5 { jumps += 1 }
            prevDb = db
            blocks += 1
            pos2 += block
        }
        let durSec = Double(n) / rate
        return (SpatialCorpusDSP.finite(rmsDb, -80), SpatialCorpusDSP.finite(crest), SpatialCorpusDSP.finite(rho, 1),
                SpatialCorpusDSP.finite(sideMid, 0), SpatialCorpusDSP.finite(centroid, 1000),
                SpatialCorpusDSP.finite(Double(jumps) / max(0.1, durSec)), SpatialCorpusDSP.finite(subRatio))
    }

    private static let strataOrder = [
        "试音曲精选", "现场/Live", "宽立体声/低相干", "钢琴/室内乐/古典",
        "管弦/影视游戏OST", "乐队摇滚/数摇/后摇", "电子/重低音/嘻哈", "人声流行/Anisong"
    ]

    private static func assignStratum(_ p: Probe, fileNameLower: String) -> String {
        if p.group == "Aki严选试音曲" { return "试音曲精选" }
        if fileNameLower.contains("[live") || fileNameLower.contains("live版") || fileNameLower.contains("现场")
            || fileNameLower.contains("live at") || fileNameLower.contains("live in") || fileNameLower.contains("ライブ")
            || p.group.lowercased().contains("live") { return "现场/Live" }
        if p.sideMidDb > -5.5 || p.rho < 0.30 { return "宽立体声/低相干" }
        let path = p.url.path
        let pianoHints = ["Bruno Bavota", "小瀬村晶", "久石譲", "久石让", "Piano", "piano", "ピアノ", "Concerto", "Nocturne",
                          "Lamento", "La Campanella", "Sonata", "Sonate", "Prelude", "Preludes", "前奏", "Clair de Lune", "Gymnop", "K. 488"]
        if pianoHints.contains(where: { path.contains($0) }) || (p.onsetRate < 3.5 && p.crestDb > 13 && p.centroidHz < 1800) {
            return "钢琴/室内乐/古典"
        }
        let rockHints = ["結束バンド", "toe", "LITE", "mouse on the keys", "Gecko&Tokage", "Gogopenguin", "LiSA", "fripSide",
                         "BUMP", "crossing field", "oath sign", "sister's noise", "only my railgun"]
        let hasRockHint = rockHints.contains(where: { path.contains($0) })
        if hasRockHint || (p.onsetRate > 5.2 && p.sideMidDb > -14 && p.centroidHz > 1100) {
            return "乐队摇滚/数摇/后摇"
        }
        let ostHints = ["KEY", "OST", "Soundtrack", "Christopher Larkin", "横山克", "牛尾宪辅", "深澤", "梶浦", "HOYO-MiX",
                        "ATRI", "Sonny Boy", "fsn", "物语", "Falcom", "魔法少女", "荒川", "少" ]
        let hasOstHint = ostHints.contains(where: { path.contains($0) })
        if hasOstHint || (p.centroidHz >= 800 && p.centroidHz < 2800 && p.onsetRate >= 1.2 && p.onsetRate < 6.5 && p.crestDb > 10.5) {
            return "管弦/影视游戏OST"
        }
        let elecHints = ["铁痕电台-MSR", "MSR", "TN163", "kinoue64", "36g", "Lambert", "真夜中", "サカナクション"]
        if elecHints.contains(where: { path.contains($0) }) || (p.subRatio > 0.22 && p.onsetRate >= 4.0) {
            return "电子/重低音/嘻哈"
        }
        return "人声流行/Anisong"
    }

    public static func prepare(request: SpatialCorpusPrepareRequest, manifestOut: URL) async throws -> SpatialCorpusManifest {
        let rate = 48_000.0
        let fm = FileManager.default
        try fm.createDirectory(at: URL(fileURLWithPath: request.cacheDir, isDirectory: true), withIntermediateDirectories: true)
        let exts: Set<String> = ["flac", "m4a", "mp3", "wav", "aac", "aiff", "aif", "caf"]

        var allURLs: [URL] = []
        var groupOf: [URL: String] = [:]
        for root in request.roots {
            guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in enumerator {
                if exts.contains(u.pathExtension.lowercased()) {
                    allURLs.append(u)
                    let rel = u.path.hasPrefix(root + "/") ? String(u.path.dropFirst(root.count + 1)) : u.lastPathComponent
                    let parts = rel.split(separator: "/")
                    groupOf[u] = parts.count > 1 ? String(parts[0]) : "_top"
                }
            }
        }
        allURLs.sort { $0.path < $1.path }
        guard !allURLs.isEmpty else { throw NSError(domain: "SpatialCorpusSampler", code: 10, userInfo: [NSLocalizedDescriptionKey: "no audio files found"]) }

        // Stratified random pre-scan allocation across top-level groups using sqrt(count) weights.
        var rng = SpatialCorpusRNG(seed: request.seed)
        var byGroup: [String: [URL]] = [:]
        for u in allURLs { byGroup[groupOf[u] ?? "_top", default: []].append(u) }
        for key in byGroup.keys { rng.shuffle(&byGroup[key]!) }
        let groups = byGroup.keys.sorted()
        var weightSum = 0.0
        var weights: [String: Double] = [:]
        for g in groups {
            let w = sqrt(Double(byGroup[g]!.count))
            weights[g] = w; weightSum += w
        }
        let targetScan = min(request.candidateScanCount, allURLs.count)
        var preSelected: [URL] = []
        var usedURLs = Set<URL>()
        for g in groups {
            let raw = (weights[g]! / weightSum) * Double(request.candidateScanCount)
            let quota = min(byGroup[g]!.count, max(min(2, byGroup[g]!.count), Int(raw.rounded(.down))))
            let take = min(quota, max(0, targetScan - preSelected.count))
            for u in byGroup[g]!.prefix(take) { preSelected.append(u); usedURLs.insert(u) }
        }
        if preSelected.count < targetScan {
            var shuffled = allURLs.filter { !usedURLs.contains($0) }
            rng.shuffle(&shuffled)
            preSelected += shuffled.prefix(targetScan - preSelected.count)
        }

        let n = preSelected.count
        let ptr = UnsafeMutablePointer<Probe?>.allocate(capacity: n)
        ptr.initialize(repeating: nil, count: n)
        let box = PointerBox(ptr)
        defer { box.ptr.deinitialize(count: n); box.ptr.deallocate() }
        let lanes = min(12, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        var scanRng = rng

        var batchBase = 0
        while batchBase < n {
            let count = min(lanes, n - batchBase)
            let seedBase = UInt64(batchBase) &* 7919 &+ request.seed
            DispatchQueue.concurrentPerform(iterations: count) { j in
                let idx = batchBase + j
                let url = preSelected[idx]
                do {
                    let af = try AVAudioFile(forReading: url)
                    let srcRate = af.processingFormat.sampleRate
                    let dur = Double(af.length) / srcRate
                    guard dur >= request.minDurationSeconds else { return }
                    var localRng = SpatialCorpusRNG(seed: seedBase &+ UInt64(idx) &* 104729)
                    let span = max(0.1, dur - 24.0)
                    let startSec = (0.1 + 0.65 * localRng.uniform01()) * span
                    let slice = try SpatialCorpusLibrarySampler.decodeStereoSlice(url: url, startSeconds: startSec, durationSeconds: 20.0, targetRate: rate)
                    guard slice.l.count > Int(10 * rate) else { return }
                    let m = SpatialCorpusLibrarySampler.acousticMetrics(l: slice.l, r: slice.r, rate: rate)
                    guard m.rmsDb > -48 else { return }
                    let group = groupOf[url] ?? "_top"
                    box.ptr[idx] = Probe(url: url, durationSeconds: dur, rmsDb: m.rmsDb, crestDb: m.crestDb, rho: m.rho,
                                         sideMidDb: m.sideMidDb, centroidHz: m.centroidHz, onsetRate: m.onsetRate,
                                         subRatio: m.subRatio, group: group)
                } catch {
                    box.ptr[idx] = nil
                }
            }
            batchBase += count
        }
        _ = scanRng

        let probes = (0..<n).compactMap { ptr[$0] }
        var probesByStratum: [String: [Probe]] = [:]
        for p in probes {
            let s = assignStratum(p, fileNameLower: p.url.lastPathComponent.lowercased())
            probesByStratum[s, default: []].append(p)
        }
        for s in strataOrder { var arr = probesByStratum[s] ?? []; rng.shuffle(&arr); probesByStratum[s] = arr }

        // Allocate quotas proportional to weights, respecting per-stratum availability and disjoint dev/heldout.
        let wMap: [String: Double] = [
            "试音曲精选": 0.06, "现场/Live": 0.08, "宽立体声/低相干": 0.14, "钢琴/室内乐/古典": 0.13,
            "管弦/影视游戏OST": 0.16, "乐队摇滚/数摇/后摇": 0.16, "电子/重低音/嘻哈": 0.13, "人声流行/Anisong": 0.14
        ]
        _ = strataOrder.reduce(0.0) { $0 + (wMap[$1] ?? 0.1) }
        func largestRemainder(total: Int, weights: [String: Double], caps: [String: Int]) -> [String: Int] {
            var out: [String: Int] = [:]
            for s in strataOrder { out[s] = 0 }
            var assigned = 0
            var remainders: [(String, Double)] = []
            for s in strataOrder {
                let wSum = weights.values.reduce(0.0, +)
            let exact = Double(total) * (weights[s] ?? 0) / max(1e-12, wSum)
                let base = min(caps[s] ?? 0, Int(exact.rounded(.down)))
                out[s] = base
                assigned += base
                remainders.append((s, exact - Double(base)))
            }
            remainders.sort { $0.1 > $1.1 }
            var idx = 0
            while assigned < total && !remainders.isEmpty {
                let s = remainders[idx % remainders.count].0
                if (out[s] ?? 0) < (caps[s] ?? 0) { out[s]! += 1; assigned += 1 }
                idx += 1
                if idx > total * 50 { break }
            }
            return out
        }

        let totalPoolCaps = strataOrder.reduce(into: [String: Int]()) { $0[$1] = probesByStratum[$1]?.count ?? 0 }
        let devCaps = totalPoolCaps.mapValues { $0 }
        var devQuota = largestRemainder(total: request.devCount, weights: wMap, caps: devCaps)
        var devChosen: [String: [Probe]] = [:]
        var chosenURLs = Set<URL>()
        var remainingUnused: [Probe] = []

        for s in strataOrder {
            let list = probesByStratum[s] ?? []
            let take = min(devQuota[s] ?? 0, list.count)
            devChosen[s] = Array(list.prefix(take))
            for p in list.prefix(take) { chosenURLs.insert(p.url) }
            remainingUnused += list.dropFirst(take)
        }
        // Top up dev if caps reduced quotas below devCount.
        let currentDevCount = devChosen.values.reduce(0) { $0 + $1.count }
        if currentDevCount < request.devCount {
            var shuf = remainingUnused
            rng.shuffle(&shuf)
            var need = request.devCount - currentDevCount
            var extra: [Probe] = []
            for p in shuf where need > 0 {
                extra.append(p); chosenURLs.insert(p.url); need -= 1
            }
            if !extra.isEmpty { devChosen["人声流行/Anisong", default: []].append(contentsOf: extra) }
        }
        remainingUnused = probes.filter { !chosenURLs.contains($0.url) }
        let holdCaps = strataOrder.reduce(into: [String: Int]()) { k, s in
            k[s] = remainingUnused.filter { assignStratum($0, fileNameLower: $0.url.lastPathComponent.lowercased()) == s }.count
        }
        let holdQuota = largestRemainder(total: request.heldoutCount, weights: wMap, caps: holdCaps)
        var holdChosen: [String: [Probe]] = [:]
        var holdUsed = Set<URL>()
        for s in strataOrder {
            let list = (probesByStratum[s] ?? []).filter { !chosenURLs.contains($0.url) && !holdUsed.contains($0.url) }
            let take = min(holdQuota[s] ?? 0, list.count)
            holdChosen[s] = Array(list.prefix(take))
            for p in list.prefix(take) { holdUsed.insert(p.url) }
        }
        var currentHold = holdChosen.values.reduce(0) { $0 + $1.count }
        if currentHold < request.heldoutCount {
            let unusedAll = probes.filter { !chosenURLs.contains($0.url) && !holdUsed.contains($0.url) }
            var shuf = unusedAll
            rng.shuffle(&shuf)
            var need = request.heldoutCount - currentHold
            for p in shuf where need > 0 {
                holdChosen["人声流行/Anisong", default: []].append(p)
                holdUsed.insert(p.url)
                need -= 1
            }
            currentHold = holdChosen.values.reduce(0) { $0 + $1.count }
        }
        _ = devQuota

        var orderedDev: [(Probe, String)] = []
        for s in strataOrder { for p in devChosen[s] ?? [] { orderedDev.append((p, s)) } }
        var orderedHold: [(Probe, String)] = []
        for s in strataOrder { for p in holdChosen[s] ?? [] { orderedHold.append((p, s)) } }

        let cacheSeconds = request.segmentSeconds
        let extraSec = 4.0
        let frames = Int((cacheSeconds * rate).rounded())
        let selectedCount = orderedDev.count + orderedHold.count
        let outEntriesPtr = UnsafeMutablePointer<SpatialCorpusAudioEntry?>.allocate(capacity: max(1, selectedCount))
        outEntriesPtr.initialize(repeating: nil, count: max(1, selectedCount))
        let outBox = PointerBoxAudio(outEntriesPtr)
        defer { outBox.ptr.deinitialize(count: max(1, selectedCount)); outBox.ptr.deallocate() }

        let combined = orderedDev.map { ($0.0, $0.1, true) } + orderedHold.map { ($0.0, $0.1, false) }
        let devN = orderedDev.count
        var posIdx = 0
        while posIdx < combined.count {
            let bCount = min(lanes, combined.count - posIdx)
            DispatchQueue.concurrentPerform(iterations: bCount) { j in
                let idx = posIdx + j
                let (p, stratum, isDev) = combined[idx]
                let id = isDev ? String(format: "DEV-%03d", idx) : String(format: "HOLD-%03d", idx - devN)
                do {
                    let span = max(0.1, p.durationSeconds - (cacheSeconds + extraSec) - 1.0)
                    let startSec = (0.1 + 0.68 * ((Double((idx * 2654435761) & 0xFFFF) / Double(0xFFFF)))) * span
                    let slice = try SpatialCorpusLibrarySampler.decodeStereoSlice(url: p.url, startSeconds: startSec, durationSeconds: cacheSeconds + extraSec, targetRate: rate)
                    guard slice.l.count >= frames + Int(extraSec * rate) else { return }
                    // Choose sub-window without very quiet half-second blocks.
                    let halfBlock = Int(0.5 * rate)
                    let halfCount = min(slice.l.count, Int((cacheSeconds + extraSec) * rate)) / halfBlock
                    var blockDb = [Double](repeating: -120, count: halfCount)
                    for b in 0..<halfCount {
                        var e = 0.0
                        for i in (b * halfBlock)..<((b + 1) * halfBlock) { e += slice.l[i] * slice.l[i] + slice.r[i] * slice.r[i] }
                        blockDb[b] = 10 * log10(max(1e-20, e / Double(2 * halfBlock)))
                    }
                    let winBlocks = Int((cacheSeconds / 0.5).rounded())
                    var bestH = 0, bestMin = -Double.infinity
                    for h in 0..<max(1, min(halfCount - winBlocks + 1, Int(extraSec / 0.5) + 1)) {
                        var mn = 0.0
                        for b in h..<(h + winBlocks) { mn = min(mn, blockDb[b]) }
                        // Also reward mean level lightly.
                        let mean = blockDb[h..<(h + winBlocks)].reduce(0, +) / Double(winBlocks)
                        let score = mn + 0.2 * mean
                        if score > bestMin { bestMin = score; bestH = h }
                    }
                    let startSample = bestH * halfBlock
                    let l = Array(slice.l[startSample..<(startSample + frames)])
                    let r = Array(slice.r[startSample..<(startSample + frames)])
                    let fUrl = URL(fileURLWithPath: request.cacheDir, isDirectory: true).appendingPathComponent("\(id).f32")
                    try SpatialCorpusDSP.writePlanarFloat32(l: l, r: r, to: fUrl)
                    let m = SpatialCorpusLibrarySampler.acousticMetrics(l: l, r: r, rate: rate)
                    outBox.ptr[idx] = SpatialCorpusAudioEntry(
                        id: id, path: p.url.path, stratum: stratum, collectionGroup: p.group,
                        rmsDb: m.rmsDb, crestDb: m.crestDb, stereoCorrelation: m.rho, sideMidDb: m.sideMidDb,
                        centroidProxyHz: m.centroidHz, onsetRatePerSec: m.onsetRate,
                        sourceDurationSeconds: p.durationSeconds, cachedFrames: frames
                    )
                } catch {
                    outBox.ptr[idx] = nil
                }
            }
            posIdx += bCount
        }

        let allBuilt = (0..<selectedCount).compactMap { outEntriesPtr[$0] }
        // Keep dev block contiguous first and heldout contiguous after, regardless of any skipped decode.
        let devBuilt = allBuilt.filter { $0.id.hasPrefix("DEV-") }.sorted { $0.id < $1.id }
        let holdBuilt = allBuilt.filter { $0.id.hasPrefix("HOLD-") }.sorted { $0.id < $1.id }
        let finalEntries = devBuilt + holdBuilt
        let devIDs = devBuilt.map { $0.id }
        let holdIDs = holdBuilt.map { $0.id }
        let manifest = SpatialCorpusManifest(seed: request.seed, segmentSeconds: request.segmentSeconds, devIDs: devIDs, heldoutIDs: holdIDs, entries: finalEntries)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: manifestOut, options: .atomic)
        print("CORPUS_PREPARED totalFiles=\(allURLs.count) scanned=\(n) validProbes=\(probes.count) dev=\(devBuilt.count) heldout=\(holdBuilt.count)")
        for s in strataOrder {
            let dc = devBuilt.filter { $0.stratum == s }.count
            let hc = holdBuilt.filter { $0.stratum == s }.count
            print("  STRATUM \(s): dev=\(dc) hold=\(hc)")
        }
        _ = devIDs; _ = holdIDs
        return manifest
    }

    private final class PointerBoxAudio: @unchecked Sendable {
        let ptr: UnsafeMutablePointer<SpatialCorpusAudioEntry?>
        init(_ ptr: UnsafeMutablePointer<SpatialCorpusAudioEntry?>) { self.ptr = ptr }
    }
}

// MARK: - Native offline self-checks (no user files needed)

public enum SpatialCorpusSelfTest {
    @MainActor
    public static func run() async throws -> [String] {
        var log: [String] = []
        func check(_ cond: Bool, _ msg: String) throws {
            if !cond { throw NSError(domain: "SpatialCorpusSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }
        }

        // 1. Safety policy: >0 dBTP is NOT a gate; sendFactor does not affect separation score; anti-phase still gates.
        var m0 = SpatialMetricVector()
        m0.nonfiniteSamples = 0
        m0.truePeakDbTP = 6.5
        m0.monoLossDb = 0.5
        m0.paClosureMaxAbs = 0
        m0.ambientSendCompleteness = 0.3
        m0.meanSiSdrDb = 12
        m0.meanSdrDb = 12
        let scA = SpatialScoreCard.make(from: m0, hasGroundTruthPA: true, staticChecks: [])
        try check(scA.safetyGatePassed, "truePeak > 0 dBTP must not fail safety gate")
        var m1 = m0
        m1.ambientSendCompleteness = 1.0
        let scB = SpatialScoreCard.make(from: m1, hasGroundTruthPA: true, staticChecks: [])
        try check(scA.separation == scB.separation, "separation subscore must not depend on sendFactor")
        var m2 = m0
        m2.monoLossDb = -25.0
        let scC = SpatialScoreCard.make(from: m2, hasGroundTruthPA: true, staticChecks: [])
        try check(!scC.safetyGatePassed, "anti-phase mono fold loss must still fail safety gate")
        log.append("PASS score safety policy (no true-peak gate, no sendFactor, anti-phase gate intact)")

        // 2. blend × send product invariance for non-guided P/A routing.
        let rate = 48_000.0
        let n = Int(6 * rate)
        var rng = SpatialCorpusRNG(seed: 12345)
        var inL = [Double](repeating: 0, count: n), inR = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            let base = 0.12 * sin(2 * Double.pi * (220 + 20 * sin(2 * Double.pi * 0.7 * t)) * t) + 0.04 * rng.gaussian()
            inL[i] = base + 0.03 * sin(2 * Double.pi * 410 * t)
            inR[i] = base + 0.03 * sin(2 * Double.pi * 470 * t)
        }
        let stereoBuf = SpatialCorpusDSP.makeStereoBuffer(inL, inR, rate: rate, frames: n)!
        for mv in [SpatialModelVersion.legacy, SpatialModelVersion.paramWiener] {
            var sa = SpatialSettings()
            sa.enabled = true; sa.layout = .adaptive
            sa.modelVersion = mv; sa.primaryAmbientAlgorithm = .covarianceModel
            sa.adaptiveAmbientBlend = 0.5; sa.next.midSend = 0.6; sa.next.sideSend = 0.8
            sa.next.ambient = .points; sa.roomEnabledAcrossLayouts = false; sa.erEnabled = false
            sa.next.understand = false; sa.trackingEnabled = false
            sa.normalize()
            var sb = sa
            sb.adaptiveAmbientBlend = 1.0; sb.next.midSend = 0.3; sb.next.sideSend = 0.4
            sb.normalize()
            let ca = SpatialPreprocessor.process(stereo: stereoBuf, config: SpatialPrepConfig(settings: sa))!
            let cb = SpatialPreprocessor.process(stereo: stereoBuf, config: SpatialPrepConfig(settings: sb))!
            var maxDiff = 0.0
            for i in 0..<n {
                maxDiff = max(maxDiff, abs(Double(ca.buffers[0].floatChannelData![0][i]) - Double(cb.buffers[0].floatChannelData![0][i])))
                maxDiff = max(maxDiff, abs(Double(ca.buffers[1].floatChannelData![0][i]) - Double(cb.buffers[1].floatChannelData![0][i])))
            }
            for b in 0..<min(ca.routed.count, cb.routed.count) {
                for i in stride(from: 0, to: n, by: 3) {
                    maxDiff = max(maxDiff, abs(Double(ca.routed[b].floatChannelData![0][i]) - Double(cb.routed[b].floatChannelData![0][i])))
                }
            }
            try check(maxDiff < 1e-5, "blend*send product invariance failed for \(mv): maxDiff=\(maxDiff)")
        }
        log.append("PASS blend×midSend / blend×sideSend product invariance (redundant triple confirmed)")

        // 3. Reference bank convolution equivalence vs direct SpatialRenderer graph.
        let engine = SpatialCorpusRenderEngine(rate: rate)
        let bank = try engine.prepareReferenceBank()
        try check(bank.hrirCheckSnrDb > 35 && bank.bedCheckSnrDb > 35, "reference kernel bank SNR too low: hrir=\(bank.hrirCheckSnrDb) bed=\(bank.bedCheckSnrDb)")
        log.append(String(format: "PASS reference kernel bank equivalence (HRIR %.1f dB, bed MIMO %.1f dB)", bank.hrirCheckSnrDb, bank.bedCheckSnrDb))

        // 4. Scene spec determinism independent of shard partition.
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jacket-corpus-selftest-\(UUID().uuidString)", isDirectory: true)
        try fmCreateDir(tmpDir)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cacheFrames = Int(26 * rate)
        var entries: [SpatialCorpusAudioEntry] = []
        for e in 0..<4 {
            var rngE = SpatialCorpusRNG(seed: UInt64(900 + e * 77))
            var l = [Double](repeating: 0, count: cacheFrames), r = [Double](repeating: 0, count: cacheFrames)
            let f1 = 196.0 + Double(e) * 55, f2 = 330.0 + Double(e) * 40
            for i in 0..<cacheFrames {
                let t = Double(i) / rate
                let beat = exp(-t.truncatingRemainder(dividingBy: 0.5) * 12)
                let harm = (sin(2 * Double.pi * f1 * t) * 0.12 + 0.06 * sin(2 * Double.pi * f2 * t)) * (0.6 + 0.4 * sin(2 * Double.pi * 1.3 * t))
                let perc = beat * (0.15 * sin(2 * Double.pi * 65 * t) + 0.08 * rngE.gaussian())
                let side = 0.05 * rngE.gaussian()
                l[i] = harm + perc + side
                r[i] = harm + perc - side
            }
            let id = String(format: "SYN-%02d", e)
            let fUrl = tmpDir.appendingPathComponent("\(id).f32")
            try SpatialCorpusDSP.writePlanarFloat32(l: l, r: r, to: fUrl)
            entries.append(SpatialCorpusAudioEntry(id: id, path: fUrl.path, stratum: "selftest", collectionGroup: "selftest",
                                                   rmsDb: -20, crestDb: 12, stereoCorrelation: 0.8, sideMidDb: -8,
                                                   centroidProxyHz: 1000, onsetRatePerSec: 2, sourceDurationSeconds: 26, cachedFrames: cacheFrames))
        }

        func baseS(_ model: String) -> SpatialSettings {
            var s = SpatialSettings()
            s.enabled = true; s.layout = .adaptive
            s.modelVersion = model; s.primaryAmbientAlgorithm = .covarianceModel
            s.sideAzimuthDeg = 30; s.adaptiveAmbientBlend = 1.0
            s.next.ambient = .points; s.next.ambientAngle = 110
            s.next.midSend = 0.6; s.next.sideSend = 0.85
            s.next.backend = .hrtfHQ
            s.roomEnabledAcrossLayouts = false; s.erEnabled = false; s.next.adaptiveRoom = false
            s.trackingEnabled = false; s.manualYawEnabled = false
            s.outputLimiter = false
            s.normalize()
            return s
        }
        var sAPES = baseS(SpatialModelVersion.priorAPES)
        sAPES.normalize()
        var sLCR = baseS(SpatialModelVersion.legacy)
        sLCR.next.refine = true; sLCR.next.refinement = .nmf
        sLCR.next.independentCenter = true; sLCR.next.centerAllocation = 0.5
        sLCR.normalize()
        try check(sLCR.usesIndependentCenter, "LCR self-test config must activate independent center after normalize")

        let cands = [
            SpatialStageCandidate(id: "c-v1", label: "v1", stage: "selftest", settings: baseS(SpatialModelVersion.legacy)),
            SpatialStageCandidate(id: "c-apes", label: "APES", stage: "selftest", settings: sAPES),
            SpatialStageCandidate(id: "c-lcr", label: "LCR50", stage: "selftest", settings: sLCR),
        ]
        let suite = SpatialCorpusSuiteSpec(name: "selftest", seed: 4242, sceneCount: 4, minBodySeconds: 6, maxBodySeconds: 7, allowedEntryIndices: [0, 1, 2, 3])
        let jobFull = SpatialCorpusJob(entries: entries, cacheDir: tmpDir.path, suite: suite, candidates: cands, shardIndex: 0, shardCount: 1)
        let full = try await SpatialCorpusBenchmark.runShard(job: jobFull)
        try check(full.count == suite.sceneCount * cands.count, "full run record count mismatch")

        var s0 = jobFull; s0.shardIndex = 0; s0.shardCount = 2
        var s1 = jobFull; s1.shardIndex = 1; s1.shardCount = 2
        let partA = try await SpatialCorpusBenchmark.runShard(job: s0)
        let partB = try await SpatialCorpusBenchmark.runShard(job: s1)
        let merged = (partA + partB).sorted { ($0.sceneIndex, $0.candidateID) < ($1.sceneIndex, $1.candidateID) }
        let sortedFull = full.sorted { ($0.sceneIndex, $0.candidateID) < ($1.sceneIndex, $1.candidateID) }
        try check(merged.count == sortedFull.count, "shard merge count mismatch")
        for (a, b) in zip(merged, sortedFull) {
            try check(a.sceneID == b.sceneID && a.candidateID == b.candidateID, "shard determinism scene/candidate mismatch")
            try check(abs(a.binauralSiSdrDb - b.binauralSiSdrDb) < 1e-5, "shard determinism binauralSiSdr mismatch")
        }
        for r in full {
            try check(r.nonfiniteSamples == 0, "nonfinite output in \(r.candidateID)")
            try check(r.binauralSiSdrDb.isFinite && r.specShapeErrDb.isFinite && r.iaccDelta.isFinite, "non-finite metric in \(r.candidateID)")
        }
        log.append("PASS corpus full-chain render, LCR NMF 3-bus pipeline, shard-count determinism")

        // 5. Catalog structural assertions: intended flags active, no .error linter conflicts.
        let catalogKeys = SpatialStageCatalog.stageKeys()
        var totalCatalogCands = 0
        for key in catalogKeys {
            let cands = SpatialStageCatalog.stageCandidates(for: key, presetDir: nil)
            for c in cands {
                totalCatalogCands += 1
                let errs = SpatialPresetLinter.check(c.settings, peakProtection: c.peakProtection, ceilingDb: c.ceilingDb).filter { $0.severity == .error }
                try check(errs.isEmpty, "catalog candidate \(c.id) has linter error: \(errs.map { $0.title })")
                if c.id.hasPrefix("front.lcr") {
                    try check(c.settings.usesIndependentCenter && c.settings.next.nmfEnabled, "\(c.id) LCR must be active with NMF")
                }
                if c.id.hasPrefix("front.five") {
                    try check(c.settings.usesFiveDirections, "\(c.id) fiveDirections must be active")
                }
                if key.hasPrefix("ambientRoute") && c.id.hasPrefix("route.") {
                    let rawPart = c.id.dropFirst("route.".count)
                    if !rawPart.contains("multiband.") {
                        let raw = String(rawPart)
                        if let route = AmbientRoute(rawValue: raw) {
                            try check(c.settings.effectiveAmbient == route, "\(c.id) effectiveAmbient \(c.settings.effectiveAmbient) != \(route)")
                        }
                    } else {
                        try check(c.settings.effectiveAmbient == .multiband, "\(c.id) multiband route expected")
                    }
                }
                if c.id == "room.rays" { try check(c.settings.usesRays, "room.rays must activate usesRays") }
                if c.id.hasPrefix("room.calibrated") || c.id.hasPrefix("cal.") {
                    try check(c.settings.effectiveRoomEngine == .calibrated && c.settings.usesCalibratedRoom, "\(c.id) calibrated room must be active")
                    let cfg = SpatialPrepConfig(settings: c.settings)
                    if c.id == "cal.add.fdn" || c.id == "cal.full" {
                        try check(cfg.fdnEnabled, "\(c.id) config.fdnEnabled must be true")
                    }
                    if c.id == "cal.full.noFDN" || c.id == "room.calibrated" {
                        try check(!cfg.fdnEnabled, "\(c.id) config.fdnEnabled must be false")
                    }
                }
                if key.hasPrefix("refine:") {
                    let idSuffix = c.id.split(separator: ".").last.map(String.init) ?? ""
                    let expected: RefinementMode
                    if idSuffix == "off" { expected = .off }
                    else if idSuffix.hasPrefix("nmfCont") || idSuffix == "nmf" { expected = .nmf }
                    else if idSuffix.hasPrefix("combined") { expected = .combined }
                    else { expected = .wpe }
                    try check(c.settings.next.refinement == expected, "\(c.id) refinement \(c.settings.next.refinement) != \(expected)")
                }
            }
        }
        log.append("PASS catalog flag & linter checks (\(totalCatalogCands) catalog candidates verified active)")

        // 6. Mechanism-wide smoke render on one real-like synthetic scene across all graph topologies.
        var smokeCands: [SpatialStageCandidate] = []
        // Resolve quad/diffuse ids robustly from route stage regardless of Chinese raw strings:
        smokeCands = []
        let pickDefs: [(String, (SpatialStageCandidate) -> Bool)] = [
            ("layout", { $0.id == "layout.msThree" }), ("layout", { $0.id == "layout.ambienceBed" }),
            ("layout", { $0.id == "layout.crossfeed" }), ("layout", { $0.id == "layout.speakerNatural" }),
            ("ambientRoute:v1", { $0.settings.next.ambient == .quad }), ("ambientRoute:v1", { $0.settings.next.ambient == .diffuse }),
            ("frontStructure:v1", { $0.id == "front.five" }), ("frontStructure:apes", { $0.id == "front.lcr50" }),
            ("roomEngine", { $0.id == "room.jacket" }), ("roomEngine", { $0.id == "room.apple" }),
            ("roomEngine", { $0.id == "room.rays" }), ("roomEngine", { $0.id == "room.calibrated.full" }),
            ("refine:v1", { $0.settings.next.refinement == .combined }), ("refine:p2", { $0.settings.next.refinement == .wpe })
        ]
        for (key, pred) in pickDefs {
            guard let found = SpatialStageCatalog.stageCandidates(for: key, presetDir: nil).first(where: pred) else {
                throw NSError(domain: "SpatialCorpusSelfTest", code: 3, userInfo: [NSLocalizedDescriptionKey: "missing smoke predicate \(key)"])
            }
            smokeCands.append(found)
        }
        let smokeSuite = SpatialCorpusSuiteSpec(name: "smoke", seed: 777, sceneCount: 1, minBodySeconds: 5, maxBodySeconds: 5, allowedEntryIndices: [0, 1, 2, 3])
        let smokeJob = SpatialCorpusJob(entries: entries, cacheDir: tmpDir.path, suite: smokeSuite, candidates: smokeCands)
        let smokeOut = try await SpatialCorpusBenchmark.runShard(job: smokeJob)
        try check(smokeOut.count == smokeCands.count, "smoke render count mismatch")
        for r in smokeOut {
            try check(r.nonfiniteSamples == 0 && r.binauralSiSdrDb.isFinite && r.specShapeErrDb.isFinite, "smoke nonfinite/nonfinite metrics \(r.candidateID)")
            print("SMOKE_OK \(r.candidateID) domain=\(r.outputDomain) biSiSdr=\(String(format: "%.2f", r.binauralSiSdrDb)) specErr=\(String(format: "%.2f", r.specShapeErrDb)) prep=\(String(format: "%.2f", r.prepSeconds))s")
        }
        log.append("PASS all-topology end-to-end smoke render (\(smokeCands.count) mechanisms incl quad/five/LCR/calibrated-FDN/WPE)")
        return log
    }

    private static func fmCreateDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
