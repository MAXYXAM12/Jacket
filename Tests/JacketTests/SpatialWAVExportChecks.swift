import AVFoundation
import Foundation
import JacketCore

@MainActor func checkSpatialWAVExport() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jacket-wav-\(UUID())")
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:directory) }
    let source = directory.appendingPathComponent("source.caf")
    let format = AudioPipeline.makeOutputFormat(targetSampleRate:48_000)
    let count:AVAudioFrameCount = 9_143
    do {
        let input = try require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:count),"WAV export fixture")
        input.frameLength = count
        let channels = try require(input.floatChannelData,"fixture planes")
        channels[0].update(repeating:0,count:Int(count))
        channels[1].update(repeating:0,count:Int(count))
        channels[0][512] = 0.25
        channels[0][3011] = -0.125
        let file = try AVAudioFile(forWriting:source,settings:format.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        try file.write(from:input)
    }
    let original = try Data(contentsOf:source)
    var s = SpatialSettings()
    s.enabled = true; s.layout = .crossfeed; s.erEnabled = false
    let configuration = SpatialExportSettings(spatial:s)
    let wav = directory.appendingPathComponent("crossfeed.wav")
    var fractions: [Double] = []
    let result = try await SpatialWAVExport.write(source:source,to:wav,settings:configuration) {
        if case let .rendering(fraction) = $0 { fractions.append(fraction) }
    }
    try expect(fractions.first == 0 && fractions.last == 1 && fractions == fractions.sorted(),"WAV export progress")
    try expect(result.frames == Int64(count) && result.sampleRate == 48_000 && result.samplePeak > 0,
               "native WAV sample count and nonzero signal")
    let pcm = try AVAudioFile(forReading:wav)
    let decoded = try require(AVAudioPCMBuffer(pcmFormat:pcm.processingFormat,frameCapacity:count),"decode exported WAV")
    try pcm.read(into:decoded)
    let data = try require(decoded.floatChannelData,"export planes")
    try expect((0..<Int(count)).contains(where:{ abs(data[1][$0]) > 0.00001 }),
               "Crossfeed moved energy into the originally silent ear")
    let originalAfterExport = try Data(contentsOf:source)
    try expect(originalAfterExport == original,"source unchanged")

    let reference = try ReferenceBinauralDataset.read(Data(#"{"format":"jacket-stereo-brir-1","sampleRate":48000,"license":"synthetic","leftSpeakerToLeft":[1,0],"leftSpeakerToRight":[0,0.5],"rightSpeakerToLeft":[0,0.5],"rightSpeakerToRight":[1,0]}"#.utf8))
    s.layout = .directStereo; s.next.backend = .hrtfHQ
    s.manualYawEnabled = false; s.trackingEnabled = false; s.outputLimiter = false
    let custom = directory.appendingPathComponent("reference.wav")
    let rendered = try await SpatialWAVExport.write(source:source,to:custom,settings:.init(spatial:s,reference:reference))
    try expect(rendered.usedCustomRenderer && rendered.samplePeak > 0,"custom renderer used once")
    s.trackingEnabled = true
    let tracked = SpatialExportSettings(spatial:s,reference:reference)
    try expect(tracked.summary.contains("HRTF HQ") && !tracked.summary.contains("BRIR"),"lock backend before freezing pose")

    // Exercise the graph used by P/A, including its same-rate HRTF output.
    s = SpatialSettings.adaptiveReference
    s.enabled = true; s.layout = .adaptive; s.next.backend = .hrtfHQ; s.erEnabled = false
    let pa = directory.appendingPathComponent("pa.wav")
    s.next.adaptiveRoom = false
    if AppleCapabilities.spatialMixer {
        let adaptive = try await SpatialWAVExport.write(source:source,to:pa,settings:.init(spatial:s))
        try expect(adaptive.frames == Int64(count) && adaptive.samplePeak > 0,"P/A → binaural WAV is not silent")
        s.layout = .directStereo
        s.trackingEnabled = false
        s.outputLimiter = false
        s.sideAzimuthDeg = 35
        s.sideReverbBlend = 0.7
        s.next.room = .calibrated
        func render(_ wet: Bool) async throws -> (Double, Double, Double) {
            var q = s
            q.erEnabled = wet
            let url = directory.appendingPathComponent(wet ? "room.wav" : "dry.wav")
            let result = try await SpatialWAVExport.write(source:source,to:url,settings:.init(spatial:q))
            let file = try AVAudioFile(forReading:url)
            let pcm = try require(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(result.frames)),"WAV read")
            try file.read(into:pcm)
            let d = try require(pcm.floatChannelData,"WAV output")
            var l = 0.0, r = 0.0, tail = 0.0
            for i in 0..<Int(result.frames) {
                let a = Double(d[0][i]), b = Double(d[1][i])
                if i < Int(count) { l += a*a; r += b*b } else { tail += a*a+b*b }
            }
            return (l,r,tail)
        }
        let dry = try await render(false), wet = try await render(true)
        try expect(dry.0 > 0 && dry.1 > 0 && dry.2 == 0 && wet.2 > 1e-15,"HRTF opposite ear and artificial tail")
        print("PASS Apple WAV graph · ear energies",dry.0,dry.1,"tail",wet.2)
    } else {
        var safe = false
        do { _ = try await SpatialWAVExport.write(source:source,to:pa,settings:.init(spatial:s)) }
        catch { safe = !FileManager.default.fileExists(atPath:pa.path) }
        try expect(safe,"missing mixer fails safely")
        print("SKIP Apple graph · PASS unavailable mixer isolation")
    }

    let destination = directory.appendingPathComponent("keep.wav")
    let preserved = Data("leave existing data intact".utf8)
    try preserved.write(to:destination)
    let cancelled = Task { @MainActor in
        try await SpatialWAVExport.write(source:source,to:destination,settings:configuration,allowReplacing:true) { p in
            if case .rendering = p { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    var cancelledAsExpected = false
    do { _ = try await cancelled.value }
    catch is CancellationError { cancelledAsExpected = true }
    let dataAfterCancel = try Data(contentsOf:destination)
    let items = try FileManager.default.contentsOfDirectory(atPath:directory.path)
    try expect(cancelledAsExpected && dataAfterCancel == preserved && !items.contains(where:{$0.hasPrefix(".Jacket-export-")}),
               "cancel preserves existing file and removes staging")

    s.layout = .directStereo; s.next.backend = .phase
    let forbidden = directory.appendingPathComponent("phase.wav")
    var rejected = false
    do { _ = try await SpatialWAVExport.write(source:source,to:forbidden,settings:.init(spatial:s)) }
    catch { rejected = true }
    try expect(rejected && !FileManager.default.fileExists(atPath:forbidden.path),"PHASE export rejects rather than substitutes")
    print("PASS spatial WAV: fixed-pose Crossfeed, frame counts, cancellation and PHASE guard")
}
