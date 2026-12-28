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
    try expect(legacy.next.ambient == .bed && !legacy.effectiveRoomEnabled,"旧版本迁移")
    var alt = settings; alt.outputLimiter = true
    try expect(alt.requiresPreparation(comparedTo:settings),"限幅拓扑应重建")
    alt = settings; alt.next.ambientAngle = 130
    try expect(!alt.requiresPreparation(comparedTo:settings),"点声源角度无需重做 DSP")
    alt.next.ambient = .quad
    try expect(alt.requiresPreparation(comparedTo:settings),"声道路由变化必须重建")
    alt.next.backend = .phase
    try expect(alt.effectiveAmbient == .points,"PHASE 四路")
    alt.next.adaptiveRoom = true; alt.normalize()
    try expect(!SpatialPrepConfig(settings:alt).roomEnabled,"避免两套房间")
    alt.trackerSource = .system; alt.trackingEnabled = true; alt.manualYawEnabled = true
    try expect(!alt.nativeTracking,"手动头位优先")
    for side in 0...1 {
        let rays = SpatialScene.reflections(initial,side:side)
        try expect(rays.count == 6 && rays.allSatisfy { $0.relativeDelaySeconds > 0 && $0.gain <= 1 },"镜像反射路径")
    }
    let guide = MusicGuidance(vocal:[.init(0,1),.init(2,1)],drum:[.init(0,1),.init(2,1)])
    var sum: Double = 0
    for rate in [44100.0,48000,88200,96000] {
        let n = Int(rate/3)
        let input = testSignal(rate:rate,count:n)
        let x = input.floatChannelData!
        for route in AmbientRoute.allCases {
            var cfg = SpatialPrepConfig(settings:settings)
            cfg.ambient = route
            cfg.understand = true
            guard let ch = SpatialPreprocessor.process(stereo:input,config:cfg,music:guide),
                let a = ch.stereoBuffer?.floatChannelData else { throw CheckError(message:"路由失败") }
            let routes: [AmbientRoute:Int] = [.bed:0,.points:2,.quad:1,.diffuse:4,.multiband:4]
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
            if route == .bed {
                let ref = SpatialPreprocessor.process(stereo:input,config:cfg)!
                let unguided = ref.stereoBuffer!.floatChannelData!
                var old: Float = 0, new: Float = 0
                for c in 0..<2 { for i in 0..<n {
                    old += unguided[c][i]*unguided[c][i]; new += a[c][i]*a[c][i]
                }}
                try expect(new>0 && new<old,"音乐保护应降低环境发送")
            }
        }
        var cfg = SpatialPrepConfig(settings:settings)
        cfg.midSend = 0; cfg.sideSend = 0
        let dry = SpatialPreprocessor.process(stereo:input,config:cfg)!
        try expect((0..<n).allSatisfy { dry.buffers[0].floatChannelData![0][$0] == x[0][$0] },"零发送应透明")
        try expect(SpatialPreprocessor.process(stereo:input,config:cfg,isCancelled:{true}) == nil,"未取消")
    }
    try expect(sum>0,"环境声静音")
    print("PASS  Spatial settings, 12 rays, 4 rates × 5 routes, guidance, complement, bypass, cancellation")
    for (rate,n) in [(48000.0,217123),(96000.0,54002)] {
        let input = testSignal(rate:rate,count:n)
        var cfg = SpatialPrepConfig(settings:settings)
        cfg.refine = true
        let t = Date()
        let baseline = SpatialPreprocessor.process(stereo:input,config:SpatialPrepConfig(settings:settings))!
        guard let result = SpatialPreprocessor.process(stereo:input,config:cfg) else { throw CheckError(message:"分块精修失败") }
        var change = 0.0, error:Float = 0, maximum:Float = 0
        for c in 0..<2 {
            let x = input.floatChannelData![c], y = result.buffers[c].floatChannelData![0]
            let a = result.stereoBuffer!.floatChannelData![c], ref = baseline.buffers[c].floatChannelData![0]
            for i in 0..<n {
                try expect(y[i].isFinite,"精修非有限值")
                change += Double(abs(y[i]-ref[i]))
                maximum = max(maximum,abs(y[i]))
                error = max(error,abs(x[i]-y[i]-a[i]))
            }
        }
        try expect(error<1e-6 && change>0.01 && maximum<2,"精修稳定性")
        print("PASS  NMF + WPE \(Int(rate)) Hz, n=\(n) maxError=\(error), maxPrimary=\(maximum) elapsed=\(Date().timeIntervalSince(t))")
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
    settings.next.refine = true
    settings.next.understand = true
    settings.next.adaptiveRoom = true
    settings.next.room = .rays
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
    let music = await AppleWorker.guidance(url)
    print(music.status, music.vocal.count)
    report("Music Understanding (child CPU excluded)")
    let source = try AudioPipeline.prepare(url:url,targetSampleRate:rate,peakProtection:false,ceilingDb:-1)
    report("decode + meters")
    var seed = cfg
    seed.refine = false
    try autoreleasepool {
        let base = SpatialPreprocessor.process(stereo:source.buffer,config:seed,music:music)
        try expect(base?.routed.count == 4,"missing diffuse path")
        report("P/A + sends without refinement")
    }
    let next = SpatialPreprocessor.process(stereo:source.buffer,config:cfg,music:music)
    try expect(next?.routed.count == 4,"missing diffuse path")
    report("P/A + sends with NMF/WPE")
}

func checkAdaptiveFingerprint() throws {
    for rate in [44100.0, 96000] {
        let frames = Int(rate * 15.31) + 7
        let source = testSignal(rate:rate,count:frames)
        var settings = SpatialSettings.adaptiveReference
        settings.next.ambient = .diffuse
        settings.next.understand = true
        settings.next.refine = true
        let guidance = MusicGuidance(vocal:[.init(0.5,0.7),.init(10,0.1),.init(16,0.4)],
                                     drum:[.init(4,0.6),.init(15,0.1)], bass:[.init(11,0.9)])
        guard let ch = SpatialPreprocessor.process(stereo:source,config:.init(settings:settings),music:guidance) else {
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
    s.next.refine = true; s.next.understand = true
    s.next.midSend = 0.9; s.next.ambient = .diffuse
    s.next.adaptiveRoom = true; s.next.room = .rays; s.next.backend = .hrtfHQ
    s.erPreset = .cathedral
    if m5 {
        s = try ListeningPreset.imported(Data(contentsOf:URL(fileURLWithPath:"Experiments/014/Presets/M5.json")),existing:[]).spatial
    }
    s.streamingAnalysis = CommandLine.arguments.contains("--streaming")
    let plan = PlaybackPlan(s,peakProtection:false)
    try expect(m5 || plan.canAppend,"progressive plan")
    for run in 1...2 {
        let started = ProcessInfo.processInfo.systemUptime
        func time() -> Double { ProcessInfo.processInfo.systemUptime-started }
        var end = 0, markers = 0
        let work = PreparationWork(expectsMusic:s.next.understand,prefix:plan.canAppend ? { audio, n in
            if end == 0 {
                print(String(format:"run %d first %.3f s · %.2f s PCM",run,time(),Double(n)/outputRate))
                fflush(stdout)
            }
            precondition(n > end && n < audio.buffer.frameLength)
            end = n; markers += 1
        } : nil)
        let job = s.next.understand ? Task.detached(priority:.userInitiated) { work.supply(await AppleWorker.guidance(url)) } : nil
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
        await job?.value
        try expect(result.buffer.frameLength == Int(duration*rate)*Int(outputRate/rate),"invalid total frames")
        if markers == 0 { print(String(format:"run %d first %.3f s · whole track",run,time())) }
        print(String(format:"run %d all %.3f s · %d prefixes",run,complete,markers),work.status)
        fflush(stdout)
    }
}

func checkProgressive() throws {
    var s = SpatialSettings.adaptiveReference
    s.next.refine = true
    try expect(PlaybackPlan(s,peakProtection:false).canAppend,"expected progressive")
    try expect(!PlaybackPlan(s,peakProtection:true).canAppend,"full mix required")
    var graph = s
    graph.next.backend = .hrtfHQ
    try expect(graph.change(from:s) == .graph,"HRTF must reuse PCM")
    graph.next.room = .rays
    graph.next.adaptiveRoom = true
    try expect(graph.change(from:s) == .graph,"image sources must reuse PCM")
    graph.next.ambient = .diffuse
    try expect(graph.change(from:s) == .audio,"four-way routing needs new data")
    graph = s
    graph.next.ambientAngle = 132
    try expect(graph.change(from:s) == .live,"rear azimuth should be live")
    graph.next.backend = .phase
    try expect(graph.change(from:s,accumulating:true) == .audio,"no partial PHASE")
    let stored = try JSONEncoder().encode(s)
    var oldJSON = try JSONSerialization.jsonObject(with:stored) as! [String:Any]
    oldJSON.removeValue(forKey:"progressiveStart")
    let migrated = try JSONDecoder().decode(SpatialSettings.self,from:JSONSerialization.data(withJSONObject:oldJSON))
    try expect(migrated == s,"legacy preference migration")
    s.next.backend = .phase
    try expect(!PlaybackPlan(s,peakProtection:false).canAppend,"PHASE must schedule entire track")
    s.next.backend = .automatic
    s.progressiveStart = false
    try expect(!PlaybackPlan(s,peakProtection:false).canAppend,"full requested")
    s.progressiveStart = true
    let rate = 44100.0
    let frames = Int(52.21*rate)
    let signal = testSignal(rate:rate,count:frames)
    let cfg = SpatialPrepConfig(settings:s)
    let work = PreparationWork(expectsMusic:false)
    var chunks = [AVAudioPCMBuffer](), snapshots = [[Float]]()
    var boundary = 0
    let audio = SpatialPreprocessor.process(stereo:signal,config:cfg,work:work,onPrefix:{ ch, end in
        let b = PCMWindow.view(ch.buffers[0],start:boundary,end:end)!
        chunks.append(b)
        snapshots.append(Array(UnsafeBufferPointer(start:b.floatChannelData![0],count:Int(b.frameLength))))
        boundary = end
    })
    guard let audio, !chunks.isEmpty else { throw CheckError(message:"missing first block") }
    try expect(PCMWindow.view(signal,start:boundary,end:boundary)==nil,"zero length")
    try expect(PCMWindow.view(signal,start:0,end:frames+1)==nil,"invalid end")
    chunks.append(PCMWindow.view(audio.buffers[0],start:boundary,end:frames)!)
    var index = 0
    for (j,block) in chunks.enumerated() {
        let samples = block.floatChannelData![0]
        for i in 0..<Int(block.frameLength) {
            if j < snapshots.count { try expect(samples[i] == snapshots[j][i],"published samples changed") }
            try expect(samples[i]==audio.buffers[0].floatChannelData![0][index],"gap or duplicate")
            index += 1
        }
    }
    try expect(index==frames,"missing tail")
    print("PASS  Progressive boundaries, immutable prefixes, tail, phase and headroom gates")
}

func checkListeningPresetsAndRooms() throws {
    var s=SpatialSettings.adaptiveReference
    s.next.room = .jacket
    s.next.adaptiveRoom=true
    s.lateRt60Seconds=1.7
    s.normalize()
    let cfg=SpatialPrepConfig(settings:s)
    try expect(cfg.roomEnabled && s.next.room == .jacket,"P/A Jacket room must survive normalization")
    try expect(SpatialRoomProcessor.earlyTaps(settings:s).count==3,"P/A ER")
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
        s.primaryAmbientAlgorithm=method
        s.next.adaptiveRoom=false
        guard let dry=SpatialPreprocessor.process(stereo:audio,config:.init(settings:s)) else { throw CheckError(message:"P/A dry failed") }
        s.next.adaptiveRoom=true
        guard let wet=SpatialPreprocessor.process(stereo:audio,config:.init(settings:s)) else { throw CheckError(message:"P/A wet failed") }
        for c in 0..<2 {
            let d=dry.buffers[c].floatChannelData![0],w=wet.buffers[c].floatChannelData![0]
            let a=dry.stereoBuffer!.floatChannelData![c],b=wet.stereoBuffer!.floatChannelData![c]
            var reference=SpatialRoomProcessor.State(sampleRate:48000,config:cfg,send:cfg.sideReverbBlend,channelVariant:c)
            var worst:Float=0,delta:Float=0
            for i in 0..<24000 {
                worst=max(worst,abs(Float(reference.process(Double(d[i])))-w[i]),abs(a[i]-b[i]))
                delta=max(delta,abs(d[i]-w[i]))
            }
            try expect(worst<1e-6 && delta>1e-5,"P/A room must affect front only, once")
        }
    }
    print("PASS  Named preset round trip / rejection / duplicate handling · P/A front-only room across all algorithms")
}

/// Opt-in integration check. Supply a stereo test clip with detectable
/// activity so that an empty fallback cannot accidentally pass.
func checkInstrumentRouting(url: URL) async throws {
    let guidance = await AppleWorker.guidance(url)
    try expect(!guidance.vocal.isEmpty || !guidance.drum.isEmpty || !guidance.bass.isEmpty, guidance.status)
    let file = try AVAudioFile(forReading: url)
    let frames = AVAudioFrameCount(min(file.length, Int64(30 * file.processingFormat.sampleRate)))
    let input = try require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames), "PCM")
    try file.read(into: input, frameCount: frames)
    try expect(file.processingFormat.channelCount == 2 && input.frameLength > 0, "Supply stereo test data")
    var s = SpatialSettings.adaptiveReference
    s.primaryAmbientAlgorithm = .covarianceModel
    s.modelVersion = SpatialModelVersion.priorAPES
    s.next.refinement = .off
    s.next.understand = true
    s.adaptiveAmbientBlend = 0.5
    s.next.midSend = 0.24
    s.next.sideSend = 0.90
    let cfg = SpatialPrepConfig(settings: s)
    try expect(cfg.understand && cfg.modelVersion == SpatialModelVersion.priorAPES, "wrong test path")
    func capture(_ music: MusicGuidance) throws -> (Double, Double) {
        var energy = 0.0, error = 0.0
        var front = [[Float]](), sampleCount = 0
        let output = SpatialPreprocessor.process(stereo: input, config: cfg, music: music, probe: { tag, _, span, channels in
            if tag == "frontBeforeRoom" {
                front = channels.map { Array(UnsafeBufferPointer(start: $0 + span.lowerBound, count: span.count)) }
            }
            if tag == "ambientSendBeforeMapping", front.count == 2 {
                for c in 0..<2 {
                    for i in span {
                        let value = Double(channels[c][i])
                        energy += value * value
                        let sum = value + Double(front[c][i - span.lowerBound])
                        error = max(error, abs(sum - Double(input.floatChannelData![c][i])))
                    }
                }
                sampleCount += span.count
            }
        })
        try expect(output != nil && sampleCount == Int(input.frameLength) && error < 1e-6, "incomplete or non-complementary routing")
        return (energy, error)
    }
    let base = try capture(MusicGuidance())
    let guided = try capture(guidance)
    print(guidance.status)
    try expect(base.0 > 0 && guided.0 > 0 && guided.0 < base.0 * 0.999999, "No measurable modulation of ambient sends")
    print(String(format:"PASS Music Understanding → APES sends %.4f dB, max closure %.3g",
                 10*log10(guided.0/base.0), max(base.1, guided.1)))
}
