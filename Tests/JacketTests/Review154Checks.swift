import Foundation
@_spi(Validation) import JacketCore

func checkReview154() throws {
    var s = SpatialSettings.adaptiveReference
    s.enabled = true; s.layout = .adaptive; s.primaryAmbientAlgorithm = .covarianceModel
    s.adaptiveAmbientBlend = 0.6; s.primaryImagePreservation = 0.2
    s.next.ambient = .diffuse; s.next.diffusionAmount = 0.7; s.next.backend = .hrtfHQ
    try expect(s.canUseParametricScene, "diffuse route supports parametric scene")
    s.next.ambientAngle = 130; s.next.midSend = 0.5; s.next.sideSend = 0.5
    try expect(s.ambientAzimuths == [-130, 130, -65, 65], "AV four point geometry")
    s.streamingAnalysis = true; s.progressiveStart = true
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
    s.layout = .msThree; s.next.room = .calibrated
    try expect(s.effectiveRoomEngine == .apple, "M/S layout uses Apple room")
    print("PASS 0.15.4 covariance routing, ambient geometry, startup and capture configuration")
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
