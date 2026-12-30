import Foundation
import JacketCore

func checkPipelineTrace() throws {
    let source = try makeTestFile(rate:48_000,seconds:0.4)
    defer { try? FileManager.default.removeItem(at:source) }
    let direct = try AudioPipeline.prepareDirect(url:source)
    let dt = try require(direct.trace,"direct evidence")
    try expect(dt.src == "同率旁路" && dt.precision.contains("Float32") && dt.observations.count == 1,"direct trace")
    var s = SpatialSettings.adaptiveReference
    s.enabled = true; s.layout = .msThree
    s.sideMidCrossoverHz = 4000; s.hfSoftenFcHz = 2400; s.normalize()
    s.roomEnabledAcrossLayouts = false
    let ms = try AudioPipeline.prepare(url:source,targetSampleRate:96_000,peakProtection:false,ceilingDb:-1,
        spatial:.init(settings:s),converter:.jacket)
    let mt = try require(ms.trace,"M/S evidence")
    try expect(mt.src == ms.filterInfo?.summary && mt.analysis.contains("M/S") &&
               mt.observations.count == 4 && mt.spatialParameters.contains(where:{$0.contains("4500")}),
               "actual FIR, three sound sources and effective crossovers")
    try expect(mt.observations.allSatisfy{$0.rate==96_000 && $0.nonfiniteSamples==0},"sample format and finite data")
    _ = try JSONEncoder().encode(mt)
    var changedLayout = s
    changedLayout.selectLayout(.directStereo)
    try expect(changedLayout.change(from:s) != .live, "layout change cannot be live-only")
    var cleanHRIR = SpatialSettings()
    cleanHRIR.enabled = true; cleanHRIR.selectLayout(.directStereo)
    cleanHRIR.roomEnabledAcrossLayouts = false; cleanHRIR.trackingEnabled = false
    cleanHRIR.manualYawEnabled = false; cleanHRIR.outputLimiter = false
    try expect(cleanHRIR.customBinauralBlockers.isEmpty, "clean fixed-pose directStereo has no custom HRIR blockers")
    print("PASS actual direct/SRC/M-S PCM trace, finite JSON, ordered crossovers, layout and HRIR gates")
}
