import Foundation
import JacketCore

private func expectBasisRejected(_ request: SpatialBasisRequest, label: String) throws {
    do {
        _ = try SpatialBasisProbe.makeSettings(for: request)
        throw CheckError(message: "expected probe rejection for \(label)")
    } catch is SpatialBasisProbeError {
        // Explicit rejection is the contract; never silently substitute another backend.
    }
}

@MainActor
private func basisContextFingerprint(for request: SpatialBasisRequest, base: SpatialSettings,
                                     placedAzimuth: Double, osBuild: String = "TEST-BUILD") -> String {
    let s = (try? SpatialBasisProbe.makeSettings(for: request, base: base)) ?? base
    return SpatialBasisProbe.makeContext(for: request, settings: s,
                                         placedAzimuthDeg: placedAzimuth, osBuild: osBuild).fingerprint()
}

@MainActor
func checkSpatialBasisProbe() async throws {
    // 1. Pure parameter and backend boundaries.
    try expectBasisRejected(SpatialBasisRequest(backend: .phase, azimuthDeg: 30), label: "PHASE backend")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, sampleRate: .nan, azimuthDeg: 30), label: "NaN rate")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, sampleRate: 500, azimuthDeg: 30), label: "too low rate")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, sampleRate: 1e6, azimuthDeg: 30), label: "too high rate")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 170), label: "azimuth > 165")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: .infinity), label: "inf azimuth")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 120, route: .front), label: "front route beyond 90")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 30, route: .ambientPoint), label: "ambient route inside 90")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 0, route: .ambientPoint), label: "ambient route at zero")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 30, yawDeg: 200), label: "yaw out of bounds")
    try expectBasisRejected(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: 30, impulseAmplitude: 0), label: "zero impulse")

    // 2. Dirty user settings never leak phase/room/tracking into probe graph, and are not mutated.
    var dirty = SpatialSettings.adaptiveReference
    dirty.enabled = true
    dirty.layout = .adaptive
    dirty.next.backend = .phase
    dirty.roomEnabledAcrossLayouts = true
    dirty.trackingEnabled = true
    dirty.manualYawEnabled = false
    dirty.outputLimiter = true
    dirty.primaryBassProtection = 0.91
    dirty.next.covarianceStrength = 0.87
    let dirtySnapshot = dirty
    let cleanProbeSettings = try SpatialBasisProbe.makeSettings(
        for: SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: -30), base: dirty)
    try expect(cleanProbeSettings.next.backend == .hrtfHQ && !cleanProbeSettings.usesPhase &&
               !cleanProbeSettings.effectiveRoomEnabled && !cleanProbeSettings.trackingEnabled &&
               cleanProbeSettings.manualYawEnabled && !cleanProbeSettings.outputLimiter &&
               cleanProbeSettings.sideAzimuthDeg == 30, "probe did not isolate renderer from dirty settings")
    try expect(dirty == dirtySnapshot, "probe settings derivation mutated caller's SpatialSettings")

    // 3. Cache-key semantics: irrelevant fields hit cache, render dimensions and OS build miss cache.
    let baseReq = SpatialBasisRequest(backend: .hrtfHQ, sampleRate: 48_000, azimuthDeg: 30)
    let keyBase = basisContextFingerprint(for: baseReq, base: dirty, placedAzimuth: 30, osBuild: "B1")
    var unrelated = dirty
    unrelated.next.covarianceStrength = 0.12
    unrelated.primaryBassProtection = 0.05
    unrelated.primaryImagePreservation = 0.93
    unrelated.directionalFocus = 0.77
    let keyUnrelated = basisContextFingerprint(for: baseReq, base: unrelated, placedAzimuth: 30, osBuild: "B1")
    try expect(keyBase == keyUnrelated, "unrelated P/A field caused probe cache miss")

    var rBackend = baseReq; rBackend.backend = .automatic
    var rRate = baseReq; rRate.sampleRate = 44_100
    var rAz = baseReq; rAz.azimuthDeg = 31
    var rYaw = baseReq; rYaw.yawDeg = 10
    var rLimiter = baseReq; rLimiter.limiterEnabled = true
    var baseDist = dirty; baseDist.distanceReferenceMeters = dirty.distanceReferenceMeters + 0.5
    var baseRoll = dirty; baseRoll.distanceRolloffFactor = dirty.distanceRolloffFactor + 0.25
    let variantKeys = [
        basisContextFingerprint(for: rBackend, base: dirty, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: rRate, base: dirty, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: rAz, base: dirty, placedAzimuth: 31, osBuild: "B1"),
        basisContextFingerprint(for: rYaw, base: dirty, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: rLimiter, base: dirty, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: baseReq, base: baseDist, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: baseReq, base: baseRoll, placedAzimuth: 30, osBuild: "B1"),
        basisContextFingerprint(for: baseReq, base: dirty, placedAzimuth: 30, osBuild: "B2"),
        basisContextFingerprint(for: SpatialBasisRequest(azimuthDeg: 110), base: dirty, placedAzimuth: 110, osBuild: "B1")
    ] + [keyBase]
    try expect(Set(variantKeys).count == variantKeys.count,
               "distinct probe cache dimensions collided onto identical key")
    print("PASS Spatial basis probe: parameter boundaries, settings isolation and cache fingerprint dimensions")

    guard AppleCapabilities.spatialMixer else {
        // CI without Spatial Mixer: verify graceful, non-fabricated behavior in-process and via worker.
        let offline = SpatialBasisProbe.scan([SpatialBasisRequest(azimuthDeg: 30)])
        try expect(!offline.spatialMixerAvailable && offline.samples.isEmpty && offline.unavailableReason != nil,
                   "unavailable Spatial Mixer must not fabricate probe samples")
        let remote = try await AppleWorker.spatialBasis(SpatialBasisScanJob(requests: [SpatialBasisRequest(azimuthDeg: 30)]))
        try expect(!remote.spatialMixerAvailable && remote.samples.isEmpty,
                   "worker fabricated samples when Spatial Mixer unavailable")
        print("SKIP Spatial basis live Apple HRTF metrics: Spatial Mixer unavailable (pure checks passed)")
        return
    }

    // 4. Real Apple HRTF HQ / Auto basis scan through SpatialRenderer offline manual rendering.
    let amp = pow(10.0, -12.0 / 20)
    var requests: [SpatialBasisRequest] = []
    let azimuths: [Double] = [-120, -110, -65, -45, -30, -15, 0, 15, 30, 45, 65, 110, 120]
    for az in azimuths { requests.append(SpatialBasisRequest(backend: .hrtfHQ, azimuthDeg: az, impulseAmplitude: amp)) }
    for az in [-30.0, 0, 30] { requests.append(SpatialBasisRequest(backend: .automatic, azimuthDeg: az, impulseAmplitude: amp)) }
    // Yaw equivariance pairs: (az=30, yaw=30) == (az=0, yaw=0); (az=30, yaw=60) == (az=-30, yaw=0).
    requests.append(SpatialBasisRequest(azimuthDeg: 30, yawDeg: 30, impulseAmplitude: amp))
    requests.append(SpatialBasisRequest(azimuthDeg: 30, yawDeg: 60, impulseAmplitude: amp))
    requests.append(SpatialBasisRequest(azimuthDeg: 30, yawDeg: -30, impulseAmplitude: amp))
    // Limiter flag and non-default sample rates.
    requests.append(SpatialBasisRequest(azimuthDeg: 0, limiterEnabled: true, impulseAmplitude: amp))
    for rate in [44_100.0, 96_000] {
        requests.append(SpatialBasisRequest(sampleRate: rate, azimuthDeg: -30, impulseAmplitude: amp))
        requests.append(SpatialBasisRequest(sampleRate: rate, azimuthDeg: 30, impulseAmplitude: amp))
    }

    let report = SpatialBasisProbe.scan(requests, baseSettings: dirty)
    try expect(report.spatialMixerAvailable && report.errors.isEmpty && report.samples.count == requests.count,
               "Apple HRTF basis scan failed: \(report.errors.map(\.message))")
    let callerUnchanged = dirty == dirtySnapshot
    try expect(callerUnchanged, "basis scan mutated caller's baseSettings")

    func find(_ predicate: (SpatialBasisSample) -> Bool) throws -> SpatialBasisSample {
        try require(report.samples.first(where: predicate), "missing expected probe sample")
    }

    for sample in report.samples {
        let ctx = sample.context
        let rel = ctx.placedAzimuthDeg - ctx.yawDeg
        try expect(sample.nonSilent && sample.peakDbFS > -50 && sample.peakDbFS < 0 &&
                   sample.ildDb.isFinite && sample.iacc.isFinite && sample.iacc >= 0 && sample.iacc <= 1,
                   "invalid or silent Apple HRTF probe row at az \(ctx.placedAzimuthDeg)")
        try expect(sample.mirrorPathCount == 0 && sample.latePointNodeCount == 0 &&
                   sample.frontNodeCount == 2, "probe graph contained room/mirror/center nodes: \(sample.graphEvidence)")
        switch SpatialBasisRequest.Route(rawValue: ctx.route)! {
        case .front:
            try expect(sample.ambientPointNodeCount == 0, "front probe rendered ambient point nodes")
        case .ambientPoint:
            try expect(sample.ambientPointNodeCount == 2, "ambient point probe did not render point pair")
        }
        if abs(rel) > 1 {
            try expect((rel < 0 && sample.ildDb > 0) || (rel > 0 && sample.ildDb < 0),
                       "ILD sign disagrees with relative azimuth \(rel): \(sample.ildDb)")
            if abs(rel) <= 45, ctx.sampleRate == 48_000, let itd = sample.itdMicroseconds {
                try expect(((rel < 0 && itd > 0) || (rel > 0 && itd < 0)) && abs(itd) < 800,
                           "ITD sign disagrees with relative azimuth \(rel): \(itd) µs")
            }
        }
        if sample.request.limiterEnabled {
            try expect(sample.graphEvidence.contains("Apple Peak Limiter"), "limiter flag missing from graph evidence")
        }
    }

    // Center and lateral gradient (measured generic profile is slightly asymmetric: ~+0.5 dB at 0°).
    let center = try find { $0.context.placedAzimuthDeg == 0 && $0.context.yawDeg == 0 && !$0.request.limiterEnabled }
    try expect(abs(center.ildDb) < 1.5 && abs(center.itdMicroseconds ?? 999) < 30 && center.iacc > 0.85,
               "center HRTF response far from symmetry: ILD \(center.ildDb) ITD \(String(describing: center.itdMicroseconds))")
    let m15 = try find { $0.context.placedAzimuthDeg == -15 && $0.context.yawDeg == 0 }
    let m30 = try find { $0.context.placedAzimuthDeg == -30 && $0.context.yawDeg == 0 }
    let m45 = try find { $0.context.placedAzimuthDeg == -45 && $0.context.yawDeg == 0 }
    try expect(abs(m15.ildDb) > abs(center.ildDb) + 2 && abs(m30.ildDb) > abs(m15.ildDb) + 2 &&
               abs(m45.ildDb) > abs(m30.ildDb), "left lateral ILD gradient not increasing with azimuth")

    // Exact relative-angle equivariance under manual listener yaw (measured bit-identical offline).
    let yawCentered = try find { $0.context.placedAzimuthDeg == 30 && $0.context.yawDeg == 30 }
    let yawMirrored = try find { $0.context.placedAzimuthDeg == 30 && $0.context.yawDeg == 60 }
    try expect(abs(yawCentered.ildDb - center.ildDb) < 1e-4 &&
               abs(yawCentered.iacc - center.iacc) < 1e-5 &&
               abs((yawCentered.itdMicroseconds ?? 0) - (center.itdMicroseconds ?? 0)) < 0.01,
               "listener yaw +30 did not recenter source at +30 (ILD \(yawCentered.ildDb) vs \(center.ildDb))")
    try expect(abs(yawMirrored.ildDb - m30.ildDb) < 1e-4 &&
               abs(yawMirrored.iacc - m30.iacc) < 1e-5, "yaw +60 at source +30 did not equal source -30 at yaw 0")

    // Bit-exact repeatability across independent engines in-process.
    let repeatA = try SpatialBasisProbe.measure(SpatialBasisRequest(azimuthDeg: -30, impulseAmplitude: amp))
    let repeatB = try SpatialBasisProbe.measure(SpatialBasisRequest(azimuthDeg: -30, impulseAmplitude: amp))
    try expect(abs(repeatA.ildDb - repeatB.ildDb) < 1e-9 &&
               abs((repeatA.itdMicroseconds ?? 0) - (repeatB.itdMicroseconds ?? 0)) < 1e-6 &&
               abs(repeatA.iacc - repeatB.iacc) < 1e-9, "repeated offline HRTF measurement not repeatable")

    // Apple Auto keeps context honest and produces lateralized output.
    let autoLeft = try find { $0.request.backend == .automatic && $0.context.placedAzimuthDeg == -30 }
    try expect(autoLeft.context.rendererLabel == "Apple Auto" && autoLeft.graphEvidence.contains("Apple Auto") &&
               autoLeft.ildDb > 5 && autoLeft.context.fingerprint() != m30.context.fingerprint(),
               "Apple Auto context or rendering algorithm mislabeled")

    // Print concise measured reference rows for auditability.
    for row in [center, m15, m30, m45, autoLeft] {
        print(String(format: "  measured %@ az=%+.0f yaw=%+.0f ILD=%+.3f dB ITD=%@ IACC=%.4f",
                     row.context.rendererLabel, row.context.placedAzimuthDeg, row.context.yawDeg,
                     row.ildDb, row.itdMicroseconds.map { String(format: "%+.1f µs", $0) } ?? "nil", row.iacc))
    }

    // 5. Isolated JacketAnalyzer subprocess via AppleWorker (async) + dirty base preset round trip.
    // Includes one PHASE request to prove mixed batches reject it into `errors` only.
    let subRequests = [
        SpatialBasisRequest(backend: .hrtfHQ, sampleRate: 48_000, azimuthDeg: -30, impulseAmplitude: amp),
        SpatialBasisRequest(backend: .hrtfHQ, sampleRate: 48_000, azimuthDeg: 110, impulseAmplitude: amp),
        SpatialBasisRequest(backend: .phase, sampleRate: 48_000, azimuthDeg: 30, impulseAmplitude: amp)
    ]
    let remote = try await AppleWorker.spatialBasis(SpatialBasisScanJob(requests: subRequests, baseSettings: dirty))
    try expect(remote.spatialMixerAvailable && remote.samples.count == 2 && remote.errors.count == 1 &&
               remote.errors[0].request.backend == .phase && remote.errors[0].message.contains("PHASE"),
               "isolated worker did not isolate PHASE request into errors")
    let inProcess = SpatialBasisProbe.scan(Array(subRequests.prefix(2)), baseSettings: dirty)
    try expect(inProcess.samples.count == 2, "in-process comparison scan failed")
    for (a, b) in zip(remote.samples, inProcess.samples) {
        try expect(a.context.fingerprint() == b.context.fingerprint() &&
                   abs(a.ildDb - b.ildDb) < 1e-6 &&
                   abs((a.itdMicroseconds ?? 0) - (b.itdMicroseconds ?? 0)) < 1e-3 &&
                   abs(a.iacc - b.iacc) < 1e-6 &&
                   a.graphEvidence == b.graphEvidence,
                   "JacketAnalyzer subprocess disagreed with in-process Apple HRTF probe")
    }
    print("PASS Spatial basis probe: Apple HRTF/Auto live basis, yaw equivariance, repeatability and isolated worker")
}
