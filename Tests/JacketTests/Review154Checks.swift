import Foundation
@_spi(Validation) import JacketCore

func checkReview154() throws {
    var s = SpatialSettings.adaptiveReference
    s.enabled = true; s.layout = .adaptive; s.primaryAmbientAlgorithm = .covarianceModel
    s.adaptiveAmbientBlend = 0.6; s.primaryImagePreservation = 0.2
    s.next.covarianceStrength = 0.5; s.next.directionalSendCovarianceEnabled = true
    s.next.ambient = .multiband; s.next.diffusionAmount = 0.7; s.next.backend = .hrtfHQ
    try expect(s.usesDirectionalSendCovariance && SpatialPrepConfig(settings:s).directionalSendCovariance > 0 &&
        SpatialPrepConfig(settings:s).covarianceStrength == 0, "one active covariance stage")
    s.next.diffusionAmount = 0
    try expect(!s.usesDirectionalSendCovariance && s.next.directionalSendCovarianceEnabled &&
        SpatialPrepConfig(settings:s).directionalSendCovariance == 0 &&
        SpatialPrepConfig(settings:s).covarianceStrength > 0, "paused directional preference, residual actually active")
    s.next.diffusionAmount = 1; s.primaryImagePreservation = 1
    try expect(!s.usesDirectionalSendCovariance && SpatialPrepConfig(settings:s).covarianceStrength == 0, "image preservation pauses covariance")
    s.primaryImagePreservation = 0.2
    s.next.ambientAngle = 130; s.next.midSend = 0.5; s.next.sideSend = 0.5
    try expect(s.ambientAzimuths == [-130, 130, -65, 65], "AV four point geometry")
    s.next.backend = .phase
    try expect(s.effectiveAmbient == .points && SpatialPrepConfig(settings:s).ambient == .points &&
        s.ambientAzimuths == [-130,130] && s.ambientPointAzimuth(2) == -65 &&
        s.ambientPointAzimuth(3) == 65, "PHASE forces two points and shares distinct geometry")
    s.sideAzimuthDeg = 30
    s.speakerRadiusMeters = 2; s.sideDistanceFactor = 1.25; s.sideElevationMeters = 0.2
    let phasePoints = (0..<4).map { s.phaseSourceTranslation(index: $0) }
    for index in [0, 2] {
        let left = phasePoints[index], right = phasePoints[index + 1]
        try expect(left.x < 0 && right.x > 0 && abs(left.x + right.x) < 0.00001 &&
            abs(left.z - right.z) < 0.00001 && abs(left.y - 0.2) < 0.00001 &&
            left.w == 1 && right.w == 1, "PHASE source transform must keep left and right separate")
    }
    try expect(phasePoints[0].z < 0 && phasePoints[2].z > 0, "PHASE front and rear half-spaces")
    try expect(PlaybackPlan(s,peakProtection:false).streamingBlockReason != nil, "PHASE streaming unavailable")
    s.next.backend = .hrtfHQ; s.streamingAnalysis = true; s.progressiveStart = true
    try expect(PlaybackPlan(s,peakProtection:false).canAppend, "progressive enabled")
    try expect(PlaybackPlan(s,peakProtection:true).progressiveBlockReason != nil, "peak protection prevents append")
    s.layout = .directStereo
    try expect(PlaybackPlan(s,peakProtection:false).streamingBlockReason != nil &&
        PlaybackPlan(s,peakProtection:false).progressiveBlockReason != nil, "non-model scheduling disabled")
    for layout in [SpatialLayout.directStereo, .msThree, .crossfeed] {
        s.layout = layout
        let p = PlaybackPlan(s, peakProtection: false)
        try expect(p.streamingBlockReason == "仅适用于自适应空间增强模式" && !p.canAppend,
                   "inactive layouts must not direct users to a missing P/A panel")
    }
    s.enabled = false
    try expect(PlaybackPlan(s, peakProtection: false).streamingBlockReason == "空间音频已关闭", "disabled startup controls")
    s.enabled = true; s.layout = .adaptive; s.primaryAmbientAlgorithm = .classic
    try expect(PlaybackPlan(s, peakProtection: false).streamingBlockReason?.contains("P/A 分解") == true,
               "adaptive classic has an accessible P/A panel")
    s.layout = .directStereo
    let original = Data([0xFF, 0x03, 0x18])
    var backedUp: Data?
    let cancelled = try ListeningPreset.recoveredLibrary(original: original, replacement: []) { _ in false }
    try expect(cancelled == nil, "cancelled backup must not create a replacement")
    let reset = try ListeningPreset.recoveredLibrary(original: original, replacement: []) { raw in
        backedUp = raw
        return true
    }
    try expect(backedUp == original && reset == Data("[]".utf8), "reset must preserve exact original bytes first")
    var writeFailed = false
    do {
        _ = try ListeningPreset.recoveredLibrary(original: original, replacement: []) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
    } catch {
        writeFailed = true
    }
    try expect(writeFailed, "backup write errors must abort recovery")
    s.trackerSource = .airPodsMotion; s.trackingEnabled = true; s.manualYawEnabled = false
    let start = HeadTrackingConfiguration(settings:s)
    s.sideAzimuthDeg += 10; s.speakerRadiusMeters += 0.1; s.manualYawDeg = 5
    try expect(start == HeadTrackingConfiguration(settings:s), "geometry only leaves capture unchanged")
    s.oneEuroBeta += 0.05
    try expect(start != HeadTrackingConfiguration(settings:s), "filter update changes capture config")
    s.manualYawEnabled = true
    try expect(HeadTrackingConfiguration(settings:s).source == nil, "manual pose stops tracker")
    s.layout = .msThree; s.next.room = .rays
    try expect(!s.usesRays, "M/S layout cannot use image-source room; Mid/Side preview correct")
    print("PASS 0.15.4 covariance routing, effective PHASE geometry, startup and capture configuration")
}

func canonicalizePresets(arguments: [String]) throws {
    guard arguments.count >= 2 else { throw NSError(domain:"JacketChecks",code:1) }
    let output = URL(fileURLWithPath:arguments[0],isDirectory:true)
    try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
    for path in arguments.dropFirst() {
        let source = URL(fileURLWithPath:path)
        let preset = try ListeningPreset.imported(Data(contentsOf:source),existing:[])
        let canonical = try preset.exported()
        let roundtrip = try ListeningPreset.imported(canonical,existing:[])
        try expect(preset.spatial == roundtrip.spatial, "preset DSP round trip: " + source.lastPathComponent)
        try canonical.write(to:output.appendingPathComponent(source.lastPathComponent),options:.atomic)
    }
    print("PASS canonical portable presets: \(arguments.count-1)")
}
