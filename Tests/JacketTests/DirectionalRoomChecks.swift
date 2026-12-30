import Foundation
import AVFAudio
import JacketCore

func checkDirectionalRoom() throws {
    func settings(_ index:Int) throws -> SpatialSettings {
        let url=URL(fileURLWithPath:"Experiments/013c/Presets/J\(index).json")
        return try ListeningPreset.imported(Data(contentsOf:url),existing:[]).spatial
    }
    let base=try settings(0)
    try expect(!base.usesCalibratedRoom && base.usesIndependentCenter,"dry control")
    for k in 1...5 {
        let s=try settings(k)
        let cfg=SpatialPrepConfig(settings:s)
        try expect(s.usesCalibratedRoom && cfg.separateTail == (k != 1),"no duplicate reverb")
        let left=SpatialScene.reflections(s,side:0), right=SpatialScene.reflections(s,side:1)
        let center=SpatialScene.reflections(s,side:2)
        try expect(left.count == 6,"six first-order path count")
        try expect(center[0].relativeDelaySeconds==center[1].relativeDelaySeconds,"centre timing")
        for i in left.indices {
            let a=left[i], b=right[i<2 || i>=6 ? i^1 : i]
            try expect(abs(a.gain-b.gain)<1e-10 && abs(a.direction.x+b.direction.x)<1e-10,"mirror gain")
            try expect(a.highShelfDB<0 && a.relativeDelaySeconds>0 && a.gain>0 && a.gain<1,"path bounds")
            let delta=abs(a.relativeDelaySeconds-b.relativeDelaySeconds)
            try expect(delta < 1e-10,"mirror timing symmetry")
        }
        let stats=try require(DirectionalRoom.reference(s,side:0),"impulse")
        let ratio=try require(stats.drrDB,"DRR")
        let arrival = try require(stats.earliestReflectionMilliseconds, "first reflection")
        try expect(abs(arrival - 1000 * left.map(\.relativeDelaySeconds).min()!) < 1e-10,
                   "early arrival follows the active ray table")
        try expect(abs(stats.directEnergyFraction + stats.earlyEnergyFraction + stats.lateEnergyFraction - 1) < 1e-12,
                   "energy fractions share the same reference plane")
        if k == 1 { try expect(stats.lateEnergyFraction < 1e-12, "no model late power when disabled") }
        let early=try require(stats.earlyRatioDB,"early ratio")
        if k==1 { try expect(abs(early-ratio)<1e-6,"early only") }
        else { try expect(early>ratio && stats.c80DB != nil,"independent tail") }
        print("J\(k)",String(format:"DRR %.3f, D/ER %.3f",ratio,early),"C80",stats.c80DB as Any,"EDT",stats.edt as Any)
    }
    var s=try settings(2)
    let normal=try require(DirectionalRoom.reference(s,side:0)?.earlyRatioDB,"ratio")
    s.sideReverbBlend *= 0.5
    let reduced=try require(DirectionalRoom.reference(s,side:0)?.earlyRatioDB,"half send")
    try expect(abs(reduced-normal-6.0206)<0.001,"amplitude dB")
    s.sideReverbBlend=0
    let lateOnly = try require(DirectionalRoom.reference(s,side:0), "late-only budget")
    try expect(lateOnly.earliestReflectionMilliseconds == nil && lateOnly.earlyEnergyFraction == 0 &&
               lateOnly.lateEnergyFraction > 0, "zero ER removes arrivals without disabling late sends")
    try expect(SpatialRoomProcessor.earlyTaps(settings:s).isEmpty && DirectionalRoom.reference(s,side:0)?.drrDB != nil,"zero ER independent")
    s.layout = .directStereo; s.erEnabled=true
    for rate in [44100.0,48000.0,88200.0,96000.0] {
        let n=Int(rate/4)
        let format=AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let x=try require(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(n)),"buffer")
        x.frameLength=UInt32(n)
        for ch in 0...1 { x.floatChannelData![ch].update(repeating:0,count:n) }
        x.floatChannelData![0][5]=0.3
        let output=try require(SpatialPreprocessor.process(stereo:x,config:.init(settings:s)),"dry fronts")
        let tail=try require(output.lateBed,"late bed")
        var energy=0.0
        for i in 0..<n {
            try expect(output.buffers[0].floatChannelData![0][i] == x.floatChannelData![0][i],"dry path changed")
            try expect(tail.floatChannelData![1][i] == 0,"right wet leak")
            if i < Int(rate*0.02) { try expect(tail.floatChannelData![0][i]==0,"late path contains early taps") }
            energy+=Double(tail.floatChannelData![0][i])*Double(tail.floatChannelData![0][i])
        }
        try expect(energy>0 && energy.isFinite,"late impulse")
    }
    s.layout = .msThree
    try expect(s.effectiveRoomEngine == .apple && !s.usesCalibratedRoom && !SpatialPrepConfig(settings:s).separateTail,"M/S calibrated fallback to Apple")
    print("PASS  directional room, 4 rates, independent ER/tail, six controlled presets")
}
