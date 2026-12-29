import AVFAudio
import Foundation

public struct SpatialGroundTruthScene: Sendable {
    public let name: String
    public let pTrueL: [Double]
    public let pTrueR: [Double]
    public let aTrueL: [Double]
    public let aTrueR: [Double]
    public let xL: [Double]
    public let xR: [Double]
    public let parDb: Double
    public let dryAzimuths: [Double]

    public init(name: String, pTrueL: [Double], pTrueR: [Double], aTrueL: [Double], aTrueR: [Double], parDb: Double, dryAzimuths: [Double]) {
        self.name = name
        self.pTrueL = pTrueL
        self.pTrueR = pTrueR
        self.aTrueL = aTrueL
        self.aTrueR = aTrueR
        self.parDb = parDb
        self.dryAzimuths = dryAzimuths
        self.xL = zip(pTrueL, aTrueL).map { $0 + $1 }
        self.xR = zip(pTrueR, aTrueR).map { $0 + $1 }
    }
}

public struct SpatialPAExtraction: Sendable {
    public var pL: [Double]
    public var pR: [Double]
    public var aL: [Double]
    public var aR: [Double]
    public var closureMaxAbs: Double
    public var processingSeconds: Double
    public var isActivePA: Bool

    public init(pL: [Double], pR: [Double], aL: [Double], aR: [Double], closureMaxAbs: Double, processingSeconds: Double, isActivePA: Bool) {
        self.pL = pL
        self.pR = pR
        self.aL = aL
        self.aR = aR
        self.closureMaxAbs = closureMaxAbs
        self.processingSeconds = processingSeconds
        self.isActivePA = isActivePA
    }
}

public struct SpatialPAMetrics: Codable, Sendable {
    public var isApplicable: Bool
    public var primarySdrDb: Double
    public var ambientSdrDb: Double
    public var meanSdrDb: Double
    public var primarySiSdrDb: Double
    public var ambientSiSdrDb: Double
    public var meanSiSdrDb: Double
    public var ambientIntoPrimaryDb: Double
    public var primaryIntoAmbientDb: Double
    public var dsrDb: Double
    public var ambientToFrontLeakDb: Double
    public var dryToAmbientLeakDb: Double
    public var paClosureMaxAbs: Double
    public var processingRatio: Double

    public init(isApplicable: Bool = false, primarySdrDb: Double = 0, ambientSdrDb: Double = 0, meanSdrDb: Double = 0, ambientIntoPrimaryDb: Double = 0, primaryIntoAmbientDb: Double = 0, dsrDb: Double = 0, ambientToFrontLeakDb: Double = 0, dryToAmbientLeakDb: Double = 0, paClosureMaxAbs: Double = 0, processingRatio: Double = 0, primarySiSdrDb: Double = 0, ambientSiSdrDb: Double = 0, meanSiSdrDb: Double = 0) {
        self.isApplicable = isApplicable
        self.primarySdrDb = primarySdrDb
        self.ambientSdrDb = ambientSdrDb
        self.meanSdrDb = meanSdrDb
        self.ambientIntoPrimaryDb = ambientIntoPrimaryDb
        self.primaryIntoAmbientDb = primaryIntoAmbientDb
        self.dsrDb = dsrDb
        self.ambientToFrontLeakDb = ambientToFrontLeakDb
        self.dryToAmbientLeakDb = dryToAmbientLeakDb
        self.paClosureMaxAbs = paClosureMaxAbs
        self.processingRatio = processingRatio
        self.primarySiSdrDb = primarySiSdrDb
        self.ambientSiSdrDb = ambientSiSdrDb
        self.meanSiSdrDb = meanSiSdrDb
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ fallback: Double = 0) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? fallback }
        self.init(
            isApplicable: (try? c.decodeIfPresent(Bool.self, forKey: .isApplicable)) ?? false,
            primarySdrDb: d(.primarySdrDb), ambientSdrDb: d(.ambientSdrDb), meanSdrDb: d(.meanSdrDb),
            ambientIntoPrimaryDb: d(.ambientIntoPrimaryDb), primaryIntoAmbientDb: d(.primaryIntoAmbientDb),
            dsrDb: d(.dsrDb), ambientToFrontLeakDb: d(.ambientToFrontLeakDb), dryToAmbientLeakDb: d(.dryToAmbientLeakDb),
            paClosureMaxAbs: d(.paClosureMaxAbs), processingRatio: d(.processingRatio),
            primarySiSdrDb: d(.primarySiSdrDb), ambientSiSdrDb: d(.ambientSiSdrDb), meanSiSdrDb: d(.meanSiSdrDb)
        )
    }
}

public struct SpatialStage1Estimate: Sendable {
    public var metrics: SpatialMetricVector
    public var scores: SpatialScoreCard
    public var staticChecks: [SpatialStaticCheck]
    public var hasGroundTruthPA: Bool
    public var stage1Objective: Double

    public init(metrics: SpatialMetricVector, scores: SpatialScoreCard, staticChecks: [SpatialStaticCheck], hasGroundTruthPA: Bool, stage1Objective: Double) {
        self.metrics = metrics
        self.scores = scores
        self.staticChecks = staticChecks
        self.hasGroundTruthPA = hasGroundTruthPA
        self.stage1Objective = stage1Objective
    }
}

private struct SpatialBenchRNG {
    var state: UInt64
    var spare: Double?

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        self.spare = nil
    }

    mutating func nextU64() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func uniform01() -> Double {
        Double((nextU64() >> 11) & ((1 << 53) - 1)) * (1.0 / 9_007_199_254_740_992.0)
    }

    mutating func bipolar() -> Double {
        uniform01() * 2 - 1
    }

    mutating func gaussian() -> Double {
        if let s = spare {
            spare = nil
            return s
        }
        let u1 = max(1e-12, uniform01())
        let u2 = uniform01()
        let r = (-2.0 * log(u1)).squareRoot()
        let theta = 2.0 * Double.pi * u2
        spare = r * sin(theta)
        return r * cos(theta)
    }
}

private final class SpatialPACacheBox: @unchecked Sendable {
    let lock = NSLock()
    var metrics: [String: SpatialPAMetrics] = [:]
    var scenes: [String: [SpatialGroundTruthScene]] = [:]
    var purity: [String: (ambientOnly: SpatialGroundTruthScene, dryOnly: SpatialGroundTruthScene)] = [:]
}

public enum SpatialBenchmark {
    /// Non-zero `devSeedOffset` selects held-out scenes; the optimizer passes this constant.
    public static let heldOutSeedOffset: UInt64 = 0x7001_2026
    public static let defaultDevSeedBase: UInt64 = 0x5EED_2026_1229

    private static let cache = SpatialPACacheBox()

    // MARK: - Seeded ground-truth synthesis

    private static func delayFractional(_ x: [Double], seconds: Double, rate: Double) -> [Double] {
        let d = max(0, seconds * rate)
        let base = Int(d.rounded(.down))
        let frac = d - Double(base)
        var out = [Double](repeating: 0, count: x.count)
        for i in 0..<x.count {
            let i0 = i - base
            let v0 = i0 >= 0 ? x[i0] : 0
            let v1 = i0 - 1 >= 0 ? x[i0 - 1] : 0
            out[i] = v0 * (1 - frac) + v1 * frac
        }
        return out
    }

    private static func panGains(_ azDeg: Double) -> (Double, Double) {
        let p = max(-1.0, min(1.0, azDeg / 90.0))
        let angle = (p + 1.0) * Double.pi / 4.0
        return (cos(angle), sin(angle))
    }

    private static func panMono(_ mono: [Double], azDeg: Double, rate: Double) -> (l: [Double], r: [Double]) {
        let (gL, gR) = panGains(azDeg)
        let itdSec = max(-0.00065, min(0.00065, (azDeg / 30.0) * 0.0004))
        let lDelay = max(0, -itdSec), rDelay = max(0, itdSec)
        let l = delayFractional(mono, seconds: lDelay, rate: rate)
        let r = delayFractional(mono, seconds: rDelay, rate: rate)
        return (l.map { $0 * gL }, r.map { $0 * gR })
    }

    /// Pink-ish stereo room ambience with partial coherence (~0.3 IACC-like diffuse field).
    /// PAR in this file is Primary-to-Ambient power ratio in dB (positive = dry louder).
    private static func makeAmbientPair(count: Int, rate: Double, seed: UInt64) -> (l: [Double], r: [Double]) {
        var rng = SpatialBenchRNG(seed: seed &+ 0x1111_2222_3333_4444)
        let ildBase = Double(Int((seed >> 8) % 7)) - 3.0
        var l = [Double](repeating: 0, count: count)
        var r = [Double](repeating: 0, count: count)
        var lpL1 = 0.0, lpR1 = 0.0, lpL2 = 0.0, lpR2 = 0.0
        let coherence = 0.30
        for i in 0..<count {
            let t = Double(i) / rate
            let drift = 1.2 * sin(2 * Double.pi * 0.23 * t + Double(seed % 5))
            let ratio = pow(10, (ildBase + drift) / 10)
            let gL = sqrt(1 / (1 + ratio)), gR = sqrt(ratio / (1 + ratio))
            let n1 = rng.gaussian(), n2 = rng.gaussian(), n3 = rng.gaussian()
            lpL1 = 0.86 * lpL1 + 0.14 * n1; lpL2 = 0.94 * lpL2 + 0.06 * n1
            lpR1 = 0.86 * lpR1 + 0.14 * n2; lpR2 = 0.94 * lpR2 + 0.06 * n3
            let pinkL = 1.8 * (0.45 * lpL1 + 0.55 * lpL2), pinkR = 1.8 * (0.45 * lpR1 + 0.55 * lpR2)
            let shared = 0.55 * n3
            l[i] = gL * (coherence * pinkL + sqrt(max(0, 1 - coherence * coherence)) * n1) * 0.55 + coherence * shared * gL * 0.2
            r[i] = gR * (coherence * pinkR + sqrt(max(0, 1 - coherence * coherence)) * n2) * 0.55 + coherence * shared * gR * 0.2
        }
        return (l, r)
    }

    private static func finishScene(name: String, pL0: [Double], pR0: [Double], aL0: [Double], aR0: [Double], parDb: Double, azimuths: [Double]) -> SpatialGroundTruthScene {
        let n = pL0.count
        var ep = 0.0, ea = 0.0, peak = 0.0
        for i in 0..<n {
            ep += pL0[i] * pL0[i] + pR0[i] * pR0[i]
            ea += aL0[i] * aL0[i] + aR0[i] * aR0[i]
        }
        let targetRatio = pow(10.0, parDb / 10.0)
        let aScale = (ep > 1e-30 && ea > 1e-30) ? sqrt((ep / targetRatio) / ea) : 1.0
        var aL = [Double](repeating: 0, count: n), aR = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let al = aL0[i] * aScale, ar = aR0[i] * aScale
            aL[i] = al; aR[i] = ar
            peak = max(peak, max(abs(pL0[i] + al), abs(pR0[i] + ar)))
        }
        let g = peak > 1e-12 ? 0.7 / peak : 1.0
        let pL = pL0.map { $0 * g }, pR = pR0.map { $0 * g }
        let aLs = aL.map { $0 * g }, aRs = aR.map { $0 * g }
        return SpatialGroundTruthScene(name: name, pTrueL: pL, pTrueR: pR, aTrueL: aLs, aTrueR: aRs, parDb: parDb, dryAzimuths: azimuths)
    }

    public static func groundTruthScenes(sampleRate: Double = 48_000, devSeedOffset: UInt64 = 0, seconds: Double = 3.0) -> [SpatialGroundTruthScene] {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        let dur = max(0.5, seconds)
        let key = "\(Int(rate.rounded()))|\(devSeedOffset)|\(dur)"
        cache.lock.lock()
        if let hit = cache.scenes[key] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()

        let isHeldOut = devSeedOffset != 0
        let n = Int((rate * dur).rounded())
        let baseSeed = defaultDevSeedBase
        func sceneSeed(_ k: UInt64) -> UInt64 {
            isHeldOut ? (baseSeed ^ devSeedOffset ^ (0x7001_0000 &+ k &* 7919)) : (baseSeed &+ k &* 7919 &+ 0x9E37)
        }

        var scenes: [SpatialGroundTruthScene] = []

        do {
            let (aL, aR) = makeAmbientPair(count: n, rate: rate, seed: sceneSeed(1))
            var rng = SpatialBenchRNG(seed: sceneSeed(11))
            var pL = [Double](repeating: 0, count: n), pR = [Double](repeating: 0, count: n)
            let az: Double = isHeldOut ? 5.0 : 0.0
            let (gL, gR) = panGains(az)
            let pitchNotes = [132.0, 156.0, 174.0, 196.0, 220.0, 148.0, 164.0, 196.0]
            var phase = 0.0, f0Smooth = 148.0
            for i in 0..<n {
                let t = Double(i) / rate
                let noteIdx = min(pitchNotes.count - 1, Int(t / max(0.05, dur / 6.5)))
                let targetF0 = pitchNotes[noteIdx] + 5.0 * sin(2 * Double.pi * 5.2 * t)
                f0Smooth += 0.0015 * (targetF0 - f0Smooth)
                phase += 2 * Double.pi * f0Smooth / rate
                var v = 0.0
                for h in 1...16 {
                    let hf = Double(h) * f0Smooth
                    let f1 = exp(-pow((hf - 520) / 180, 2))
                    let f2 = 0.7 * exp(-pow((hf - 1480) / 250, 2))
                    let f3 = 0.4 * exp(-pow((hf - 2500) / 350, 2))
                    v += (f1 + f2 + f3 + 0.15) * pow(Double(h), -0.75) * sin(Double(h) * phase + Double(h) * 0.17)
                }
                let syll = pow(0.5 + 0.5 * sin(2 * Double.pi * 2.8 * t + 0.5 * sin(2 * Double.pi * 0.33 * t)), 1.8)
                let s = (v * 0.32 + rng.gaussian() * 0.004) * syll
                pL[i] = s * gL
                pR[i] = s * gR
            }
            let par: Double = isHeldOut ? 7.0 : 5.0
            scenes.append(finishScene(name: "居中元音共振峰 + 扩散厅堂", pL0: pL, pR0: pR, aL0: aL, aR0: aR, parDb: par, azimuths: [az]))
        }

        do {
            let (aL, aR) = makeAmbientPair(count: n, rate: rate, seed: sceneSeed(2))
            var pMono = [Double](repeating: 0, count: n)
            let notes = [293.66, 329.63, 392.0, 440.0, 392.0, 329.63, 349.23, 293.66]
            let seg = max(0.05, dur / 8.0)
            var ph = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                let idx = min(notes.count - 1, Int(t / seg))
                let local = t - Double(idx) * seg
                let f0 = notes[idx] * (1 + 0.003 * sin(2 * Double.pi * 4.8 * t))
                ph += 2 * Double.pi * f0 / rate
                let env = (1 - exp(-local * 90)) * exp(-local * 2.4)
                let s = (sin(ph) * 0.7 + sin(2 * ph) * 0.22 + sin(3 * ph) * 0.12 + sin(5 * ph) * 0.05) * env
                pMono[i] = s * 0.5
            }
            let az: Double = isHeldOut ? 21.0 : 28.0
            let (pl, pr) = panMono(pMono, azDeg: az, rate: rate)
            let par: Double = isHeldOut ? 1.5 : 4.0
            scenes.append(finishScene(name: "偏置弦乐主奏 + 扩散环境", pL0: pl, pR0: pr, aL0: aL, aR0: aR, parDb: par, azimuths: [az]))
        }

        do {
            let (aL, aR) = makeAmbientPair(count: n, rate: rate, seed: sceneSeed(3))
            var mono1 = [Double](repeating: 0, count: n), mono2 = [Double](repeating: 0, count: n)
            let pluckNotes = [220.0, 261.63, 329.63, 392.0, 329.63, 293.66, 440.0, 392.0]
            let bellNotes = [587.33, 659.25, 523.25, 587.33]
            let bellRatios = [1.0, 2.0, 2.76, 5.40, 8.93]
            let bellWeights = [1.0, 0.5, 0.36, 0.18, 0.1]
            let bellDecay = [3.2, 4.0, 5.2, 7.5, 10.0]
            for i in 0..<n {
                let t = Double(i) / rate
                let pSeg = 0.375
                let pi = Int(t / pSeg)
                let lp = t - Double(pi) * pSeg
                let pf = pluckNotes[pi % pluckNotes.count]
                let pEnv = exp(-lp * 7.0) * (1 - exp(-lp * 600))
                var pluck = 0.0
                for h in 1...7 { pluck += sin(2 * Double.pi * Double(h) * pf * lp) / Double(h) }
                mono1[i] = pluck * pEnv * 0.34

                let bSeg = 0.75
                let bi = Int(t / bSeg)
                let lb = t - Double(bi) * bSeg - 0.12
                if lb >= 0 {
                    let bf = bellNotes[bi % bellNotes.count]
                    var bell = 0.0
                    for m in 0..<bellRatios.count {
                        bell += bellWeights[m] * exp(-lb * bellDecay[m]) * sin(2 * Double.pi * bf * bellRatios[m] * lb)
                    }
                    mono2[i] = bell * (1 - exp(-lb * 1200)) * 0.2
                }
            }
            let az1: Double = isHeldOut ? -35.0 : -42.0
            let az2: Double = isHeldOut ? 47.0 : 38.0
            let (p1l, p1r) = panMono(mono1, azDeg: az1, rate: rate)
            let (p2l, p2r) = panMono(mono2, azDeg: az2, rate: rate)
            let pl = (0..<n).map { p1l[$0] + p2l[$0] }
            let pr = (0..<n).map { p1r[$0] + p2r[$0] }
            let par: Double = isHeldOut ? 7.0 : 5.0
            scenes.append(finishScene(name: "双乐器硬偏置 + 环境", pL0: pl, pR0: pr, aL0: aL, aR0: aR, parDb: par, azimuths: [az1, az2]))
        }

        do {
            let (aL0, aR0) = makeAmbientPair(count: n, rate: rate, seed: sceneSeed(4))
            var rng = SpatialBenchRNG(seed: sceneSeed(44))
            var pl = [Double](repeating: 0, count: n), pr = [Double](repeating: 0, count: n)
            var al = [Double](repeating: 0, count: n), ar = [Double](repeating: 0, count: n)
            let beat = 60.0 / 116.0
            let bassNotes = [55.0, 55.0, 65.41, 73.42, 82.41, 65.41, 55.0, 49.0]
            let snareAzL: Double = isHeldOut ? -12.0 : -18.0
            let snareAzR: Double = isHeldOut ? 24.0 : 18.0
            let (snGL, _) = panGains(snareAzL)
            let (_, snGR) = panGains(snareAzR)
            var kickPhase = 0.0
            var prevNoise = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                let bt = t.truncatingRemainder(dividingBy: beat)
                let halfBar = t.truncatingRemainder(dividingBy: 2 * beat)
                let kf = 48 + 105 * exp(-bt * 34)
                kickPhase += 2 * Double.pi * kf / rate
                let kick = sin(kickPhase) * exp(-bt * 11) * (1 - exp(-bt * 800)) * 0.75

                let isSnareBeat = halfBar >= beat
                let st = isSnareBeat ? halfBar - beat : 99.0
                let nz = rng.gaussian()
                let hp = nz - prevNoise
                prevNoise = nz
                let snare = st < beat ? (hp * 0.45 + 0.35 * sin(2 * Double.pi * 190 * st)) * exp(-st * 26) * (1 - exp(-st * 1000)) : 0

                let eighth = beat * 0.5
                let bi = Int(t / eighth)
                let lb = t - Double(bi) * eighth
                let bf = bassNotes[bi % bassNotes.count]
                let bEnv = (1 - exp(-lb * 120)) * exp(-lb * 5.0)
                let bass = (sin(2 * Double.pi * bf * lb) + 0.35 * sin(4 * Double.pi * bf * lb)) * bEnv * 0.45

                let dryCenter = kick + bass
                pl[i] = dryCenter + snare * snGL
                pr[i] = dryCenter + snare * snGR

                let wash = exp(-bt * 3.4)
                al[i] = aL0[i] * (0.42 + 0.58 * wash)
                ar[i] = aR0[i] * (0.42 + 0.58 * wash)
            }
            let par: Double = isHeldOut ? 3.0 : 6.0
            scenes.append(finishScene(name: "鼓组瞬态与贝斯 + 衰减房间环境", pL0: pl, pR0: pr, aL0: al, aR0: ar, parDb: par, azimuths: [0.0, snareAzL, snareAzR]))
        }

        cache.lock.lock()
        cache.scenes[key] = scenes
        cache.lock.unlock()
        return scenes
    }

    public static func purityStimuli(sampleRate: Double = 48_000, devSeedOffset: UInt64 = 0, seconds: Double = 2.0) -> (ambientOnly: SpatialGroundTruthScene, dryOnly: SpatialGroundTruthScene) {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        let dur = max(0.4, seconds)
        let key = "\(Int(rate.rounded()))|\(devSeedOffset)|\(dur)"
        cache.lock.lock()
        if let hit = cache.purity[key] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()

        let n = Int((rate * dur).rounded())
        let seed: UInt64 = devSeedOffset != 0 ? (0xA11B_7001 ^ devSeedOffset) : 0xA11B_5EED
        let (aL, aR) = makeAmbientPair(count: n, rate: rate, seed: seed)
        let amb = SpatialGroundTruthScene(name: "纯环境刺激", pTrueL: [Double](repeating: 0, count: n), pTrueR: [Double](repeating: 0, count: n), aTrueL: aL, aTrueR: aR, parDb: -60, dryAzimuths: [])

        var mono = [Double](repeating: 0, count: n)
        var rng = SpatialBenchRNG(seed: seed &+ 99)
        var ph = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            let f0 = 174.0 + 18.0 * sin(2 * Double.pi * 0.5 * t) + 4 * sin(2 * Double.pi * 5.1 * t)
            ph += 2 * Double.pi * f0 / rate
            let env = pow(0.5 + 0.5 * sin(2 * Double.pi * 2.4 * t), 1.5)
            var v = 0.0
            for h in 1...10 { v += sin(Double(h) * ph) / Double(h) }
            let local = t.truncatingRemainder(dividingBy: 0.4)
            let pluck = sin(2 * Double.pi * 523.25 * local) * exp(-local * 12) * 0.25
            mono[i] = (v * 0.3 + pluck + rng.bipolar() * 0.005) * env
        }
        let (pl, pr) = panMono(mono, azDeg: 4.0, rate: rate)
        let dry = SpatialGroundTruthScene(name: "纯干声刺激", pTrueL: pl, pTrueR: pr, aTrueL: [Double](repeating: 0, count: n), aTrueR: [Double](repeating: 0, count: n), parDb: 60, dryAzimuths: [4.0])

        cache.lock.lock()
        cache.purity[key] = (amb, dry)
        cache.lock.unlock()
        return (amb, dry)
    }

    // MARK: - Production P/A extraction

    /// Settings copy used to read complementary 2ch P/A front and `.points` ambient buses.
    public static func extractionSettings(for settings: SpatialSettings) -> SpatialSettings {
        var s = settings
        s.enabled = true
        s.layout = .adaptive
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.next.adaptiveRoom = false
        s.next.room = .jacket
        s.next.ambient = .points
        s.next.fiveDirections = false
        s.next.independentCenter = false
        s.next.centerAllocation = 0
        // Unity send gains make ResidualRouting.route an identity pass-through on
        // residual (Sender initializes mGain/sGain to midSend*amount = 1 with zero
        // slew transient), so buffers/routed expose the exact complementary
        // decomposer pair P and A independent of crossfade send settings.
        s.adaptiveAmbientBlend = 1
        s.next.midSend = 1
        s.next.sideSend = 1
        s.next.understand = false
        s.streamingAnalysis = false
        s.progressiveStart = false
        s.outputLimiter = false
        s.trackingEnabled = false
        s.manualYawEnabled = false
        s.normalize()
        return s
    }

    public static func extractionFingerprint(for settings: SpatialSettings) -> String {
        let s = extractionSettings(for: settings)
        let cfg = SpatialPrepConfig(settings: s)
        return [
            "pa=\(s.adaptiveAmbientBlend.isFinite)",
            "alg=\(s.primaryAmbientAlgorithm.rawValue)",
            "mv=\(cfg.modelVersion)",
            "blend=\(String(format: "%.6f", cfg.adaptiveAmbientBlend))",
            "m=\(String(format: "%.6f", cfg.midSend))",
            "sd=\(String(format: "%.6f", cfg.sideSend))",
            "tp=\(String(format: "%.6f", cfg.primaryTransientProtection))",
            "bp=\(String(format: "%.6f", cfg.primaryBassProtection))",
            "im=\(String(format: "%.6f", cfg.primaryImbalanceConstraint))",
            "ln=\(String(format: "%.6f", cfg.primaryAmbientLearning))",
            "ip=\(String(format: "%.6f", cfg.primaryImagePreservation))",
            "sh=\(String(format: "%.6f", cfg.primaryStatisticalShrinkage))",
            "st=\(cfg.stabilizeCenter)",
            "foc=\(String(format: "%.6f", cfg.effectiveFocus))",
            "cov=\(String(format: "%.6f", cfg.covarianceStrength))",
            "scov=\(String(format: "%.6f", cfg.directionalSendCovariance))",
            "ref=\(cfg.refinement.rawValue)",
            "sus=\(cfg.protectSustains)",
            "mr=\(cfg.multiResolution)",
            "cp=\(cfg.confidenceProtection)",
            "ss=\(cfg.stateSpacePrior)",
            "rc=\(cfg.refineContinuity)",
            "rcb=\(String(format: "%.4f", cfg.crossWindowPriorBlend))",
        ].joined(separator: "|")
    }

    public static func extractPA(settings: SpatialSettings, stereo: AVAudioPCMBuffer, isCancelled: () -> Bool = { false }) -> SpatialPAExtraction? {
        let total = Int(stereo.frameLength)
        guard total > 0, stereo.format.channelCount == 2, let src = stereo.floatChannelData else { return nil }
        var xl = [Double](repeating: 0, count: total), xr = [Double](repeating: 0, count: total)
        for i in 0..<total { xl[i] = Double(src[0][i]); xr[i] = Double(src[1][i]) }

        guard settings.hasPA else {
            return SpatialPAExtraction(pL: xl, pR: xr, aL: [Double](repeating: 0, count: total), aR: [Double](repeating: 0, count: total), closureMaxAbs: 0, processingSeconds: 0, isActivePA: false)
        }

        let exS = extractionSettings(for: settings)
        let cfg = SpatialPrepConfig(settings: exS)
        let t0 = ProcessInfo.processInfo.systemUptime
        guard let ch = SpatialPreprocessor.process(stereo: stereo, config: cfg, music: MusicGuidance(), tailFrames: 0, isCancelled: isCancelled),
              ch.buffers.count >= 2, ch.routed.count >= 2,
              let p0 = ch.buffers[0].floatChannelData, let p1 = ch.buffers[1].floatChannelData,
              let a0 = ch.routed[0].floatChannelData, let a1 = ch.routed[1].floatChannelData
        else { return nil }
        let elapsed = ProcessInfo.processInfo.systemUptime - t0

        var pL = [Double](repeating: 0, count: total), pR = [Double](repeating: 0, count: total)
        var aL = [Double](repeating: 0, count: total), aR = [Double](repeating: 0, count: total)
        var maxClosure = 0.0
        for i in 0..<total {
            let pl = Double(p0[0][i]), pr = Double(p1[0][i])
            let al = Double(a0[0][i]), ar = Double(a1[0][i])
            pL[i] = pl; pR[i] = pr; aL[i] = al; aR[i] = ar
            let eL = abs(pl + al - Double(src[0][i]))
            let eR = abs(pr + ar - Double(src[1][i]))
            if eL > maxClosure { maxClosure = eL }
            if eR > maxClosure { maxClosure = eR }
        }
        return SpatialPAExtraction(pL: pL, pR: pR, aL: aL, aR: aR, closureMaxAbs: maxClosure, processingSeconds: elapsed, isActivePA: true)
    }

    private static func makeStereoBuffer(_ l: [Double], _ r: [Double], rate: Double, count: Int) -> AVAudioPCMBuffer? {
        guard count > 0, let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)), let data = buf.floatChannelData
        else { return nil }
        buf.frameLength = AVAudioFrameCount(count)
        let n = min(count, l.count, r.count)
        for i in 0..<n { data[0][i] = Float(l[i]); data[1][i] = Float(r[i]) }
        if n < count {
            for i in n..<count { data[0][i] = 0; data[1][i] = 0 }
        }
        return buf
    }

    private static func slice(_ x: [Double], _ n: Int) -> [Double] {
        Array(x.prefix(min(x.count, n)))
    }

    public static func paMetrics(for settings: SpatialSettings, sampleRate: Double = 48_000, devSeedOffset: UInt64 = 0, shortStage1: Bool = false, forceRefresh: Bool = false) -> SpatialPAMetrics {
        guard settings.hasPA else { return SpatialPAMetrics(isApplicable: false) }
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        let key = "\(extractionFingerprint(for: settings))|\(Int(rate.rounded()))|\(devSeedOffset)|\(shortStage1 ? "short" : "full")"
        if !forceRefresh {
            cache.lock.lock()
            let hit = cache.metrics[key]
            cache.lock.unlock()
            if let hit { return hit }
        }

        let fullSeconds: Double = shortStage1 ? 2.4 : 3.6
        let allScenes = groundTruthScenes(sampleRate: rate, devSeedOffset: devSeedOffset, seconds: fullSeconds)
        let chosenScenes = allScenes
        let puritySec = shortStage1 ? 2.4 : 3.0
        let purity = shortStage1 ? nil : purityStimuli(sampleRate: rate, devSeedOffset: devSeedOffset, seconds: puritySec)

        var pSdrList = [Double](), aSdrList = [Double](), meanSdrList = [Double]()
        var pSiList = [Double](), aSiList = [Double]()
        var lsrAP = [Double](), lsrPA = [Double](), dsrList = [Double]()
        var maxClosure = 0.0
        var procSeconds = 0.0, audioSeconds = 0.0
        let trimLoSec: Double = shortStage1 ? 0.4 : 0.6
        let trimHiSec: Double = shortStage1 ? 0.3 : 0.4

        for scene in chosenScenes {
            let n = scene.xL.count
            let xL = scene.xL, xR = scene.xR
            guard let buf = makeStereoBuffer(xL, xR, rate: rate, count: n),
                  let ex = extractPA(settings: settings, stereo: buf)
            else { continue }
            let lo = min(n / 4, Int((trimLoSec * rate).rounded()))
            let hi = max(lo + 256, n - Int((trimHiSec * rate).rounded()))
            let hiClamped = min(n, hi)
            guard hiClamped - lo > 512 else { continue }
            // Closure measured on full body including transition regions.
            maxClosure = max(maxClosure, ex.closureMaxAbs)
            procSeconds += ex.processingSeconds
            audioSeconds += Double(hiClamped - lo) / rate

            let pTL = Array(scene.pTrueL[lo..<hiClamped]), pTR = Array(scene.pTrueR[lo..<hiClamped])
            let aTL = Array(scene.aTrueL[lo..<hiClamped]), aTR = Array(scene.aTrueR[lo..<hiClamped])
            let pEL = Array(ex.pL[lo..<hiClamped]), pER = Array(ex.pR[lo..<hiClamped])
            let aEL = Array(ex.aL[lo..<hiClamped]), aER = Array(ex.aR[lo..<hiClamped])
            let m = hiClamped - lo

            var ep = 0.0, ea = 0.0, eep = 0.0, eea = 0.0
            for i in 0..<m {
                ep += pTL[i] * pTL[i] + pTR[i] * pTR[i]
                ea += aTL[i] * aTL[i] + aTR[i] * aTR[i]
                let epL = pTL[i] - pEL[i], epR = pTR[i] - pER[i]
                let eaL = aTL[i] - aEL[i], eaR = aTR[i] - aER[i]
                eep += epL * epL + epR * epR
                eea += eaL * eaL + eaR * eaR
            }
            let sP = 10 * log10(max(1e-30, ep) / max(1e-30, eep))
            let sA = 10 * log10(max(1e-30, ea) / max(1e-30, eea))
            pSdrList.append(sP)
            aSdrList.append(sA)
            meanSdrList.append(0.5 * (sP + sA))
            func sceneSiSdr(_ eL: [Double], _ eR: [Double], _ tL: [Double], _ tR: [Double]) -> Double {
                var ee = 0.0, cross = 0.0, te = 0.0
                for i in 0..<tL.count {
                    ee += eL[i]*eL[i] + eR[i]*eR[i]
                    cross += eL[i]*tL[i] + eR[i]*tR[i]
                    te += tL[i]*tL[i] + tR[i]*tR[i]
                }
                guard ee > 1e-24 else { return -60 }
                let alpha = cross / ee
                var targetE = 0.0, errE = 0.0
                for i in 0..<tL.count {
                    let tl = alpha * eL[i], tr = alpha * eR[i]
                    targetE += tl*tl + tr*tr
                    let dl = tL[i] - tl, dr = tR[i] - tr
                    errE += dl*dl + dr*dr
                }
                _ = te
                return 10 * log10(max(1e-30, targetE) / max(1e-30, errE))
            }
            pSiList.append(sceneSiSdr(pEL, pER, pTL, pTR))
            aSiList.append(sceneSiSdr(aEL, aER, aTL, aTR))

            if let rep = PrimaryAmbientErrorDecomposition.measure(
                pTrueL: pTL, pTrueR: pTR, aTrueL: aTL, aTrueR: aTR,
                pHatL: pEL, pHatR: pER, aHatL: aEL, aHatR: aER
            ) {
                lsrAP.append(rep.lsrAmbientIntoPrimaryDb)
                lsrPA.append(rep.lsrPrimaryIntoAmbientDb)
                dsrList.append(rep.dsrDb)
            }
        }

        var ambToFrontLeak = 0.0, dryToAmbLeak = 0.0
        if let purity {
        do {
            let xl = purity.ambientOnly.xL, xr = purity.ambientOnly.xR
            let n = min(xl.count, xr.count)
            if n > Int(rate), let buf = makeStereoBuffer(xl, xr, rate: rate, count: n),
               let ex = extractPA(settings: settings, stereo: buf) {
                maxClosure = max(maxClosure, ex.closureMaxAbs)
                let lo = Int(0.5 * rate), hi = n - Int(0.2 * rate)
                let ef = SpatialSignalDSP.energy(Array(ex.pL[lo..<hi])) + SpatialSignalDSP.energy(Array(ex.pR[lo..<hi]))
                let exE = SpatialSignalDSP.energy(Array(xl[lo..<hi])) + SpatialSignalDSP.energy(Array(xr[lo..<hi]))
                ambToFrontLeak = 10 * log10(max(1e-30, ef) / max(1e-30, exE))
            }
        }
        do {
            let xl = purity.dryOnly.xL, xr = purity.dryOnly.xR
            let n = min(xl.count, xr.count)
            if n > Int(rate), let buf = makeStereoBuffer(xl, xr, rate: rate, count: n),
               let ex = extractPA(settings: settings, stereo: buf) {
                maxClosure = max(maxClosure, ex.closureMaxAbs)
                let lo = Int(0.5 * rate), hi = n - Int(0.2 * rate)
                let eaHat = SpatialSignalDSP.energy(Array(ex.aL[lo..<hi])) + SpatialSignalDSP.energy(Array(ex.aR[lo..<hi]))
                let exE = SpatialSignalDSP.energy(Array(xl[lo..<hi])) + SpatialSignalDSP.energy(Array(xr[lo..<hi]))
                dryToAmbLeak = 10 * log10(max(1e-30, eaHat) / max(1e-30, exE))
            }
        }
        }

        func avg(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        let out = SpatialPAMetrics(
            isApplicable: !pSdrList.isEmpty,
            primarySdrDb: avg(pSdrList),
            ambientSdrDb: avg(aSdrList),
            meanSdrDb: avg(meanSdrList),
            ambientIntoPrimaryDb: avg(lsrAP),
            primaryIntoAmbientDb: avg(lsrPA),
            dsrDb: avg(dsrList),
            ambientToFrontLeakDb: ambToFrontLeak.isFinite ? ambToFrontLeak : 0,
            dryToAmbientLeakDb: dryToAmbLeak.isFinite ? dryToAmbLeak : 0,
            paClosureMaxAbs: maxClosure,
            processingRatio: audioSeconds > 0 ? procSeconds / audioSeconds : 0,
            primarySiSdrDb: avg(pSiList),
            ambientSiSdrDb: avg(aSiList),
            meanSiSdrDb: 0.5 * (avg(pSiList) + avg(aSiList))
        )
        cache.lock.lock()
        cache.metrics[key] = out
        cache.lock.unlock()
        return out
    }

    // MARK: - Shared mono fold-down metric

    /// `rho` = zero-lag L/R correlation coefficient; `10*log10(max(1e-6, 1 + rho))`.
    /// Uncorrelated stereo (rho=0) -> 0 dB, dual-mono (rho=1) -> +3.01 dB, anti-phase (rho->-1) -> -60 dB (clamped).
    public static func monoLossDb(left: [Double], right: [Double]) -> Double {
        let n = min(left.count, right.count)
        guard n > 1 else { return 0 }
        var cross = 0.0, pL = 0.0, pR = 0.0
        left.withUnsafeBufferPointer { lp in
            right.withUnsafeBufferPointer { rp in
                for i in 0..<n {
                    let a = lp[i], b = rp[i]
                    cross += a * b; pL += a * a; pR += b * b
                }
            }
        }
        guard pL > 1e-24, pR > 1e-24, pL.isFinite, pR.isFinite else { return 0 }
        let rho = max(-1.0, min(1.0, cross / (pL * pR).squareRoot()))
        return 10 * log10(max(1e-6, 1 + rho))
    }

    // MARK: - Stage 1 cheap surrogate metrics

    public static func evaluateStage1PreHRTF(
        _ settings: SpatialSettings,
        peakProtection: Bool = true,
        sampleRate: Double = 48_000,
        weights: SpatialScoreWeights = SpatialScoreWeights.preset(for: .balanced),
        goal: SpatialLabGoal = .balanced,
        devSeedOffset: UInt64 = 0
    ) -> SpatialStage1Estimate {
        var s = settings
        s.normalize()
        s.trackingEnabled = false
        let staticChecks = SpatialPresetLinter.check(s, peakProtection: peakProtection)
        let hasPA = s.hasPA
        let pa = paMetrics(for: s, sampleRate: sampleRate, devSeedOffset: devSeedOffset, shortStage1: true)

        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
            guard v.isFinite else { return lo }
            return min(hi, max(lo, v))
        }

        var m = SpatialMetricVector()
        m.paClosureMaxAbs = hasPA ? pa.paClosureMaxAbs : 0
        m.processingRatio = hasPA ? pa.processingRatio : 0
        m.truePeakDbTP = -4.0
        m.nonfiniteSamples = 0
        m.absLoudnessTrimDb = 1.2
        m.ambientToFrontLeakDb = hasPA ? pa.ambientToFrontLeakDb : 0
        m.dryToAmbientLeakDb = hasPA ? pa.dryToAmbientLeakDb : 0
        m.ambientSendCompleteness = hasPA ? 0.5 * (min(max(s.effectiveAmbientMidSend, 0), 1) + min(max(s.effectiveAmbientSideSend, 0), 1)) : 1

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
        }

        let sideSend = s.effectiveAmbientSideSend, midSend = s.effectiveAmbientMidSend
        let sendPower = hasPA ? clamp(0.18 * midSend * midSend + 0.65 * sideSend * sideSend, 0, 0.85) : 0
        let angleSpread = clamp((s.next.ambientAngle - 95) / 55, 0, 1)
        let diffusionBonus: Double
        switch s.effectiveAmbient {
        case .points: diffusionBonus = 0
        case .bed: diffusionBonus = hasPA ? 0.28 : 0
        case .quad: diffusionBonus = hasPA ? 0.2 : 0
        case .diffuse: diffusionBonus = hasPA ? 0.32 : 0
        case .multiband: diffusionBonus = hasPA ? 0.35 * s.next.diffusionAmount : 0
        }

        let roomOn = s.effectiveRoomEnabled && s.layout.supportsRoom
        let eng = s.effectiveRoomEngine
        let wetLinear: Double
        if !roomOn || !s.hasRoomSend {
            wetLinear = 0
        } else {
            let send = s.sideReverbBlend
            switch eng {
            case .apple: wetLinear = send * pow(10, s.lateLevelDb / 20) * 3.0
            case .jacket:
                let er = send * pow(10, s.earlyLevelDb / 20) * 1.4
                let lr = s.next.lateEnabled ? send * pow(10, s.lateLevelDb / 20) * 2.2 : 0
                wetLinear = er + lr
            case .rays: wetLinear = send * pow(10, s.earlyLevelDb / 20) * 2.0 + (s.next.lateEnabled ? send * pow(10, s.lateLevelDb / 20) * 2.5 : 0)
            case .calibrated: wetLinear = DirectionalRoom.earlySend(s) * 2.5 + (s.next.lateEnabled ? send * pow(10, (s.lateLevelDb + DirectionalRoom.wetTrimDB(s)) / 20) * 2.0 : 0)
            }
        }
        let roomWrap = wetLinear > 0 ? clamp(0.55 * wetLinear / (0.08 + wetLinear), 0, 0.45) : 0

        switch s.layout {
        case .directStereo:
            m.frontIldSpanDb = clamp(s.sideAzimuthDeg * 0.7, 0, 24)
            m.azimuthErrorDeg = s.enabled ? 1.6 : 12
            m.centerIldAbsDb = 0.3
            m.imagingFocusRatio = s.enabled ? clamp(0.86 - abs(s.sideAzimuthDeg - 30) * 0.006 - roomWrap * 0.5, 0.3, 0.95) : 0.4
            m.stereoIsolationDb = s.enabled ? 65 : 70
            m.wrapAroundFraction = s.enabled ? clamp(0.03 + roomWrap * 0.75, 0, 0.6) : 0.03
            m.lateIacc = s.enabled ? clamp(0.84 - m.wrapAroundFraction * 0.5, 0.4, 0.95) : 0.85
        case .adaptive:
            let frontAng = s.frontAngle
            m.frontIldSpanDb = s.enabled ? clamp(frontAng * 0.68 - sendPower * 6, 0, 24) : 12
            let sdrPenalty = hasPA ? clamp((8 - pa.meanSdrDb) * 0.35, 0, 6) : 0
            m.azimuthErrorDeg = s.enabled ? clamp(2.0 + sdrPenalty + abs(s.effectiveAmbientMidSend - 0.3) * 3, 1, 25) : 12
            m.centerIldAbsDb = s.enabled ? clamp(0.4 + midSend * 1.2, 0, 5) : 0.5
            m.imagingFocusRatio = s.enabled ? clamp(0.78 - diffusionBonus * 0.35 - roomWrap * 0.45 - sendPower * 0.25, 0.15, 0.92) : 0.4
            m.stereoIsolationDb = s.enabled ? clamp(48 + pa.meanSdrDb * 2.0, 20, 68) : 70
            m.wrapAroundFraction = s.enabled ? clamp(0.03 + sendPower * (0.45 + 0.5 * angleSpread) + diffusionBonus * 0.55 + roomWrap, 0, 0.85) : 0.05
            m.lateIacc = s.enabled ? clamp(0.86 - m.wrapAroundFraction * 0.62 - diffusionBonus * 0.35 - (s.next.fdnEnabled && roomOn ? 0.08 : 0), 0.2, 0.95) : 0.88
        case .msThree:
            let sideDbAvg = 0.5 * (s.sideMidGainDb + s.sideUpperMidGainDb)
            m.frontIldSpanDb = s.enabled ? clamp(14 + sideDbAvg * 1.1 + (s.sideAzimuthDeg - 40) * 0.15, 4, 24) : 12
            m.azimuthErrorDeg = s.enabled ? clamp(4.0 + abs(sideDbAvg) * 0.7 + max(0, s.sideAzimuthDeg - 35) * 0.15, 2, 25) : 12
            m.centerIldAbsDb = s.enabled ? clamp(0.3 + max(0, s.centerGain - 1) * 1.2, 0, 4) : 0.5
            m.imagingFocusRatio = s.enabled ? clamp(0.68 + (s.centerGain - 1) * 0.4 - max(0, sideDbAvg) * 0.03, 0.25, 0.88) : 0.4
            m.stereoIsolationDb = s.enabled ? clamp(12 + (s.bassMonoEnabled ? 5 : 0) - sideDbAvg * 1.4 - max(0, s.sideGain - 1) * 6, 3, 35) : 70
            m.wrapAroundFraction = s.enabled ? clamp(0.14 + max(0, s.sideGain - 1) * 0.2 + roomWrap * 0.6, 0, 0.6) : 0.05
            m.lateIacc = s.enabled ? clamp(0.8 - m.wrapAroundFraction * 0.4, 0.3, 0.95) : 0.88
        case .crossfeed:
            let cfDb = s.activeCrossfeedGain
            m.frontIldSpanDb = s.enabled ? clamp(18 - abs(cfDb) * 0.45, 6, 20) : 18
            m.azimuthErrorDeg = s.enabled ? clamp(13 + max(0, -cfDb - 14) * 0.4, 8, 28) : 12
            m.centerIldAbsDb = 0.2
            m.imagingFocusRatio = s.enabled ? clamp(0.42 + (cfDb + 12) * 0.015, 0.25, 0.55) : 0.4
            m.stereoIsolationDb = s.enabled ? clamp(-cfDb * 0.95 + 1.0, 4, 28) : 70
            m.wrapAroundFraction = 0.02
            m.lateIacc = 0.92
        case .ambienceBed:
            m.frontIldSpanDb = s.enabled ? 6 : 18
            m.azimuthErrorDeg = s.enabled ? 22 : 12
            m.centerIldAbsDb = s.enabled ? 1.5 : 0.3
            m.imagingFocusRatio = s.enabled ? 0.2 : 0.4
            m.stereoIsolationDb = s.enabled ? 7 : 70
            m.wrapAroundFraction = s.enabled ? 0.62 : 0.05
            m.lateIacc = s.enabled ? 0.38 : 0.88
        default:
            m.frontIldSpanDb = 14
            m.azimuthErrorDeg = 8
            m.centerIldAbsDb = 0.5
            m.imagingFocusRatio = 0.5
            m.stereoIsolationDb = 30
            m.wrapAroundFraction = 0.1
            m.lateIacc = 0.8
        }

        m.musicIaccShift = roomWrap * 0.35 + (hasPA ? sendPower * 0.10 : 0) + (s.layout == .crossfeed ? 0.05 : 0)
        m.earlyIacc = s.layout == .crossfeed ? 0.96 : clamp(0.85 + (0.5 - m.wrapAroundFraction) * 0.2, 0.4, 0.98)
        if wetLinear > 0 {
            m.drrDb = clamp(14 - 10 * log10(max(1e-4, wetLinear)), -5, 28)
            m.c80Db = clamp(12 - 8 * log10(max(1e-4, wetLinear)), -4, 24)
            if eng == .apple {
                m.rt60Seconds = s.next.lateEnabled ? clamp(s.erPreset.roomScale * 1.1, 0.3, 4) : nil
            } else if eng == .rays {
                m.rt60Seconds = s.next.lateEnabled ? clamp(s.erPreset.roomScale * 1.0, 0.3, 4) : nil
            } else {
                m.rt60Seconds = s.next.lateEnabled ? s.lateRt60Seconds * s.erPreset.roomScale : nil
            }
        } else {
            m.drrDb = 30
            m.c80Db = 22
            m.rt60Seconds = nil
        }

        var spectrumErr = 0.0, comb = 1.4, notch = 3.5, slopeErr = 0.15, treble = -0.2, crestLoss = 0.0
        switch s.layout {
        case .directStereo:
            spectrumErr = 0.6 + roomWrap * 9 + max(0, wetLinear - 0.12) * 12
            comb = 1.5 + roomWrap * 5
            notch = 3.8 + roomWrap * 14
        case .adaptive:
            let sdrPenalty = hasPA ? clamp((10 - pa.meanSdrDb) * 0.16, 0, 3.5) : 0
            let dsrPenalty = hasPA ? max(0, pa.dsrDb + 10) * 0.12 : 0
            spectrumErr = 0.8 + sdrPenalty + dsrPenalty + diffusionBonus * 1.2 + roomWrap * 10 + max(0, wetLinear - 0.12) * 12
            comb = 1.6 + diffusionBonus * 2.2 + roomWrap * 5 + (s.next.refinement != .off ? 0.5 : 0)
            notch = 4.0 + diffusionBonus * 4 + roomWrap * 12
        case .msThree:
            let hfLoss = max(0, -s.sideHighGainDb) * 0.08 + (s.bassMonoEnabled ? 0.25 : 0)
            spectrumErr = 1.8 + hfLoss + abs(s.sideMidGainDb) * 0.12 + roomWrap * 8
            comb = 2.0 + roomWrap * 4
            notch = 4.5 + roomWrap * 10
            slopeErr = 0.3 + abs(s.sideHighGainDb) * 0.02
            treble = min(0, s.sideHighGainDb) * 0.25
        case .crossfeed:
            let cutRatio = clamp(s.activeCrossfeedCutoff / 1800, 0.4, 2)
            spectrumErr = 2.2 + abs(s.activeCrossfeedGain + 14) * 0.14 + (1.6 / cutRatio) * 0.8
            comb = 1.5
            notch = 3.0
            slopeErr = 0.55 / cutRatio
            treble = -1.2 / cutRatio
            crestLoss = 0.2
        case .ambienceBed:
            spectrumErr = 3.8 + roomWrap * 8
            comb = 2.4 + roomWrap * 3
            notch = 5.5 + roomWrap * 8
            slopeErr = 0.5
        default:
            spectrumErr = 3.0
        }
        m.spectrumErrorDb = max(0.05, spectrumErr)
        m.spectrumP90ErrorDb = m.spectrumErrorDb * 1.55
        m.spectrumMaxErrorDb = m.spectrumErrorDb * 2.6
        m.combResidualDb = comb
        m.deepestNotchDb = notch
        m.slopeErrorDbPerOct = abs(slopeErr)
        m.trebleChangeDb = treble - roomWrap * 1.2
        m.transientCrestLossDb = max(0, crestLoss + (s.hasPA ? max(0, 0.75 - s.primaryTransientProtection) * 4 : 0))
        m.monoLossDb = clamp(0.8 - m.wrapAroundFraction * 4.0 - m.stereoIsolationDb * 0.04, -6, 2)

        let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: hasPA, staticChecks: staticChecks)
        let w = weights.normalized()
        var objective = scores.weightedScore(weights: w)
        if goal == .externalization && scores.safetyGatePassed {
            objective += min(4.0, m.wrapAroundFraction * 6) - (hasPA ? 0 : 0.8)
        }
        return SpatialStage1Estimate(metrics: m, scores: scores, staticChecks: staticChecks, hasGroundTruthPA: hasPA, stage1Objective: objective)
    }

    // MARK: - Pure CPU numeric self-tests

    public enum SelfTestError: LocalizedError {
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .failed(let m): return m
            }
        }
    }

    public static func runNumericSelfChecks(paSeconds: Double = 1.0, sampleRate: Double = 48_000) throws -> [String] {
        var logs: [String] = []
        func check(_ cond: Bool, _ msg: String) throws {
            if !cond { throw SelfTestError.failed(msg) }
        }
        let rate = sampleRate

        var baseM = SpatialMetricVector()
        baseM.truePeakDbTP = -6
        baseM.monoLossDb = 0
        let baseCard = SpatialScoreCard.make(from: baseM, hasGroundTruthPA: false, staticChecks: [])
        try check(baseCard.safetyGatePassed, "baseline card should pass gate")
        var m1 = baseM; m1.truePeakDbTP = 1.5
        try check(SpatialScoreCard.make(from: m1, hasGroundTruthPA: false, staticChecks: []).safetyGatePassed, "truePeak 1.5 must not fail gate (Core Audio downstream attenuation handles peaks)")
        var m2 = baseM; m2.nonfiniteSamples = 2
        try check(!SpatialScoreCard.make(from: m2, hasGroundTruthPA: false, staticChecks: []).safetyGatePassed, "nonfinite 2 must fail gate")
        var m3 = baseM; m3.monoLossDb = -30
        try check(!SpatialScoreCard.make(from: m3, hasGroundTruthPA: false, staticChecks: []).safetyGatePassed, "monoLoss -30 must fail gate")
        var m4 = baseM; m4.spectrumErrorDb = 6
        try check(SpatialScoreCard.make(from: m4, hasGroundTruthPA: false, staticChecks: []).timbre < baseCard.timbre, "higher spectrumErrorDb must lower timbre")
        var m5 = baseM; m5.lateIacc = 0.95
        var m6 = baseM; m6.lateIacc = 0.45
        try check(SpatialScoreCard.make(from: m6, hasGroundTruthPA: false, staticChecks: []).externalization > SpatialScoreCard.make(from: m5, hasGroundTruthPA: false, staticChecks: []).externalization, "higher lateIacc must lower externalization")
        let w = SpatialScoreWeights(imaging: 2, externalization: 1, separation: 3, timbre: 2, stability: 2).normalized()
        try check(abs(w.imaging + w.externalization + w.separation + w.timbre + w.stability - 1) < 1e-12, "normalized weights sum to 1")
        logs.append("scorecard gates & monotonicity OK")

        try check(abs(monoLossDb(left: [0.5, -0.2, 0.3, 0.1], right: [0.5, -0.2, 0.3, 0.1]) - 3.0103) < 0.01, "dual-mono monoLossDb must be +3.01 dB")
        try check(abs(monoLossDb(left: [1, 0, -1, 0], right: [0, 1, 0, -1])) < 1e-9, "orthogonal L/R monoLossDb must be ~0 dB")
        try check(monoLossDb(left: [0.5, -0.2, 0.3, 0.1], right: [-0.5, 0.2, -0.3, -0.1]) <= -50, "anti-phase monoLossDb must be <= -50 dB")
        logs.append("monoLossDb formula conventions OK")

        do {
            let n = 24_000
            var rng = SpatialBenchRNG(seed: 0x1234_5678)
            var ptL = [Double](), ptR = [Double](), atL = [Double](), atR = [Double]()
            for _ in 0..<n { ptL.append(rng.gaussian()); ptR.append(rng.gaussian()); atL.append(rng.gaussian()); atR.append(rng.gaussian()) }
            // Make aTrue stereo & pTrue stereo partly orthogonal by orthogonalizing a against p per channel.
            let clean = try {
                guard let r = PrimaryAmbientErrorDecomposition.measure(pTrueL: ptL, pTrueR: ptR, aTrueL: atL, aTrueR: atR, pHatL: ptL, pHatR: ptR, aHatL: atL, aHatR: atR) else {
                    throw SelfTestError.failed("clean decomposition returned nil")
                }
                return r
            }()
            try check(clean.dsrDb < -100 && clean.lsrAmbientIntoPrimaryDb < -100 && clean.lsrPrimaryIntoAmbientDb < -100, "perfect P/A must give very negative dsr/lsr")
            let leakGain = 0.4
            let pHatL = (0..<n).map { ptL[$0] + leakGain * atL[$0] }
            let pHatR = (0..<n).map { ptR[$0] + leakGain * atR[$0] }
            let dirty = try {
                guard let r = PrimaryAmbientErrorDecomposition.measure(pTrueL: ptL, pTrueR: ptR, aTrueL: atL, aTrueR: atR, pHatL: pHatL, pHatR: pHatR, aHatL: atL, aHatR: atR) else {
                    throw SelfTestError.failed("leaky decomposition returned nil")
                }
                return r
            }()
            var gLL = 0.0, gTT = 0.0
            for i in 0..<n { gLL += atL[i] * atL[i] + atR[i] * atR[i]; gTT += ptL[i] * ptL[i] + ptR[i] * ptR[i] }
            let expectedLSR = 10 * log10(leakGain * leakGain * gLL / gTT)
            try check(abs(dirty.lsrAmbientIntoPrimaryDb - expectedLSR) < 0.6, "injected 0.4 leak LSR mismatch: got \(dirty.lsrAmbientIntoPrimaryDb), expected ~\(expectedLSR)")
            try check(dirty.lsrAmbientIntoPrimaryDb < 0 && dirty.lsrAmbientIntoPrimaryDb > -30, "0.4 amplitude ambient leak LSR must be negative and moderate")
            logs.append(String(format: "Gram LSR/DSR signs OK (0.4 leak -> LSR %.2f dB, expected %.2f dB)", dirty.lsrAmbientIntoPrimaryDb, expectedLSR))
        }

        do {
            let devA = groundTruthScenes(sampleRate: rate, devSeedOffset: 0, seconds: 2.0)
            let devB = groundTruthScenes(sampleRate: rate, devSeedOffset: 0, seconds: 2.0)
            try check(devA.count == 4 && devA[1].xL == devB[1].xL, "ground-truth generator must be deterministic")
            let held = groundTruthScenes(sampleRate: rate, devSeedOffset: heldOutSeedOffset, seconds: 2.0)
            try check(held[1].xL != devA[1].xL, "held-out seeds must differ from dev")
            for (idx, targetPAR) in devA.enumerated().map({ ($0.offset, $0.element.parDb) }) {
                let s = devA[idx]
                let ep = SpatialSignalDSP.energy(s.pTrueL) + SpatialSignalDSP.energy(s.pTrueR)
                let ea = SpatialSignalDSP.energy(s.aTrueL) + SpatialSignalDSP.energy(s.aTrueR)
                let measuredPAR = 10 * log10(ep / max(1e-30, ea))
                try check(abs(measuredPAR - targetPAR) < 0.05, "scene \(idx) PAR \(measuredPAR) != target \(targetPAR)")
            }
            try check(devA[0].dryAzimuths.first != held[0].dryAzimuths.first || devA[1].dryAzimuths.first != held[1].dryAzimuths.first, "held-out angles must differ from dev")
            logs.append("deterministic seeds, PAR accuracy and held-out shift OK")
        }

        do {
            var cfgS = SpatialSettings.adaptiveReference
            cfgS.next.covarianceStrength = 0.4
            cfgS.next.ambient = .multiband
            cfgS.next.diffusionAmount = 0.7
            cfgS.next.directionalSendCovarianceEnabled = true
            let cfg = SpatialPrepConfig(settings: cfgS)
            try check(!(cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0), "covariance single-stage invariant violated")
            logs.append("single-stage covariance invariant OK")
        }

        let pmCheck = paMetrics(for: SpatialSettings.adaptiveReference, sampleRate: sampleRate, shortStage1: true)
        try check(pmCheck.isApplicable && pmCheck.meanSiSdrDb.isFinite && pmCheck.primarySiSdrDb.isFinite && pmCheck.ambientSiSdrDb.isFinite, "paMetrics SI-SDR fields must be finite")
        logs.append("paMetrics SI-SDR companion fields OK")

        let dur = max(0.8, paSeconds)
        let gt = groundTruthScenes(sampleRate: rate, devSeedOffset: 0, seconds: dur).first!
        let p = purityStimuli(sampleRate: rate, devSeedOffset: 0, seconds: dur)
        for label in ["v1", "P2"] {
            var s = SpatialSettings.adaptiveReference
            if label == "P2" { s.selectPAModel(SpatialModelVersion.paramWiener) }
            let n = Int(dur * rate)
            let xl = Array(gt.xL.prefix(n)), xr = Array(gt.xR.prefix(n))
            guard let buf = makeStereoBuffer(xl, xr, rate: rate, count: n), let ex = extractPA(settings: s, stereo: buf) else {
                throw SelfTestError.failed("\(label) P/A extraction returned nil")
            }
            try check(ex.isActivePA && ex.closureMaxAbs < 1e-4, "\(label) P/A closure too large: \(ex.closureMaxAbs)")

            var ambLeak = 0.0, dryLeak = 0.0
            let axl = Array(p.ambientOnly.xL.prefix(n)), axr = Array(p.ambientOnly.xR.prefix(n))
            let dxl = Array(p.dryOnly.xL.prefix(n)), dxr = Array(p.dryOnly.xR.prefix(n))
            let ambInE = SpatialSignalDSP.energy(axl) + SpatialSignalDSP.energy(axr)
            let dryInE = SpatialSignalDSP.energy(dxl) + SpatialSignalDSP.energy(dxr)
            if let ab = makeStereoBuffer(axl, axr, rate: rate, count: n),
               let ea = extractPA(settings: s, stereo: ab) {
                ambLeak = 10 * log10(max(1e-30, SpatialSignalDSP.energy(ea.pL) + SpatialSignalDSP.energy(ea.pR)) / max(1e-30, ambInE))
            }
            if let db = makeStereoBuffer(dxl, dxr, rate: rate, count: n),
               let ed = extractPA(settings: s, stereo: db) {
                dryLeak = 10 * log10(max(1e-30, SpatialSignalDSP.energy(ed.aL) + SpatialSignalDSP.energy(ed.aR)) / max(1e-30, dryInE))
            }
            try check(ambLeak.isFinite && dryLeak.isFinite && ambLeak < 0 && dryLeak < 0, "\(label) purity leaks must be negative: amb=\(ambLeak), dry=\(dryLeak)")

            var bypass = s
            bypass.adaptiveAmbientBlend = 0
            try check(!bypass.hasPA, "blend=0 must disable hasPA")
            if let bbuf = makeStereoBuffer(xl, xr, rate: rate, count: n), let bex = extractPA(settings: bypass, stereo: bbuf) {
                let maxBypassDiff = zip(bex.pL, xl).map { abs($0 - $1) }.max() ?? 1
                try check(!bex.isActivePA && bex.closureMaxAbs == 0 && maxBypassDiff < 1e-6, "blend=0 extraction must bypass cleanly (maxDiff \(maxBypassDiff))")
            } else {
                throw SelfTestError.failed("blend=0 bypass extraction returned nil")
            }
            logs.append(String(format: "%@ P/A closure max %.3e (<1e-4), purity leak ratios amb %.2f dB / dry %.2f dB OK", label, ex.closureMaxAbs, ambLeak, dryLeak))
        }

        return logs
    }
}
