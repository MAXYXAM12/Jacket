import Foundation
import AVFAudio
import JacketCore

private func testSignal(rate: Double, count: Int) -> AVAudioPCMBuffer {
    let format = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
    let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count))!
    buffer.frameLength = AVAudioFrameCount(count)
    let x = buffer.floatChannelData!
    var seed: UInt64 = 87
    func noise() -> Float {
        seed = 2862933555777941757 &* seed &+ 3037000493
        return Float(Int32(truncatingIfNeeded:seed>>32))/Float(Int32.max)
    }
    for i in 0..<count {
        let t = Double(i)/rate
        let voice = Float(0.17*sin(2 * .pi * 313*t) + 0.10*sin(2 * .pi * 843*t))
        x[0][i] = voice+noise()*0.09
        x[1][i] = voice+noise()*0.12
    }
    return buffer
}

func checkAdaptiveSettings() throws {
    let primary = CGRect(x:0.1,y:0.3,width:0.2,height:0.3)
    let passer = CGRect(x:0.62,y:0.23,width:0.3,height:0.42)
    try expect(FacePoseTracker.choose(boxes:[passer,primary],target:primary)==1,"Vision face continuity")
    try expect(FacePoseTracker.choose(boxes:[passer],target:primary)==nil,"Vision identity hold")
    let mono = try autoreleasepool { () throws -> AVAudioPCMBuffer in
        let buf = testSignal(rate:48000,count:10000)
        buf.floatChannelData![1][8000] = 0.245
        guard let part = PCMWindow.view(buf,start:7000,channel:1),
              let tail = PCMWindow.view(part,start:1000) else { throw CheckError(message:"PCM window creation") }
        try expect(tail.floatChannelData![0]==buf.floatChannelData![1].advanced(by:8000),"PCM view copied")
        try expect(PCMWindow.view(buf,start:10000)==nil && PCMWindow.view(buf,channel:2)==nil,"out of range window")
        return tail
    }
    try expect(mono.floatChannelData![0][0]==0.245 && mono.frameLength==2000,"PCM source lifetime")
    print("PASS  Noncopying PCM view, nested seek, bounds and owner lifetime")
    let initial = SpatialSettings.adaptiveReference
    let saved = try JSONEncoder().encode(initial)
    let settings = try JSONDecoder().decode(SpatialSettings.self,from:saved)
    try expect(settings==initial,"空间配置未能往返")
    let legacy = try JSONDecoder().decode(SpatialSettings.self,from:Data(#"{"layout":"adaptive","enabled":true}"#.utf8))
    try expect(legacy.next.ambient == .quad && !legacy.effectiveRoomEnabled,"部分 JSON 默认环境床路由")
    var alt = settings; alt.outputLimiter = true
    try expect(alt.requiresPreparation(comparedTo:settings),"限幅拓扑应重建")
    alt = settings; alt.next.ambientAngle = 130
    try expect(!alt.requiresPreparation(comparedTo:settings),"点声源角度无需重做 DSP")
    alt.next.ambient = .quad
    try expect(alt.requiresPreparation(comparedTo:settings),"声道路由变化必须重建")
    alt.next.adaptiveRoom = true; alt.normalize()
    try expect(!SpatialPrepConfig(settings:alt).separateTail,"Apple 房间不叠加独立离线晚场")
    alt.trackerSource = .system; alt.trackingEnabled = true; alt.manualYawEnabled = true
    try expect(!alt.nativeTracking,"手动头位优先")
    for side in 0...1 {
        let rays = SpatialScene.reflections(initial,side:side)
        try expect(rays.count == 6 && rays.allSatisfy { $0.relativeDelaySeconds > 0 && $0.gain <= 1 },"镜像反射路径")
    }
    var sum: Double = 0
    for rate in [44100.0,48000,88200,96000] {
        let n = Int(rate/3)
        let input = testSignal(rate:rate,count:n)
        let x = input.floatChannelData!
        for route in AmbientRoute.allCases {
            var cfg = SpatialPrepConfig(settings:settings)
            cfg.ambient = route
            guard let ch = SpatialPreprocessor.process(stereo:input,config:cfg),
                let a = ch.stereoBuffer?.floatChannelData else { throw CheckError(message:"路由失败") }
            let routes: [AmbientRoute:Int] = [.points:2,.quad:1,.diffuse:4]
            try expect(ch.routed.count == routes[route],"环境路由通道数")
            if route == .quad { try expect(ch.routed[0].format.channelCount==4 && ch.routed[0].format.channelLayout != nil,"Quad layout") }
            for c in 0..<2 {
                let p = ch.buffers[c].floatChannelData![0]
                for i in 0..<n {
                    try expect(abs(x[c][i]-p[i]-a[c][i])<1e-6,"分支重构误差")
                    sum += Double(a[c][i]*a[c][i])
                }
                if route == .points { try expect(ch.routed[c].floatChannelData![0][n/2]==a[c][n/2],"点源映射") }
            }
            for b in ch.routed {
                for c in 0..<Int(b.format.channelCount) {
                    let y = b.floatChannelData![c]
                    try expect((0..<n).allSatisfy { y[$0].isFinite },"环境声非有限值")
                }
            }
        }
        var cfg = SpatialPrepConfig(settings:settings)
        cfg.midSend = 0; cfg.sideSend = 0
        let dry = SpatialPreprocessor.process(stereo:input,config:cfg)!
        try expect((0..<n).allSatisfy { dry.buffers[0].floatChannelData![0][$0] == x[0][$0] },"零发送应透明")
        try expect(SpatialPreprocessor.process(stereo:input,config:cfg,isCancelled:{true}) == nil,"未取消")
    }
    try expect(sum>0,"环境声静音")
    print("PASS  Spatial settings, 12 rays, 4 rates × 5 routes, complement, bypass, cancellation")
    for (rate,n) in [(48000.0,217123),(96000.0,54002)] {
        let input = testSignal(rate:rate,count:n)
        let cfg = SpatialPrepConfig(settings:settings)
        let t = Date()
        guard let baseline = SpatialPreprocessor.process(stereo:input,config:cfg),
              let result = SpatialPreprocessor.process(stereo:input,config:cfg) else {
            throw CheckError(message:"纯 DSP 准备失败")
        }
        var error:Float = 0
        for c in 0..<2 {
            let x = input.floatChannelData![c], y = result.buffers[c].floatChannelData![0]
            let ref = baseline.buffers[c].floatChannelData![0], a = result.stereoBuffer!.floatChannelData![c]
            for i in 0..<n {
                try expect(y[i].isFinite && y[i].bitPattern == ref[i].bitPattern,"纯 DSP 输出非有限或不确定")
                error = max(error,abs(x[i]-y[i]-a[i]))
            }
        }
        try expect(error < 1e-6,"纯 DSP 重构误差")
        print(String(format:"PASS  Pure-DSP P/A determinism & reconstruction %d Hz, n=%d maxError=%.3g elapsed=%.3fs",Int(rate),n,error,Date().timeIntervalSince(t)))
    }
}

func makeTestFile(rate: Double, seconds: Double) throws -> URL {
    let b = testSignal(rate:rate,count:Int(rate*seconds))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Jacket-\(UUID().uuidString).wav")
    do {
        let file = try AVAudioFile(forWriting:url,settings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVLinearPCMBitDepthKey:16,
            AVSampleRateKey:rate, AVNumberOfChannelsKey:2, AVLinearPCMIsFloatKey:false
        ],commonFormat:.pcmFormatFloat32,interleaved:false)
        try file.write(from:b)
    }
    let test = try AVAudioFile(forReading:url)
    print("Fixture WAV", test.length, test.processingFormat.sampleRate, "mixer",AppleCapabilities.spatialMixer)
    return url
}

func checkMastering() throws {
    for (rate, factor) in [(44100.0,2.0),(48000,2),(44100,4),(48000,4),(96000,1)] {
        let url = try makeTestFile(rate:rate,seconds:1.75)
        defer { try? FileManager.default.removeItem(at:url) }
        for mode in SRCMode.allCases where mode != .jacket {
            let audio = try AudioPipeline.prepare(url:url,targetSampleRate:rate*factor,peakProtection:true,
                ceilingDb:-1,spatial:.init(settings:.adaptiveReference),converter:mode)
            let n = Int(audio.buffer.frameLength)
            try expect(abs(n-Int(rate*1.75*factor))<=1 && audio.analysis.truePeakDb.isFinite && audio.filterInfo==nil,"Apple SRC 帧数或峰值异常")
            try expect(audio.analysis.truePeakDb > -30 && audio.analysis.truePeakDb < 0,"Apple SRC 静音或过载")
            print("PASS  \(mode.title) / native \(Int(rate)) → \(Int(rate*factor)) Hz, \(n) frames")
        }
        try expect(SRCMode.restored(nil,legacyMastering:true) == .mastering,"legacy Mastering")
        try expect(SRCMode.restored(nil,legacyMastering:false) == .jacket,"legacy FIR")
        for mode in SRCMode.allCases {
            try expect(SRCMode.restored(mode.rawValue,legacyMastering:true) == mode,"SRC mode persistence")
        }
    }
}

func profilePlayback() async throws {
    let rate = 44100.0
    let seconds = Double(ProcessInfo.processInfo.environment["JACKET_BENCH_SECONDS"] ?? "") ?? 180
    let url = try makeTestFile(rate:rate,seconds:seconds)
    defer { try? FileManager.default.removeItem(at:url) }
    var settings = SpatialSettings.adaptiveReference
    settings.next.ambient = .diffuse
    settings.next.midSend = 0.9
    settings.next.adaptiveRoom = true
    settings.next.room = .calibrated
    settings.next.backend = .hrtfHQ
    settings.erPreset = .cathedral
    print("logical CPU", ProcessInfo.processInfo.activeProcessorCount)
    let cfg = SpatialPrepConfig(settings:settings)
    var t = ProcessInfo.processInfo.systemUptime, cpu = clock()
    func report(_ step:String) {
        let wall = ProcessInfo.processInfo.systemUptime - t, used = Double(clock()-cpu)/Double(CLOCKS_PER_SEC)
        print(String(format:"%@ %.3fs · CPU %.3fs · %.2f cores",step,wall,used,used/wall))
        fflush(stdout)
        t = ProcessInfo.processInfo.systemUptime
        cpu = clock()
    }
    let source = try AudioPipeline.prepare(url:url,targetSampleRate:rate,peakProtection:false,ceilingDb:-1)
    report("decode + meters")
    try autoreleasepool {
        let base = SpatialPreprocessor.process(stereo:source.buffer,config:cfg)
        try expect(base?.routed.count == 4,"missing diffuse path")
        report("P/A + sends pass 1")
    }
    let next = SpatialPreprocessor.process(stereo:source.buffer,config:cfg)
    try expect(next?.routed.count == 4,"missing diffuse path")
    report("P/A + sends pass 2")
}

func checkAdaptiveFingerprint() throws {
    for rate in [44100.0, 96000] {
        let frames = Int(rate * 15.31) + 7
        let source = testSignal(rate:rate,count:frames)
        var settings = SpatialSettings.adaptiveReference
        settings.next.ambient = .diffuse
                guard let ch = SpatialPreprocessor.process(stereo:source,config:.init(settings:settings)) else {
            throw CheckError(message:"no signal")
        }
        for b in ch.buffers + [ch.stereoBuffer!] + ch.routed {
            for c in 0..<Int(b.format.channelCount) {
                let p = b.floatChannelData![c]
                var hash: UInt64 = 5381
                for i in 0..<frames { hash = hash &* 33 &+ UInt64(p[i].bitPattern) }
                print(Int(rate), frames, hash)
            }
        }
    }
}

func profileFirstBlock() async throws {
    let m5 = CommandLine.arguments.contains("--m5")
    let rate = m5 ? 48000.0 : 44100.0
    let outputRate = CommandLine.arguments.contains("--double-rate") ? 2*rate : rate
    let duration = Double(ProcessInfo.processInfo.environment["JACKET_BENCH_SECONDS"] ?? "") ?? 180
    let url = try makeTestFile(rate:rate,seconds:duration)
    defer { try? FileManager.default.removeItem(at:url) }
    var s = SpatialSettings.adaptiveReference
    s.next.midSend = 0.9; s.next.ambient = .diffuse
    s.next.adaptiveRoom = true; s.next.room = .apple; s.next.backend = .hrtfHQ
    s.erPreset = .cathedral
    if m5 {
        s = try ListeningPreset.imported(Data(contentsOf:URL(fileURLWithPath:"Experiments/014/Presets/M5.json")),existing:[]).spatial
    }
    s.streamingAnalysis = !CommandLine.arguments.contains("--whole-track")
    let plan = PlaybackPlan(s,peakProtection:false)
    try expect(m5 || s.streamingAnalysis == false || plan.canAppend,"progressive plan")
    for run in 1...2 {
        let started = ProcessInfo.processInfo.systemUptime
        func time() -> Double { ProcessInfo.processInfo.systemUptime-started }
        var end = 0, markers = 0
        let work = PreparationWork(prefix:plan.canAppend ? { audio, n in
            if end == 0 {
                print(String(format:"run %d first %.3f s · %.2f s PCM",run,time(),Double(n)/outputRate))
                fflush(stdout)
            }
            precondition(n > end && n < audio.buffer.frameLength)
            end = n; markers += 1
        } : nil)
        let result = try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<PreparedAudio,Error>) in
            DispatchQueue.global(qos:.userInitiated).async {
                continuation.resume(with:Result {
                    try AudioPipeline.prepare(url:url,targetSampleRate:outputRate,filter:FilterDesignSpec.standard.resolvedFilter,
                        designSpec:.standard,peakProtection:false,ceilingDb:-1,spatial:plan.spatial,
                        appleMastering:CommandLine.arguments.contains("--mastering"),work:work)
                })
            }
        }
        let complete = time()
        try expect(result.buffer.frameLength == Int(duration*rate)*Int(outputRate/rate),"invalid total frames")
        if markers == 0 { print(String(format:"run %d first %.3f s · whole track",run,time())) }
        print(String(format:"run %d all %.3f s · %d prefixes",run,complete,markers))
        fflush(stdout)
    }
}

func checkProgressive() throws {
    var s = SpatialSettings.adaptiveReference
    s.streamingAnalysis = true
    try expect(PlaybackPlan(s,peakProtection:false).canAppend,"expected progressive")
    try expect(!PlaybackPlan(s,peakProtection:true).canAppend,"full mix required")
    var graph = s
    graph.outputLimiter = !s.outputLimiter
    try expect(graph.change(from:s) == .graph,"limiter graph change must reuse PCM")
    graph.next.room = .apple
    graph.roomEnabledAcrossLayouts = true
    try expect(graph.change(from:s) == .graph,"Apple room node toggle must reuse PCM")
    graph.next.ambient = .diffuse
    try expect(graph.change(from:s) == .audio,"four-way routing needs new data")
    graph = s
    graph.next.ambientAngle = 132
    try expect(graph.change(from:s) == .live,"rear azimuth should be live")
    graph = s
    graph.streamingAnalysis = false
    try expect(graph.change(from:s,accumulating:true) == .audio,"streaming analysis toggle needs audio preparation")
    let stored = try JSONEncoder().encode(s)
    var oldJSON = try JSONSerialization.jsonObject(with:stored) as! [String:Any]
    oldJSON.removeValue(forKey:"progressiveStart")
    let migrated = try JSONDecoder().decode(SpatialSettings.self,from:JSONSerialization.data(withJSONObject:oldJSON))
    try expect(migrated == s,"legacy preference migration")
    s.progressiveStart = false
    try expect(!PlaybackPlan(s,peakProtection:false).canAppend,"full requested")
    s.progressiveStart = true
    s.streamingAnalysis = false
    let rate = 44100.0
    let frames = Int(52.21*rate)
    let signal = testSignal(rate:rate,count:frames)
    let cfg = SpatialPrepConfig(settings:s)
    let work = PreparationWork()
    var prefixCalls = 0
    let audio = SpatialPreprocessor.process(stereo:signal,config:cfg,work:work,onPrefix:{ _, end in
        prefixCalls += 1
        if end <= 0 || end >= frames { prefixCalls = -1000 }
    })
    guard let audio else { throw CheckError(message:"missing whole-track output") }
    try expect(prefixCalls == 0,"non-streaming whole-track path must not publish partial prefixes")
    try expect(PCMWindow.view(signal,start:0,end:0)==nil,"zero length")
    try expect(PCMWindow.view(signal,start:0,end:frames+1)==nil,"invalid end")
    try expect(Int(audio.buffers[0].frameLength) == frames,"whole-track frame count")
    let out = audio.buffers[0].floatChannelData![0]
    try expect((0..<frames).allSatisfy { out[$0].isFinite },"non-finite whole-track output")
    print("PASS  Progressive scheduling gates, whole-track non-streaming delivery, PCMWindow bounds")
}

func checkListeningPresetsAndRooms() throws {
    var s=SpatialSettings.adaptiveReference
    s.next.room = .calibrated
    s.next.adaptiveRoom=true
    s.lateRt60Seconds=1.7
    s.normalize()
    let cfg=SpatialPrepConfig(settings:s)
    try expect(cfg.separateTail && s.next.room == .calibrated,"P/A calibrated room must survive normalization")
    try expect(SpatialRoomProcessor.earlyTaps(settings:s).count==6,"P/A calibrated ER")
    let preset=ListeningPreset(name:"  电影 · 近场 ",spatial:s,upsampling:true,factor:4,converter:.mastering,
        filter:.standard,normalization:true,targetLUFS:-16,peakProtection:true,ceilingDB:-1)
    let data=try preset.exported()
    let copy=try ListeningPreset.imported(data,existing:[])
    let duplicate=try ListeningPreset.imported(data,existing:[copy])
    try expect(copy.id != preset.id && duplicate.id != copy.id && duplicate.name=="电影 · 近场 (2)","import must not overwrite")
    try expect(copy.name=="电影 · 近场" && copy.spatial==s && copy.converter == .mastering &&
               copy.factor==4 && copy.targetLUFS == -16 && copy.filter == .standard,"preset round trip")
    var json=try JSONSerialization.jsonObject(with:data) as! [String:Any]
    json["version"]=2
    let invalid=try JSONSerialization.data(withJSONObject:json)
    for bad in [invalid,Data("{}".utf8),Data(repeating:0,count:ListeningPreset.fileLimit+1)] {
        let rejected=(try? ListeningPreset.imported(bad,existing:[])) == nil
        try expect(rejected,"reject invalid preset")
    }
    let audio=testSignal(rate:48000,count:24000)
    for method in PrimaryAmbientAlgorithm.allCases {
        s.primaryAmbientAlgorithm = method
        for engine in [RoomEngine.apple, RoomEngine.calibrated] {
            s.next.room = engine
            s.next.adaptiveRoom = false
            guard let dry = SpatialPreprocessor.process(stereo: audio, config: .init(settings: s)) else { throw CheckError(message: "P/A dry failed") }
            s.next.adaptiveRoom = true
            guard let wet = SpatialPreprocessor.process(stereo: audio, config: .init(settings: s)) else { throw CheckError(message: "P/A wet failed") }
            for c in 0..<2 {
                let d = dry.buffers[c].floatChannelData![0], w = wet.buffers[c].floatChannelData![0]
                let a = dry.stereoBuffer!.floatChannelData![c], b = wet.stereoBuffer!.floatChannelData![c]
                for i in 0..<24000 {
                    if d[i] != w[i] || a[i] != b[i] { throw CheckError(message: "room toggle must not bake into P/A buses") }
                }
            }
            if engine == .calibrated {
                guard let tail = wet.lateBed?.floatChannelData, dry.lateBed == nil else { throw CheckError(message: "calibrated room needs separate lateBed only when enabled") }
                var peak: Float = 0
                for i in 0..<24000 { peak = max(peak, abs(tail[0][i]), abs(tail[1][i])) }
                try expect(peak > 1e-6, "calibrated lateBed non-silent across P/A algorithms")
            } else {
                try expect(wet.lateBed == nil, "Apple room adds no offline lateBed")
            }
        }
    }
    _ = cfg
    print("PASS  Named preset round trip / rejection / duplicate handling · P/A bus purity across room engines and algorithms")
}
