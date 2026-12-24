import AVFoundation
import Accelerate
import Foundation
import JacketCore

/// Exercise preset clock families and the free-form edges accepted by Settings.
func sweepSRC() throws {
    var count = 0
    for rate in [44100.0, 48000] {
        for db in [60.0, 100, 120, 140, 150, 160, 200] {
            let edges: [Double] = db == 60 || db == 200 ? [1000, 18000, 21000] :
                [1000, 5000, 10000, 13000, 15000, 16000, 17500, 18000, 19000, 20000, 21000]
            for edge in edges {
                for method in DesignMethod.allCases {
                    for phase in PhaseResponse.allCases where !method.locksPhase || phase == .linear {
                        let spec = FilterDesignSpec(passbandEdgeHz: edge, stopbandAttenuationDb: db,
                            passbandRippleDb: db == 200 ? 0.001 : 0.01, designMethod: method, phaseResponse: phase)
                        for factor in [2, 4] where factor == 2 || spec.supportsFourTimes {
                            let result = FilterDesign.verifiedKernel(inputRate: rate,
                                outputRate: rate * Double(factor), spec: spec)
                            try expect(result.kernel != nil && result.measurement?.meets(spec) == true,
                                "SRC design rejected: \(rate) ×\(factor) \(spec) \(String(describing: result.measurement?.worstStopbandDb))")
                            count += 1
                        }
                    }
                }
            }
        }
    }
    print("PASS  \(count) SRC designs, including passband, transition and stopband checks")
}

/// Compare actual forward-time output with the UI and with irregular blocks.
/// Center the test pulse at a block boundary and include both stream endpoints.
func checkSRCAlignment() throws {
    var input = [Double](repeating: 0, count: 4099)
    let center = 2047
    input[0] = 0.125
    input[center] = 1
    input[input.count - 1] = -0.25
    for fs in [44100.0, 48000] {
        for method in DesignMethod.allCases {
            for phase in PhaseResponse.allCases where !method.locksPhase || phase == .linear {
                let spec = FilterDesignSpec(passbandEdgeHz: 20000, designMethod: method, phaseResponse: phase)
                for factor in [2, 4] where factor == 2 || spec.supportsFourTimes {
                    let (pcm, designed) = try PolyphaseResampler.renderFloat64(channels: [input],
                        inputRate: fs, outputRate: fs * Double(factor), filter: spec.resolvedFilter, designSpec: spec)
                    let kernel = try require(designed, "Missing kernel")
                    let measured = FilterDesign.measure(kernel: kernel, spec: spec)
                    try expect(measured.meets(spec), "Filter failed verification")
                    let stream = PolyphaseResampler.PolyphaseStreamRenderer(kernel: kernel, channelCount: 1)
                    var actual = [Double]()
                    var offset = 0
                    for length in [1, 3, 127, 1000, 916, 1, 5, 257, input.count] {
                        let end = min(input.count, offset + length)
                        actual += stream.process([Array(input[offset..<end])])[0]
                        offset = end
                    }
                    actual += stream.finish()[0]
                    try expect(stream.finish().allSatisfy(\.isEmpty), "SRC flush emitted twice")
                    try expect(actual.count == input.count * factor && pcm[0].count == actual.count, "SRC duration")
                    try expect(zip(actual, pcm[0]).allSatisfy { abs($0 - $1) < 1e-12 }, "block boundary mismatch")
                    let peak = actual.indices.max { abs(actual[$0]) < abs(actual[$1]) }!
                    let start = (center - kernel.lookahead) * factor
                    for j in measured.impulse.indices {
                        try expect(abs(actual[start + j] / abs(actual[peak]) - measured.impulse[j]) < 1e-11,
                                   "displayed impulse differs from playback")
                    }
                    let segment = actual[(center - 1024) * factor..<(center + 1024) * factor]
                    let above = segment.indices.filter { abs(actual[$0]) >= abs(actual[peak]) * 0.001 }
                    let pre = peak - above.first!, post = above.last! - peak
                    switch phase {
                    case .linear:
                        try expect(peak == center * factor && pre == post, "linear phase offset or asymmetry")
                    case .minimum:
                        try expect(kernel.lookahead == 0 && pre < post, "reversed minimum phase")
                        try expect(segment.prefix(1024 * factor).allSatisfy { $0 == 0 }, "noncausal minimum phase")
                    case .intermediate:
                        try expect(pre < post && kernel.lookahead > 0, "mixed phase direction")
                    }
                    if method == .halfband {
                        try expect(input.indices.allSatisfy { input[$0] == actual[2 * $0] }, "halfband changed source")
                    }
                }
            }
        }
    }
    let custom = FilterDesignSpec(passbandEdgeHz: 18670, stopbandAttenuationDb: 147)
    let restored = try JSONDecoder().decode(FilterDesignSpec.self, from: JSONEncoder().encode(custom))
    try expect(restored == custom && restored.passbandEdgeHz == 18670 && restored.stopbandAttenuationDb == 147,
               "custom values changed during restoration")
    print("PASS  SRC phase, alignment, UI impulse, irregular blocks, endpoint flush and settings")
}

/// Numeric CAF fixtures only. No audio device or playback required.
func compareAllSRC() throws {
    let n = 65536, center = 16383
    print("fs,mode,peakOffset,pre60ms,post60ms,overshootPct,undershootPct,g20dB,image20dB")
    for rate in [44100.0, 48000] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = AudioPipeline.makeOutputFormat(targetSampleRate: rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n/2))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { buffer.floatChannelData![c].update(repeating: 0, count: n/2) }
        buffer.floatChannelData![0][center] = 0.5
        for j in center..<n/2 { buffer.floatChannelData![1][j] = 0.5 }
        do {
            var settings = fmt.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let writer = try AVAudioFile(forWriting: url, settings: settings)
            try writer.write(from: buffer)
        }
        var appleSignatures = Set<[Float]>()
        func run(_ name: String, _ mode: SRCMode, _ spec: FilterDesignSpec) throws {
            let audio = try AudioPipeline.prepare(url: url, targetSampleRate: rate * 2, filter: spec.resolvedFilter,
                designSpec: spec, peakProtection: false, ceilingDb: -1, converter: mode)
            try expect(audio.buffer.frameLength == n && (audio.filterInfo == nil) == (mode != .jacket), "wrong SRC path")
            let data = audio.buffer.floatChannelData!
            if mode != .jacket { appleSignatures.insert(Array(UnsafeBufferPointer(start: data[0], count: n))) }
            var r = (0..<n).map { Double(data[0][$0]) }
            var i = [Double](repeating: 0, count: n)
            let step = (n/4..<3*n/4).map { 2 * Double(data[1][$0]) }
            let peak = r.indices.max { abs(r[$0]) < abs(r[$1]) }!
            let support = r.indices.filter { abs(r[$0]) >= abs(r[peak]) * 0.001 }
            let pre = Double(peak - support.first!) * 500 / rate
            let post = Double(support.last! - peak) * 500 / rate
            let plan = vDSP_create_fftsetupD(16, FFTRadix(kFFTRadix2))!
            defer { vDSP_destroy_fftsetupD(plan) }
            r.withUnsafeMutableBufferPointer { re in
                i.withUnsafeMutableBufferPointer { im in
                    var z = DSPDoubleSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zipD(plan, &z, 1, 16, FFTDirection(FFT_FORWARD))
                }
            }
            func db(_ k: Int) -> Double { 20 * log10(max(1e-16, hypot(r[k], i[k]))) }
            let bin = 20000 * Double(n) / (2 * rate)
            let image = (n/2-Int(bin)...n/2).map(db).max()!
            print(String(format: "%.0f,%@,%d,%.3f,%.3f,%.3f,%.3f,%.4f,%.2f",
                rate, name, peak - 2 * center, pre, post, (step.max()! - 1) * 100, -step.min()! * 100, db(Int(bin.rounded())), image))
        }
        for mode in SRCMode.allCases where mode != .jacket { try run(mode.rawValue, mode, .standard) }
        try expect(appleSignatures.count == 4, "Apple SRC presets produced duplicate outputs")
        for edge in [18000.0, 20000] {
            for method in DesignMethod.allCases {
                for phase in PhaseResponse.allCases where !method.locksPhase || phase == .linear {
                    try run("\(method.shortName)-\(Int(edge/1000))k-\(phase.rawValue)", .jacket,
                        FilterDesignSpec(passbandEdgeHz: edge, designMethod: method, phaseResponse: phase))
                }
            }
        }
        for algorithm in [InterpolationAlgorithm.linear, .cubic] {
            try run(algorithm.rawValue, .jacket, FilterDesignSpec(interpolation: algorithm))
        }
    }
}
