import AVFoundation
import Foundation
import JacketCore

/// Model route target → prepare real file → verify PCM and actual converter.
/// Invoked by JacketChecks --sample-rate-matrix; does not open a hardware device.
func checkSampleRateMatrix() throws {
    let frames = 1_009
    let pulse = 250
    for (source, expectedTarget) in [(44_100.0, 88_200.0), (48_000, 96_000), (88_200, 88_200), (96_000, 96_000)] {
        let format = AudioPipeline.makeOutputFormat(targetSampleRate: source)
        let clip = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), "CAF fixture")
        clip.frameLength = AVAudioFrameCount(frames)
        let pcm = try require(clip.floatChannelData, "fixture PCM planes")
        pcm[0].update(repeating: 0, count: frames)
        pcm[1].update(repeating: 0, count: frames)
        pcm[0][pulse] = 0.5
        pcm[1][pulse] = -0.25
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: clip)
        }
        let target = AudioPipeline.targetSampleRate(forSourceRate: source)
        try expect(target == expectedTarget, "unexpected family target \(source) → \(target)")
        try expect(AudioPipeline.canUseFixed96(source), "common rate not eligible for fixed 96")
        for phase in PhaseResponse.allCases {
            let spec = FilterDesignSpec(passbandEdgeHz: 18_000, designMethod: .kaiser, phaseResponse: phase)
            let converted = try AudioPipeline.prepare(url: url, targetSampleRate: target,
                filter: spec.resolvedFilter, designSpec: spec, peakProtection: false, ceilingDb: -1, converter: .jacket)
            let label = "\(source)→\(target) \(phase)"
            let length = Int(Double(frames) * target / source)
            try expect(converted.buffer.format.sampleRate == target && converted.sourceSampleRate == source &&
                Int(converted.buffer.frameLength) == length && converted.buffer.format.commonFormat == .pcmFormatFloat32 &&
                converted.buffer.format.channelCount == 2, "incorrect rate/frame count or PCM format: \(label)")
            let samples = try require(converted.buffer.floatChannelData, "prepared PCM planes")
            try expect((converted.filterInfo != nil) == (source != target), "wrong FIR/bypass path: \(label)")
            if source == target {
                try expect((0..<frames).allSatisfy { samples[0][$0] == pcm[0][$0] && samples[1][$0] == pcm[1][$0] },
                           "native-rate bypass changed samples: \(label)")
            } else {
                let peak = (0..<length).max { abs(samples[0][$0]) < abs(samples[0][$1]) }!
                try expect((0..<length).allSatisfy {
                    samples[0][$0].isFinite && abs(samples[0][$0] + 2 * samples[1][$0]) < 1e-6
                }, "phase affected channel isolation or produced nonfinite PCM: \(label)")
                try expect(abs(samples[0][peak]) > 0.05, "missing pulse: \(label)")
                if phase == .linear || phase == .minimum {
                    try expect(phase == .linear ? peak == 2 * pulse : (0..<(2 * pulse)).allSatisfy { samples[0][$0] == 0 },
                               "incorrect phase time orientation: \(label)")
                }
            }
        }
        // Every source above can take the fixed-96 path, including rational
        // 44.1-family conversion and the true native bypass for 96 kHz.
        let fixed = try AudioPipeline.prepare(url: url, targetSampleRate: 96_000,
            filter: FilterDesignSpec.standard.resolvedFilter, designSpec: .standard,
            peakProtection: false, ceilingDb: -1, converter: .mastering)
        try expect(fixed.buffer.format.sampleRate == 96_000 &&
                   Int(fixed.buffer.frameLength) == Int(Double(frames) * 96_000 / source) &&
                   fixed.filterInfo == nil, "wrong fixed-96 path for \(source)")
    }
    print("PASS  sample-rate matrix: real CAF decoding, Jacket FIR phases, native bypass, Apple fixed 96")
}
