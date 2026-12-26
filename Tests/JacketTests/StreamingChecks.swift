import AVFoundation
import JacketCore

func checkWindowedPreparation() throws {
    var s = SpatialSettings.adaptiveReference
    let reference = s
    s.streamingAnalysis = true
    try expect(s.change(from:reference) == .audio, "streaming requires fresh priors")
    try expect(PlaybackPlan(s,peakProtection:false).streaming,"windowed P/A")
    try expect(!PlaybackPlan(s,peakProtection:true).canAppend,"full gain")
    try expect(!PlaybackPlan(s,peakProtection:false,normalization:true).canAppend,"full LUFS")
    s.next.backend = .phase
    try expect(!PlaybackPlan(s,peakProtection:false).streaming,"whole PHASE scheduling")
    s.next.backend = .hrtfHQ
    let restored = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
    try expect(restored == s,"streaming preference")
    let url = try makeTestFile(rate:44100,seconds:17.135)
    defer { try? FileManager.default.removeItem(at:url) }
    let routes: [(Int, SRCMode, Bool, AmbientRoute)] = [(1,.jacket,true,.diffuse),(2,.jacket,false,.quad)]
        + SRCMode.allCases.filter { $0 != .jacket }.map { (2,$0,false,.points) }
    for (factor,mode,refine,route) in routes {
        s.next.refine = refine
        s.next.ambient = route
        s.next.understand = true
        let plan = PlaybackPlan(s,peakProtection:false)
        let flag = DispatchSemaphore(value:0)
        var prefix = [Float]()
        let guide = MusicGuidance(vocal:[.init(0,0.5),.init(18,0.9)],status:"test")
        let work = PreparationWork(expectsMusic:true,prefix:{ audio,end in
            let a = audio.spatial!.buffers[0].floatChannelData![0]
            precondition(end > prefix.count && end < audio.buffer.frameLength)
            prefix.append(contentsOf:UnsafeBufferPointer(start:a+prefix.count,count:end-prefix.count))
        })
        work.supply(guide)
        let spec = FilterDesignSpec.standard
        let rate = 44100.0*Double(factor)
        let result = try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:spec.resolvedFilter,
            designSpec:spec,peakProtection:false,ceilingDb:-1,spatial:plan.spatial,converter:mode,work:work)
        let spatial = result.spatial!
        let n = Int(result.buffer.frameLength)
        try expect(n == Int(17.135*44100)*factor && !prefix.isEmpty && prefix.count < n,"stream end")
        let left = spatial.buffers[0].floatChannelData![0]
        try expect(prefix.elementsEqual(UnsafeBufferPointer(start:left,count:prefix.count)),"played prefix mutated")
        var worst:Float = 0
        for c in 0..<2 {
            let x = result.buffer.floatChannelData![c]
            let p = spatial.buffers[c].floatChannelData![0]
            let a = spatial.stereoBuffer!.floatChannelData![c]
            for i in 0..<n {
                guard (p[i]+a[i]).isFinite else { throw CheckError(message:"nonfinite streaming sample") }
                worst = max(worst,abs(x[i]-p[i]-a[i]))
            }
        }
        try expect(worst < 1e-6,"complement across stream seams")
        try expect(spatial.routed.allSatisfy { Int($0.frameLength) == n },"route length")
        if factor == 1 {
            var roomSettings=s
            roomSettings.next.room = .jacket
            roomSettings.next.adaptiveRoom=true
            let wetConfig=SpatialPrepConfig(settings:roomSettings)
            let roomWork=PreparationWork(expectsMusic:true,prefix:{ _,_ in })
            roomWork.supply(guide)
            let wet=try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:spec.resolvedFilter,
                designSpec:spec,peakProtection:false,ceilingDb:-1,spatial:wetConfig,converter:mode,work:roomWork)
            let front=wet.spatial!.buffers[0].floatChannelData![0]
            var state=SpatialRoomProcessor.State(sampleRate:rate,config:wetConfig,send:wetConfig.sideReverbBlend)
            var error:Float=0
            for i in 0..<n { error=max(error,abs(front[i]-Float(state.process(Double(left[i]))))) }
            try expect(error < 1e-6,"windowed room history must survive publication")
            let delayed = PreparationWork(expectsMusic: true, prefix: { _,_ in })
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.9) { delayed.supply(guide) }
            let late = try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:spec.resolvedFilter,
                designSpec:spec,peakProtection:false,ceilingDb:-1,spatial:plan.spatial,converter:mode,work:delayed)
            for c in 0..<2 {
                let a = spatial.stereoBuffer!.floatChannelData![c]
                let b = late.spatial!.stereoBuffer!.floatChannelData![c]
                try expect(UnsafeBufferPointer(start:a,count:n).elementsEqual(UnsafeBufferPointer(start:b,count:n)),
                           "guidance timing changed samples")
            }
        }
        let stop = PreparationWork(expectsMusic:false,prefix:{ _,_ in flag.signal() })
        do {
            _ = try AudioPipeline.prepare(url:url,targetSampleRate:rate,peakProtection:false,ceilingDb:-1,
                spatial:plan.spatial,converter:mode,work:stop,isCancelled:{ flag.wait(timeout:.now()) == .success })
            throw CheckError(message:"cancelled stream completed")
        } catch AudioPipelineError.cancelled {}
        print("PASS  streaming \(Int(rate)) Hz SRC=\(mode) refine=\(refine) immutable prefix, tail, late guidance, cancel; max error \(worst)")
    }
    let short = try makeTestFile(rate:44100,seconds:0.037)
    defer { try? FileManager.default.removeItem(at:short) }
    s.next.refine = true
    let end = try AudioPipeline.prepare(url:short,targetSampleRate:44100,peakProtection:false,ceilingDb:-1,
        spatial:.init(settings:s),work:PreparationWork(expectsMusic:false,prefix:{ _,_ in preconditionFailure() }))
    try expect(Int(end.buffer.frameLength)==Int(44100*0.037),"short final block")
}
