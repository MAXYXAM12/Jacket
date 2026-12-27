import AVFoundation
import Foundation
import JacketCore

func checkRefinement(_ path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath:path))
    let old = try ListeningPreset.imported(data,existing:[]).spatial
    try expect(old.next.refinement == .combined && !old.next.sustainProtectionEnabled, "legacy F migration")
    let presets: [(String,RefinementMode,Bool)] = [
        ("R",.off,false),("E",.combined,false),("F",.combined,false),("G1",.off,false),
        ("G2",.nmf,false),("G3",.wpe,false),("G4",.wpe,true),("G5",.combined,true)]
    for (tag,mode,protect) in presets {
        let url = URL(fileURLWithPath:"Experiments/013a/Presets/" + tag + ".json")
        let preset = try ListeningPreset.imported(Data(contentsOf:url),existing:[]).spatial
        let config = SpatialPrepConfig(settings:preset)
        try expect(config.refinement == mode && config.protectSustains == protect,"import " + tag)
        try expect(!preset.trackingEnabled && !preset.next.understand,"fixed conditions")
        try expect(preset.layout == (tag == "R" ? .directStereo : .adaptive),"layout")
    }
    var s = old
    s.next.understand = false
    s.trackingEnabled = false
    s.next.refine = false
    let legacyOff = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
    try expect(legacyOff.next.refinement == .off, "legacy off migration")
    s.next.nmfEnabled = true
    try expect(s.next.refinement == .nmf, "NMF switch")
    s.next.wpeEnabled = true
    try expect(s.next.refinement == .combined, "combine")
    s.next.nmfEnabled = false
    try expect(s.next.refinement == .wpe, "WPE switch")
    s.next.wpeEnabled = false
    try expect(s.next.refinement == .off, "disable")
    let cases: [(RefinementMode,Bool)] = [(.off,false),(.nmf,false),(.wpe,false),
                                         (.combined,false),(.combined,true),(.wpe,true)]
    for rate in [44100.0,48000.0,88200.0,96000.0] {
        let n = Int(rate * 0.55) + 17
        let format = try require(AVAudioFormat(standardFormatWithSampleRate:rate,channels:2),"format")
        let input = try require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),"input")
        input.frameLength = AVAudioFrameCount(n)
        let x = input.floatChannelData!
        for i in 0..<n {
            let t = Double(i)*2*Double.pi/rate
            x[0][i] = Float(0.17*sin(231.7*t)+0.03*sin(467*t))
            x[1][i] = Float(0.08*sin(231.7*t)-0.03*sin(469*t))
        }
        var previous: SpatialSettings?
        for (mode,protect) in cases {
            s.next.refinement = mode
            s.next.sustainProtectionEnabled = protect
            let restored = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
            try expect(restored == s,"mode round trip")
            if let previous { try expect(s.change(from:previous) == .audio,"invalidate cached audio") }
            previous = s
            let config = SpatialPrepConfig(settings:s)
            try expect(config.refinement == mode && config.protectSustains == protect,"active mode")
            let y = try require(SpatialPreprocessor.process(stereo:input,config:config),"whole-track P/A")
            let bed = try require(y.stereoBuffer,"ambient").floatChannelData!
            for ch in 0...1 {
                let p = y.buffers[ch].floatChannelData![0]
                for i in 0..<n {
                    try expect(abs(x[ch][i]-p[i]-bed[ch][i]) < 2e-6,"full P+A reconstruction")
                }
            }
        }
    }
    s.adaptiveAmbientBlend = 0
    try expect(SpatialPrepConfig(settings:s).refinement == .off,"stereo reference bypass")
    print("PASS  refinement routing, legacy presets, toggles, reconstruction")
}
