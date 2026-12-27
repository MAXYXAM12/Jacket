import Foundation
import AVFoundation
import JacketCore

// A known common source plus an independent narrow-band difference signal.
// Measure the front feeds after user sends, before reflection/HRTF rendering.
func checkSeparation(_ path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath:path))
    let s = try ListeningPreset.imported(data,existing:[]).spatial
    try expect(s.directionalFocus > 0 && s.primaryAmbientAlgorithm == .covarianceModel, "need F preset")
    var off = s
    off.directionalFocus = 0
    try expect(s.change(from:off) == .audio, "must invalidate processed audio")
    var legacy = try JSONSerialization.jsonObject(with:JSONEncoder().encode(s)) as! [String:Any]
    legacy.removeValue(forKey:"directionalFocus")
    let migrated = try JSONDecoder().decode(SpatialSettings.self,from:JSONSerialization.data(withJSONObject:legacy))
    try expect(migrated == off, "legacy bypass")
    let rate = 48000.0, n = 512 * 112
    let format = AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
    let input = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n))!
    input.frameLength = AVAudioFrameCount(n)
    let x = input.floatChannelData!
    func render(_ settings:SpatialSettings) throws -> [[Float]] {
        let output = try require(SpatialPreprocessor.process(stereo:input,config:.init(settings:settings)), "P/A")
        let arrays = output.buffers.map { Array(UnsafeBufferPointer(start:$0.floatChannelData![0],count:n)) }
        let bed = output.stereoBuffer!.floatChannelData!
        for ch in 0...1 {
            for i in 0..<n {
                try expect(abs(arrays[ch][i]+bed[ch][i]-x[ch][i]) < 2e-6, "P+A null")
            }
        }
        return arrays
    }
    func measure(_ front:[[Float]]) -> (Double,Double) {
        var side = 0.0, err = 0.0, ref = 0.0, mid = 0.0
        for i in 4096..<(n-4096) {
            let l=Double(front[0][i]), r=Double(front[1][i])
            let sum=Double(x[0][i]+x[1][i]), diff=Double(x[0][i]-x[1][i])
            side += (l-r)*(l-r); ref += diff*diff
            mid += sum*sum; err += (l+r-sum)*(l+r-sum)
        }
        return (10*log10(side/ref),10*log10(err/mid))
    }
    for hz in [240.0, 800.0, 2400.0] {
        for i in 0..<n {
            let t = Double(i)*2*Double.pi/rate
            let common = 0.23*sin(hz*t) + 0.09*sin((hz+60)*t)
            let side = 0.038*sin((hz+11)*t) + 0.021*sin((hz+51)*t)
            x[0][i] = Float(common+side); x[1][i] = Float(common-side)
        }
        for refine in [false,true] {
            var a = s
            a.next.refine = refine
            let focused = try render(a)
            a.directionalFocus = 0
            let base = try render(a)
            let m = measure(base)
            let f = measure(focused)
            print("focused side_dB=\(f.0) mid_error_dB=\(f.1) delta=\(f.0-m.0)")
            print("Hz=\(hz) refine=\(refine) side_dB=\(m.0) mid_error_dB=\(m.1)")
            try expect(f.0 < m.0 - 0.4 && f.1 < -35, "insufficient separation or excessive Mid error")
        }
    }
    for pan:Float in [1,0,-1,0.5] {
        for i in 0..<n { x[1][i] = pan*x[0][i] }
        var a=off
        a.next.refine=false
        let b=try render(a)
        a.directionalFocus=s.directionalFocus
        let f=try render(a)
        try expect(b==f,"single-axis bypass")
    }
    var mix = s
    for gap in [11.0,75.0] {
      for pan in [0.28,0.45,0.65,1.0] {
        for i in 0..<n {
            let t=Double(i)*2*Double.pi/rate
            let a=0.15*sin(240*t), b=0.15*sin((240+gap)*t)
            x[0][i]=Float(a*(1+pan)+b*(1-pan))
            x[1][i]=Float(b*(1+pan)+a*(1-pan))
        }
        var values=[Double]()
        for focus in [0.0,0.85] {
          mix.directionalFocus=focus
          let out=try render(mix)
          let span=4096..<(4096+48000)
          let l=goertzelMagnitude(Array(out[0][span]),freqHz:240,rate:rate)
          let r=goertzelMagnitude(Array(out[1][span]),freqHz:240,rate:rate)
          values.append((l-r)/(l+r))
        }
        let delta=values[1]-values[0]
        print("Twin sources, Hz gap",gap,"pan",pan,"before after",values,"change",delta)
        try expect(abs(delta)<0.01, "two-source pan drift")
      }
    }
    print("PASS  Focus / exact single-axis bypass / preset migration / reconstruction")
}
