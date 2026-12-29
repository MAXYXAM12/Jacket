import AudioToolbox
import AVFoundation
import Foundation
import JacketCore

struct CheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckError(message: message) }
}

func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw CheckError(message: message) }
    return value
}

/// Single-bin Goertzel magnitude for a real tone. The test frequencies are
/// chosen to be integer-periodic over the buffer so there is no leakage.
func goertzelMagnitude(_ samples: [Float], freqHz: Double, rate: Double) -> Double {
    guard !samples.isEmpty else { return 0 }
    let omega = 2 * Double.pi * freqHz / rate
    let coeff = 2 * cos(omega)
    var s0 = 0.0
    var s1 = 0.0
    var s2 = 0.0
    for value in samples {
        s0 = Double(value) + coeff * s1 - s2
        s2 = s1
        s1 = s0
    }
    let real = s1 - s2 * cos(omega)
    let imaginary = s2 * sin(omega)
    let magnitude = hypot(real, imaginary)
    return 2 * magnitude / Double(samples.count)
}

/// Smallest L with L * freq / rate an integer (both as integer Hz values).
func integerPeriod(of freqHz: Double, rate: Double) -> Int? {
    let freq = Int(freqHz.rounded())
    let rateValue = Int(rate.rounded())
    guard freq > 0, rateValue > 0, freq < rateValue else { return nil }
    var a = freq
    var b = rateValue
    while b != 0 {
        let remainder = a % b
        a = b
        b = remainder
    }
    return rateValue / a
}

/// Largest mid segment whose length makes every listed frequency
/// integer-periodic at `rate` (needed for leakage-free Goertzel), skipping
/// the FIR startup transient at the head and the run-out at the tail.
func integerPeriodSegment(
    of samples: [Float],
    rate: Double,
    skip: Int,
    freqs: [Double]
) -> ArraySlice<Float>? {
    // The edge regions span roughly the full kernel width in output frames
    // (2 * taps per phase on each side for a 2x kernel).
    let edge = 2 * skip
    guard samples.count > 2 * edge else { return nil }
    let usable = samples.count - 2 * edge
    var period = 1
    for freq in freqs {
        guard let intPeriod = integerPeriod(of: freq, rate: rate) else { return nil }
        period = leastCommonMultiple(period, intPeriod)
        guard period <= usable else { return nil }
    }
    let length = (usable / period) * period
    guard length > 0 else { return nil }
    return samples[(edge)..<(edge + length)]
}

func leastCommonMultiple(_ lhs: Int, _ rhs: Int) -> Int {
    let product = lhs * rhs
    var a = lhs
    var b = rhs
    while b != 0 {
        let remainder = a % b
        a = b
        b = remainder
    }
    return product / a
}

func checkSineAnalysis() throws {
    let format = AudioPipeline.makeOutputFormat()
    let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 9600), "无法创建测试缓冲区")
    buffer.frameLength = 9600
    let channels = try require(buffer.floatChannelData, "缺少 Float32 声道数据")
    for frame in 0..<9600 {
        let sample = Float(sin(Double(frame) * 2 * .pi * 440 / 96000) * 0.5)
        channels[0][frame] = sample
        channels[1][frame] = sample
    }
    let analysis = DSPProcessor.process(buffer: buffer, peakProtection: false)
    try expect(abs(analysis.samplePeakDb - (-6.02)) < 0.05, "正弦波峰值不正确")
    try expect(analysis.loudnessLufs.isFinite, "响度结果不是有限值")
    try expect(analysis.waveform.count == 512, "波形 bin 数量不正确")
    try expect(abs(analysis.preGainDb) < 0.0001, "未超峰时不应预衰减")
}

func checkPeakProtection() throws {
    let format = AudioPipeline.makeOutputFormat()
    let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024), "无法创建峰值测试缓冲区")
    buffer.frameLength = 1024
    let channels = try require(buffer.floatChannelData, "缺少峰值测试声道数据")
    for channel in 0..<Int(format.channelCount) {
        for frame in 0..<1024 { channels[channel][frame] = 1.0 }
    }
    let analysis = DSPProcessor.process(buffer: buffer, peakProtection: true, ceilingDb: -1)
    try expect(analysis.truePeakDb >= 0, "满幅矩形信号的真峰值不应低于样本峰值")
    try expect(abs(analysis.preGainDb - (-1 - analysis.truePeakDb)) < 0.001, "预衰减应依据真峰值")
    let processed = DSPProcessor.decibels(Double(abs(channels[0][0])))
    try expect(processed <= -0.999, "处理后样本峰值应不超过 -1 dBFS")
    let post = DSPProcessor.process(buffer: buffer, peakProtection: false)
    try expect(abs(post.truePeakDb + 1) < 0.001, "处理后真峰值应约 −1 dBTP")
}

func checkPipelineConversion() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("jacket-test-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }

    let inputFormat = try require(AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 44_100,
        channels: 2,
        interleaved: false
    ), "无法创建 Int16 输入格式")
    let input = try require(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4410), "无法创建输入缓冲区")
    input.frameLength = 4410
    let inputChannels = try require(input.int16ChannelData, "缺少 Int16 声道数据")
    for frame in 0..<4410 {
        let sample = Int16((sin(Double(frame) * 2 * .pi * 441 / 44100) * 0.4) * Double(Int16.max))
        inputChannels[0][frame] = sample
        inputChannels[1][frame] = sample
    }

    do {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false
            ],
            commonFormat: .pcmFormatInt16,
            interleaved: false
        )
        try file.write(from: input)
    }

    let target = AudioPipeline.targetSampleRate(forSourceRate: 44_100)
    let prepared = try AudioPipeline.prepare(
        url: url,
        targetSampleRate: target,
        filter: .polySincExt2,
        peakProtection: true,
        ceilingDb: -1
    )
    try expect(prepared.buffer.format.sampleRate == 88_200, "44.1 kHz 源未升频到 88.2 kHz")
    try expect(prepared.buffer.format.commonFormat == .pcmFormatFloat32, "输出不是 Float32")
    try expect(prepared.buffer.format.channelCount == 2, "输出不是双声道")
    try expect(abs(prepared.duration - 0.1) < 0.003, "转换后时长不正确（2 倍升频应保持时长）")
    try expect(prepared.analysis.samplePeakDb.isFinite, "转换后没有有效峰值")
    let stats = try require(prepared.dspStats, "缺少 DSP 耗时统计")
    try expect(stats.blockCount >= 1, "DSP 块数量错误")
    try expect(stats.averageBlockMs > 0, "DSP 平均块耗时未统计")
    try expect(stats.cumulativeMs > 0, "DSP 累计耗时未统计")
    try expect(prepared.sourceSampleRate == 44_100, "源采样率记录不正确")
    try expect(prepared.preparationMs > 0, "缺少整条链路的准备耗时")
    try expect(prepared.analysis.loudnessLufs.isFinite, "LUFS 不是有限值")
    let onDemand = try AudioPipeline.analyze(url: url, ceilingDb: -1)
    try expect(onDemand.loudnessLufs.isFinite, "按需分析没有产出 LUFS")
}

func checkPolyphaseFilters() throws {
    // Exact 2x pairs only: 44.1k → 88.2k and 48k → 96k.
    let pairs: [(inputRate: Double, outputRate: Double)] = [
        (44_100, 88_200),
        (48_000, 96_000)
    ]
    for filter in UpsamplingFilter.allCases {
        for pair in pairs {
            let label = "\(filter.rawValue) \(Int(pair.inputRate))→\(Int(pair.outputRate))"
            let kernel = try require(
                PolyphaseResampler.makeKernel(
                    inputRate: pair.inputRate,
                    outputRate: pair.outputRate,
                    filter: filter
                ),
                "\(label) 无法生成内核"
            )
            try expect(kernel.info.phaseCount == 2, "\(label) 相位数量不是 2（2 倍升频）")
            if filter == .parametricKaiser || filter == .halfband {
                try expect(kernel.info.tapsPerPhase % 2 == 1, "\(label) 求解抽头数应为奇数")
                try expect(kernel.info.tapsPerPhase >= 65, "\(label) 求解抽头数过小")
            } else {
                try expect(kernel.info.tapsPerPhase == filter.tapsPerPhase, "\(label) 抽头数量错误")
            }
            if filter == .halfband {
                // Phase 0 must be a pure delay: the zero-coefficient structure
                // is what makes a halfband cheaper than a dense FIR.
                let offset = 0
                let nonzero = kernel.coefficients[offset..<(offset + kernel.info.tapsPerPhase)]
                    .filter { abs($0) > 1e-12 }
                try expect(nonzero.count == 1, "\(label) halfband phase 0 不是单一延迟抽头")
                try expect(abs((nonzero.first ?? 0) - 1) < 1e-12, "\(label) halfband 延迟抽头不为 1")
            }
            for phase in [0, 1] {
                let offset = phase * kernel.info.tapsPerPhase
                let sum = kernel.coefficients[offset..<(offset + kernel.info.tapsPerPhase)].reduce(0, +)
                try expect(abs(sum - 1) < 1e-9, "\(label) phase \(phase) 直流增益不为 1")
            }
            let passband = kernel.magnitudeDb(freqHz: 1_000)
            try expect(abs(passband) < 0.08, "\(label) 1 kHz 通带偏差过大：\(passband) dB")
            print(
                "PASS  \(label) · \(kernel.info.summary) · 1 kHz \(String(format: "%.3f", passband)) dB"
            )

            let inputFrames = 4_410
            let sine = (0..<inputFrames).map { frame in
                sin(2 * Double.pi * 1_000 * Double(frame) / pair.inputRate) * 0.25
            }
            let rendered = try PolyphaseResampler.render(
                channels: [sine, sine],
                inputRate: pair.inputRate,
                outputRate: pair.outputRate,
                filter: filter
            )
            try expect(
                Int(rendered.buffer.format.sampleRate) == Int(pair.outputRate),
                "\(label) 渲染输出采样率错误"
            )
            try expect(
                abs(Double(rendered.buffer.frameLength) - Double(inputFrames) * 2) < 2,
                "\(label) 输出帧数不是输入的 2 倍"
            )
            let samples = try require(rendered.buffer.floatChannelData, "缺少渲染输出")
            let renderedFrames = Int(rendered.buffer.frameLength)
            let start = min(renderedFrames - 1, 2_000)
            let end = min(renderedFrames, 9_500)
            var sumSquares = 0.0
            for frame in start..<end {
                let value = Double(samples[0][frame])
                sumSquares += value * value
            }
            let rms = sqrt(sumSquares / Double(max(1, end - start)))
            let level = 20 * log10(max(1e-12, rms))
            try expect(abs(level - (-15.05)) < 0.25, "\(label) 1 kHz 电平异常：\(level) dBFS")

            // System-level image rejection: a 10 kHz tone at the input rate
            // lands at 10 kHz after 2x upsampling; the image of the
            // zero-stuffing spectrum appears at fs_in − 10 kHz. The tone is
            // long enough for the FIR to fully settle, the measured segment
            // skips the startup transient, and its length keeps both tones
            // integer-periodic so Goertzel reads them leakage-free.
            let toneFrames = 16_384
            let tone = (0..<toneFrames).map { frame in
                sin(2 * Double.pi * 10_000 * Double(frame) / pair.inputRate) * 0.25
            }
            let toneRendered = try PolyphaseResampler.render(
                channels: [tone, tone],
                inputRate: pair.inputRate,
                outputRate: pair.outputRate,
                filter: filter
            )
            let toneData = try require(toneRendered.buffer.floatChannelData, "缺少镜像测试输出")
            let toneSamples = Array(
                UnsafeBufferPointer(start: toneData[0], count: Int(toneRendered.buffer.frameLength))
            )
            let imageFreq = pair.inputRate - 10_000
            let segment = try require(
                integerPeriodSegment(
                    of: toneSamples,
                    rate: pair.outputRate,
                    skip: 2 * kernel.info.tapsPerPhase,
                    freqs: [10_000, imageFreq]
                ),
                "\(label) 无法构造整周期测量段"
            )
            let signalLevel = goertzelMagnitude(Array(segment), freqHz: 10_000, rate: pair.outputRate)
            let imageLevel = goertzelMagnitude(Array(segment), freqHz: imageFreq, rate: pair.outputRate)
            try expect(signalLevel > 0.2, "\(label) 升频后 10 kHz 信号电平异常：\(signalLevel)")
            let suppressionDb = 20 * log10(max(1e-12, imageLevel / max(1e-12, signalLevel)))
            try expect(suppressionDb < -110, "\(label) 镜像抑制不足：\(suppressionDb) dB")
            print(
                "PASS  \(label) 镜像抑制 \(String(format: "%.0f", suppressionDb)) dB"
            )
        }
    }

    // Both poly-sinc families target -160 dB stopband attenuation.
    for filter in [UpsamplingFilter.polySincGauss, .polySincGaussApod,
                   .polySincExt2, .polySincExt2Apod] {
        try expect(
            abs(filter.attenuationDb - 160) < 0.001,
            "\(filter.rawValue) 阻带目标不是 -160 dB"
        )
    }

    // The two poly-sinc families each ship an explicit apod variant, and the
    // apod kernel must record the flag while keeping unity DC gain per phase.
    for filter in [UpsamplingFilter.polySincGaussApod, .polySincExt2Apod] {
        let apodKernel = try require(
            PolyphaseResampler.makeKernel(
                inputRate: 44_100,
                outputRate: 88_200,
                filter: filter
            ),
            "\(filter.rawValue) 无法生成内核"
        )
        try expect(filter.isApodizing, "\(filter.rawValue) 未标记为 apod 变体")
        try expect(apodKernel.info.apodizing, "\(filter.rawValue) 内核未记录 apodizing 标记")
        let apodSum = apodKernel.coefficients[0..<apodKernel.info.tapsPerPhase].reduce(0, +)
        try expect(abs(apodSum - 1) < 1e-9, "\(filter.rawValue) phase 0 直流增益不为 1")
        let plainKernel = try require(
            PolyphaseResampler.makeKernel(
                inputRate: 44_100,
                outputRate: 88_200,
                filter: filter == .polySincGaussApod ? .polySincGauss : .polySincExt2
            ),
            "非 apod 对照内核无法生成"
        )
        try expect(!plainKernel.info.apodizing, "非 apod 内核不应带 apodizing 标记")
    }
}

func checkDecoderEOFHandling() throws {
    let eof = NSError(domain: NSOSStatusErrorDomain, code: -39)
    try expect(
        !AudioPipeline.isEndOfStreamRead(eof, remainingFrames: 5_000_000)
            && AudioPipeline.isEndOfStreamRead(eof, remainingFrames: 1_336),
        "只允许在末块内将 EOF 视为流结束"
    )
    let generic = NSError(domain: "Foundation._GenericObjCError", code: 0)
    try expect(
        AudioPipeline.isEndOfStreamRead(generic, remainingFrames: 1_336),
        "末块内的通用 ObjC 错误应视为流结束"
    )
    try expect(
        !AudioPipeline.isEndOfStreamRead(generic, remainingFrames: 5_000_000),
        "文件中部的通用错误不应被吞掉"
    )
    let parameter = NSError(domain: NSOSStatusErrorDomain, code: -50)
    try expect(
        !AudioPipeline.isEndOfStreamRead(parameter, remainingFrames: 4_096),
        "参数错误不应被当作 EOF"
    )
}

func checkStreamingRenderer() throws {
    let inputFrames = 12_345
    var generator = SystemRandomNumberGenerator()
    let left = (0..<inputFrames).map { _ in Double.random(in: -0.5...0.5, using: &generator) }
    let right = (0..<inputFrames).map { _ in Double.random(in: -0.5...0.5, using: &generator) }
    let cases: [(UpsamplingFilter, FilterDesignSpec?)] = [
        (.halfband, nil),
        (.parametricKaiser, FilterDesignSpec(
            passbandEdgeHz: 18_000,
            stopbandAttenuationDb: 150,
            passbandRippleDb: 0.01,
            designMethod: .kaiser,
            phaseResponse: .minimum
        ))
    ]
    for (filter, spec) in cases {
        let reference = try PolyphaseResampler.renderFloat64(
            channels: [left, right],
            inputRate: 44_100,
            outputRate: 88_200,
            filter: filter,
            designSpec: spec
        )
        let kernel = try require(
            PolyphaseResampler.makeKernel(
                inputRate: 44_100,
                outputRate: 88_200,
                filter: filter,
                designSpec: spec
            ),
            "\(filter.rawValue) 流式内核生成失败"
        )
        let renderer = PolyphaseResampler.PolyphaseStreamRenderer(kernel: kernel, channelCount: 2)
        var streamed: [[Double]] = [[], []]
        var offset = 0
        while offset < inputFrames {
            let end = min(inputFrames, offset + 977)
            let block = [Array(left[offset..<end]), Array(right[offset..<end])]
            let output = renderer.process(block)
            streamed[0].append(contentsOf: output[0])
            streamed[1].append(contentsOf: output[1])
            offset = end
        }
        let tail = renderer.finish()
        if !tail.isEmpty {
            streamed[0].append(contentsOf: tail[0])
            streamed[1].append(contentsOf: tail[1])
        }
        try expect(
            streamed[0].count == reference.samples[0].count,
            "\(filter.rawValue) 流式输出帧数不一致"
        )
        var maximumDifference = 0.0
        for channel in 0..<2 {
            for index in streamed[channel].indices {
                maximumDifference = max(
                    maximumDifference,
                    abs(streamed[channel][index] - reference.samples[channel][index])
                )
            }
        }
        try expect(
            maximumDifference < 1e-9,
            "\(filter.rawValue) 流式渲染与整曲参考不一致：\(maximumDifference)"
        )
        print("PASS  \(filter.rawValue) 流式渲染与整曲参考一致 · 最大差 \(String(format: "%.2e", maximumDifference))")
    }
}

func checkFilterDesign() throws {
    let spec = FilterDesignSpec.standard
    for inputRate in [44_100.0, 48_000.0] {
        let solution = FilterDesign.solve(spec: spec, inputRate: inputRate)
        try expect(
            abs(solution.stopbandEdgeHz - inputRate / 2) < 0.001,
            "阻带起点应自动等于输入奈奎斯特频率"
        )
        try expect(
            abs(solution.transitionWidthHz - (solution.stopbandEdgeHz - solution.passbandEdgeHz)) < 0.001,
            "过渡带宽求解错误"
        )
        try expect(solution.tapsPerPhase % 2 == 1, "FIR 抽头数应为奇数")
        try expect(solution.kaiserBeta > 0, "Kaiser β 未自动求解")
        try expect(solution.groupDelayMs > 0, "群延迟未自动求解")

        let designed = FilterDesign.verifiedKernel(
            inputRate: inputRate,
            outputRate: inputRate * 2,
            spec: spec
        )
        let kernel = try require(designed.kernel, "参数化内核生成失败")
        let measurement = try require(designed.measurement, "参数化内核响应测量缺失")
        try expect(kernel.info.filter == .parametricKaiser, "参数化内核类型错误")
        try expect(
            measurement.meets(spec, toleranceDb: 1.5),
            String(
                format: "%.0f kHz 实测未达标：纹波 %.5f dB / 阻带最差 %.0f dB / %d taps",
                inputRate / 1000,
                measurement.passbandRippleDb,
                measurement.worstStopbandDb,
                measurement.tapsPerPhase
            )
        )
        print(
            "PASS  参数化设计 \(Int(inputRate)) Hz · \(solution.summary) · 最大偏差 \(String(format: "%.5f", measurement.passbandMaxDeviationDb)) dB · 峰峰 \(String(format: "%.5f", measurement.passbandPeakToPeakDb)) dB · 阻带最差 \(String(format: "%.0f", measurement.worstStopbandDb)) dB · GD \(measurement.groupDelaySummary)"
        )
    }

    // The report asks for three generic FIR prototypes: Kaiser-Sinc,
    // Equiripple and Gaussian-Sinc, each measured on its final coefficients.
    for method in [DesignMethod.kaiser, .equiripple, .gaussian] {
        let methodSpec = FilterDesignSpec(
            passbandEdgeHz: 18_000,
            stopbandAttenuationDb: 150,
            passbandRippleDb: 0.01,
            designMethod: method,
            phaseResponse: .linear
        )
        let designed = FilterDesign.verifiedKernel(
            inputRate: 44_100,
            outputRate: 88_200,
            spec: methodSpec
        )
        let kernel = try require(designed.kernel, "\(method.shortName) 内核生成失败")
        let measurement = try require(designed.measurement, "\(method.shortName) 响应测量缺失")
        try expect(
            measurement.worstStopbandDb < -140,
            "\(method.shortName) 阻带不足：\(measurement.worstStopbandDb) dB"
        )
        try expect(
            measurement.passbandMaxDeviationDb < 0.02,
            "\(method.shortName) 通带最大偏差过大：\(measurement.passbandMaxDeviationDb) dB"
        )
        print(
            "PASS  \(method.shortName) 原型 · \(measurement.tapsPerPhase) taps · 最大偏差 \(String(format: "%.5f", measurement.passbandMaxDeviationDb)) dB · 峰峰 \(String(format: "%.5f", measurement.passbandPeakToPeakDb)) dB · 阻带最差 \(String(format: "%.0f", measurement.worstStopbandDb)) dB"
        )
    }

    // Short interpolation algorithms are intentionally brief and honest:
    // they must stay short, be DC-normalised, and measure worse than sinc.
    for algorithm in [InterpolationAlgorithm.linear, .cubic] {
        let shortSpec = FilterDesignSpec(
            passbandEdgeHz: 18_000,
            stopbandAttenuationDb: 150,
            passbandRippleDb: 0.01,
            designMethod: .kaiser,
            phaseResponse: .linear,
            interpolation: algorithm
        )
        let kernel = try require(
            PolyphaseResampler.makeKernel(
                inputRate: 44_100,
                outputRate: 88_200,
                filter: .parametricKaiser,
                designSpec: shortSpec
            ),
            "\(algorithm.rawValue) 内核生成失败"
        )
        try expect(kernel.info.tapsPerPhase <= 7, "\(algorithm.rawValue) 内核没有保持短抽头")
        for phase in 0..<kernel.info.phaseCount {
            let start = phase * kernel.info.tapsPerPhase
            let sum = kernel.coefficients[start..<(start + kernel.info.tapsPerPhase)].reduce(0, +)
            try expect(abs(sum - 1) < 1e-9, "\(algorithm.rawValue) 相位 \(phase) 直流增益异常：\(sum)")
        }
        let measured = FilterDesign.measure(kernel: kernel, spec: shortSpec)
        try expect(measured.worstStopbandDb > -90, "\(algorithm.rawValue) 不应伪装成深阻带滤波器")
        print(
            "PASS  插值算法 \(algorithm.rawValue) · \(kernel.info.tapsPerPhase) taps · 阻带最差 \(String(format: "%.0f", measured.worstStopbandDb)) dB"
        )
    }

    // Halfband: symmetric edges, a pure-delay phase 0 and a usable stopband.
    for inputRate in [44_100.0, 48_000.0] {
        let solution = FilterDesign.solveHalfband(spec: spec, inputRate: inputRate)
        try expect(
            abs(solution.passbandEdgeHz + solution.stopbandEdgeHz - inputRate) < 0.5,
            "Halfband 边缘不满足 fp + fs = Fin"
        )
        let designed = FilterDesign.verifiedHalfbandKernel(
            inputRate: inputRate,
            outputRate: inputRate * 2,
            spec: spec
        )
        let kernel = try require(designed.kernel, "Halfband 内核生成失败")
        let measurement = try require(designed.measurement, "Halfband 响应测量缺失")
        try expect(kernel.info.filter == .halfband, "Halfband 内核类型错误")
        try expect(
            measurement.worstStopbandDb < -140,
            "Halfband 阻带不足：\(measurement.worstStopbandDb) dB"
        )
        print(
            String(
                format: "PASS  Halfband %@ · fp %.1f kHz → fs %.1f kHz · %d taps · 最大偏差 %.5f dB · 阻带最差 %.0f dB",
                inputRate == 44_100 ? "44.1→88.2" : "48→96",
                solution.passbandEdgeHz / 1000,
                solution.stopbandEdgeHz / 1000,
                measurement.tapsPerPhase,
                measurement.passbandMaxDeviationDb,
                measurement.worstStopbandDb
            )
        )
    }

    // The settings UI now routes every method through one entry point:
    // halfband must still resolve to the structural kernel and must refuse a
    // non-linear phase, because the fast path depends on both.
    var unifiedHalfband = FilterDesignSpec.standard
    unifiedHalfband.designMethod = .halfband
    unifiedHalfband.phaseResponse = .minimum
    unifiedHalfband.normalize()
    try expect(
        unifiedHalfband.phaseResponse == .linear,
        "Halfband 未强制线性相位"
    )
    let unifiedKernel = try require(
        FilterDesign.verifiedKernel(
            inputRate: 44_100,
            outputRate: 88_200,
            spec: unifiedHalfband
        ).kernel,
        "统一入口未返回 Halfband 内核"
    )
    try expect(
        unifiedKernel.info.filter == .halfband,
        "统一入口没有使用半带结构"
    )

    // The charts measure real coefficients; make sure every preset's
    // measured overall response is sane (no phase-alignment regressions).
    for filter in UpsamplingFilter.allCases where filter != .parametricKaiser {
        let kernel = try require(
            PolyphaseResampler.makeKernel(inputRate: 44_100, outputRate: 88_200, filter: filter),
            "\(filter.rawValue) 内核生成失败"
        )
        // Halfband uses symmetric edges: its stopband starts at Fin - fp
        // (26.1 kHz for an 18 kHz passband), not at the input Nyquist.
        let stopEdge: Double? = filter == .halfband
            ? 44_100 - spec.passbandEdgeHz
            : nil
        let measured = FilterDesign.measure(kernel: kernel, spec: spec, stopbandEdgeHz: stopEdge)
        try expect(
            measured.worstStopbandDb < -100,
            "\(filter.rawValue) 实测阻带最差仅 \(measured.worstStopbandDb) dB"
        )
    }
}

func energyCentroid(_ measurement: FilterResponseMeasurement) -> Double {
    let impulse = measurement.impulse
    let weights = impulse.map { $0 * $0 }
    let total = weights.reduce(0.0, +)
    guard total > 0 else { return 0.5 }
    var moment = 0.0
    for index in weights.indices { moment += Double(index) * weights[index] }
    return moment / total / Double(max(1, impulse.count - 1))
}

func checkAdvancedDesign() throws {
    var equirippleSpec = FilterDesignSpec.standard
    equirippleSpec.designMethod = .equiripple
    let equiripple = FilterDesign.verifiedKernel(
        inputRate: 44_100, outputRate: 88_200, spec: equirippleSpec
    )
    let equirippleKernel = try require(equiripple.kernel, "Equiripple 内核生成失败")
    let equirippleMeasurement = try require(equiripple.measurement, "Equiripple 测量缺失")
    try expect(equirippleKernel.info.tapsPerPhase % 2 == 1, "Equiripple 抽头数应为奇数")
    try expect(
        equirippleMeasurement.meets(equirippleSpec, toleranceDb: 2.0),
        String(
            format: "Equiripple 实测未达标：纹波 %.5f dB / 阻带最差 %.0f dB / %d taps",
            equirippleMeasurement.passbandRippleDb,
            equirippleMeasurement.worstStopbandDb,
            equirippleMeasurement.tapsPerPhase
        )
    )
    print(
        "PASS  Lawson Equiripple · \(equirippleMeasurement.tapsPerPhase) taps · 纹波 \(String(format: "%.5f", equirippleMeasurement.passbandRippleDb)) dB · 阻带最差 \(String(format: "%.0f", equirippleMeasurement.worstStopbandDb)) dB"
    )

    var centroids: [PhaseResponse: Double] = [:]
    for phase in PhaseResponse.allCases {
        var spec = FilterDesignSpec.standard
        spec.phaseResponse = phase
        let designed = FilterDesign.verifiedKernel(
            inputRate: 44_100, outputRate: 88_200, spec: spec
        )
        let measurement = try require(designed.measurement, "\(phase.rawValue) 测量缺失")
        try expect(designed.kernel != nil && measurement.meets(spec), "Phase shaping missed design targets")
        centroids[phase] = energyCentroid(measurement)
        print(
            "PASS  \(phase.rawValue) · 能量质心 \(String(format: "%.3f", centroids[phase]!)) · 阻带最差 \(String(format: "%.0f", measurement.worstStopbandDb)) dB · \(measurement.tapsPerPhase) taps"
        )
    }
    let linear = try require(centroids[.linear], "缺少线性相位测量")
    let intermediate = try require(centroids[.intermediate], "缺少混合相位测量")
    let minimum = try require(centroids[.minimum], "缺少最小相位测量")
    try expect(minimum < linear * 0.75, "最小相位未把能量前移：\(minimum) vs \(linear)")
    try expect(intermediate < linear, "混合相位未把能量前移")
    try expect(minimum <= intermediate + 0.02, "相位折中次序不正确")
}

func checkLoudness() throws {
    let rate = 48_000.0
    let frames = 96_000
    func sine(_ amplitude: Double, frequency: Double) -> [[Double]] {
        let channel = (0..<frames).map { frame in
            amplitude * sin(2 * Double.pi * frequency * Double(frame) / rate)
        }
        return [channel, channel]
    }

    let silence = [[Double]](
        repeating: [Double](repeating: 0, count: frames),
        count: 2
    )
    let silentLoudness = LoudnessMeter.integratedLufs(channels: silence, sampleRate: rate)
    try expect(silentLoudness < -69.5, "静音应低于 -70 LUFS 绝对门限：\(silentLoudness)")

    let reference = LoudnessMeter.integratedLufs(
        channels: sine(0.1, frequency: 1_000),
        sampleRate: rate
    )
    let doubled = LoudnessMeter.integratedLufs(
        channels: sine(0.2, frequency: 1_000),
        sampleRate: rate
    )
    try expect(reference.isFinite && doubled.isFinite, "K 加权响度不是有限值")
    try expect(abs((doubled - reference) - 6.0206) < 0.2, "幅度加倍应提升 6.02 LU，实测 \(doubled - reference)")
    try expect(reference > -28 && reference < -18, "1 kHz / 0.1 幅度响度不合理：\(reference) LUFS")

    let lowFrequency = LoudnessMeter.integratedLufs(
        channels: sine(0.1, frequency: 30),
        sampleRate: rate
    )
    try expect(
        lowFrequency < reference - 3,
        "K 加权应明显衰减 30 Hz：\(lowFrequency) vs \(reference)"
    )

    // Absolute + relative gates must discard a very quiet second half.
    var gated = [Double](repeating: 0, count: frames)
    for frame in 0..<48_000 {
        gated[frame] = 0.1 * sin(2 * Double.pi * 1_000 * Double(frame) / rate)
    }
    for frame in 48_000..<frames {
        gated[frame] = 1e-6 * sin(2 * Double.pi * 1_000 * Double(frame) / rate)
    }
    let gatedLoudness = LoudnessMeter.integratedLufs(
        channels: [gated, gated],
        sampleRate: rate
    )
    try expect(
        abs(gatedLoudness - reference) < 1.5,
        "门限未排除安静段：\(gatedLoudness) vs \(reference)"
    )
    print("PASS  ITU-R BS.1770 积分响度 · 1 kHz/0.1 = \(String(format: "%.2f", reference)) LUFS · K 加权与双门限")
}

/// The recommended chain: Float64 through the FIR, analysis after all DSP,
/// optional static gain, and exactly one Float32 conversion at the very end.
func checkPlaybackChainOrder() throws {
    let frames = 2_048
    let level = 1.2
    let channels: [[Double]] = (0..<2).map { _ in
        (0..<frames).map { _ in level }
    }
    let rendered = try PolyphaseResampler.renderFloat64(
        channels: channels,
        inputRate: 44_100,
        outputRate: 88_200,
        filter: .polySincExt2
    )
    let kernel = try require(rendered.kernel, "升频内核缺失")
    try expect(kernel.info.outputRate == 88_200, "输出速率错误")
    try expect(rendered.samples[0].count == frames * 2, "输出帧数不是 2 倍")

    let before = rendered.samples[0][frames]
    var analysis = DSPProcessor.analyze(channels: rendered.samples, ceilingDb: -1)
    try expect(analysis.gainAppliedDb == 0, "峰值检测不应改动样本")
    try expect(rendered.samples[0][frames] == before, "分析阶段修改了 Float64 样本")
    try expect(analysis.preGainDb < 0, "超峰值时应给出建议衰减")
    try expect(analysis.truePeakDb > 0, "True Peak 监测未生效")

    var gained = rendered.samples
    DSPProcessor.applyGain(&gained, gainDb: analysis.preGainDb)
    analysis.gainAppliedDb = analysis.preGainDb
    try expect(gained[0][frames] < before, "静态增益未应用")
    try expect(
        abs(DSPProcessor.analyze(channels: gained, sampleRate: 88_200).truePeakDb - (-1)) < 0.01,
        "增益后峰值未到达天花板"
    )

    let buffer = try PolyphaseResampler.makeBuffer(samples: gained, sampleRate: 88_200)
    try expect(buffer.format.commonFormat == .pcmFormatFloat32, "最终输出不是 Float32")
    try expect(
        Double(try require(buffer.floatChannelData, "缺少输出数据")[0][frames]) == Double(Float(gained[0][frames])),
        "Float32 转换与 Float64 样本不一致"
    )
}

func checkCompilationAlbumGrouping() throws {
    let first = Track(
        path: "/tmp/compilation/01-first.flac",
        title: "First",
        artist: "Artist A",
        album: "Shared Album",
        albumArtist: "Artist A",
        format: "FLAC",
        trackNumber: 1
    )
    let second = Track(
        path: "/tmp/compilation/02-second.flac",
        title: "Second",
        artist: "Artist B",
        album: "Shared Album",
        albumArtist: "Artist B",
        format: "FLAC",
        trackNumber: 2
    )
    let grouped = Dictionary(grouping: [first, second], by: \.albumGroupingKey)
    try expect(grouped.count == 1, "同一专辑被不同曲目艺术家拆成了多张专辑")
    try expect(grouped.values.first?.count == 2, "同一专辑的曲目未归入同一组")
    var other = second
    other.path = "/tmp/another-release/track.flac"
    try expect(first.albumGroupingKey != other.albumGroupingKey, "same-title releases merged")
    other.path = "/tmp/compilation/CD 2/track.flac"
    try expect(first.albumGroupingKey == other.albumGroupingKey, "disc folder split")
    try expect(first.artistNames == ["Artist A"], "duplicate artist names")
    other.artist = "Guest"
    try expect(other.artistNames.count == 2, "guest missing")
}

func checkOutputDetection() throws -> OutputDeviceInfo {
    let devices = OutputDeviceManager.availableOutputDevices()
    try expect(!devices.isEmpty, "没有枚举到输出设备")
    let realDevices = devices.filter { !$0.looksLikeCoreAudioAggregate }
    let preferred = realDevices.first(where: { $0.looksLikeHeadphones })
        ?? realDevices.first(where: { $0.looksLikeBuiltInSpeakers })
        ?? realDevices.first(where: { $0.isDefault })
        ?? realDevices.first
        ?? devices[0]
    let info = OutputDeviceManager.deviceInfo(preferred.id)
    try expect(info.deviceID > 0, "没有检测到输出设备")
    try expect(info.sampleRate > 0, "没有读取到输出采样率")
    try expect(!info.physicalFormatName.isEmpty, "没有读取到物理输出格式")
    print("INFO  输出设备列表：\(devices.map(\.name).joined(separator: " / "))")
    print("INFO  设备明细：" + devices.map {
        "\($0.name) [id=\($0.id) uid=\($0.uid) default=\($0.isDefault) aggregate=\($0.looksLikeCoreAudioAggregate)]"
    }.joined(separator: " | "))
    return info
}

/// The device volume Jacket now drives is the same control Audio MIDI Setup
/// and the system volume HUD show, so the dB readout has to come from the
/// device's own scalar→dB converter. The device level is restored afterwards.
func checkHardwareVolume() throws {
    let devices = OutputDeviceManager.availableOutputDevices()
    // A running player that holds Hog Mode is not writable by this process;
    // fall back to any free output instead of failing the whole run.
    func isFree(_ device: AudioOutputDevice) -> Bool {
        let owner = OutputDeviceManager.deviceInfo(device.id).hogOwnerPID
        return owner <= 0 || owner == getpid()
    }
    let preferred = devices.filter { $0.looksLikeHeadphones && isFree($0) }
        + devices.filter { $0.isDefault && isFree($0) }
        + devices.filter { isFree($0) }
    guard let target = preferred.first else {
        print("INFO  所有输出设备都被其它进程独占，跳过设备音量校验")
        return
    }
    guard HardwareVolume.supportsVolume(deviceID: target.id) else {
        print("INFO  \(target.name) 没有软件音量控制，Jacket 使用数字音量")
        return
    }

    let original = HardwareVolume.state(deviceID: target.id)
    defer {
        HardwareVolume.setMuted(original.isMuted, deviceID: target.id)
        if let scalar = original.scalar {
            HardwareVolume.setScalar(scalar, deviceID: target.id)
        }
    }

    try expect(HardwareVolume.setScalar(0.4, deviceID: target.id), "无法写入设备音量")
    let written = try require(
        HardwareVolume.state(deviceID: target.id).scalar,
        "无法读取设备音量"
    )
    try expect(abs(written - 0.4) < 0.01, "设备音量写入未生效：\(written)")

    let state = HardwareVolume.state(deviceID: target.id)
    let decibels = try require(state.decibels, "缺少设备 dB 读数")
    try expect(state.hasDecibelRange, "缺少设备 dB 范围")
    try expect(
        decibels <= state.maximumDecibels + 0.01 && decibels >= state.minimumDecibels - 0.01,
        "dB 读数 \(decibels) 超出设备范围"
    )
    // 设备 dB 与标量必须互逆（同一套曲线）；若读数来自线性化的
    // ScalarToDecibels，反算会偏 10 dB 以上，界面上就和音频 MIDI 设置对不上。
    if let back = HardwareVolume.scalar(forDecibels: decibels, deviceID: target.id) {
        try expect(abs(back - 0.4) < 0.02, "dB → 标量反算不一致：\(back) vs 0.4")
    }
    let linear = state.minimumDecibels + 0.4 * (state.maximumDecibels - state.minimumDecibels)
    print(String(
        format: "INFO  设备 dB %.2f（VolumeDecibels）· 线性换算 %.2f（ScalarToDecibels，不采用）",
        decibels,
        linear
    ))

    try expect(HardwareVolume.setScalar(0.25, deviceID: target.id), "无法设置 0.25")
    let quieter = try require(
        HardwareVolume.state(deviceID: target.id).decibels,
        "缺少 0.25 的 dB 读数"
    )
    try expect(quieter < decibels - 1, "音量调低后 dB 未下降：\(quieter) vs \(decibels)")

    try expect(HardwareVolume.setScalar(1, deviceID: target.id), "无法设置满刻度")
    let unity = try require(
        HardwareVolume.state(deviceID: target.id).decibels,
        "缺少满刻度 dB 读数"
    )
    try expect(abs(unity) < 0.05, "满刻度应为 0 dB，实测 \(unity)")

    if let scalar = HardwareVolume.scalar(forDecibels: -12, deviceID: target.id) {
        let back = try require(
            HardwareVolume.decibels(forScalar: scalar, deviceID: target.id),
            "缺少反算 dB"
        )
        try expect(abs(back + 12) < 0.2, "dB → 标量往返不一致：\(back)")
    }

    // Hog Mode is exclusive, but the owner still drives the same volume the
    // system shows; if that ever stops being true the slider would be inert
    // during playback.
    let hog = OutputDeviceManager.configure(
        hogEnabled: true,
        requestedSampleRate: AudioPipeline.targetSampleRate,
        allowSampleRateChange: false
    )
    if hog.info.isHogOwnedByThisProcess {
        try expect(
            HardwareVolume.setScalar(0.33, deviceID: target.id),
            "Hog 模式下无法写入设备音量"
        )
        let underHog = try require(
            HardwareVolume.state(deviceID: target.id).scalar,
            "Hog 模式下无法读取设备音量"
        )
        try expect(abs(underHog - 0.33) < 0.02, "Hog 模式下音量写入未生效：\(underHog)")
        _ = OutputDeviceManager.configure(
            hogEnabled: false,
            requestedSampleRate: AudioPipeline.targetSampleRate
        )
    } else {
        print("INFO  Hog Mode 被占用（owner \(hog.info.hogOwnerPID)），跳过独占下的音量写入校验")
    }

    print(String(
        format: "PASS  设备音量与 dB 读数 · %@ · 0.40 → %.1f dB · 范围 %.1f…%.1f dB",
        target.name,
        decibels,
        state.minimumDecibels,
        state.maximumDecibels
    ))
}

func checkHogAcquireAndRelease() throws {    let acquired = OutputDeviceManager.configure(
        hogEnabled: true,
        requestedSampleRate: AudioPipeline.targetSampleRate,
        allowSampleRateChange: false
    )
    defer {
        _ = OutputDeviceManager.configure(
            hogEnabled: false,
            requestedSampleRate: AudioPipeline.targetSampleRate
        )
    }
    try expect(acquired.info.isHogOwnedByThisProcess, acquired.message ?? "无法取得 Hog Mode（device \(acquired.info.deviceID)，owner \(acquired.info.hogOwnerPID)，pid \(getpid())）")
    let released = OutputDeviceManager.configure(
        hogEnabled: false,
        requestedSampleRate: AudioPipeline.targetSampleRate
    )
    try expect(!released.info.isHogOwnedByThisProcess, released.message ?? "无法释放 Hog Mode")
}

@MainActor
func runOutputVerification() -> Int32 {
    let player = AudioPlayer()
    player.hogModeEnabled = true
    player.upsamplingEnabled = true
    player.refreshAvailableOutputDevices()
    let devices = player.availableOutputDevices
    let realDevices = devices.filter { !$0.looksLikeCoreAudioAggregate }
    guard let target = realDevices.first(where: { $0.looksLikeHeadphones })
        ?? realDevices.first(where: { $0.looksLikeBuiltInSpeakers })
        ?? realDevices.first(where: { $0.isDefault })
        ?? realDevices.first
        ?? devices.first else {
        print("FAIL  没有可用的输出设备")
        return 1
    }
    player.selectOutputDevice(uid: target.uid)
    player.verifyOutputPath()
    defer { player.stop() }

    guard let report = player.outputVerification else {
        print("FAIL  没有生成输出验证报告：\(player.errorMessage ?? "未知错误")")
        return 1
    }
    print("OUTPUT VERIFY")
    print("  device: \(report.deviceName)")
    for item in report.items {
        print("  \(item.passed ? "PASS" : "FAIL")  \(item.label): \(item.detail)")
    }
    print("  result: \(report.passed ? "PASS" : "FAIL")")
    return report.passed ? 0 : 1
}

// Diagnostic entry points for the embedded Apple Music runtime. Kept separate
// from the DSP checks so they can run on their own and print the state machine.
if CommandLine.arguments.contains("--amstatus")
    || CommandLine.arguments.contains("--amprepare")
    || CommandLine.arguments.contains("--amstop") {
    MainActor.assumeIsolated {
        let runtime = AppleMusicRuntime()
        let prepare = CommandLine.arguments.contains("--amprepare")
        let stop = CommandLine.arguments.contains("--amstop")
        Task { @MainActor in
            if stop {
                await runtime.stopEnvironment()
            } else if prepare {
                await runtime.prepare()
            } else {
                await runtime.refresh()
            }
            print("AMRUNTIME stage=\(runtime.stage) ready=\(runtime.isReady)")
            print("  service=\(runtime.serviceRunning) exists=\(runtime.containerExists) running=\(runtime.containerRunning) listening=\(runtime.wrapperListening)")
            print("  credentials=\(runtime.credentialsPresent) account=\(runtime.accountLabel)")
            print("  ports=\(runtime.toolConfig.manifestPort)/\(runtime.toolConfig.decryptPort) folders=\(runtime.toolConfig.saveFolders.joined(separator: ","))")
            for step in runtime.steps {
                print("  [\(step.state)] \(step.title) · \(step.detail)")
            }
            if let error = runtime.lastError { print("  error: \(error)") }
            for line in runtime.log.suffix(40) { print("  | \(line)") }
            exit(runtime.isReady || !prepare ? 0 : 2)
        }
        RunLoop.main.run()
    }
}

if CommandLine.arguments.contains("--cache-profile") {
    do { try profileCache(seconds:Int(CommandLine.arguments.last ?? "") ?? 0); exit(0) }
    catch { print("FAIL",error); exit(1) }
}
if let index = CommandLine.arguments.firstIndex(of:"--canonicalize-presets") {
    do { try canonicalizePresets(arguments:Array(CommandLine.arguments.dropFirst(index+1))); exit(0) }
    catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--combination-gate") {
    do { try checkCombinationGate(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--spatial-basis") {
    MainActor.assumeIsolated {
        Task { @MainActor in
            do { try await checkSpatialBasisProbe(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        RunLoop.main.run()
    }
}
if CommandLine.arguments.contains("--spatial-lab-core") {
    do { try checkSpatialLabCore(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--spatial-corpus-core") {
    Task { @MainActor in
        do {
            let lines = try await SpatialCorpusSelfTest.run()
            for l in lines { print(l) }
            exit(0)
        } catch { print("FAIL", error); exit(1) }
    }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--spatial-lab-binaural") {
    MainActor.assumeIsolated {
        Task { @MainActor in
            do { try await checkSpatialLabBinaural(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        RunLoop.main.run()
    }
}
if CommandLine.arguments.contains("--nextgen-models") {
    MainActor.assumeIsolated {
        Task { @MainActor in
            do { try await checkNextgenModels(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        RunLoop.main.run()
    }
}
if CommandLine.arguments.contains("--review-154") {
    do { try checkReview154(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--review-153") {
    do { try checkReview153(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pipeline-trace") {
    do { try checkPipelineTrace(); exit(0) } catch { print("FAIL", error); exit(1) }
}

if CommandLine.arguments.contains("--integration-15") {
    do { try checkIntegration15(); exit(0) } catch { print("FAIL",error); exit(1) }
}

if CommandLine.arguments.contains("--spatial-wav-export") {
    Task { @MainActor in
        do { try await checkSpatialWAVExport(); exit(0) }
        catch { print("FAIL", error); exit(1) }
    }
    dispatchMain()
}

if CommandLine.arguments.contains("--pa-metric-selftest") {
    do { try checkPAMetricSelfTest(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-production-bench") {
    do { try runPAProductionComparison(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-improved-dev") {
    do { try runPAImprovedDev(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-improved-bench") {
    do { try runPAImprovedHeldout(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-e5merge-dev") {
    do { try runPAE5MergeDev(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-e5merge-bench") {
    do { try runPAE5MergeHeldout(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--pa-model-bench") {
    do {
        try benchmarkPrimaryAmbientModel()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if CommandLine.arguments.contains("--render-14") {
    do { try checkSpatial14Render(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--benchmark-14") {
    do { try benchmarkSpatial14(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--pa-ablation") {
    do { try checkSpatialQuickControls(); try checkRoomPreferenceMigration(); try checkPrimaryAmbientAblation(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--spatial-14") {
    do { try checkSpatial14(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--yaw-calibration") {
    do { try checkHeadYawCalibration(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--diffusion") {
    do { try checkDiffusion(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--directional-room") {
    do { try checkDirectionalRoom(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--lcr") {
    do { try checkIndependentCenter(); exit(0) } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--stream-tests") {
    do { try checkWindowedPreparation(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--adaptive-dsp") {
    do { try checkAdaptiveSettings()
        try checkProgressive(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--fingerprint") {
    try checkAdaptiveFingerprint()
    exit(0)
}
if CommandLine.arguments.contains("--profile-first") {
    Task {
        do { try await profileFirstBlock(); exit(0) } catch { print("FAIL", error); exit(1) }
    }
    dispatchMain()
}
if CommandLine.arguments.contains("--profile-playback") {
    Task {
        do { try await profilePlayback(); exit(0) } catch { print("FAIL", error); exit(1) }
    }
    dispatchMain()
}
if CommandLine.arguments.contains("--release-101") {
    do { try checkRelease101(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--library-clock") {
    Task { @MainActor in
        do {
            try await checkLibrarySources()
            try checkClockConversion()
            try checkSpatialOrder()
            exit(0)
        } catch { print("FAIL", error); exit(1) }
    }
    dispatchMain()
}
if CommandLine.arguments.contains("--output-audit") {
    let devices = OutputDeviceManager.availableOutputDevices()
    if devices.isEmpty { print("No Core Audio output visible"); exit(2) }
    for device in devices {
        print(device.name,OutputDeviceManager.nominalRateSummary(device.id),
              OutputDeviceManager.clockAudit(device.id,expected:device.sampleRate).detail)
    }
    exit(0)
}
if CommandLine.arguments.contains("--sample-rate-matrix") {
    do { try checkSampleRateMatrix(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--sweep-src") {
    do { try sweepSRC(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--compare-all-src") {
    do { try compareAllSRC(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--compare-src") {
    do { try compareSRC(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if CommandLine.arguments.contains("--apple-src") {
    do { try checkMastering(); exit(0) } catch { print("FAIL", error); exit(1) }
}
if let index = CommandLine.arguments.firstIndex(of: "--check-instrument-routing") {
    guard index + 1 < CommandLine.arguments.count else { exit(64) }
    Task {
        do {
            try await checkInstrumentRouting(url: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            exit(0)
        } catch { print(error); exit(1) }
    }
    dispatchMain()
}
if CommandLine.arguments.contains("--apple-music-analysis") {
    Task {
        do {
            let url = try makeTestFile(rate:44100, seconds:16)
            defer { try? FileManager.default.removeItem(at:url) }
            let result = await AppleWorker.guidance(url)
            print(result.status, "activity", result.vocal.count, result.drum.count, result.bass.count)
            if AppleCapabilities.music {
                try expect(!result.vocal.isEmpty || !result.drum.isEmpty || !result.bass.isEmpty,
                           "AppleCapabilities.music 为真但返回空活动曲线（\(result.status)）")
            }
            var settings = SpatialSettings.adaptiveReference
            settings.next.understand = true
            let prepared = try AudioPipeline.prepare(url:url, targetSampleRate:44100,peakProtection:false,
                ceilingDb:-1,spatial:SpatialPrepConfig(settings:settings),music:result)
            try expect(prepared.spatial?.routed.count == 2 && prepared.buffer.frameLength == 705600, "音乐分析后准备失败")
            print("PASS  Analysis isolation and subsequent DSP preparation")
            exit(0)
        } catch { print(error); exit(1) }
    }
    dispatchMain()
}
if let idx = CommandLine.arguments.firstIndex(of:"--refinement") {
    do {
        try expect(idx+1 < CommandLine.arguments.count, "supply F preset path")
        try checkRefinement(CommandLine.arguments[idx+1])
        exit(0)
    } catch { print("FAIL",error); exit(1) }
}
if let idx = CommandLine.arguments.firstIndex(of:"--separation") {
    do {
        try expect(idx+1 < CommandLine.arguments.count, "supply F preset path")
        try checkSeparation(CommandLine.arguments[idx+1])
        exit(0)
    } catch { print("FAIL",error); exit(1) }
}
if CommandLine.arguments.contains("--spatial-dsp") {
    do {
        try checkRoomMetrics15()
        try checkPrimaryAmbientConfidence()
        try checkSOFAHRIRReference()
        try checkOfflineHRIRRenderer()
        try checkMappedPCMReference()
        try checkSineAnalysis()
        try checkPeakProtection()
        try checkSpatialAudio(includeHRTF: false)
        try checkSpatialUpgrade()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if CommandLine.arguments.contains("--spatial-live") {
    do {
        try runSpatialLiveProbe()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}


if CommandLine.arguments.contains("--output") {
    let code = MainActor.assumeIsolated { runOutputVerification() }
    exit(code)
}

// Diagnostic mode: reports real resident memory for library loading and for
// preparing the longest track in the user's library.
func residentMegabytes() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(
        MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / 1024 / 1024
}

final class PeakSampler {
    private let lock = NSLock()
    private var peak: Double = 0
    private var running = true

    func start() {
        let thread = Thread { [weak self] in
            guard let self else { return }
            while true {
                self.lock.lock()
                let alive = self.running
                self.lock.unlock()
                if !alive { break }
                let value = residentMegabytes()
                self.lock.lock()
                self.peak = max(self.peak, value)
                self.lock.unlock()
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        thread.stackSize = 512 * 1024
        thread.start()
    }

    func stop() -> Double {
        lock.lock()
        running = false
        let value = peak
        lock.unlock()
        return value
    }
}

func runMemoryReport() {
    print(String(format: "MEM  启动基线 %.0f MB", residentMegabytes()))
    let baseline = residentMegabytes()

    var library: LibraryStore? = MainActor.assumeIsolated { LibraryStore() }
    let tracks: [Track] = MainActor.assumeIsolated { library?.tracks ?? [] }
    print(String(format: "MEM  曲库载入 %d 首 · %.0f MB（增量 %.0f MB）",
                 tracks.count, residentMegabytes(), residentMegabytes() - baseline))
    library = nil

    let jsonURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Jacket/Library.json")
    let attributes = try? FileManager.default.attributesOfItem(atPath: jsonURL.path)
    let jsonSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
    print(String(format: "MEM  Library.json %.1f MB · 封面文件 %.1f MB",
                 Double(jsonSize) / 1024 / 1024,
                 Double(ArtworkStore.diskUsageBytes()) / 1024 / 1024))

    guard let candidate = tracks.max(by: { $0.duration < $1.duration }) else {
        print("MEM  曲库为空，跳过播放准备测量")
        return
    }
    print(String(format: "MEM  最长曲目 %.1f 分钟 · %.0f Hz · %@",
                 candidate.duration / 60, candidate.sampleRate, candidate.title))

    let sampler = PeakSampler()
    sampler.start()
    let before = residentMegabytes()
    let result = try? AudioPipeline.prepare(
        url: candidate.url,
        targetSampleRate: AudioPipeline.targetSampleRate(forSourceRate: candidate.sampleRate),
        filter: .polySincExt2,
        designSpec: nil,
        peakProtection: false,
        ceilingDb: -1
    )
    let peak = sampler.stop()
    if let result {
        let bufferMB = Double(result.buffer.frameLength)
            * Double(result.buffer.format.channelCount)
            * 4 / 1024 / 1024
        print(String(format: "MEM  prepare 峰值 %.0f MB（准备前 %.0f MB，输出缓冲 %.0f MB，准备耗时 %.2f s）",
                     peak, before, bufferMB, result.preparationMs / 1000))
        print(String(format: "MEM  分析 · 样本峰值 %.2f dB · LUFS %.2f · 时长 %.1f s",
                     result.analysis.samplePeakDb, result.analysis.loudnessLufs, result.duration))
    } else {
        print("MEM  prepare 失败")
    }
}

if CommandLine.arguments.contains("--persist") {
    MainActor.assumeIsolated {
        let store = LibraryStore()
        if let first = store.tracks.first {
            store.toggleFavorite(first)
        }
        print("PERSIST tracks=\(store.tracks.count) error=\(store.errorMessage ?? "none")")
    }
    exit(0)
}

if CommandLine.arguments.contains("--scan") {
    runScanReport()
    exit(0)
}

if CommandLine.arguments.contains("--memory") {
    runMemoryReport()
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--catalog"),
   CommandLine.arguments.count > flag + 1 {
    runCatalogProbe(query: CommandLine.arguments[flag + 1])
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--match"),
   CommandLine.arguments.count > flag + 1 {
    runMatchProbe(argument: CommandLine.arguments[flag + 1])
    exit(0)
}

if CommandLine.arguments.contains("--matchtest") {
    runMatchTest()
    exit(0)
}

if CommandLine.arguments.contains("--live-input") {
    do { try checkListeningPresetsAndRooms(); print(try LiveInputDiagnostics.run()); exit(0) }
    catch { print("FAIL: \(error.localizedDescription)"); exit(1) }
}
if CommandLine.arguments.contains("--webdsp") {
    let report = WebAudioBridge.runOfflineDSPCheck()
    print(report, terminator: "")
    exit(report.contains("PASS=YES") ? 0 : 1)
}

if let flag = CommandLine.arguments.firstIndex(of: "--webfreq") {
    let name = CommandLine.arguments.count > flag + 1 ? CommandLine.arguments[flag + 1] : "poly-sinc-ext2"
    let filter = UpsamplingFilter(rawValue: name) ?? .polySincExt2
    print(WebAudioVerification.runFrequencyResponseProbe(filter: filter), terminator: "")
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--play"),
   CommandLine.arguments.count > flag + 1 {
    MainActor.assumeIsolated {
        runPlaybackProbe(paths: Array(CommandLine.arguments[(flag + 1)...]))
    }
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--track"),
   CommandLine.arguments.count > flag + 1 {
    runTrackProbe(path: CommandLine.arguments[flag + 1])
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--direct"),
   CommandLine.arguments.count > flag + 1 {
    let startedAt = Date()
    do {
        let prepared = try AudioPipeline.prepareDirect(url: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
        var peak: Float = 0
        var sum: Double = 0
        var count = 0
        if let data = prepared.buffer.floatChannelData {
            for channel in 0..<Int(prepared.buffer.format.channelCount) {
                for frame in 0..<Int(prepared.buffer.frameLength) {
                    let value = data[channel][frame]
                    peak = max(peak, abs(value))
                    sum += Double(value) * Double(value)
                    count += 1
                }
            }
        }
        let rms = count > 0 ? (sum / Double(count)).squareRoot() : 0
        print(String(
            format: "DIRECT ok frames=%d rate=%.0f peak=%.5f rms=%.5f lufs=%.2f truepeak=%.2f analysisOK=%@ prepare=%.2fs PASS=%@",
            prepared.buffer.frameLength,
            prepared.buffer.format.sampleRate,
            peak, rms,
            prepared.analysis.loudnessLufs,
            prepared.analysis.truePeakDb,
            prepared.analysis.loudnessLufs.isFinite ? "YES" : "NO",
            Date().timeIntervalSince(startedAt),
            peak > 0 && peak <= 1.01 && prepared.analysis.loudnessLufs.isFinite ? "YES" : "NO"
        ))
    } catch {
        print("DIRECT failed \(error)")
    }
    exit(0)
}

if CommandLine.arguments.contains("--lrcself") {
    let text = """
    [ar:Example]
    [00:00.00]Intro
    [00:12.50]First line
    [00:33.20][00:45.00]Repeated line
    """
    let lines = LyricsStore.parse(text)
    let ok = lines.count == 4
        && abs(lines[0].time - 0) < 0.01
        && abs(lines[1].time - 12.5) < 0.01
        && lines[2].text == "Repeated line"
        && lines[3].time == 45
        && LyricsStore.parse("\u{FEFF}[00:02.00][00:04.00]Same\r\n[offset:+500]\r\n[00:06.00]Tail").map(\.time) == [2.5, 4.5, 6.5]
        && LyricsStore.parse("[offset:-900]\n[00:00.10]A\n[00:00.20]B").map(\.time) == [0, 0]
    print("LRC lines=\(lines.count) third=\(lines.last?.text ?? "-") PASS=\(ok ? "YES" : "NO")")
    exit(ok ? 0 : 1)
}

do {
    try checkSineAnalysis()
    print("PASS  正弦波峰值与波形分析")
    try checkPeakProtection()
    print("PASS  峰值保护与 Float64 预衰减")
    try checkPipelineConversion()
    print("PASS  Int16 → 88.2 kHz Float32 转换（44.1k 源 2 倍升频）")
    try checkPolyphaseFilters()
    try checkFilterDesign()
    print("PASS  参数化 Kaiser 设计与实际系数响应验证")
    try checkStreamingRenderer()
    print("PASS  分块流式渲染与整曲参考等价")
    try checkDecoderEOFHandling()
    print("PASS  解码 EOF 判定 · 容器补白截断不再中断播放")
    try checkPlaybackChainOrder()
    print("PASS  Float64 链路顺序 · 峰值监测 · 可选静态增益 · 单次 Float32 转换")
    try checkAdvancedDesign()
    try checkSRCAlignment()
    print("PASS  Equiripple 设计与混合/最小相位")
    try checkLoudness()
    try checkCompilationAlbumGrouping()
    print("PASS  合辑按专辑名归组，不按曲目艺术家拆分")
    let dspOnly = !CommandLine.arguments.contains("--hardware") && !CommandLine.arguments.contains("--hog")
    try checkSpatialAudio(includeHRTF: !dspOnly)
    try checkSpatialUpgrade()
    try checkAdaptiveSettings()
    try checkProgressive()
    try checkWindowedPreparation()
    if dspOnly {
        print("PASS  DSP-only checks (不访问 HRTF 组件、硬件音量或 Hog Mode)")
        exit(0)
    }
    let outputInfo = try checkOutputDetection()
    print("PASS  输出设备与物理格式检测 · \(outputInfo.name) · \(String(format: "%.1f kHz", outputInfo.sampleRate / 1000)) · \(outputInfo.physicalFormatName)")
    try checkHardwareVolume()
    var total = 15
    if CommandLine.arguments.contains("--hog") {
        try checkHogAcquireAndRelease()
        total += 1
        print("PASS  Hog Mode 获取与释放")
    }
    print("JacketCore: \(total)/\(total) checks passed")
} catch {
    FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
    exit(1)
}

/// Loads one file through the exact playback preparation path so format
/// problems can be reproduced outside the UI.
func runTrackProbe(path: String) {
    let url = URL(fileURLWithPath: path)
    let startedAt = Date()
    do {
        let prepared = try AudioPipeline.prepare(
            url: url,
            targetSampleRate: AudioPipeline.targetSampleRate(forSourceRate: 44_100),
            filter: .polySincExt2,
            designSpec: nil,
            peakProtection: false,
            ceilingDb: -1
        )
        print(String(
            format: "TRACK ok frames=%d dur=%.2fs lufs=%.2f peak=%.2f prepare=%.2fs truncated=%d",
            prepared.buffer.frameLength,
            prepared.duration,
            prepared.analysis.loudnessLufs,
            prepared.analysis.samplePeakDb,
            Date().timeIntervalSince(startedAt),
            prepared.truncatedFrames
        ))
        if prepared.truncatedFrames > 0,
           let data = prepared.buffer.floatChannelData {
            let total = Int(prepared.buffer.frameLength)
            let window = min(total, 512)
            var tailPeak: Float = 0
            for channel in 0..<Int(prepared.buffer.format.channelCount) {
                for index in (total - window)..<total {
                    tailPeak = max(tailPeak, abs(data[channel][index]))
                }
            }
            print(String(format: "TRACK tail fade peak (last 10 ms) = %.6f", tailPeak))
        }
    } catch {
        let ns = error as NSError
        print("TRACK failed domain=\(ns.domain) code=\(ns.code) message=\(ns.localizedDescription)")
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] {
            print("TRACK underlying=\(underlying)")
        }
    }
}

func runCatalogProbe(query: String) {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let tracks: [CatalogTrack]
            var usedStorefront = "cn"
            if let url = URL(string: query), MusicCatalog.isAppleMusicLink(url) {
                tracks = try await MusicCatalog.lookup(appleMusicURL: url)
                usedStorefront = MusicCatalog.storefront(in: url) ?? "cn"
            } else {
                let outcome = try await MusicCatalog.searchAcrossStorefronts(term: query, limit: 5)
                tracks = outcome.tracks
                usedStorefront = outcome.storefront
            }
            print("CATALOG count=\(tracks.count) storefront=\(usedStorefront)")
            for track in tracks {
                print("CATALOG \(track.artist) — \(track.title) · \(track.album) · \(track.durationText) · preview=\(track.previewURL != nil)")
            }
            if let first = tracks.first, let preview = first.previewURL {
                let file = try await MusicCatalog.download(
                    from: preview,
                    suggestedName: "probe - \(first.title)",
                    to: FileManager.default.temporaryDirectory
                )
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
                let size = (attributes?[.size] as? Int) ?? 0
                print("CATALOG download ok \(file.lastPathComponent) · \(size / 1024) KB")
                try? FileManager.default.removeItem(at: file)
            }
        } catch {
            print("CATALOG failed \(error.localizedDescription)")
        }
        fflush(stdout)
        semaphore.signal()
    }
    semaphore.wait()
}

@MainActor
func runPlaybackProbe(paths: [String]) {
    let player = AudioPlayer()
    player.upsamplingEnabled = true
    player.hogModeEnabled = true
    for path in paths {
        let url = URL(fileURLWithPath: path)
        guard let file = try? AVAudioFile(forReading: url) else {
            print("PLAY 无法读取文件：\(path)")
            continue
        }
        let sourceRate = file.processingFormat.sampleRate
        let track = Track(
            path: path,
            title: url.deletingPathExtension().lastPathComponent,
            format: url.pathExtension.uppercased(),
            duration: sourceRate > 0 ? Double(file.length) / sourceRate : 0,
            sampleRate: sourceRate
        )
        player.play(track, queue: [track])
        let deadline = Date().addingTimeInterval(30)
        while player.isLoading, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        // Let the engine render for a moment, then look at the graph again.
        let settle = Date().addingTimeInterval(1.5)
        while Date() < settle {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        print("PLAY \(url.lastPathComponent) · source \(Int(sourceRate)) Hz → target \(Int(player.playbackSampleRate)) Hz · playing=\(player.isPlaying)")
        print("FORMATS \(player.renderFormatSummary)")
    }
    player.verifyOutputPath()
    if let report = player.outputVerification {
        print("VERIFY \(report.passed ? "PASS" : "FAIL") · \(report.deviceName)")
        for item in report.items {
            print("  \(item.passed ? "PASS" : "FAIL")  \(item.label): \(item.detail)")
        }
    }
    player.stop()
}

func runScanReport() {
    let url = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Jacket/Library.json")
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawTracks = object["tracks"] as? [[String: Any]] else {
        print("SCAN 无法读取曲库")
        return
    }
    let urls = rawTracks.compactMap { $0["path"] as? String }.map { URL(fileURLWithPath: $0) }
    print("SCAN \(urls.count) 首 · 基线 \(String(format: "%.0f", residentMegabytes())) MB")
    let sampler = PeakSampler()
    sampler.start()
    let startedAt = Date()
    let scanned = LibraryScanner.scan(files: urls)
    let peak = sampler.stop()
    let withTrack = scanned.filter { $0.trackNumber != nil }.count
    let withArt = scanned.filter { $0.artworkID != nil }.count
    print(String(
        format: "SCAN 完成 %d 首 · 曲目号 %d · 封面 %d · %.1fs · 峰值 %.0f MB",
        scanned.count, withTrack, withArt,
        Date().timeIntervalSince(startedAt), peak
    ))
}

// MARK: - Web player → local library matching

/// `--match "title|artist|album|duration"` — feed the exact strings the web
/// player exposes and see what the library answers.
func runMatchProbe(argument: String) {
    let parts = argument.components(separatedBy: "|")
    let query = TrackQuery(
        title: parts.count > 0 ? parts[0] : "",
        artist: parts.count > 1 ? parts[1] : "",
        album: parts.count > 2 ? parts[2] : "",
        duration: parts.count > 3 ? (Double(parts[3]) ?? 0) : 0
    )
    let tracks: [Track] = MainActor.assumeIsolated { LibraryStore().tracks }
    let matcher = LibraryMatcher(tracks: tracks)
    print("MATCH 查询 \(query.title) · \(query.artist) · \(String(format: "%.1fs", query.duration))")
    let startedAt = Date()
    let matches = matcher.candidates(for: query, limit: 5)
    let elapsed = Date().timeIntervalSince(startedAt) * 1000
    for match in matches {
        print(String(
            format: "  %.3f  标题 %.2f  艺术家 %.2f  时长 %.2f  %@ — %@  (%.1fs)",
            match.score, match.titleScore, match.artistScore, match.durationScore,
            match.track.title, match.track.artist, match.track.duration
        ))
    }
    if matches.isEmpty { print("  （没有命中）") }
    print(String(format: "  扫描 %d 首 · %.1f ms", matcher.count, elapsed))
}

/// `--matchtest` — rewrites each sampled track the way Apple Music tends to
/// spell it and checks the library still recognises it. This measures
/// tolerance to spelling drift, not real-world hit rate: that needs a live
/// session report.
func runMatchTest() {
    let tracks: [Track] = MainActor.assumeIsolated { LibraryStore().tracks }
    guard !tracks.isEmpty else { print("MATCH 曲库为空"); return }
    let matcher = LibraryMatcher(tracks: tracks)
    let sample = stride(from: 0, to: tracks.count, by: 8).map { tracks[$0] }
    let labels = [
        "原样", "去掉括号补充", "「- Single」+大写", "「Remastered」-2s",
        "「Live」+无专辑", "全小写·无时长"
    ]
    var hits = [Int](repeating: 0, count: labels.count)
    var millis = [Double](repeating: 0, count: labels.count)

    for track in sample {
        for variant in 0..<labels.count {
            let query = perturbedQuery(track, variant: variant)
            let startedAt = Date()
            let best = matcher.bestMatch(for: query)
            millis[variant] += Date().timeIntervalSince(startedAt) * 1000
            if let best, isSameRecording(best.track, track) { hits[variant] += 1 }
        }
    }

    print("MATCH 抽样 \(sample.count) 首 × \(labels.count) 种写法")
    for index in labels.indices {
        let rate = Double(hits[index]) / Double(sample.count) * 100
        print(String(
            format: "  %-18@ %3d/%3d  %5.1f%%  %.1f ms",
            labels[index] as NSString, hits[index], sample.count, rate,
            millis[index] / Double(sample.count)
        ))
    }
}

func perturbedQuery(_ track: Track, variant: Int) -> TrackQuery {
    switch variant {
    case 1:
        return TrackQuery(
            title: LibraryMatcher.simplify(track.title),
            artist: track.artist, album: track.album, duration: track.duration
        )
    case 2:
        return TrackQuery(
            title: track.title + " - Single",
            artist: track.artist.uppercased(),
            album: track.album, duration: track.duration + 1.4
        )
    case 3:
        return TrackQuery(
            title: track.title + " (Remastered 2019)",
            artist: track.artist, album: track.album, duration: track.duration - 2.2
        )
    case 4:
        return TrackQuery(
            title: track.title + " (Live)",
            artist: track.artist.replacingOccurrences(of: "(feat.", with: "feat."),
            album: "", duration: track.duration
        )
    case 5:
        return TrackQuery(
            title: track.title.lowercased(),
            artist: track.artist.lowercased(),
            album: "", duration: 0
        )
    default:
        return TrackQuery(
            title: track.title, artist: track.artist,
            album: track.album, duration: track.duration
        )
    }
}

func isSameRecording(_ lhs: Track, _ rhs: Track) -> Bool {
    guard LibraryMatcher.simplify(lhs.title) == LibraryMatcher.simplify(rhs.title) else { return false }
    guard lhs.duration > 1, rhs.duration > 1 else { return true }
    return abs(lhs.duration - rhs.duration) <= 5
}
