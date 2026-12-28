import AVFoundation
import Foundation
@_spi(Validation) import JacketCore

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
        channels[0][512] = 0.5
        channels[0][3011] = -0.125
        let file = try AVAudioFile(forWriting:source,settings:format.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        try file.write(from:input)
    }
    try await check151(directory)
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
    s.next.backend = .phase
    let phase = SpatialExportSettings(spatial:s,reference:reference)
    try expect(!phase.summary.contains("BRIR") && phase.summary.contains("PHASE"), "PHASE owns binaural rendering")
    s.next.backend = .hrtfHQ
    // Overload a synthetic HRIR/BRIR output, not the source file, to check
    // that limiting happens after convolution and never changes the backend.
    let elevated = try ReferenceBinauralDataset.read(Data(#"{"format":"jacket-stereo-brir-1","sampleRate":48000,"license":"synthetic","leftSpeakerToLeft":[8,0],"leftSpeakerToRight":[4,0],"rightSpeakerToLeft":[4,0],"rightSpeakerToRight":[8,0]}"#.utf8))
    let hot = try await SpatialWAVExport.write(source:source,to:directory.appendingPathComponent("hot.wav"),
        settings:.init(spatial:s,reference:elevated))
    s.outputLimiter = true
    let limitedURL = directory.appendingPathComponent("limited.wav")
    let limited = try await SpatialWAVExport.write(source:source,to:limitedURL,settings:.init(spatial:s,ceilingDb:-3,reference:elevated))
    let target = Float(pow(10.0,-3.0/20))
    try expect(hot.usedCustomRenderer && hot.samplePeak > 1 && limited.usedCustomRenderer &&
        abs(limited.samplePeak - target) < 0.00001 && limited.frames == hot.frames,
        "custom BRIR uses linked post-convolution sample limiting without changing the backend or length")
    let limitedFile = try AVAudioFile(forReading:limitedURL)
    let limitedPCM = try require(AVAudioPCMBuffer(pcmFormat:limitedFile.processingFormat,
        frameCapacity:AVAudioFrameCount(limited.frames)), "limited BRIR fixture")
    try limitedFile.read(into:limitedPCM)
    let limitedData = try require(limitedPCM.floatChannelData,"limited BRIR planes")
    try expect(abs(limitedData[0][512] * 0.5 - limitedData[1][512]) < 0.0001,
        "post-convolution limiting must preserve the stereo sample ratio")
    s.outputLimiter = false
    for db in [-6.0,-1.0] {
        let protectedURL = directory.appendingPathComponent("protected-\(db).wav")
        let protected = try await SpatialWAVExport.write(source:source,to:protectedURL,
            settings:.init(spatial:s,protection:true,ceilingDb:db,reference:elevated))
        try expect(protected.usedCustomRenderer && protected.frames == hot.frames &&
            protected.samplePeak <= Float(pow(10,db/20)) + 0.00001,"custom BRIR static protection respects ceiling")
    }
    // A quiet convolution of a hot dry source must not receive an unnecessary
    // dry peak cut. Use a stringent ceiling below the source's peak.
    let attenuated = try ReferenceBinauralDataset.read(Data(#"{"format":"jacket-stereo-brir-1","sampleRate":48000,"license":"synthetic","leftSpeakerToLeft":[0.1,0],"leftSpeakerToRight":[0.05,0],"rightSpeakerToLeft":[0.05,0],"rightSpeakerToRight":[0.1,0]}"#.utf8))
    // Use a floating-point source above the configurable ceiling.
    let hotSource = directory.appendingPathComponent("hot-source.caf")
    let hotBuffer = try require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:count),"hot source")
    hotBuffer.frameLength = count
    let h = try require(hotBuffer.floatChannelData,"hot source planes")
    h[0].update(repeating:0,count:Int(count)); h[1].update(repeating:0,count:Int(count)); h[0][512] = 1.5
    do {
        let hotFile = try AVAudioFile(forWriting:hotSource,settings:format.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        try hotFile.write(from:hotBuffer)
    }
    let unprotected = try await SpatialWAVExport.prepare(hotSource,settings:.init(spatial:s,reference:attenuated))
    let protectedQuiet = try await SpatialWAVExport.prepare(hotSource,settings:.init(spatial:s,protection:true,ceilingDb:-6,reference:attenuated))
    try expect(abs(unprotected.binauralPostProcessing!.analysis.samplePeakDb - protectedQuiet.binauralPostProcessing!.analysis.samplePeakDb) < 0.001 &&
        abs(protectedQuiet.analysis.gainAppliedDb) < 0.001 &&
        abs(protectedQuiet.binauralPostProcessing!.staticGainDb) < 0.001,
        "quiet BRIR must not receive dry peak attenuation or be boosted")
    print("PASS quiet custom BRIR avoids duplicate dry peak attenuation")
    s.outputLimiter = true
    let both = try await SpatialWAVExport.write(source:source,to:directory.appendingPathComponent("both.wav"),
        settings:.init(spatial:s,protection:true,ceilingDb:-4,reference:elevated))
    try expect(both.usedCustomRenderer && both.samplePeak <= Float(pow(10,-4.0/20)) + 0.00001,
        "custom BRIR limiter and static protection respect the same ceiling")
    s.outputLimiter = false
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

@MainActor private func check151(_ directory:URL) async throws {
    // Float32 exactly represents signed 16/24-bit PCM. Use asymmetric planes
    // and an odd remainder so a swap or short final block fails.
    let rate = 48_000.0
    let fmt = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
    for bits in [16,24,32] {
        let url = directory.appendingPathComponent("direct-\(bits).wav")
        let n = 32771
        let b = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(n)),"fixture")
        b.frameLength = b.frameCapacity
        let x = b.floatChannelData!
        let scale = Float(1 << (bits == 16 ? 15 : 23))
        for i in 0..<n {
            x[0][i] = Float((i*3571)%Int(scale)-Int(scale/2))/scale
            x[1][i] = bits == 32 ? Float(sin(Double(i)*0.05)*0.7) : (x[0][i] == 0 ? 0 : -x[0][i])
        }
        // Build bytes directly: system Float→integer writers may add dither.
        var bytes = Data("RIFF".utf8)
        func put(_ v:UInt32, _ count:Int = 4) {
            for k in 0..<count { bytes.append(UInt8(truncatingIfNeeded:v >> (k*8))) }
        }
        let stride = bits/4
        put(UInt32(36+n*stride)); bytes.append(Data("WAVEfmt ".utf8))
        put(16); put(bits == 32 ? 3 : 1,2); put(2,2); put(48000); put(UInt32(48000*stride))
        put(UInt32(stride),2); put(UInt32(bits),2); bytes.append(Data("data".utf8)); put(UInt32(n*stride))
        for i in 0..<n {
            for c in 0..<2 {
                put(bits == 32 ? x[c][i].bitPattern : UInt32(bitPattern:Int32(x[c][i]*scale)),bits/8)
            }
        }
        try bytes.write(to:url)
        let direct = try AudioPipeline.prepareDirect(url:url)
        try expect(direct.truncatedFrames == 0 && direct.buffer.frameLength == n,"direct frame count")
        for c in 0..<2 {
            try expect(memcmp(x[c],direct.buffer.floatChannelData![c],n*4)==0,"exact Float32 decode \(bits)")
        }
        print("PASS native PCM",bits,"→ Float32")
    }
    let url = try makeTestFile(rate:rate,seconds:5.138)
    defer { try? FileManager.default.removeItem(at:url) }
    var s = SpatialSettings.adaptiveReference
    s.enabled = true; s.streamingAnalysis = true; s.next.understand = false
    s.next.backend = .hrtfHQ; s.trackingEnabled = false; s.outputLimiter = false
    s.next.adaptiveRoom = true; s.erEnabled = true; s.next.room = .calibrated
    s.next.lateEnabled = true; s.next.jointRoomBudget = true
    s.earlyLevelDb = -2; s.lateLevelDb = -5; s.sideReverbBlend = 0.7
    s.next.independentCenter = true; s.next.fiveDirections = true
    s.next.confidenceProtectionEnabled = true; s.next.multiResolution = true
    try expect(s.usesFiveDirections && !s.usesIndependentCenter && DirectionalRoom.wetTrimDB(s) < 0,"five-way topology / wet budget")
    let audit = try SpatialAudit.run(s)
    try expect(audit.foldError < 1e-6 && audit.fiveDirectionEnergy.allSatisfy { $0 > 0 },"five-way fold")
    let plan = SpatialExportSettings(spatial:s)
    let work = PreparationWork(expectsMusic:false,prefix:{ _,_ in })
    let ref = try AudioPipeline.prepare(url:url,targetSampleRate:rate,peakProtection:false,ceilingDb:-1,
        spatial:.init(settings:s),work:work)
    let out = try await SpatialWAVExport.prepare(url,settings:plan)
    let n = Int(ref.buffer.frameLength)
    func buses(_ a:PreparedAudio) -> [AVAudioPCMBuffer] {
        guard let c = a.spatial else { return [] }
        return c.buffers + c.routed + [c.stereoBuffer,c.lateBed].compactMap { $0 }
    }
    try expect(ref.spatial?.buffers.count == 5 && buses(ref).count == buses(out).count && out.buffer.frameLength > n,"streaming topology")
    for (a,b) in zip(buses(ref),buses(out)) {
        for c in 0..<Int(a.format.channelCount) {
            try expect(memcmp(a.floatChannelData![c],b.floatChannelData![c],n*4)==0,"windowed program null")
        }
    }
    print("PASS windowed 5-way PCM, fold",audit.foldError,"wet trim",DirectionalRoom.wetTrimDB(s))
    guard AppleCapabilities.spatialMixer else { return }
    let path = directory.appendingPathComponent("five.wav")
    _ = try await SpatialWAVExport.write(source:url,to:path,settings:plan)
    let wav = try AVAudioFile(forReading:path)
    let engine = AVAudioEngine()
    try engine.enableManualRenderingMode(.offline,format:fmt,maximumFrameCount:4096)
    let renderer = SpatialRenderer(engine:engine)
    defer { renderer.stop(); engine.stop(); renderer.disconnect() }
    renderer.apply(s)
    try renderer.connect(layout:s.layout,outputFormat:fmt)
    renderer.setHeadroomGain(ref.spatialHeadroomGain)
    engine.prepare(); try engine.start()
    try renderer.schedule(channels:ref.spatial,stereoBuffer:ref.buffer,layout:s.layout,offset:0,completion:{})
    renderer.restoreListener(); renderer.play()
    let a = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:4096),"reference mixer")
    let b = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:4096),"readback")
    var power = 0.0, difference = 0.0, peak = 0.0
    for offset in stride(from:0,to:n,by:4096) {
        let len = AVAudioFrameCount(min(4096,n-offset))
        guard try engine.renderOffline(len,to:a) == .success else { throw CheckError(message:"manual playback") }
        try wav.read(into:b,frameCount:len)
        try expect(a.frameLength == len && b.frameLength == len,"aligned mixer blocks")
        for c in 0..<2 {
            for i in 0..<Int(len) {
                let x = Double(a.floatChannelData![c][i]), d = x-Double(b.floatChannelData![c][i])
                power += x*x; difference += d*d; peak = max(peak,abs(d))
            }
        }
    }
    print("Apple mixer vs WAV · peak",peak,"relative RMS",sqrt(difference/max(1e-20,power)))
    try expect(power > 1e-9 && difference < power*1e-6,"independent mixer vs WAV below -60 dB")
}
