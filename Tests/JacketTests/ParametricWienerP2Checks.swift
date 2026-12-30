import Foundation
import JacketCore

private final class P2TestBuf {
    let ptr: UnsafeMutablePointer<Float>
    let count: Int
    init(_ values: [Float]) {
        count = max(1, values.count)
        ptr = UnsafeMutablePointer<Float>.allocate(capacity: count)
        for i in 0..<values.count { ptr[i] = values[i] }
    }
    init(zeros count: Int) {
        self.count = count
        ptr = UnsafeMutablePointer<Float>.allocate(capacity: count)
        ptr.update(repeating: 0, count: count)
    }
    deinit { ptr.deallocate() }
}

private func runP2Model(_ run: (UnsafePointer<Float>, UnsafePointer<Float>,
                                UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>,
                                UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Bool,
                        _ l: [Float], _ r: [Float]) throws -> (pl: [Float], pr: [Float], al: [Float], ar: [Float]) {
    let lb = P2TestBuf(l), rb = P2TestBuf(r)
    let pl = P2TestBuf(zeros: l.count), pr = P2TestBuf(zeros: l.count)
    let al = P2TestBuf(zeros: l.count), ar = P2TestBuf(zeros: l.count)
    let ok = run(lb.ptr, rb.ptr, pl.ptr, pr.ptr, al.ptr, ar.ptr, l.count)
    try expect(ok, "P2 run returned false")
    return (Array(UnsafeBufferPointer(start: pl.ptr, count: l.count)),
            Array(UnsafeBufferPointer(start: pr.ptr, count: l.count)),
            Array(UnsafeBufferPointer(start: al.ptr, count: l.count)),
            Array(UnsafeBufferPointer(start: ar.ptr, count: l.count)))
}

func checkParametricWienerP2Integration() throws {
    let fs = 48_000.0
    // 1. Default remains legacy; effective gating and JSON round trip.
    let def = SpatialSettings()
    try expect(def.modelVersion == SpatialModelVersion.legacy, "default modelVersion must remain legacy")
    try expect(SpatialModelVersion.isKnown(SpatialModelVersion.paramWiener), "paramWiener not registered in known")

    var s = SpatialSettings.adaptiveReference
    s.enabled = true
    s.layout = .adaptive
    s.primaryAmbientAlgorithm = .covarianceModel
    s.adaptiveAmbientBlend = 0.6
    s.modelVersion = SpatialModelVersion.paramWiener
    s.normalize()
    try expect(s.effectiveModelVersion == SpatialModelVersion.paramWiener, "paramWiener not effective on adaptive covariance model")
    try expect(SpatialPrepConfig(settings: s).modelVersion == SpatialModelVersion.paramWiener, "SpatialPrepConfig lost paramWiener")
    let roundTrip = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(s))
    try expect(roundTrip.modelVersion == SpatialModelVersion.paramWiener, "paramWiener JSON round trip failed")

    var refChange = SpatialSettings.adaptiveReference
    refChange.enabled = true; refChange.layout = .adaptive; refChange.next.backend = .hrtfHQ
    refChange.primaryAmbientAlgorithm = .covarianceModel; refChange.adaptiveAmbientBlend = 0.6
    try expect(s.change(from: refChange) == .audio, "switching modelVersion to paramWiener must be .audio change")

    var g = s; g.primaryAmbientAlgorithm = .classic
    try expect(g.effectiveModelVersion == SpatialModelVersion.legacy, "paramWiener leaked into classic algorithm")
    g = s; g.primaryAmbientAlgorithm = .enhanced
    try expect(g.effectiveModelVersion == SpatialModelVersion.legacy, "paramWiener leaked into enhanced algorithm")
    g = s; g.layout = .msThree
    try expect(g.effectiveModelVersion == SpatialModelVersion.legacy, "paramWiener active on non-adaptive layout")
    g = s; g.adaptiveAmbientBlend = 0
    try expect(g.effectiveModelVersion == SpatialModelVersion.legacy, "paramWiener active at zero ambient blend")

    // 2. Equivalence with exact benchmarked P2 frozen prototype + complementarity.
    let n = Int(fs*6)
    var rng: UInt64 = 0x1234_5678_9ABC
    func rnd() -> Float {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Float(Double((rng >> 11) & ((1 << 53) - 1))/Double(1 << 53)*2 - 1)
    }
    var l = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i)/fs
        let dry = 0.25*sin(2*Double.pi*220*t) + 0.12*sin(2*Double.pi*330*t + 0.3)
        l[i] = Float(dry*0.8) + rnd()*0.08
        r[i] = Float(dry*0.45) + rnd()*0.08
    }

    var p2Opts = ImprovedPAOptions()
    p2Opts.ambientLearning = 0.9; p2Opts.transientProtection = 0.65; p2Opts.bassProtection = 0.6
    p2Opts.imagePreservation = 0.55; p2Opts.statisticalShrinkage = 0.65; p2Opts.stabilizeCenter = true
    p2Opts.ambientScaleBias = 1.6; p2Opts.ipAdapt = 0.45
    let proto = try require(MVDRHybridPAModel(sampleRate: fs, options: p2Opts), "proto P2 nil")
    let oProto = try runP2Model({ lp, rp, plp, prp, alp, arp, cnt in
        proto.process(left: lp, right: rp, primaryLeft: plp, primaryRight: prp, ambientLeft: alp, ambientRight: arp, frameCount: cnt)
    }, l, r)

    let prod = try require(ParametricWienerPAModel(sampleRate: fs, transientProtection: 0.65, bassProtection: 0.6,
                                                  ambientLearning: 0.9, statisticalShrinkage: 0.65, stabilizeCenter: true),
                           "production P2 init nil")
    let oProd = try runP2Model({ lp, rp, plp, prp, alp, arp, cnt in
        prod.process(left: lp, right: rp, primaryLeft: plp, primaryRight: prp, ambientLeft: alp, ambientRight: arp, frameCount: cnt, parallel: true)
    }, l, r)

    var maxProtoDiff = 0.0, maxComp = 0.0
    for i in 0..<n {
        maxProtoDiff = max(maxProtoDiff, abs(Double(oProto.pl[i] - oProd.pl[i])), abs(Double(oProto.pr[i] - oProd.pr[i])))
        maxComp = max(maxComp, abs(Double(oProd.pl[i] + oProd.al[i]) - Double(l[i])),
                      abs(Double(oProd.pr[i] + oProd.ar[i]) - Double(r[i])))
    }
    try expect(maxProtoDiff < 1e-5, "production P2 deviates from benchmarked frozen P2: \(maxProtoDiff)")
    try expect(maxComp < 1e-4, "production P2 complementarity broken: \(maxComp)")

    // 3. WindowedPreparation API contract: parallel:false + externalAmbientPrior + priorBlend.
    let learner = try require(ModelPrimaryAmbientProcessor(sampleRate: fs), "learner nil")
    let lb = P2TestBuf(l), rb = P2TestBuf(r)
    guard let learned = learner.learnedAmbientShapes(left: lb.ptr, right: rb.ptr, frameCount: n), !learned.isEmpty else {
        throw CheckError(message: "no learned bins for external prior test")
    }
    let extShape = StereoCovariance(ll: 1.7, rr: 0.3, crossReal: 0.2, crossImag: 0.05).regularizedAmbient()
    let ext = [StereoCovariance](repeating: extShape, count: learned.count)
    let prodWin = try require(ParametricWienerPAModel(sampleRate: fs, externalAmbientPrior: ext, priorBlend: 0.7), "win P2 nil")
    let oWin = try runP2Model({ lp, rp, plp, prp, alp, arp, cnt in
        prodWin.process(left: lp, right: rp, primaryLeft: plp, primaryRight: prp, ambientLeft: alp, ambientRight: arp, frameCount: cnt, parallel: false)
    }, l, r)
    var extEffect = 0.0
    for i in 0..<n {
        try expect(oWin.pl[i].isFinite && oWin.al[i].isFinite, "non-finite windowed output")
        extEffect = max(extEffect, abs(Double(oWin.pl[i] - oProd.pl[i])))
    }
    try expect(extEffect > 1e-4, "external ambient prior blend did not affect P2 output (prior not wired)")

    // Serial (parallel:false, no external prior) matches parallel:true.
    let prodSerial = try require(ParametricWienerPAModel(sampleRate: fs), "serial P2 nil")
    let oSer = try runP2Model({ lp, rp, plp, prp, alp, arp, cnt in
        prodSerial.process(left: lp, right: rp, primaryLeft: plp, primaryRight: prp, ambientLeft: alp, ambientRight: arp, frameCount: cnt, parallel: false)
    }, l, r)
    var serialDiff = 0.0
    for i in 0..<n { serialDiff = max(serialDiff, abs(Double(oSer.pl[i] - oProd.pl[i])), abs(Double(oSer.pr[i] - oProd.pr[i]))) }
    try expect(serialDiff < 1e-5, "serial vs parallel P2 mismatch: \(serialDiff)")

    let smoothed = try require(ParametricWienerPAModel(sampleRate: fs, statisticalShrinkage: 0.95), "P2 high-shrink init")
    func runSmooth(_ left: [Float], _ right: [Float], parallel: Bool) throws -> ([Float], [Float]) {
        let o = try runP2Model({ x, y, a, b, c, d, count in
            smoothed.process(left: x, right: y, primaryLeft: a, primaryRight: b,
                             ambientLeft: c, ambientRight: d, frameCount: count, parallel: parallel)
        }, left, right)
        return (o.pl, o.pr)
    }
    let normal = try runSmooth(l, r, parallel: true)
    let flipped = try runSmooth(r, l, parallel: false)
    var mirror = 0.0
    for i in 0..<n {
        mirror = max(mirror, abs(Double(normal.0[i] - flipped.1[i])), abs(Double(normal.1[i] - flipped.0[i])))
    }
    try expect(mirror < 1e-5 && normal.0 != oProd.pl, "high-shrink mirror or parameter activation failed: \(mirror)")
    print(String(format: "PASS P2 shrinkage change and mirror across paths %.2e", mirror))
    print(String(format: "PASS P2 integration: production==benchmark frozen P2 (max diff %.2e), closure %.2e, external prior blend active (%.4f), serial diff %.2e",
                 maxProtoDiff, maxComp, extEffect, serialDiff))
}
