import Accelerate
import AVFoundation
import JacketCore

/// Compare the samples at the same Float32 playback boundary. A centered
/// impulse has a flat input spectrum and avoids both ends of the file.
func compareSRC() throws {
    let n = 131072
    for rate in [44100.0,48000.0] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".caf")
        defer { try? FileManager.default.removeItem(at:url) }
        let format = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n/2))!
        b.frameLength = b.frameCapacity
        for c in 0..<2 {
            let p = b.floatChannelData![c]
            p.update(repeating:0,count:n/2)
            p[n/4] = 0.5
        }
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let writer = try AVAudioFile(forWriting:url,settings:settings)
            try writer.write(from:b)
        }
        func prepare(_ input:URL, _ apple:Bool) throws -> PreparedAudio {
            var spec = FilterDesignSpec.standard
            if CommandLine.arguments.contains("--wide") { spec.passbandEdgeHz = 20000 }
            return try AudioPipeline.prepare(url:input,targetSampleRate:2*rate,filter:spec.resolvedFilter,
                designSpec:spec,peakProtection:false,ceilingDb:-1,appleMastering:apple)
        }
        let timed = try makeTestFile(rate:rate,seconds:30)
        defer { try? FileManager.default.removeItem(at:timed) }
        for apple in [false,true] {
            let result = try prepare(url,apple)
            try expect(Int(result.buffer.frameLength)==n && (result.filterInfo == nil) == apple,"SRC route or length")
            let p = result.buffer.floatChannelData![0]
            var re = (0..<n).map { Double(p[$0]) }
            var im = [Double](repeating:0,count:n)
            let peak = re.indices.max(by:{ abs(re[$0]) < abs(re[$1]) })!
            let asym = (1..<min(n-peak,peak)).map { abs(re[peak+$0]-re[peak-$0]) }.max()!
            let support = re.indices.filter { abs(re[$0]) >= abs(re[peak])*1e-5 }
            let taps = support.last! - support.first! + 1
            let setup = vDSP_create_fftsetupD(17,FFTRadix(kFFTRadix2))!
            defer { vDSP_destroy_fftsetupD(setup) }
            re.withUnsafeMutableBufferPointer { a in
                im.withUnsafeMutableBufferPointer { b in
                    var d = DSPDoubleSplitComplex(realp:a.baseAddress!,imagp:b.baseAddress!)
                    vDSP_fft_zipD(setup,&d,1,17,FFTDirection(FFT_FORWARD))
                }
            }
            // 0.5 × interpolation gain 2 = unity.
            let response = (0...n/2).map { 20*log10(max(1e-15,hypot(re[$0],im[$0]))) }
            let df = 2*rate/Double(n)
            let pass = response[0...Int(18000/df)]
            let stop = response[Int(ceil((rate-18000)/df))...]
            let f3 = Double(response.firstIndex(where:{$0 <= -3}) ?? 0)*df
            let f20 = response[Int((20000/df).rounded())]
            try expect(abs(peak-n/2)<=1 && pass.min()! > -0.01 && pass.max()! < 0.01 && stop.max()! < -95,"2x response out of bounds")
            var timings = [Double]()
            for _ in 0..<3 {
                let r = try prepare(timed,apple)
                try expect(Int(r.buffer.frameLength)==Int(rate)*60,"timing length")
                timings.append(r.preparationMs)
            }
            print(String(format:"%.0f %@ ripple18=%.8f dB g20=%.5f dB f3=%.1f Hz image18=%.2f dB offset=%d asym=%.3g span100=%d samples median30=%.1f ms",
               rate,apple ? "Apple Mastering" : (CommandLine.arguments.contains("--wide") ? "Jacket 20k" : "Jacket standard"),pass.max()!-pass.min()!,f20,f3,stop.max()!,peak-n/2,asym,taps,timings.sorted()[1]))
            withExtendedLifetime(result) {}
        }
    }
}
