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
    try checkProbeAnalysis()
    typealias Page = SpatialSettingsPanel
    var draft = SpatialSettings.adaptiveReference
    draft.enabled = false
    try expect(Page.visible(in:draft) == [.overview], "disabled mode exposes audio settings")
    draft.enabled = true
    for layout in SpatialLayout.selectableModes {
        draft.selectLayout(layout)
        let pages = Page.visible(in:draft)
        try expect(pages.first == .overview && Set(pages).count == pages.count &&
                   pages.contains(.analysis) == (layout == .adaptive) &&
                   pages.contains(.ambient) == (layout == .adaptive) &&
                   pages.contains(.bands) == (layout == .msThree) &&
                   pages.contains(.room) == layout.supportsRoom &&
                   pages.contains(.pose) == layout.usesHeadTracking &&
                   pages.contains(.renderer) == layout.usesHeadTracking &&
                   pages.contains(.scene) == layout.hasPointSources, "wrong settings for " + layout.title)
    }
    draft.selectLayout(.adaptive)
    draft.adaptiveAmbientBlend = 0
    try expect(Page.visible(in:draft).contains(.ambient) && !draft.hasPA, "bypass hides the re-enable control")
    try expect(Page.matching("wpe") == .analysis && Page.matching("空间 扩散") == .ambient &&
               Page.matching("头动") == .pose && Page.matching("HRIR") == .renderer &&
               Page.matching("M/S") == .bands && Page.matching("") == nil,"search routes")
    print("PASS Settings: 5 layout routes, bypass recovery and keyword navigation")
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

private func checkProbeAnalysis() throws {
    let build = "fixture"
    var keys = Set<String>()
    for rate in SpatialProbePlan.rates {
        var left = [Double](repeating: 0, count: 16384), right = left
        left[8192] = 0.25
        right[8201] = 0.125
        let result = try require(ProbeSpectrum.measure(left,right,rate:rate,impulse:0.25),"probe response")
        try expect(result.centersHz.count == 37 && result.bandIldDb.count == 4, "response band counts")
        try expect(result.leftDb.allSatisfy { abs($0) < 1e-7 } &&
                   result.rightDb.allSatisfy { abs($0+6.020599913) < 1e-6 } &&
                   result.bandIldDb.allSatisfy { abs($0-6.020599913) < 1e-6 }, "delay contaminated magnitude")
        try expect(abs(result.gainDb - 10*log10(1.25)) < 1e-7, "impulse gain normalization")
        try expect(abs((result.thresholdITDUs ?? 0) - 9e6/rate) < 1e-7, "ITD sign or scaling")
        let mirror = try require(ProbeSpectrum.measure(right,left,rate:rate,impulse:0.25),"mirrored probe")
        try expect(mirror.leftDb == result.rightDb && mirror.rightDb == result.leftDb &&
                   mirror.thresholdITDUs == -(result.thresholdITDUs ?? 0), "ear swap")
        try expect(result.trebleDip(left: true) == nil && result.trebleDip(left:false) == nil,"false notch")
        let json = try JSONEncoder().encode(result)
        let restored = try JSONDecoder().decode(ProbeSpectrum.self, from:json)
        try expect(restored == result,"spectrum JSON")
        let request = SpatialBasisRequest(sampleRate: rate, azimuthDeg: 0)
        let context = SpatialBasisProbe.makeContext(for:request, settings:try SpatialBasisProbe.makeSettings(for:request),
                                                    placedAzimuthDeg:0, osBuild:build)
        func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        }
        var row: [String:Any] = ["request":try object(request), "context":try object(context), "graphEvidence":"fixture",
                              "frontNodeCount":2, "ambientPointNodeCount":0, "mirrorPathCount":0, "latePointNodeCount":0,
                              "peakAbs":0.25, "peakDbFS":-12.04, "truePeakDbTP":-12.04, "nonSilent":true,
                              "ildDb":6.0206, "iacc":1, "spectrum":try object(result)]
        func sweep(_ rows: [[String:Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject:["schemaVersion":2, "spatialMixerAvailable":true,
                "osBuild":build, "osVersion":build, "samples":rows, "errors":[]])
        }
        let imported = try SpatialBasisScanReport.readSweep(sweep([row]))
        try expect(imported.samples.first?.spectrum == result,"valid probe scan rejected")
        let duplicate = try sweep([row,row])
        var broken = try object(result) as! [String:Any]
        broken["rightDb"] = [0]
        row["spectrum"] = broken
        for invalid in [duplicate,try sweep([row]),Data(count:2_097_153)] {
            let decoded = try? SpatialBasisScanReport.readSweep(invalid)
            try expect(decoded == nil,"invalid scan accepted")
        }
        for backend in [SpatialBackend.hrtfHQ, .automatic] {
            for quick in [true,false] {
                keys.insert(SpatialCalibrationReport.contextKey(backend:backend,sampleRate:rate,osBuild:build,quick:quick))
                var settings = SpatialSettings.adaptiveReference
                settings.sideAzimuthDeg = 27.5
                let plan = SpatialProbePlan.sweep(base:settings,backend:backend,rate:rate,quick:quick,yaw:30)
                let controls = SpatialProbePlan.yawControls(for: plan.requests[0])
                try expect(controls.map(\.azimuthDeg) == [-60,-30,0] &&
                           controls.allSatisfy { $0.yawDeg == 0 && $0.backend == backend && $0.sampleRate == rate } &&
                           SpatialProbePlan.yawControls(for: controls[0]).isEmpty,"incorrect yaw controls")
                let angles = plan.requests.map(\.azimuthDeg)
                try expect(Set(angles).count == angles.count && angles == angles.reversed().map { -$0 }
                           && angles.contains(0) && angles.contains(27.5) && angles.contains(-135), "incomplete/split scan")
                for request in plan.requests {
                    try request.validate()
                    let s = try SpatialBasisProbe.makeSettings(for: request, base:settings)
                    try expect(request.yawDeg == 30 && s.effectiveBackend == backend && !s.effectiveRoomEnabled,"probe isolation")
                    if request.azimuthDeg == 0 { try expect(s.frontAngle == 0,"center not at zero") }
                }
            }
        }
    }
    try expect(keys.count == 16 && SpatialCalibrationReport.linkedSDK > 0, "calibration key collision or SDK missing")
    try expect(ProbeSpectrum.measure([Double](repeating:0,count:100),[Double](repeating:0,count:100),rate:48000,impulse:0.25) == nil, "silent input")
    try expect(SpatialProbePlan.three(target:0,alpha:45) == [0,0,1] &&
               SpatialProbePlan.three(target:-45,alpha:45) == [1,0,0] &&
               SpatialProbePlan.three(target:45,alpha:45) == [0,1,0], "three point routing")
    for a in [30.0,45,60] {
        for az in stride(from:0.0,through:a,by:1) {
            let p = SpatialProbePlan.pair(tangent:true,target:az,alpha:a)
            let m = SpatialProbePlan.pair(tangent:true,target:-az,alpha:a)
            try expect(abs(p[0]-m[1]) < 1e-12 && abs(p[0]+p[1]-1) < 1e-12 && p[0] <= p[1],"tangent weights")
        }
    }
    let curve: [(Double,Double)] = [(-30,10),(0,0),(30,-10),(135,0)]
    try expect(SpatialProbePlan.inverseFrontILD(5,points:curve) == -15 &&
               SpatialProbePlan.inverseFrontILD(0,points:curve) == 0 &&
               SpatialProbePlan.inverseFrontILD(12,points:curve) == nil &&
               SpatialProbePlan.inverseFrontILD(-5,points:curve+[(60,0)]) == nil, "ambiguous ILD inverse")
    print("PASS Spatial probe: validated scan import, yaw controls, ear-swap, four rates, 37 frequency points, 6.0206 dB ILD, 9-sample ITD, 16 cache keys, panning and inverse ambiguity")
}
