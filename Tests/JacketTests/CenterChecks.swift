import AVFoundation
import Foundation
import JacketCore

// These are the actual covariance model, routing and room. Fold at the
// pre-HRTF boundary, where the allocation has a well-defined inverse.
func checkIndependentCenter() throws {
    func preset(_ name: String) throws -> SpatialSettings {
        let url = URL(fileURLWithPath:"Experiments/013b/Presets/" + name + ".json")
        return try ListeningPreset.imported(Data(contentsOf:url),existing:[]).spatial
    }
    let base = try preset("H0")
    try expect(!base.usesIndependentCenter,"legacy stereo path")
    let candidates: [(String,Double,Bool)] = [
        ("H1",0.35,false),("H2",0.65,false),("H3",0,true),("H4",0.65,true)]
    for (tag,amount,protection) in candidates {
        let s = try preset(tag)
        let config = SpatialPrepConfig(settings:s)
        try expect(config.centerAllocation == amount && config.protectSustains == protection,tag)
        let copy = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
        try expect(copy == s,"centre preset round trip")
    }
    var s = try preset("H2")
    try expect(s.change(from:base) == .audio,"new front layout invalidates audio")
    let active = s
    s.next.centerAllocation = 0
    try expect(SpatialPrepConfig(settings:s) == SpatialPrepConfig(settings:base),"zero must bypass")
    s = active
    s.next.backend = .phase
    try expect(!s.usesIndependentCenter,"PHASE fallback")
    s = active
    s.next.refinement = .wpe
    try expect(!s.usesIndependentCenter,"no EM fallback")
    s = active
    s.adaptiveAmbientBlend = 0
    try expect(!s.usesIndependentCenter,"no P/A fallback")
    let paths = SpatialScene.reflections(active,side:2)
    try expect(paths.count == 6 && paths.allSatisfy { $0.relativeDelaySeconds >= 0 },"centre rays")
    for rate in [44100.0,48000.0,88200.0,96000.0] {
        let n = Int(rate * 0.48) + 17
        let fmt = try require(AVAudioFormat(standardFormatWithSampleRate:rate,channels:2),"format")
        let x = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(n)),"buffer")
        x.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i)*2*Double.pi/rate
            let mid = 0.18*sin(480*t)
            x.floatChannelData![0][i] = Float(mid + 0.07*sin(860*t))
            x.floatChannelData![1][i] = Float(mid + 0.07*sin(1230*t))
        }
        func prepare(_ q: SpatialSettings) throws -> SpatialChannels {
            try require(SpatialPreprocessor.process(stereo:x,config:.init(settings:q)),"process")
        }
        for room in [RoomEngine.rays, .jacket] {
            var on = active
            on.next.room = room
            var off = on
            off.next.independentCenter = false
            let a = try prepare(off)
            let b = try prepare(on)
            try expect(a.buffers.count == 2 && b.buffers.count == 3,"front arity")
            let center = b.buffers[2].floatChannelData![0]
            var peak: Float = 0
            for ch in 0...1 {
                let left = a.buffers[ch].floatChannelData![0]
                let side = b.buffers[ch].floatChannelData![0]
                let dryBed = a.stereoBuffer!.floatChannelData![ch]
                let bed = b.stereoBuffer!.floatChannelData![ch]
                for i in 0..<n {
                    peak = max(peak,abs(center[i]))
                    try expect(abs(side[i] + center[i]*0.70710678 - left[i]) < 2e-6,"LR fold")
                    try expect(abs(dryBed[i]-bed[i]) < 2e-6,"ambient invariant")
                }
            }
            try expect(peak > 0.01,"centre inactive")
        }
    }
    print("PASS  centre fallback, geometry, crossover, stereo fold, unchanged bed")
}
