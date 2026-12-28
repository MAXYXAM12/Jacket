import Foundation
import JacketCore

private final class FBuf {
    let ptr: UnsafeMutablePointer<Float>
    let count: Int
    init(count: Int, fill: (Int) -> Float = { _ in 0 }) {
        self.count = count
        ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(1, count))
        for i in 0..<count { ptr[i] = fill(i) }
    }
    deinit { ptr.deallocate() }
    var array: [Float] { Array(UnsafeBufferPointer(start: ptr, count: count)) }
    var doubleArray: [Double] { array.map(Double.init) }
}

private struct PAScene {
    let name: String
    let pl: [Float]
    let pr: [Float]
    let al: [Float]
    let ar: [Float]
    let l: [Float]
    let r: [Float]
    let evalLo: Int
    let evalHi: Int
}

private struct RNG64 {
    var s: UInt64
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 11) & ((1 << 53) - 1))/Double(1 << 53)*2 - 1
    }
}

private func makeScene(_ kind: Int, seed: UInt64, rate: Double = 48_000, seconds: Double = 10) -> PAScene {
    let n = Int(rate*seconds)
    var rng = RNG64(s: seed &+ UInt64(kind &* 7919) &+ 0x9E3779B97F4A7C15)
    var pl = [Float](repeating: 0, count: n), pr = [Float](repeating: 0, count: n)
    var al = [Float](repeating: 0, count: n), ar = [Float](repeating: 0, count: n)

    // Ambient generator: pink-ish decorrelated pair with ILD in dB (positive = right louder).
    func fillAmbient(rng: inout RNG64, ildStart: Double, ildEnd: Double, coherence: Double, gain: Double) {
        var lpL1 = 0.0, lpR1 = 0.0, lpL2 = 0.0, lpR2 = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let f = t/(seconds - 1)
            let ildDb = ildStart + (ildEnd - ildStart)*f
            let ratio = pow(10, ildDb/10)
            let gL = gain*sqrt(1/(1 + ratio)), gR = gain*sqrt(ratio/(1 + ratio))
            let n1 = rng.next(), n2 = rng.next(), n3 = rng.next()
            lpL1 = 0.86*lpL1 + 0.14*n1; lpL2 = 0.94*lpL2 + 0.06*n1
            lpR1 = 0.86*lpR1 + 0.14*n2; lpR2 = 0.94*lpR2 + 0.06*n3
            let pinkL = 1.8*(0.45*lpL1 + 0.55*lpL2), pinkR = 1.8*(0.45*lpR1 + 0.55*lpR2)
            let shared = 0.55*n3
            al[i] = Float(gL*(coherence*pinkL + sqrt(max(0, 1 - coherence*coherence))*n1)*0.55 + coherence*shared*gL*0.2)
            ar[i] = Float(gR*(coherence*pinkR + sqrt(max(0, 1 - coherence*coherence))*n2)*0.55 + coherence*shared*gR*0.2)
        }
    }
    func panGains(_ azDeg: Double) -> (Double, Double) {
        let a = (azDeg)*Double.pi/180
        return (cos(Double.pi/4 - a), sin(Double.pi/4 - a))
    }

    switch kind {
    case 1: // Center-ish moving formant vocal + diffuse ambience (PAR ~ +2 dB)
        fillAmbient(rng: &rng, ildStart: 1.5, ildEnd: 1.5, coherence: 0.35, gain: 0.11)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let f0 = 132 + 9*sin(2*Double.pi*5.1*t) + 6*sin(2*Double.pi*0.55*t)
            phase += 2*Double.pi*f0/rate
            var v = 0.0
            for h in 1...14 {
                let hf = Double(h)*f0
                let e1 = exp(-pow((hf - 520)/190, 2)), e2 = exp(-pow((hf - 1480)/260, 2))*0.65
                let e3 = exp(-pow((hf - 2550)/380, 2))*0.3, roll = 1/pow(Double(h), 1.15)
                v += (e1 + e2 + e3)*roll*sin(Double(h)*phase + Double(h)*0.3)
            }
            let syll = 0.45 + 0.55*pow(max(0, sin(2*Double.pi*3.2*t)), 0.7)
            let breath = rng.next()*0.025
            let (gl, gr) = panGains(-8 + 14*sin(2*Double.pi*0.21*t))
            let s = (v*0.55 + breath)*syll*0.28
            pl[i] = Float(s*gl); pr[i] = Float(s*gr)
        }
    case 2: // Hard-left dry + reverse right-heavy ambient ILD (+8 dB)
        fillAmbient(rng: &rng, ildStart: 8, ildEnd: 8, coherence: 0.3, gain: 0.13)
        let (gl, gr) = panGains(-68)
        for i in 0..<n {
            let t = Double(i)/rate
            let f0 = 98 + 5*sin(2*Double.pi*4.6*t)
            let env = 0.6 + 0.4*sin(2*Double.pi*2.1*t)
            let s = (sin(2*Double.pi*f0*t)*0.6 + sin(4*Double.pi*f0*t)*0.25 + sin(6*Double.pi*f0*t + 0.4)*0.2 + rng.next()*0.08)*env*0.34
            pl[i] = Float(s*gl); pr[i] = Float(s*gr)
        }
    case 3: // Two independent dry sources (left pluck + right harmonic string) + ambience
        fillAmbient(rng: &rng, ildStart: -2, ildEnd: -2, coherence: 0.4, gain: 0.10)
        let (gl1, gr1) = panGains(-42), (gl2, gr2) = panGains(50)
        var ph2 = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let local = t.truncatingRemainder(dividingBy: 0.75)
            let env1 = exp(-local*7.5)*(1 - exp(-local*400))
            let s1 = (sin(2*Double.pi*220*local) + 0.5*sin(2*Double.pi*440*local) + 0.3*sin(2*Double.pi*660*local))*env1*0.26
            let f2 = 330 + 7*sin(2*Double.pi*4.2*t)
            ph2 += 2*Double.pi*f2/rate
            let s2 = (sin(ph2)*0.6 + sin(2*ph2)*0.25 + sin(3*ph2)*0.15)*(0.55 + 0.45*sin(2*Double.pi*0.9*t))*0.24
            pl[i] = Float(s1*gl1 + s2*gl2); pr[i] = Float(s1*gr1 + s2*gr2)
        }
    case 4: // Drums (random transients) + bass line + diffuse room bed
        fillAmbient(rng: &rng, ildStart: -1, ildEnd: -1, coherence: 0.45, gain: 0.11)
        let beat = 60.0/112.0
        var hpPrev = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let bt = t.truncatingRemainder(dividingBy: beat)
            let kf = 48 + 105*exp(-bt*38)
            let kick = sin(2*Double.pi*kf*bt)*exp(-bt*10.5)*(t.truncatingRemainder(dividingBy: 2*beat) < 1.2 ? 1.0 : 0.0)
            let sb = (t + beat*0.5).truncatingRemainder(dividingBy: 2*beat)
            let nz = rng.next()
            let hp = nz - hpPrev; hpPrev = nz*0.92
            let snare = (nz*0.7 + hp*0.5)*exp(-sb*24)*0.5
            let (kL, kR) = panGains(kick != 0 ? -10 : 12)
            let sKick = kick*0.52
            let sSnare = snare*0.24
            let bassF: Double = (Int(t/1.07) % 2 == 0) ? 65.41 : 82.41
            let bEnv = 0.65 + 0.35*sin(2*Double.pi*2.6*t)
            let bass = (sin(2*Double.pi*bassF*t) + 0.35*sin(4*Double.pi*bassF*t))*bEnv*0.22
            pl[i] = Float(sKick*kL + sSnare*0.62 + bass*0.707)
            pr[i] = Float(sKick*kR + sSnare*0.72 + bass*0.707)
        }
    case 5: // ITD / ICTD delayed stereo dry (0.34 ms delay + small ILD) + ambience
        fillAmbient(rng: &rng, ildStart: -3, ildEnd: -3, coherence: 0.35, gain: 0.115)
        let delaySamples = 0.00034*rate // 16.32 samples
        let (gl, gr) = panGains(22)
        var mono = [Double](repeating: 0, count: n)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let f0 = 180 + 18*sin(2*Double.pi*1.7*t)
            phase += 2*Double.pi*f0/rate
            mono[i] = (sin(phase) + 0.55*sin(2*phase) + 0.3*sin(3*phase) + 0.2*rng.next())*(0.6 + 0.4*sin(2*Double.pi*2.7*t))*0.28
        }
        for i in 0..<n {
            let idx = Double(i) - delaySamples
            let j = Int(floor(idx)), frac = idx - Double(j)
            let rVal = (j >= 0 && j < n - 1) ? mono[j]*(1 - frac) + mono[j + 1]*frac : 0
            pl[i] = Float(mono[i]*gl*0.78); pr[i] = Float(rVal*gr*1.08)
        }
    case 6: // Moving primary pan + time-varying ambient ILD (-7 to +7 dB)
        fillAmbient(rng: &rng, ildStart: -7, ildEnd: 7, coherence: 0.35, gain: 0.12)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i)/rate
            let az = -52*cos(2*Double.pi*t/seconds)
            let (gl, gr) = panGains(az)
            let f0 = 156 + 11*sin(2*Double.pi*4.8*t)
            phase += 2*Double.pi*f0/rate
            let s = (sin(phase)*0.6 + 0.3*sin(2*phase + 0.2) + 0.18*sin(3*phase) + 0.05*rng.next())*0.3
            pl[i] = Float(s*gl); pr[i] = Float(s*gr)
        }
    case 7: // Pure ambient bed (purity test)
        fillAmbient(rng: &rng, ildStart: 5, ildEnd: -4, coherence: 0.35, gain: 0.15)
    case 8: // Pure dry (purity test)
        var phase = 0.0
        let (gl, gr) = panGains(24)
        for i in 0..<n {
            let t = Double(i)/rate
            let f0 = 148 + 8*sin(2*Double.pi*4.4*t)
            phase += 2*Double.pi*f0/rate
            let s = (sin(phase) + 0.45*sin(2*phase) + 0.2*sin(3*phase))*(0.5 + 0.5*sin(2*Double.pi*3.1*t))*0.3
            pl[i] = Float(s*gl); pr[i] = Float(s*gr)
        }
    default: break
    }
    var l = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n)
    for i in 0..<n { l[i] = pl[i] + al[i]; r[i] = pr[i] + ar[i] }
    let trim = Int(rate*1.0)
    return PAScene(name: "", pl: pl, pr: pr, al: al, ar: ar, l: l, r: r, evalLo: trim, evalHi: n - trim)
}

private let sceneNames: [Int: String] = [
    1: "S1居中/移动人声+扩散环境",
    2: "S2硬偏左+反向ILD环境",
    3: "S3双独立干声源+环境",
    4: "S4鼓组瞬态+贝斯+房间",
    5: "S5 ITD时延声像(0.34ms)+环境",
    6: "S6声像移动+环境ILD漂移"
]

private struct ModelRunOutput {
    let pl: [Double], pr: [Double], al: [Double], ar: [Double]
}

private typealias PAModelRunner = (UnsafePointer<Float>, UnsafePointer<Float>,
    UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>,
    UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Bool

private func executeRunner(_ runner: PAModelRunner, scene: PAScene) -> ModelRunOutput? {
    let n = scene.l.count
    let lb = FBuf(count: n, fill: { scene.l[$0] }), rb = FBuf(count: n, fill: { scene.r[$0] })
    let pl = FBuf(count: n), pr = FBuf(count: n), al = FBuf(count: n), ar = FBuf(count: n)
    let ok = runner(lb.ptr, rb.ptr, pl.ptr, pr.ptr, al.ptr, ar.ptr, n)
    guard ok else { return nil }
    return ModelRunOutput(pl: pl.doubleArray, pr: pr.doubleArray, al: al.doubleArray, ar: ar.doubleArray)
}

private struct SceneScores {
    let meanSdr: Double      // 0.5*(P-SDR + A-SDR) — primary ranking metric (higher better)
    let pSdr: Double
    let aSdr: Double
    let lsrAP: Double        // LSR ambient->primary dB (lower better)
    let lsrPA: Double        // LSR primary->ambient dB (lower better)
    let alpha: Double        // LS target projection gain (closer to 1 = less dry gain change)
    let closureMax: Double   // max |(pHat+aHat) - x|
}

private func scoreScene(_ out: ModelRunOutput, scene: PAScene) -> SceneScores {
    let lo = scene.evalLo, hi = scene.evalHi
    var ep = 0.0, ea = 0.0, errP = 0.0, errA = 0.0, closure = 0.0
    var hpL = [Double](), hpR = [Double](), haL = [Double](), haR = [Double]()
    hpL.reserveCapacity(hi - lo); hpR.reserveCapacity(hi - lo)
    haL.reserveCapacity(hi - lo); haR.reserveCapacity(hi - lo)
    for i in lo..<hi {
        let pl = scene.pl[i], pr = scene.pr[i], al = scene.al[i], ar = scene.ar[i]
        let il = Double(pl + al), ir = Double(pr + ar)
        let plD = Double(pl), prD = Double(pr), alD = Double(al), arD = Double(ar)
        let dpl = out.pl[i] - plD, dpr = out.pr[i] - prD
        let dal = out.al[i] - alD, dar = out.ar[i] - arD
        ep += plD*plD + prD*prD
        ea += alD*alD + arD*arD
        errP += dpl*dpl + dpr*dpr
        errA += dal*dal + dar*dar
        closure = max(closure, abs(out.pl[i] + out.al[i] - il), abs(out.pr[i] + out.ar[i] - ir))
        hpL.append(out.pl[i]); hpR.append(out.pr[i])
        haL.append(out.al[i]); haR.append(out.ar[i])
    }
    let pSdr = 10*log10(max(1e-30, ep)/max(1e-30, errP))
    let aSdr = 10*log10(max(1e-30, ea)/max(1e-30, errA))
    var lsrAP = 0.0, lsrPA = 0.0, alpha = 0.0
    let ptL = Array(scene.pl[lo..<hi]).map(Double.init), ptR = Array(scene.pr[lo..<hi]).map(Double.init)
    let atL = Array(scene.al[lo..<hi]).map(Double.init), atR = Array(scene.ar[lo..<hi]).map(Double.init)
    if let rep = PrimaryAmbientErrorDecomposition.measure(pTrueL: ptL, pTrueR: ptR,
            aTrueL: atL, aTrueR: atR, pHatL: hpL, pHatR: hpR, aHatL: haL, aHatR: haR) {
        lsrAP = 10*log10(max(1e-30, rep.lsrAmbientIntoPrimaryRatio))
        lsrPA = 10*log10(max(1e-30, rep.lsrPrimaryIntoAmbientRatio))
        alpha = rep.primaryTargetProjectionGain
    }
    return SceneScores(meanSdr: 0.5*(pSdr + aSdr), pSdr: pSdr, aSdr: aSdr,
                       lsrAP: lsrAP, lsrPA: lsrPA, alpha: alpha, closureMax: closure)
}

private func purityScores(_ out: ModelRunOutput, scene: PAScene) -> (falsePrimaryOrLeak: Double, targetKeep: Double) {
    let lo = scene.evalLo, hi = scene.evalHi
    var epHat = 0.0, eaHat = 0.0, eIn = 0.0
    for i in lo..<hi {
        epHat += out.pl[i]*out.pl[i] + out.pr[i]*out.pr[i]
        eaHat += out.al[i]*out.al[i] + out.ar[i]*out.ar[i]
        eIn += Double(scene.l[i])*Double(scene.l[i]) + Double(scene.r[i])*Double(scene.r[i])
    }
    if scene.pl.reduce(0, +) == 0 && scene.pr.reduce(0, +) == 0 {
        // Ambient-only: falsePrimary ratio = E_pHat / E_input, targetKeep = E_aHat / E_in.
        return (epHat/max(1e-30, eIn), eaHat/max(1e-30, eIn))
    }
    // Dry-only: falsePrimaryOrLeak = E_aHat / E_input, targetKeep = E_pHat / E_input.
    return (eaHat/max(1e-30, eIn), epHat/max(1e-30, eIn))
}

private func baselineRunners() -> [(String, PAModelRunner)] {
    let cfg = SpatialPrepConfig(settings: SpatialSettings())
    let fs = 48_000.0
    let classic: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let p = PrimaryAmbientProcessor(sampleRate: fs, stabilizeCenter: cfg.stabilizeCenter) else { return false }
        return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    let robust: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let p = EnhancedPrimaryAmbientProcessor(sampleRate: fs,
            transientProtection: cfg.primaryTransientProtection, bassProtection: cfg.primaryBassProtection,
            imbalanceConstraint: cfg.primaryImbalanceConstraint, stabilizeCenter: cfg.stabilizeCenter) else { return false }
        return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    let v1: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let p = ModelPrimaryAmbientProcessor(sampleRate: fs,
            transientProtection: cfg.primaryTransientProtection, bassProtection: cfg.primaryBassProtection,
            ambientLearning: cfg.primaryAmbientLearning, imagePreservation: cfg.primaryImagePreservation,
            focus: cfg.refine ? 0 : cfg.effectiveFocus, statisticalShrinkage: cfg.primaryStatisticalShrinkage,
            stabilizeCenter: cfg.stabilizeCenter, multiResolution: cfg.multiResolution,
            covarianceStrength: cfg.covarianceStrength, confidenceProtection: cfg.confidenceProtection,
            stateSpacePrior: cfg.stateSpacePrior) else { return false }
        return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    let e4: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let p = PosteriorPrimaryAmbientProcessor(sampleRate: fs,
            transientProtection: cfg.primaryTransientProtection, bassProtection: cfg.primaryBassProtection,
            ambientLearning: cfg.primaryAmbientLearning, imagePreservation: cfg.primaryImagePreservation,
            statisticalShrinkage: cfg.primaryStatisticalShrinkage, stabilizeCenter: cfg.stabilizeCenter) else { return false }
        return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    let e5: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let p = PriorGuidedAPESProcessor(sampleRate: fs,
            transientProtection: cfg.primaryTransientProtection, bassProtection: cfg.primaryBassProtection,
            ambientLearning: cfg.primaryAmbientLearning, imagePreservation: cfg.primaryImagePreservation, statisticalShrinkage: cfg.primaryStatisticalShrinkage,
            stabilizeCenter: cfg.stabilizeCenter) else { return false }
        return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    return [
        ("直通P=x", { l, r, pl, pr, _, _, n in
            for i in 0..<n { pl[i] = l[i]; pr[i] = r[i] }
            return true
        }),
        ("全给A(P=0,A=x)", { l, r, pl, pr, al, ar, n in
            for i in 0..<n { pl[i] = 0; pr[i] = 0; al[i] = l[i]; ar[i] = r[i] }
            return true
        }),
        ("经典PCA", classic),
        ("稳健Wiener", robust),
        ("协方差v1(默认)", v1),
        ("后验E4", e4),
        ("先验APES E5", e5)
    ]
}

private func protoRunner(_ family: Int, options: ImprovedPAOptions) -> PAModelRunner {
    let fs = 48_000.0
    return { l, r, pl, pr, al, ar, n in
        switch family {
        case 0:
            guard let m = ExactV1ReplicaPAModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        case 1:
            guard let m = PrewhitenedPowerWienerPAModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        case 2:
            guard let m = MVDRHybridPAModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        default:
            guard let m = AdaptiveAmbientPAModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        }
    }
}

private func baseProtoOptions() -> ImprovedPAOptions {
    let cfg = SpatialPrepConfig(settings: SpatialSettings())
    var o = ImprovedPAOptions()
    o.ambientLearning = cfg.primaryAmbientLearning
    o.transientProtection = cfg.primaryTransientProtection
    o.bassProtection = cfg.primaryBassProtection
    o.imagePreservation = cfg.primaryImagePreservation
    o.statisticalShrinkage = cfg.primaryStatisticalShrinkage
    o.stabilizeCenter = cfg.stabilizeCenter
    return o
}

private func candidateGrids() -> [(Int, String, [ImprovedPAOptions])] {
    let base = baseProtoOptions()
    var g1 = [ImprovedPAOptions]()
    for bias in [1.4, 2.0, 2.6, 3.2, 3.8] {
        for ip in [0.2, 0.4, 0.6, 0.8] {
            var o = base; o.ambientScaleBias = bias; o.imagePreservation = ip
            g1.append(o)
        }
    }
    var g2 = [ImprovedPAOptions]()
    for ipA in [0.0, 0.2, 0.45] {
        for bias in [1.6, 2.2, 2.8] {
            for ip in [0.3, 0.55] {
                var o = base; o.ipAdapt = ipA; o.ambientScaleBias = bias; o.imagePreservation = ip
                g2.append(o)
            }
        }
    }
    var g3 = [ImprovedPAOptions]()
    for la in [0.0, 0.5, 1.0] {
        for bias in [1.6, 2.2, 2.8] {
            for ip in [0.35, 0.6] {
                var o = base; o.localAdaptation = la; o.ambientScaleBias = bias; o.imagePreservation = ip
                o.localTimeConstant = 0.35
                g3.append(o)
            }
        }
    }
    return [(1, "P1参数化协方差Wiener", g1), (2, "P2相干自适应像保", g2), (3, "P3局部环境自适应", g3)]
}

private func sdrMetricPreflight() throws {
    // 1. Full Gram-role metric self-test + parametric Wiener contraction algebra test.
    try checkPAMetricSelfTest()
    try expect(ImprovedPAAlgebraChecks.run(), "ImprovedPA parametric Wiener algebra check failed (non-contractive or bad inverse)")

    // 2. Exact analytic SDR and LSR identities on known Float arrays.
    let n = 32_768
    var rng = RNG64(s: 0xC0FFEE)
    var pl = [Float](repeating: 0, count: n), pr = [Float](repeating: 0, count: n)
    var al = [Float](repeating: 0, count: n), ar = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i)/48000
        pl[i] = Float(0.4*sin(2*Double.pi*300*t)*sin(2*Double.pi*3*t)) + Float(0.05*rng.next())
        pr[i] = Float(0.3*sin(2*Double.pi*300*t + 0.3)*sin(2*Double.pi*3*t)) + Float(0.04*rng.next())
        al[i] = Float(0.25*rng.next()); ar[i] = Float(0.2*rng.next())
    }
    let alpha = 0.5
    let lMix = (0..<n).map { Float(pl[$0] + al[$0]) }, rMix = (0..<n).map { Float(pr[$0] + ar[$0]) }
    // Complementary pHat = alpha*p, aHat = x - pHat.
    let out = ModelRunOutput(
        pl: (0..<n).map { Double(pl[$0])*alpha },
        pr: (0..<n).map { Double(pr[$0])*alpha },
        al: (0..<n).map { Double(lMix[$0]) - Double(pl[$0])*alpha },
        ar: (0..<n).map { Double(rMix[$0]) - Double(pr[$0])*alpha })
    let sc = scoreScene(out, scene: PAScene(name: "m", pl: pl, pr: pr, al: al, ar: ar,
                                            l: lMix, r: rMix, evalLo: 0, evalHi: n))
    let expPSdr = -20*log10(1 - alpha)
    try expect(abs(sc.pSdr - expPSdr) < 1e-6, "P-SDR analytic mismatch: \(sc.pSdr) vs \(expPSdr)")
    var ea = 0.0, errE = 0.0, ep = 0.0
    for i in 0..<n {
        ep += Double(pl[i])*Double(pl[i]) + Double(pr[i])*Double(pr[i])
        ea += Double(al[i])*Double(al[i]) + Double(ar[i])*Double(ar[i])
        let el = out.al[i] - Double(al[i]), er = out.ar[i] - Double(ar[i])
        errE += el*el + er*er
    }
    try expect(abs(sc.aSdr - 10*log10(ea/errE)) < 1e-9, "A-SDR exact mismatch")
    // Since pHat is exactly alpha*pTrue (no ambient component), partial LS beta must be ~0
    // and LSR A->P (energy ratio) < 1e-18; alpha projection gain must equal 0.5.
    try expect(sc.lsrAP < -180.0, "LSR A->P should be < -180 dB for pure scaled target, got \(sc.lsrAP)")
    try expect(abs(sc.alpha - alpha) < 1e-9, "alpha recovery wrong: \(sc.alpha)")
    try expect(sc.closureMax < 1e-5, "complementary closure failed: \(sc.closureMax)")

    // Pure target scaling pHat = 0.5*p with NO ambient in P gives LSR A->P = 0, yet P-SDR is only 6.02 dB.
    // That proves SDR and LSR measure DIFFERENT things (LS alone ignores amplitude error if LS re-fits u;
    // here direct P-SDR catches the 6 dB shrinkage that scale-free DSR ignores). Both must be reported together.
    // Verify scoreScene's meanSdr equals 0.5*(pSdr+aSdr) and differs from energy-weighted
    // Joint SDR = 10*log10((Ep+Ea)/(2*err)) by a scene-only constant across error levels.
    let out2 = ModelRunOutput(
        pl: (0..<n).map { Double(pl[$0])*0.8 },
        pr: (0..<n).map { Double(pr[$0])*0.8 },
        al: (0..<n).map { Double(lMix[$0]) - Double(pl[$0])*0.8 },
        ar: (0..<n).map { Double(rMix[$0]) - Double(pr[$0])*0.8 })
    let sc2 = scoreScene(out2, scene: PAScene(name: "m2", pl: pl, pr: pr, al: al, ar: ar,
                                              l: lMix, r: rMix, evalLo: 0, evalHi: n))
    var errE2 = 0.0
    for i in 0..<n {
        let el = out2.al[i] - Double(al[i]), er = out2.ar[i] - Double(ar[i])
        errE2 += el*el + er*er
    }
    func sdrJoint(_ e: Double) -> Double { 10*log10((ep + ea)/(2*e)) }
    let constDiff1 = sc.meanSdr - sdrJoint(errE)
    let constDiff2 = sc2.meanSdr - sdrJoint(errE2)
    try expect(abs(constDiff1 - constDiff2) < 1e-9, "SDR_mean vs SDR_joint rank-equivalence failed: \(constDiff1) vs \(constDiff2)")
    try expect(abs(sc.meanSdr - 0.5*(sc.pSdr + sc.aSdr)) < 1e-12 && sc.pSdr < sc2.pSdr && sc.aSdr < sc2.aSdr,
               "SDR ordering/monotonicity check failed: sc=\(sc.pSdr)/\(sc.aSdr) sc2=\(sc2.pSdr)/\(sc2.aSdr)")
    print(String(format: "PASS SDR preflight: alpha=0.5 P-SDR=%.4f dB exact, alpha=0.8 P-SDR=%.4f/A-SDR=%.4f, LSR A->P=%.1f dB, α=%.9f, closure=%.2e",
                 sc.pSdr, sc2.pSdr, sc2.aSdr, sc.lsrAP, sc.alpha, sc.closureMax))
}

private let frozenOptionsPath = "/tmp/jacket-pa-frozen-options.json"

private struct FrozenRecord {
    let family: Int
    let name: String
    let options: ImprovedPAOptions

    func toDict() -> [String: Any] {
        let o = options
        return [
            "family": family, "name": name,
            "ambientLearning": o.ambientLearning, "transientProtection": o.transientProtection,
            "bassProtection": o.bassProtection, "statisticalShrinkage": o.statisticalShrinkage,
            "stabilizeCenter": o.stabilizeCenter, "powerCompensation": o.powerCompensation,
            "imagePreservation": o.imagePreservation, "generalizedDirection": o.generalizedDirection,
            "mvdrBlend": o.mvdrBlend,
            "localAdaptation": o.localAdaptation, "localTimeConstant": o.localTimeConstant,
            "ambientScaleBias": o.ambientScaleBias, "keepScale": o.keepScale,
            "centerKeepWeight": o.centerKeepWeight, "ipAdapt": o.ipAdapt
        ]
    }

    static func fromDict(_ d: [String: Any]) throws -> FrozenRecord {
        guard let family = d["family"] as? Int, let name = d["name"] as? String else {
            throw CheckError(message: "Malformed frozen dict")
        }
        func num(_ k: String) -> Double {
            if let v = d[k] as? Double { return v }
            if let v = d[k] as? Int { return Double(v) }
            return 0
        }
        var o = ImprovedPAOptions()
        o.ambientLearning = num("ambientLearning")
        o.transientProtection = num("transientProtection")
        o.bassProtection = num("bassProtection")
        o.statisticalShrinkage = num("statisticalShrinkage")
        o.stabilizeCenter = d["stabilizeCenter"] as? Bool ?? false
        o.powerCompensation = num("powerCompensation")
        o.imagePreservation = num("imagePreservation")
        o.generalizedDirection = num("generalizedDirection")
        o.mvdrBlend = num("mvdrBlend")
                o.localAdaptation = num("localAdaptation")
        o.localTimeConstant = num("localTimeConstant")
        o.ambientScaleBias = num("ambientScaleBias")
        o.keepScale = num("keepScale")
        o.centerKeepWeight = num("centerKeepWeight")
        o.ipAdapt = num("ipAdapt")
        return FrozenRecord(family: family, name: name, options: o)
    }
}

private func describeOpts(_ o: ImprovedPAOptions) -> String {
    String(format: "pc=%.2f ip=%.2f ipA=%.2f mv=%.2f la=%.2f tc=%.2f bias=%.2f ks=%.2f ckw=%.2f",
           o.powerCompensation, o.imagePreservation, o.ipAdapt, o.mvdrBlend,
           o.localAdaptation, o.localTimeConstant, o.ambientScaleBias, o.keepScale, o.centerKeepWeight)
}

/// Phase 1 (development only): tune candidate hyperparameters on dev seeds; never touches held-out seeds.
func runPAImprovedDev() throws {
    try sdrMetricPreflight()
    let devSeeds: [UInt64] = [0xD001, 0xD002]
    var devScenes = [PAScene]()
    for kind in 1...6 {
        for s in devSeeds { devScenes.append(makeScene(kind, seed: s)) }
    }
    let v1Runner = baselineRunners().first { $0.0 == "协方差v1(默认)" }!.1
    var v1DevScores = [SceneScores]()
    for sc in devScenes {
        let out = try require(executeRunner(v1Runner, scene: sc), "v1 dev nil")
        v1DevScores.append(scoreScene(out, scene: sc))
    }
    let v1Mean = v1DevScores.reduce(0) { $0 + $1.meanSdr }/Double(v1DevScores.count)
    let v1LsrAP = v1DevScores.map(\.lsrAP).reduce(0, +)/Double(v1DevScores.count)
    let v1LsrPA = v1DevScores.map(\.lsrPA).reduce(0, +)/Double(v1DevScores.count)
    print(String(format: "\n=== DEV SET (2 seeds × 6 scenes = 12 instances): v1 SDR_mean=%.3f dB, LSR A->P=%.2f, LSR P->A=%.2f ===",
                 v1Mean, v1LsrAP, v1LsrPA))
    for kind in 1...6 {
        var m = 0.0
        for s in 0..<2 { m += v1DevScores[(kind - 1)*2 + s].meanSdr }
        print(String(format: "  v1 dev %@: SDR_mean=%.3f dB", sceneNames[kind] ?? "", m/2))
    }

    // Equivalence control: neutral backbone replica on SpatialSTFTCore MUST match production v1 (<0.05 dB).
    let replicaRunner = protoRunner(0, options: baseProtoOptions())
    var maxReplicaDiff = 0.0, maxReplicaArrayDiff = 0.0
    for (i, sc) in devScenes.enumerated() {
        let out = try require(executeRunner(replicaRunner, scene: sc), "replica nil")
        let v1Out = try require(executeRunner(v1Runner, scene: sc), "v1 nil")
        let s = scoreScene(out, scene: sc)
        maxReplicaDiff = max(maxReplicaDiff, abs(s.meanSdr - v1DevScores[i].meanSdr))
        for j in sc.evalLo..<sc.evalHi {
            maxReplicaArrayDiff = max(maxReplicaArrayDiff, abs(out.pl[j] - v1Out.pl[j]), abs(out.pr[j] - v1Out.pr[j]))
        }
    }
    print(String(format: "Backbone equivalence control (neutral replica vs production v1 on 12 dev instances): max |ΔSDR_mean| = %.5f dB, max |sample diff| = %.2e",
                 maxReplicaDiff, maxReplicaArrayDiff))
    try expect(maxReplicaDiff < 0.05, "Backbone replica deviates from production v1 by \(maxReplicaDiff) dB — abort before tuning")

    print("\nDEV 现有模型基线概览：")
    for (name, r) in baselineRunners() {
        var ms = 0.0, la = 0.0, lp = 0.0
        for sc in devScenes {
            let out = try require(executeRunner(r, scene: sc), "baseline dev nil")
            let s = scoreScene(out, scene: sc)
            ms += s.meanSdr; la += s.lsrAP; lp += s.lsrPA
        }
        let n = Double(devScenes.count)
        print(String(format: "  %@: SDR_mean=%.3f dB, LSR A->P=%.2f dB, LSR P->A=%.2f dB", name, ms/n, la/n, lp/n))
    }

    var frozen = [FrozenRecord]()
    for (fam, label, grid) in candidateGrids() {
        var rows: [(idx: Int, meanGain: Double, meanSdr: Double, winFrac: Double, lsrAP: Double, lsrPA: Double, worstDrop: Double, meanAlpha: Double, opts: ImprovedPAOptions)] = []
        for (idx, opts) in grid.enumerated() {
            let runner = protoRunner(fam, options: opts)
            var gains = [Double](), lsrA = [Double](), lsrP = [Double](), wins = 0
            var sdrSum = 0.0, worstDrop = Double.infinity, alphaSum = 0.0
            for (i, sc) in devScenes.enumerated() {
                guard let out = executeRunner(runner, scene: sc) else { throw CheckError(message: "dev run failed") }
                let s = scoreScene(out, scene: sc)
                let g = s.meanSdr - v1DevScores[i].meanSdr
                gains.append(g); sdrSum += s.meanSdr
                lsrA.append(s.lsrAP); lsrP.append(s.lsrPA); alphaSum += s.alpha
                if g > 0 { wins += 1 }
                worstDrop = min(worstDrop, g)
            }
            rows.append((idx, gains.reduce(0, +)/Double(gains.count), sdrSum/Double(devScenes.count),
                         Double(wins)/Double(devScenes.count), lsrA.reduce(0, +)/Double(lsrA.count),
                         lsrP.reduce(0, +)/Double(lsrP.count), worstDrop, alphaSum/Double(devScenes.count), opts))
        }
        rows.sort { a, b in
            if abs(a.meanGain - b.meanGain) > 0.01 { return a.meanGain > b.meanGain }
            return a.lsrAP < b.lsrAP
        }
        print("\nDEV \(label) 参数搜索（前 5 名；按 mean ΔSDR 排序）：")
        print("idx | ΔSDR(vs v1) | SDR_mean | 胜率 | LSR A->P | LSR P->A | 最差Δ | α | 参数")
        for r in rows.prefix(5) {
            print(String(format: "%2d | %+.3f | %.3f | %.0f%% | %.2f | %.2f | %+.3f | %.3f | %@",
                r.idx, r.meanGain, r.meanSdr, r.winFrac*100, r.lsrAP, r.lsrPA, r.worstDrop, r.meanAlpha, describeOpts(r.opts)))
        }
        // Also show bottom 1 for insight into failure mode.
        if let worst = rows.last {
            print(String(format: "  最差: idx=%d ΔSDR=%+.3f 参数=%@", worst.idx, worst.meanGain, describeOpts(worst.opts)))
        }
        // Pre-registered fidelity-constrained selection (computed purely on dev):
        // alpha in [0.80, 1.15], LSR P->A no worse than v1 - 1.5 dB (i.e. >= v1LsrPA - 1.5), worst scene drop >= -1.5 dB.
        let feasible = rows.filter { $0.meanAlpha >= 0.80 && $0.meanAlpha <= 1.15 && $0.lsrPA <= v1LsrPA + 1.5 && $0.worstDrop >= -1.5 }
        let uncons = rows[0]
        if fam == 1 {
            frozen.append(FrozenRecord(family: fam, name: "P1-纯SDR无约束最优", options: uncons.opts))
        }
        if let bestC = feasible.first {
            print(String(format: "  -> 保真约束最优: idx=%d ΔSDR=%+.3f α=%.3f LSR P->A=%.2f 最差Δ=%+.3f", bestC.idx, bestC.meanGain, bestC.meanAlpha, bestC.lsrPA, bestC.worstDrop))
            frozen.append(FrozenRecord(family: fam, name: label + "(保真约束)", options: bestC.opts))
        } else {
            print("  -> 无配置满足保真约束，退选 dev ΔSDR 最接近 0 且 α 最接近 1 的配置")
            let fallback = rows.sorted { abs($0.meanGain) < abs($1.meanGain) }.first!
            frozen.append(FrozenRecord(family: fam, name: label + "(无满足约束项)", options: fallback.opts))
        }
        // Per-scene dev gain of frozen top-1 vs v1 (diagnostic for mechanism understanding).
        let bestRunner = protoRunner(fam, options: frozen.last!.options)
        var sceneDelta = [Double](repeating: 0, count: 6)
        for (i, sc) in devScenes.enumerated() {
            let out = try require(executeRunner(bestRunner, scene: sc), "diag nil")
            let s = scoreScene(out, scene: sc)
            sceneDelta[i/2] += (s.meanSdr - v1DevScores[i].meanSdr)*0.5
        }
        print("  冻结保真配置 分场景开发集 ΔSDR: " + (1...6).map { String(format: "S%d=%+.2f", $0, sceneDelta[$0-1]) }.joined(separator: ", "))
    }
    let dicts = frozen.map { $0.toDict() }
    let data = try JSONSerialization.data(withJSONObject: dicts, options: [.prettyPrinted])
    try data.write(to: URL(fileURLWithPath: frozenOptionsPath))
    print("\nFrozen options saved to \(frozenOptionsPath). Held-out has NOT been run in this phase.")
}

/// Phase 2 (held-out only): reads frozen options, evaluates on 4 fresh seeds never used in dev.
func runPAImprovedHeldout() throws {
    try sdrMetricPreflight()
    guard let data = FileManager.default.contents(atPath: frozenOptionsPath),
          let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw CheckError(message: "Missing/invalid \(frozenOptionsPath); run --pa-improved-dev first.")
    }
    let frozen = try raw.map { try FrozenRecord.fromDict($0) }
    try expect(frozen.count == 4, "Expected 4 frozen records, got \(frozen.count)")
    for f in frozen {
        print("Frozen \(f.name): \(describeOpts(f.options))")
    }

    var models: [(String, PAModelRunner)] = baselineRunners()
    models.append(("v1同骨干复刻", protoRunner(0, options: baseProtoOptions())))
    for f in frozen { models.append((f.name, protoRunner(f.family, options: f.options))) }

    try reportPAComparison(models)
}

/// The six shipping/compatibility processors, without research prototypes or tuning files.
func runPAProductionComparison() throws {
    try checkPAMetricSelfTest()
    try sdrMetricPreflight()
    var models = baselineRunners()
    let p2: PAModelRunner = { l, r, pl, pr, al, ar, n in
        guard let model = ParametricWienerPAModel(sampleRate: 48_000) else { return false }
        return model.process(left: l, right: r, primaryLeft: pl, primaryRight: pr,
                             ambientLeft: al, ambientRight: ar, frameCount: n)
    }
    models.append(("参数化 Wiener P2", p2))
    try reportPAComparison(models)
}

private func reportPAComparison(_ models: [(String, PAModelRunner)]) throws {
    let heldSeeds: [UInt64] = [0x7001_1111, 0x7002_2222, 0x7003_3333, 0x7004_4444]
    var scenesByKind = [Int: [PAScene]]()
    for kind in 1...8 { scenesByKind[kind] = heldSeeds.map { makeScene(kind, seed: $0) } }

    var perModelAllScores = [[SceneScores]]()
    for m in models {
        var list = [SceneScores]()
        for kind in 1...6 {
            for sc in scenesByKind[kind]! {
                let out = try require(executeRunner(m.1, scene: sc), "run nil \(m.0)")
                let s = scoreScene(out, scene: sc)
                try expect(s.closureMax < 1e-5 && s.meanSdr.isFinite, "Closure violated on \(m.0): \(s.closureMax)")
                list.append(s)
            }
        }
        perModelAllScores.append(list)
    }

    let v1Idx = models.firstIndex { $0.0 == "协方差v1(默认)" }!
    let v1Flat = perModelAllScores[v1Idx].map(\.meanSdr)

    print("\n=== HELD-OUT 总表（4 个固定留出种子 × 6 场景 = 24 实例，参数已冻结） ===\n")
    print("| 模型 | 平均 SDR_mean ↑ | 平均 P-SDR ↑ | 平均 A-SDR ↑ | vs v1 配对Δ | 对v1胜场 | LSR A→P ↓ | LSR P→A ↓ | 平均 α | 最大互补误差 |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for mi in models.indices {
        let all = perModelAllScores[mi]
        let n = Double(all.count)
        let meanP = all.map(\.pSdr).reduce(0, +)/n
        let meanA = all.map(\.aSdr).reduce(0, +)/n
        let meanM = all.map(\.meanSdr).reduce(0, +)/n
        let meanLAP = all.map(\.lsrAP).reduce(0, +)/n
        let meanLPA = all.map(\.lsrPA).reduce(0, +)/n
        let meanAlpha = all.map(\.alpha).reduce(0, +)/n
        let maxCl = all.map(\.closureMax).max() ?? 0
        var diffSum = 0.0, wins = 0
        for k in 0..<all.count {
            let d = all[k].meanSdr - v1Flat[k]
            diffSum += d
            if d > 0.01 { wins += 1 }
        }
        print(String(format: "| %@ | %.3f | %.3f | %.3f | %+.3f | %d/24 | %.2f | %.2f | %.3f | %.2e |",
                     models[mi].0, meanM, meanP, meanA, diffSum/n, wins, meanLAP, meanLPA, meanAlpha, maxCl))
    }

    func printSceneTable(_ title: String, _ keyPath: KeyPath<SceneScores, Double>) {
        print("\n### \(title)\n")
        print("| 场景 | " + models.map(\.0).joined(separator: " | ") + " |")
        print("|---|" + models.map { _ in "---:" }.joined(separator: "|") + "|")
        for kind in 1...6 {
            var row = "| \(sceneNames[kind]!) |"
            for mi in models.indices {
                var s = 0.0
                for seedIdx in 0..<4 { s += perModelAllScores[mi][(kind - 1)*4 + seedIdx][keyPath: keyPath] }
                row += String(format: " %.3f |", s/4.0)
            }
            print(row)
        }
    }
    printSceneTable("分场景 SDR_mean 均值（4 种子平均，dB）", \.meanSdr)
    printSceneTable("分场景串扰 LSR A→P（环境漏进主声，dB，越负越好）", \.lsrAP)
    printSceneTable("分场景串扰 LSR P→A（干声漏进环境，dB，越负越好）", \.lsrPA)

    print("\n### 纯环境/纯干声专项（4 种子均值）\n")
    print("| 模型 | 纯环境误进主声能量比 ↓ | 纯环境保留率(目标1) ↑ | 纯干声漏进环境比 ↓ | 纯干声保留率(目标1) ↑ |")
    print("|---|---:|---:|---:|---:|")
    for m in models {
        var fp = 0.0, ak = 0.0, lk = 0.0, dk = 0.0
        for sc in scenesByKind[7]! {
            let out = try require(executeRunner(m.1, scene: sc), "purity A nil")
            let s = purityScores(out, scene: sc)
            fp += s.falsePrimaryOrLeak; ak += s.targetKeep
        }
        for sc in scenesByKind[8]! {
            let out = try require(executeRunner(m.1, scene: sc), "purity P nil")
            let s = purityScores(out, scene: sc)
            lk += s.falsePrimaryOrLeak; dk += s.targetKeep
        }
        print(String(format: "| %@ | %.4f | %.3f | %.4f | %.3f |", m.0, fp/4, ak/4, lk/4, dk/4))
    }

    print("\n### 计算耗时（12 s 音频、48 kHz、release 构建、串行测，预热 1 次取 5 次中位数）\n")
    print("| 模型 | 中位耗时 (s) | 实时倍速 (xRT) |")
    print("|---|---:|---:|")
    let longScene = makeScene(1, seed: 0xBEEF, seconds: 12)
    for m in models {
        _ = executeRunner(m.1, scene: longScene)
        var times = [Double]()
        for _ in 0..<5 {
            let t0 = Date().timeIntervalSinceReferenceDate
            _ = executeRunner(m.1, scene: longScene)
            times.append(Date().timeIntervalSinceReferenceDate - t0)
        }
        times.sort()
        print(String(format: "| %@ | %.3f | %.1fx |", m.0, times[2], 12.0/times[2]))
    }
}


// MARK: - Round 2: E5 + P2 merge experiments (fresh dev & fresh held-out seeds, wide PAR)

private func makeScenePAR(_ kind: Int, seed: UInt64, ambScaleDb: Double) -> PAScene {
    let base = makeScene(kind, seed: seed)
    let scale = Float(pow(10, ambScaleDb/20.0))
    let al = base.al.map { $0*scale }, ar = base.ar.map { $0*scale }
    var l = [Float](repeating: 0, count: al.count), r = [Float](repeating: 0, count: al.count)
    for i in al.indices { l[i] = base.pl[i] + al[i]; r[i] = base.pr[i] + ar[i] }
    return PAScene(name: "\(sceneNames[kind] ?? "")@amb\(String(format: "%+.0f", ambScaleDb))dB",
                   pl: base.pl, pr: base.pr, al: al, ar: ar, l: l, r: r,
                   evalLo: base.evalLo, evalHi: base.evalHi)
}

private func p2LastFrozenOptions() -> ImprovedPAOptions {
    var o = baseProtoOptions()
    o.imagePreservation = 0.55
    o.ipAdapt = 0.45
    o.ambientScaleBias = 1.6
    return o
}

private let e5FrozenPath = "/tmp/jacket-pa-e5merge-frozen.json"

private func e5MergeRunner(family: Int, options: ImprovedPAOptions) -> PAModelRunner {
    let fs = 48_000.0
    return { l, r, pl, pr, al, ar, n in
        switch family {
        case 90:
            // Equal-budget tuned E5 baseline.
            guard let p = PriorGuidedAPESProcessor(sampleRate: fs,
                transientProtection: options.transientProtection, bassProtection: options.bassProtection,
                ambientLearning: options.ambientLearning, statisticalShrinkage: options.statisticalShrinkage,
                stabilizeCenter: options.stabilizeCenter, priorTrust: options.e5PriorTrust) else { return false }
            return p.process(left: l, right: r, primaryLeft: pl, primaryRight: pr,
                             ambientLeft: al, ambientRight: ar, frameCount: n)
        case 10:
            guard let m = EMergeM0ControlModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        case 11:
            guard let m = EMergeE5ShareModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        default:
            guard let m = EMergeE5ShapeModel(sampleRate: fs, options: options) else { return false }
            return m.process(left: l, right: r, primaryLeft: pl, primaryRight: pr, ambientLeft: al, ambientRight: ar, frameCount: n)
        }
    }
}

private struct E5Frozen {
    let family: Int
    let name: String
    let options: ImprovedPAOptions

    func toDict() -> [String: Any] {
        [
            "family": family, "name": name,
            "ambientLearning": options.ambientLearning, "transientProtection": options.transientProtection,
            "bassProtection": options.bassProtection, "imagePreservation": options.imagePreservation,
            "statisticalShrinkage": options.statisticalShrinkage, "stabilizeCenter": options.stabilizeCenter,
            "ambientScaleBias": options.ambientScaleBias, "ipAdapt": options.ipAdapt,
            "shareShift": options.shareShift, "dirShapeWeight": options.dirShapeWeight,
            "e5PriorTrust": options.e5PriorTrust
        ]
    }

    static func fromDict(_ d: [String: Any]) throws -> E5Frozen {
        guard let family = d["family"] as? Int, let name = d["name"] as? String else {
            throw CheckError(message: "bad E5 frozen dict")
        }
        func num(_ k: String) -> Double {
            if let v = d[k] as? Double { return v }
            if let v = d[k] as? Int { return Double(v) }
            return 0
        }
        var o = ImprovedPAOptions()
        o.ambientLearning = num("ambientLearning")
        o.transientProtection = num("transientProtection")
        o.bassProtection = num("bassProtection")
        o.imagePreservation = num("imagePreservation")
        o.statisticalShrinkage = num("statisticalShrinkage")
        o.stabilizeCenter = d["stabilizeCenter"] as? Bool ?? true
        o.ambientScaleBias = num("ambientScaleBias")
        o.ipAdapt = num("ipAdapt")
        o.shareShift = num("shareShift")
        o.dirShapeWeight = num("dirShapeWeight")
        o.e5PriorTrust = num("e5PriorTrust")
        return E5Frozen(family: family, name: name, options: o)
    }
}

private func e5Describe(_ o: ImprovedPAOptions) -> String {
    String(format: "bias=%.2f shift=%.2f dirW=%.2f ip=%.2f ipA=%.2f trust=%.2f shrink=%.2f",
           o.ambientScaleBias, o.shareShift, o.dirShapeWeight, o.imagePreservation,
           o.ipAdapt, o.e5PriorTrust, o.statisticalShrinkage)
}

func runPAE5MergeDev() throws {
    try sdrMetricPreflight()
    let devSeeds: [UInt64] = [0xE500_1001, 0xE500_2002]
    var devScenes = [PAScene]()
    var devParOffsets = [Double]()
    var idxCounter = 0
    for kind in 1...6 {
        for off in [-6.0, 0.0, 6.0] {
            let sd = devSeeds[idxCounter % 2]
            devScenes.append(makeScenePAR(kind, seed: sd, ambScaleDb: off))
            devParOffsets.append(off)
            idxCounter += 1
        }
    }
    func meanOf(_ xs: [Double]) -> Double { xs.reduce(0.0) { $0 + $1 }/max(1.0, Double(xs.count)) }
    let v1Runner = baselineRunners().first { $0.0 == "协方差v1(默认)" }!.1
    var v1Scores = [SceneScores]()
    for sc in devScenes {
        let out = try require(executeRunner(v1Runner, scene: sc), "v1 dev nil")
        v1Scores.append(scoreScene(out, scene: sc))
    }
    let v1MeanM = meanOf(v1Scores.map { $0.meanSdr })
    let v1MeanLPA = meanOf(v1Scores.map { $0.lsrPA })
    print(String(format: "=== E5合并 开发集（全新种子 × PAR偏移 -6/0/+6 dB = 18 实例）：v1 SDR_mean=%.3f, LSR P->A=%.2f ===",
                 v1MeanM, v1MeanLPA))
    let p2StaticRunner = protoRunner(2, options: p2LastFrozenOptions())
    var p2StaticM = [Double]()
    for sc in devScenes {
        let out = try require(executeRunner(p2StaticRunner, scene: sc), "p2 dev nil")
        p2StaticM.append(scoreScene(out, scene: sc).meanSdr)
    }
    print(String(format: "静态P2冻结参考(dev): SDR_mean=%.3f (PAR -6/0/+6: %.3f / %.3f / %.3f)",
        meanOf(p2StaticM),
        meanOf(devParOffsets.indices.filter { devParOffsets[$0] == -6.0 }.map { p2StaticM[$0] }),
        meanOf(devParOffsets.indices.filter { devParOffsets[$0] == 0.0 }.map { p2StaticM[$0] }),
        meanOf(devParOffsets.indices.filter { devParOffsets[$0] == 6.0 }.map { p2StaticM[$0] })))

    // Fixed equal-budget tuned E5 config selected in prior dev pass (dev-only info).
    var e5Tuned = baseProtoOptions()
    e5Tuned.e5PriorTrust = 0.35
    e5Tuned.statisticalShrinkage = 0.9
    let e5TRunner = e5MergeRunner(family: 90, options: e5Tuned)
    var e5TunedSdr = [Double]()
    for sc in devScenes {
        e5TunedSdr.append(scoreScene(try require(executeRunner(e5TRunner, scene: sc), "e5t nil"), scene: sc).meanSdr)
    }
    print(String(format: "E5同预算调参参考(dev): SDR_mean=%.3f (vs v1 %+.3f)", meanOf(e5TunedSdr), meanOf(e5TunedSdr) - v1MeanM))

    // Pre-registered NON-NEUTRAL merge grids (shareShift != 0; M2 also dirShapeWeight != 0).
    var shareGrid = [ImprovedPAOptions]()
    for bias in [1.4, 1.8, 2.2] {
        for shift in [0.05, 0.12] {
            var o = baseProtoOptions()
            o.imagePreservation = 0.55; o.ipAdapt = 0.45
            o.ambientScaleBias = bias; o.shareShift = shift; o.e5PriorTrust = 0.65
            shareGrid.append(o)
        }
    }
    var shapeGrid = [ImprovedPAOptions]()
    for dw in [0.2, 0.5] {
        for bias in [1.6, 2.0] {
            for shift in [0.05, 0.15] {
                var o = baseProtoOptions()
                o.imagePreservation = 0.55; o.ipAdapt = 0.45
                o.dirShapeWeight = dw; o.ambientScaleBias = bias; o.shareShift = shift
                shapeGrid.append(o)
            }
        }
    }

    var frozen = [E5Frozen(family: 90, name: "E5同预算调参(开发已测过保真)", options: e5Tuned)]
    let specs: [(Int, String, [ImprovedPAOptions])] = [
        (10, "M0无E5份额自适应", shareGrid),
        (11, "M1_E5自适应环境份额", shareGrid),
        (12, "M2_E5份额加方向形状", shapeGrid)
    ]
    for (fam, label, grid) in specs {
        var rows: [(idx: Int, meanGain: Double, meanSdr: Double, lsrAP: Double, lsrPA: Double, worstDrop: Double, meanAlpha: Double, opts: ImprovedPAOptions)] = []
        for (idx, opts) in grid.enumerated() {
            let runner = e5MergeRunner(family: fam, options: opts)
            var gains = [Double](), lsrA = [Double](), lsrP = [Double](), sdrM = [Double](), alphaSum = 0.0
            var worstDrop = Double.infinity
            for (i, sc) in devScenes.enumerated() {
                let s = scoreScene(try require(executeRunner(runner, scene: sc), "dev nil"), scene: sc)
                let g = s.meanSdr - v1Scores[i].meanSdr
                gains.append(g); sdrM.append(s.meanSdr); lsrA.append(s.lsrAP); lsrP.append(s.lsrPA)
                alphaSum += s.alpha; worstDrop = min(worstDrop, g)
            }
            rows.append((idx, meanOf(gains), meanOf(sdrM), meanOf(lsrA), meanOf(lsrP), worstDrop, alphaSum/Double(devScenes.count), opts))
        }
        rows.sort { $0.meanGain > $1.meanGain }
        print("\nDEV \(label)（非中性网格前 3 名）：")
        for r in rows.prefix(3) {
            print(String(format: "  idx=%d ΔSDR(vs v1)=%+.3f SDR=%.3f LSR A->P=%.2f LSR P->A=%.2f 最差Δ=%+.3f α=%.3f %@",
                r.idx, r.meanGain, r.meanSdr, r.lsrAP, r.lsrPA, r.worstDrop, r.meanAlpha, e5Describe(r.opts)))
        }
        let top = rows[0]
        let passConstr = top.meanAlpha >= 0.80 && top.meanAlpha <= 1.15 && top.lsrPA <= v1MeanLPA + 1.5 && top.worstDrop >= -1.5
        let beatP2 = top.meanSdr > meanOf(p2StaticM)
        let note = (passConstr ? "过约束" : "未过约束") + (beatP2 ? "+赢静态P2" : "+未赢静态P2")
        print(String(format: "  冻结开发最优非零配置: %@ [%@]", e5Describe(top.opts), note))
        frozen.append(E5Frozen(family: fam, name: label + "[" + note + "]", options: top.opts))
    }

    // Quick dev paired M1-M0 across the 6 shared grid indices (sanity of E5 features on new grid too).
    print("\nM1-M0 同参数配对(开发集 SDR_mean 差)：")
    for idx in 0..<shareGrid.count {
        let r0 = e5MergeRunner(family: 10, options: shareGrid[idx])
        let r1 = e5MergeRunner(family: 11, options: shareGrid[idx])
        var s0 = 0.0, s1 = 0.0
        for sc in devScenes {
            s0 += scoreScene(try require(executeRunner(r0, scene: sc), "m0 nil"), scene: sc).meanSdr
            s1 += scoreScene(try require(executeRunner(r1, scene: sc), "m1 nil"), scene: sc).meanSdr
        }
        print(String(format: "  idx=%d: M0=%.3f M1=%.3f 差=%+.3f dB", idx, s0/18.0, s1/18.0, (s1 - s0)/18.0))
    }

    let data = try JSONSerialization.data(withJSONObject: frozen.map { $0.toDict() }, options: [.prettyPrinted])
    try data.write(to: URL(fileURLWithPath: e5FrozenPath))
    print("\nFrozen \(frozen.count) configs saved. Held-out NOT run in this phase.")
}

func runPAE5MergeHeldout() throws {
    try sdrMetricPreflight()
    guard let data = FileManager.default.contents(atPath: e5FrozenPath),
          let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw CheckError(message: "Missing E5 frozen JSON; run --pa-e5merge-dev first")
    }
    let frozen = try raw.map { try E5Frozen.fromDict($0) }
    try expect(frozen.count == 4, "Expected 4 frozen E5-merge configs, got \(frozen.count)")
    for f in frozen { print("Frozen: \(f.name) [family=\(f.family)] \(e5Describe(f.options))") }

    let heldSeeds: [UInt64] = [0x5E1D_0001_1111, 0x5E1D_0002_2222, 0x5E1D_0003_3333, 0x5E1D_0004_4444]
    var scenesA = [PAScene]() // nominal PAR, 6 kinds x 4 seeds = 24
    for kind in 1...6 { for sd in heldSeeds { scenesA.append(makeScenePAR(kind, seed: sd, ambScaleDb: 0)) } }
    var scenesMinus6 = [PAScene]() // -6 dB ambient (PAR stress: primary stronger)
    var scenesPlus6 = [PAScene]()  // +6 dB ambient (PAR stress: ambient stronger)
    for kind in 1...6 {
        for sd in heldSeeds { scenesMinus6.append(makeScenePAR(kind, seed: sd, ambScaleDb: -6)) }
        for sd in heldSeeds { scenesPlus6.append(makeScenePAR(kind, seed: sd, ambScaleDb: 6)) }
    }

    var models: [(String, PAModelRunner)] = [
        ("协方差v1(默认)", baselineRunners().first { $0.0 == "协方差v1(默认)" }!.1),
        ("稳健Wiener", baselineRunners().first { $0.0 == "稳健Wiener" }!.1),
        ("先验APES E5(默认)", baselineRunners().first { $0.0 == "先验APES E5" }!.1),
        ("上一轮P2静态冻结(bias1.6)", protoRunner(2, options: p2LastFrozenOptions()))
    ]
    for f in frozen { models.append((f.name, e5MergeRunner(family: f.family, options: f.options))) }

    func evalAll(_ sceneList: [PAScene]) throws -> [[SceneScores]] {
        var res = [[SceneScores]]()
        for m in models {
            var list = [SceneScores]()
            for sc in sceneList {
                let out = try require(executeRunner(m.1, scene: sc), "eval nil \(m.0)")
                let s = scoreScene(out, scene: sc)
                try expect(s.closureMax < 1e-2, "closure fail \(m.0): \(s.closureMax)")
                list.append(s)
            }
            res.append(list)
        }
        return res
    }

    let scoresA = try evalAll(scenesA)
    let scoresM6 = try evalAll(scenesMinus6)
    let scoresP6 = try evalAll(scenesPlus6)

    func printSummary(_ title: String, _ sc: [[SceneScores]]) {
        let v1Arr = sc[0].map(\.meanSdr)
        let p2Idx = 3 // static P2 in models list
        let p2Arr = sc[p2Idx].map(\.meanSdr)
        let n = Double(sc[0].count)
        print("\n=== \(title)（N=\(Int(n)) 实例）===")
        print("| 模型 | SDR_mean ↑ | P-SDR | A-SDR | vs v1 Δ | 对v1胜场 | vs P2静态 Δ | 对P2胜场 | LSR A→P ↓ | LSR P→A ↓ | 平均α |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for mi in models.indices {
            let arr = sc[mi]
            var dV = 0.0, wV = 0, dP = 0.0, wP = 0
            for i in 0..<arr.count {
                let dv = arr[i].meanSdr - v1Arr[i], dp = arr[i].meanSdr - p2Arr[i]
                dV += dv; dP += dp
                if dv > 0.01 { wV += 1 }
                if dp > 0.01 { wP += 1 }
            }
            let mMean: Double = arr.reduce(0.0) { $0 + $1.meanSdr }/n
            let pMean: Double = arr.reduce(0.0) { $0 + $1.pSdr }/n
            let aMean: Double = arr.reduce(0.0) { $0 + $1.aSdr }/n
            let laMean: Double = arr.reduce(0.0) { $0 + $1.lsrAP }/n
            let lpMean: Double = arr.reduce(0.0) { $0 + $1.lsrPA }/n
            let alMean: Double = arr.reduce(0.0) { $0 + $1.alpha }/n
            let fmt: String = "| %@ | %.3f | %.3f | %.3f | %+.3f | %d | %+.3f | %d | %.2f | %.2f | %.3f |"
            print(String(format: fmt, models[mi].0, mMean, pMean, aMean, dV/n, wV, dP/n, wP, laMean, lpMean, alMean))
        }
    }

    print("\n================ E5 合并实验：全新留出种子（4 个新种子，一次正式运行） ================")
    printSummary("Part A：标称 PAR（ambScale=0 dB，6 场景）", scoresA)
    printSummary("Part B-：PAR 压力 -6 dB 环境（主声相对更强）", scoresM6)
    printSummary("Part B+：PAR 压力 +6 dB 环境（环境相对更强）", scoresP6)

    // Combined 72-instance summary (simple average of per-condition means weighted by instance count).
    let allSc = [scoresA, scoresM6, scoresP6]
    func sumSdr(_ arr: [SceneScores]) -> Double { arr.reduce(0.0) { $0 + $1.meanSdr } }
    let v1Comb: Double = (sumSdr(scoresA[0]) + sumSdr(scoresM6[0]) + sumSdr(scoresP6[0]))/72.0
    let p2Comb: Double = (sumSdr(scoresA[3]) + sumSdr(scoresM6[3]) + sumSdr(scoresP6[3]))/72.0
    print("\n=== Part A+B 全组合并（72 实例）===")
    print("| 模型 | 合并 SDR_mean ↑ | vs v1 配对Δ | vs P2静态 Δ | LSR A→P ↓ | LSR P→A ↓ | 平均α |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for mi in models.indices {
        var sumM = 0.0, sumLAP = 0.0, sumLPA = 0.0, sumAl = 0.0
        for part in allSc {
            for item in part[mi] {
                sumM += item.meanSdr; sumLAP += item.lsrAP
                sumLPA += item.lsrPA; sumAl += item.alpha
            }
        }
        print(String(format: "| %@ | %.3f | %+.3f | %+.3f | %.2f | %.2f | %.3f |",
                     models[mi].0, sumM/72, sumM/72 - v1Comb, sumM/72 - p2Comb, sumLAP/72, sumLPA/72, sumAl/72))
    }

    // Purity on fresh held-out seeds (ambient-only and dry-only at ambScale 0 and +12 dB ambient).
    let purA = heldSeeds.map { makeScene(7, seed: $0) } // pure ambient
    let purD = heldSeeds.map { makeScene(8, seed: $0) } // pure dry
    print("\n### 纯环境/纯干声专项（4 个新留出种子均值）")
    print("| 模型 | 纯环境误进主声能量比 ↓ | 纯环境保留率 ↑ | 纯干声漏进环境比 ↓ | 纯干声保留率 ↑ |")
    print("|---|---:|---:|---:|---:|")
    for m in models {
        var fp = 0.0, ak = 0.0, lk = 0.0, dk = 0.0
        for sc in purA {
            let s = purityScores(try require(executeRunner(m.1, scene: sc), "pa nil"), scene: sc)
            fp += s.falsePrimaryOrLeak; ak += s.targetKeep
        }
        for sc in purD {
            let s = purityScores(try require(executeRunner(m.1, scene: sc), "pd nil"), scene: sc)
            lk += s.falsePrimaryOrLeak; dk += s.targetKeep
        }
        print(String(format: "| %@ | %.4f | %.3f | %.4f | %.3f |", m.0, fp/4, ak/4, lk/4, dk/4))
    }

    print("\n### 计算耗时（12 s 音频，48 kHz，release，预热 1 次取 5 次中位数）")
    print("| 模型 | 中位耗时 (s) | 实时倍速 |")
    print("|---|---:|---:|")
    let benchScene = makeScene(1, seed: 0xBEE5, seconds: 12)
    for m in models {
        _ = executeRunner(m.1, scene: benchScene)
        var ts = [Double]()
        for _ in 0..<5 {
            let t0 = Date().timeIntervalSinceReferenceDate
            _ = executeRunner(m.1, scene: benchScene)
            ts.append(Date().timeIntervalSinceReferenceDate - t0)
        }
        ts.sort()
        print(String(format: "| %@ | %.3f | %.1fx |", m.0, ts[2], 12.0/ts[2]))
    }
}
