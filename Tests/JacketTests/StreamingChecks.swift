import AVFoundation
import JacketCore

func checkWindowedPreparation() throws {
    var s = SpatialSettings.adaptiveReference
    let reference = s
    s.streamingAnalysis = true
    try expect(s.change(from:reference) == .audio, "streaming requires fresh priors")
    try expect(PlaybackPlan(s,peakProtection:false).streaming,"windowed P/A")
    let guarded = PlaybackPlan(s,peakProtection:true)
    try expect(guarded.streaming && !guarded.canAppend && guarded.measuresWholeTrackFirst,
               "static spatial headroom delays playback but must preserve windowed P/A")
    let normalized = PlaybackPlan(s,peakProtection:false,normalization:true)
    try expect(normalized.streaming && normalized.canAppend && normalized.measuresWholeTrackFirst,
               "source loudness scan precedes windowed P/A and can still publish prefixes")
    s.progressiveStart = false
    try expect(PlaybackPlan(s,peakProtection:false).streaming && !PlaybackPlan(s,peakProtection:false).canAppend,
               "batch start must not silently enable progressive playback")
    s.progressiveStart = true
    let restored = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
    try expect(restored == s,"streaming preference")
    let url = try makeTestFile(rate:44100,seconds:17.135)
    defer { try? FileManager.default.removeItem(at:url) }
    let routes: [(Int, SRCMode, Bool, AmbientRoute)] = [
        (1,.jacket,true,.diffuse),(2,.jacket,false,.quad),
        (1,.jacket,false,.points),(2,.jacket,false,.quad),
        (2,.jacket,true,.diffuse)]
        + SRCMode.allCases.filter { $0 != .jacket }.map { (2,$0,false,AmbientRoute.points) }
    for (factor,mode,alt,route) in routes {
        let lcr = factor == 2 && alt
        s.next.fdnEnabled=lcr
        s.next.adaptiveRoom = lcr
        s.next.room = lcr ? .calibrated : .apple
        s.next.independentCenter = lcr
        s.next.ambient = route
        let plan = PlaybackPlan(s,peakProtection:false)
        let flag = DispatchSemaphore(value:0)
        var prefix = [Float]()
        var prefixC = [Float](), prefixTail = [Float]()
        let work = PreparationWork(prefix:{ audio,end in
            let a = audio.spatial!.buffers[0].floatChannelData![0]
            precondition(end > prefix.count && end < audio.buffer.frameLength)
            if lcr {
                let tail = audio.spatial!.lateBed!.floatChannelData![0]
                prefixTail.append(contentsOf:UnsafeBufferPointer(start:tail+prefix.count,count:end-prefix.count))
                let c = audio.spatial!.buffers[2].floatChannelData![0]
                prefixC.append(contentsOf:UnsafeBufferPointer(start:c+prefix.count,count:end-prefix.count))
            }
            prefix.append(contentsOf:UnsafeBufferPointer(start:a+prefix.count,count:end-prefix.count))
        })
        let spec = FilterDesignSpec.standard
        let rate = 44100.0*Double(factor)
        let result = try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:spec.resolvedFilter,
            designSpec:spec,peakProtection:false,ceilingDb:-1,spatial:plan.spatial,converter:mode,work:work)
        let spatial = result.spatial!
        let n = Int(result.buffer.frameLength)
        try expect(n == Int(17.135*44100)*factor && !prefix.isEmpty && prefix.count < n,"stream end")
        let left = spatial.buffers[0].floatChannelData![0]
        try expect(prefix.elementsEqual(UnsafeBufferPointer(start:left,count:prefix.count)),"played prefix mutated")
        try expect(spatial.buffers.count == (lcr ? 3 : 2),"streaming layout")
        let center = lcr ? spatial.buffers[2].floatChannelData?[0] : nil
        if let center {
            let tail = try require(spatial.lateBed,"missing streaming tail")
            try expect(tail.format.channelCount==8,"FDN stream")
            let samples = tail.floatChannelData![0]
            try expect(Int(tail.frameLength)==n && prefixTail.elementsEqual(UnsafeBufferPointer(start:samples,count:prefix.count)),"late prefix mutated")
            try expect(prefixC.count == prefix.count && prefixC.elementsEqual(
                UnsafeBufferPointer(start:center,count:prefixC.count)),"centre prefix mutated")
        }
        var worst:Float = 0
        for c in 0..<2 {
            let x = result.buffer.floatChannelData![c]
            let p = spatial.buffers[c].floatChannelData![0]
            let a = spatial.stereoBuffer!.floatChannelData![c]
            for i in 0..<n {
                guard (p[i]+a[i]).isFinite else { throw CheckError(message:"nonfinite streaming sample") }
                let shared = center?[i] ?? 0
                try expect(shared.isFinite,"invalid centre sample")
                worst = max(worst,abs(x[i]-p[i]-a[i]-shared))
            }
        }
        try expect(worst < 1e-6,"complement across stream seams")
        try expect(spatial.routed.allSatisfy { Int($0.frameLength) == n },"route length")
        if factor == 1 {
            let delayed = PreparationWork(prefix: { _,_ in })
            let late = try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:spec.resolvedFilter,
                designSpec:spec,peakProtection:false,ceilingDb:-1,spatial:plan.spatial,converter:mode,work:delayed)
            for c in 0..<2 {
                let a = spatial.stereoBuffer!.floatChannelData![c]
                let b = late.spatial!.stereoBuffer!.floatChannelData![c]
                try expect(UnsafeBufferPointer(start:a,count:n).elementsEqual(UnsafeBufferPointer(start:b,count:n)),
                           "independent prep determinism")
            }
        }
        let stop = PreparationWork(prefix:{ _,_ in flag.signal() })
        do {
            _ = try AudioPipeline.prepare(url:url,targetSampleRate:rate,peakProtection:false,ceilingDb:-1,
                spatial:plan.spatial,converter:mode,work:stop,isCancelled:{ flag.wait(timeout:.now()) == .success })
            throw CheckError(message:"cancelled stream completed")
        } catch AudioPipelineError.cancelled {}
        print("PASS  streaming \(Int(rate)) Hz SRC=\(mode) alt=\(alt) immutable prefix, tail, repeat prep, cancel; max error \(worst)")
    }
    let short = try makeTestFile(rate:44100,seconds:0.037)
    defer { try? FileManager.default.removeItem(at:short) }
    s.next.independentCenter = true
    let end = try AudioPipeline.prepare(url:short,targetSampleRate:44100,peakProtection:false,ceilingDb:-1,
        spatial:.init(settings:s),work:PreparationWork(prefix:{ _,_ in preconditionFailure() }))
    try expect(Int(end.buffer.frameLength)==Int(44100*0.037),"short final block")
}
