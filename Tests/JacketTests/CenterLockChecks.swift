import Foundation
import JacketCore

@MainActor
func checkCenterLockContract() async throws {
    func clExpect(_ cond: Bool, _ msg: String) throws {
        if !cond { throw CheckError(message: "CenterLock contract: " + msg) }
    }

    let p = try CenterLockProbe.pointAngleSelfTest(rate: 48_000)
    try clExpect(p.maxErrDeg < 4.5 && p.rmsErrDeg < 2.0, "ILD angle meter point-source error too large: max=\(p.maxErrDeg) rms=\(p.rmsErrDeg)")

    let d = try CenterLockProbe.dynamicBlockTrackingSelfTest(rate: 48_000)
    try clExpect(d.perfectTrackErrRmsDeg < 3.0, "perfect tracking world position error too high: \(d.perfectTrackErrRmsDeg)")
    try clExpect(d.trackingOffDriftRmsDeg > 12.0, "tracking-off world swing too small (listener yaw updates not taking effect?): \(d.trackingOffDriftRmsDeg)")

    // Pure tracker chain trajectory behavior: sensitivity 2 overshoots vs sensitivity 1.
    var fastS = SpatialSettings.adaptiveReference
    fastS.enabled = true
    fastS.layout = .adaptive
    fastS.trackingEnabled = true
    fastS.manualYawEnabled = false
    fastS.sensitivity = 1.0
    fastS.smoothing = 0.8
    fastS.oneEuroMinCutoff = 5.0
    fastS.next.predictionMS = 0
    fastS.normalize()
    let times: [Double] = stride(from: 0.25, to: 3.0, by: 0.02).map { $0 }
    let y1 = CenterLockProbe.listenerYawTrajectory(settings: fastS, sensorRate: 60, queryTimes: times)
    var s2 = fastS
    s2.sensitivity = 2.0
    s2.normalize()
    let y2 = CenterLockProbe.listenerYawTrajectory(settings: s2, sensorRate: 60, queryTimes: times)
    var e1 = 0.0, e2 = 0.0
    for i in times.indices {
        let tY = CenterLockProbe.physicalHeadYawDeg(at: times[i])
        e1 += pow(y1[i] - tY, 2)
        e2 += pow(y2[i] - tY, 2)
    }
    let rms1 = (e1 / Double(times.count)).squareRoot(), rms2 = (e2 / Double(times.count)).squareRoot()
    try clExpect(rms2 > rms1 + 2.0, "sensitivity 2 should have larger trajectory error than 1 on ±35° motion: \(rms2) vs \(rms1)")

    // Measure determinism and LCR activation on preprocessed buses.
    var pairS = SpatialSettings.adaptiveReference
    pairS.enabled = true
    pairS.layout = .adaptive
    pairS.primaryAmbientAlgorithm = .covarianceModel
    pairS.modelVersion = SpatialModelVersion.legacy
    pairS.adaptiveAmbientBlend = 1
    pairS.next.ambient = .quad
    pairS.next.midSend = 0.2
    pairS.next.sideSend = 0.6
    pairS.roomEnabledAcrossLayouts = false
    pairS.outputLimiter = false
    pairS.next.independentCenter = false
    pairS.next.centerAllocation = 0
    pairS.trackingEnabled = true
    pairS.sensitivity = 1.0
    pairS.normalize()

    var lcrS = pairS
    lcrS.next.independentCenter = true
    lcrS.next.centerAllocation = 0.2
    lcrS.normalize()
    try clExpect(lcrS.usesIndependentCenter, "LCR 0.2 must activate independent center")

    let m1 = try await CenterLockProbe.measure(settings: lcrS, rate: 48_000, includeDynamic: true)
    let m2 = try await CenterLockProbe.measure(settings: lcrS, rate: 48_000, includeDynamic: true)
    for v in [m1.centerOffsetDeg, m1.signedOffsetDeg, m1.staticWorldLockRmsDeg, m1.headDriftRmsDeg, m1.headDriftP95Deg] {
        try clExpect(v.isFinite, "CenterLockProbe.measure produced non-finite value")
    }
    try clExpect(abs(m1.centerOffsetDeg - m2.centerOffsetDeg) < 1e-4 && abs(m1.headDriftRmsDeg - m2.headDriftRmsDeg) < 1e-3,
                 "CenterLockProbe.measure not deterministic: \(m1) vs \(m2)")

    // Scorecard monotonicity on new metrics.
    var base = SpatialMetricVector()
    base.azimuthErrorDeg = 4
    base.centerIldAbsDb = 0.5
    base.centerOffsetDeg = 1.0
    base.staticWorldLockRmsDeg = 2.0
    base.headDriftRmsDeg = 4.0
    base.headDriftP95Deg = 8.0
    base.centerWidthNarrowDb = 0.5
    let card0 = SpatialScoreCard.make(from: base, hasGroundTruthPA: false, staticChecks: [])

    var mOff = base
    mOff.centerOffsetDeg = 4.0
    try clExpect(SpatialScoreCard.make(from: mOff, hasGroundTruthPA: false, staticChecks: []).imaging < card0.imaging, "higher centerOffsetDeg must lower imaging")

    var mDrift = base
    mDrift.headDriftRmsDeg = 12.0
    try clExpect(SpatialScoreCard.make(from: mDrift, hasGroundTruthPA: false, staticChecks: []).stability < card0.stability, "higher headDriftRmsDeg must lower stability")

    var mNarrow = base
    mNarrow.centerWidthNarrowDb = 5.0
    let cardN = SpatialScoreCard.make(from: mNarrow, hasGroundTruthPA: false, staticChecks: [])
    try clExpect(cardN.stability < card0.stability && cardN.externalization < card0.externalization, "higher centerWidthNarrowDb must lower stability and externalization")

    for g in SpatialLabGoal.allCases {
        let w = SpatialScoreWeights.preset(for: g).normalized()
        try clExpect(abs(w.imaging + w.externalization + w.separation + w.timbre + w.stability - 1.0) < 1e-9, "weights not normalized for \(g)")
        let enc = try JSONEncoder().encode(g)
        let dec = try JSONDecoder().decode(SpatialLabGoal.self, from: enc)
        try clExpect(dec == g, "goal Codable round-trip for \(g)")
    }
    try clExpect(SpatialLabGoal.centerLock.title == "中心结像稳定" && SpatialLabGoal.allCases.count == 4, "centerLock goal registered")

    // .centerLock goal score favors strong center lock metrics over weak ones under its preset weights.
    var goodM = base
    goodM.centerOffsetDeg = 0.3; goodM.staticWorldLockRmsDeg = 1.2; goodM.headDriftRmsDeg = 3.0; goodM.headDriftP95Deg = 6.0
    var badM = base
    badM.centerOffsetDeg = 5.0; badM.staticWorldLockRmsDeg = 8.0; badM.headDriftRmsDeg = 20.0; badM.headDriftP95Deg = 40.0
    let goodCard = SpatialScoreCard.make(from: goodM, hasGroundTruthPA: false, staticChecks: [])
    let badCard = SpatialScoreCard.make(from: badM, hasGroundTruthPA: false, staticChecks: [])
    try clExpect(goodCard.score(for: .centerLock) > badCard.score(for: .centerLock) + 10, "centerLock goal score must strongly separate good vs bad center lock (\(goodCard.score(for: .centerLock)) vs \(badCard.score(for: .centerLock)))")

    print(String(format: "INFO CenterLock contract checks passed (pointMax=%.2f°, perfectTrack=%.2f°, offSwing=%.1f°, sens2 err %.2f vs sens1 %.2f, lcrStatic=%.2f°)",
        p.maxErrDeg, d.perfectTrackErrRmsDeg, d.trackingOffDriftRmsDeg, rms2, rms1, m1.centerOffsetDeg))
}
