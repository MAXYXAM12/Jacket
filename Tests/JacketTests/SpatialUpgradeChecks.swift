import AVFoundation
import Foundation
import JacketCore
import simd

func checkSpatialUpgrade() throws {
    try checkPrimaryAmbientLab()
    try checkPrimaryAmbientModel()
    // One topology for Monitor/Room, old serialized presets still decode.
    try expect(SpatialLayout.selectableModes.count == 5
        && Set(SpatialLayout.selectableModes).count == 5
        && SpatialLayout.selectableModes.allSatisfy { !$0.isLegacy }, "渲染模式清单重复")
    var monitorMigration = try JSONDecoder().decode(SpatialSettings.self,
        from: Data(#"{"enabled":true,"layout":"stereoMonitor","erEnabled":true,"sideAzimuthDeg":32,"trackingEnabled":true}"#.utf8))
    monitorMigration.normalize()
    try expect(monitorMigration.layout == .directStereo && !monitorMigration.erEnabled
        && monitorMigration.enabled && monitorMigration.trackingEnabled
        && monitorMigration.sideAzimuthDeg == 32, "Monitor 迁移须保留干声、几何与追踪")
    var legacy = try JSONDecoder().decode(SpatialSettings.self,
        from: Data(#"{"layout":"speakerNatural","erPreset":"plate","erEnabled":true}"#.utf8))
    legacy.normalize()
    try expect(legacy.layout == .speakerNatural && legacy.erPreset == .mediumRoom
        && legacy.effectiveRoomEnabled, "旧自然音箱/房间别名兼容失败")
    try expect(SpatialReverbPreset.selectableScales.count == 6
        && Set(SpatialReverbPreset.selectableScales.map { $0.roomScale }).count == 6
        && SpatialReverbPreset.allCases.allSatisfy { $0.canonical.roomScale == $0.roomScale },
        "房间预设尺度去重不正确")
    var clean = SpatialSettings()
    try expect(!clean.trackingEnabled, "新设置不应默认启用摄像头")
    clean.enabled = true; clean.layout = .directStereo; clean.erEnabled = false
    var irrelevant = clean
    irrelevant.sideAzimuthDeg = 30
    irrelevant.naturalCrossfeedDb = -20
    irrelevant.centerGain = 2
    irrelevant.lateRt60Seconds = 3
    irrelevant.trackingEnabled = true
    try expect(!irrelevant.requiresPreparation(comparedTo: clean), "无效或实时参数不应重载整曲")
    irrelevant.erEnabled = true
    try expect(irrelevant.requiresPreparation(comparedTo: clean), "开启房间须重新准备")
    var crossfeed = clean; crossfeed.layout = .crossfeed
    var change = crossfeed; change.naturalDelayMs = 0.5
    try expect(change.requiresPreparation(comparedTo: crossfeed), "有效 Crossfeed 参数须重新准备")
    change = crossfeed; change.erEnabled = true; change.sideHighGainDb = -4
    try expect(!change.requiresPreparation(comparedTo: crossfeed), "Crossfeed 不受 HRTF/房间/M-S 参数影响")
    clean.enabled = false; irrelevant.enabled = false
    try expect(!irrelevant.requiresPreparation(comparedTo: clean), "关闭时不应重载空间音频")
    var design = FilterDesignSpec.standard
    try expect(design.effectiveUpsamplingFactor(4) == 4, "Kaiser 线性相位应支持 4x")
    for method in [DesignMethod.halfband, .equiripple] {
        design.designMethod = method
        try expect(design.effectiveUpsamplingFactor(4) == 2, "双相结构不应静默使用 4x")
        let adapted = design.compatibleWithConversion(inputRate: 96_000, outputRate: 48_000)
        try expect(adapted.designMethod == .kaiser && adapted.phaseResponse == .linear, "非 2x 转换后备算法错误")
    }
    design = .standard; design.phaseResponse = .minimum
    try expect(design.effectiveUpsamplingFactor(4) == 2, "非线性相位仅支持 2x")
    design.interpolation = .linear; design.designMethod = .halfband
    let short = try require(FilterDesign.verifiedKernel(inputRate: 44_100, outputRate: 176_400, spec: design).kernel,
                            "短插值不应被残留的 Halfband 设置锁死")
    try expect(short.info.phaseCount == 4 && short.info.tapsPerPhase < 10, "4x 短插值内核错误")
    // Cross-check the measured 4x response against the exact renderer
    // indexing, rather than assuming the two-phase interleave also fits 4x.
    let four = FilterDesign.verifiedKernel(inputRate: 44_100, outputRate: 176_400, spec: .standard)
    let fourKernel = try require(four.kernel, "4x Kaiser 内核缺失")
    let fourMeasurement = try require(four.measurement, "4x Kaiser 响应缺失")
    try expect(fourKernel.info.tapsPerPhase == fourMeasurement.tapsPerPhase, "验证结果与返回系数不一致")
    let taps = fourKernel.info.tapsPerPhase
    var renderedImpulse = [Double](repeating: 0, count: taps * 4)
    for n in renderedImpulse.indices {
        let phaseOffset = (n % 4) * taps
        let tapIndex = taps - 1 - n / 4
        renderedImpulse[n] = fourKernel.coefficients[phaseOffset + tapIndex]
    }
    for k in stride(from: 0, to: fourMeasurement.frequenciesHz.count, by: 37) {
        let omega = 2 * Double.pi * fourMeasurement.frequenciesHz[k] / 176_400
        var re = 0.0; var im = 0.0
        for n in renderedImpulse.indices {
            re += renderedImpulse[n] * cos(omega * Double(n))
            im += renderedImpulse[n] * sin(omega * Double(n))
        }
        let expected = pow(10, fourMeasurement.magnitudeDb[k] / 20)
        try expect(abs(hypot(re, im) / 4 - expected) < 1e-9, "4x 响应与真实渲染系数不符")
    }
    print("PASS  Settings: five modes, Monitor migration, room scale aliases, relevant preparation, factor compatibility")

    let signal = (0..<4096).map { i -> Double in
        let fade = min(1.0, Double(min(i, 4095-i)) / 128)
        return fade * sin(.pi * Double(i) / 2 + .pi / 4)
    }
    var whole = TruePeakMeter(); whole.append(signal)
    var split = TruePeakMeter()
    for start in stride(from: 0, to: signal.count, by: 37) {
        split.append(Array(signal[start..<min(signal.count, start+37)]))
    }
    try expect(whole.finishedPeak() > 0.98 && whole.finishedPeak() < 1.03, "FIR 真峰值未检测到采样间峰值")
    try expect(abs(whole.finishedPeak() - split.finishedPeak()) < 1e-12, "真峰值跨块不一致")

    let rate = 48_000.0
    let coefficient = 1 - exp(-2 * Double.pi * 2000 / rate)
    var integer = CrossfeedProcessor(sampleRate: rate, cutoffHz: 2000, delayMs: 2 / rate * 1000, gainDb: 0)
    let integerOut = (0..<5).map { integer.process(left: $0 == 0 ? 1 : 0, right: 0).right }
    try expect(abs(integerOut[0]) < 1e-12 && abs(integerOut[1]) < 1e-12 && abs(integerOut[2]-coefficient) < 1e-12, "整数延迟错误")
    var fractional = CrossfeedProcessor(sampleRate: rate, cutoffHz: 2000, delayMs: 2.25 / rate * 1000, gainDb: 0)
    let fractionOut = (0..<5).map { fractional.process(left: $0 == 0 ? 1 : 0, right: 0).right }
    try expect(abs(fractionOut[2] - coefficient*0.75) < 1e-12
        && abs(fractionOut[3] - (coefficient*0.25 + coefficient*(1-coefficient)*0.75)) < 1e-12, "分数延迟错误")
    var zero = CrossfeedProcessor(sampleRate: rate, cutoffHz: 2000, delayMs: 0, gainDb: 0)
    try expect(abs(zero.process(left: 1, right: 0).right - coefficient) < 1e-12, "零延迟首样本丢失")

    let n = 8192
    let format = AudioPipeline.makeOutputFormat(targetSampleRate: rate)
    let input = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), "PCM 分配失败")
    input.frameLength = AVAudioFrameCount(n)
    let data = input.floatChannelData!
    let l = (0..<n).map { Float(0.4 * sin(2 * .pi * 1000 * Double($0) / rate)) }
    let r = (0..<n).map { Float(0.3 * sin(2 * .pi * 2400 * Double($0) / rate)) }
    for i in 0..<n { data[0][i] = l[i]; data[1][i] = r[i] }

    var settings = SpatialSettings(); settings.layout = .msThree
    settings.centerGain = 1; settings.sideGain = 1; settings.bassMonoEnabled = false
    settings.sideLowGainDb = 0; settings.sideMidGainDb = 0; settings.sideUpperMidGainDb = 0; settings.sideHighGainDb = 0
    settings.erEnabled = false
    let config = SpatialPrepConfig(settings: settings)
    var stream = StreamingSpatialProcessor(sampleRate: rate, config: config)
    let entire = try require(stream.process(left: l, right: r), "流式 M/S 失败")
    var maxError: Float = 0
    for i in 0..<n {
        maxError = max(maxError, abs(entire[0][i]+entire[1][i]-l[i]), abs(entire[0][i]+entire[2][i]-r[i]))
    }
    try expect(maxError < 1e-6, "流式 M/S 中性重建误差")
    settings.erEnabled = true
    let roomConfig = SpatialPrepConfig(settings: settings)
    var fullRoom = StreamingSpatialProcessor(sampleRate: rate, config: roomConfig)
    var blockRoom = StreamingSpatialProcessor(sampleRate: rate, config: roomConfig)
    let full = try require(fullRoom.process(left: l, right: r), "流式房间失败")
    var reconstructed = [[Float](), [Float](), [Float]()]
    for start in stride(from: 0, to: n, by: 113) {
        let end = min(n, start+113)
        let block = try require(blockRoom.process(left: Array(l[start..<end]), right: Array(r[start..<end])), "分块房间失败")
        for channel in block.indices { reconstructed[channel].append(contentsOf: block[channel]) }
    }
    try expect(full == reconstructed, "流式房间处理中断点不一致")

    settings.layout = .stereoMonitor
    let monitor = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "Monitor 失败")
    try expect(monitor.buffers[0].floatChannelData![0][1000] == l[1000], "Monitor 不应加入房间")
    settings.layout = .directStereo; settings.erEnabled = false
    let unified = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "虚拟双音箱干声失败")
    for channel in 0..<2 {
        let a = monitor.buffers[channel].floatChannelData![0]
        let b = unified.buffers[channel].floatChannelData![0]
        try expect((0..<n).allSatisfy { a[$0] == b[$0] }, "Monitor 与统一模式关闭房间应完全相等")
    }
    settings.layout = .crossfeed
    let cross = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "Crossfeed 失败")
    try expect(cross.stereoBuffer != nil && cross.buffers.isEmpty, "独立 Crossfeed 不应创建 HRTF 点源")

    settings.layout = .adaptive; settings.adaptiveAmbientBlend = 0
    let dryAdaptive = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "Adaptive 零分解失败")
    for ch in 0..<2 {
        let p = dryAdaptive.buffers[ch].floatChannelData![0]
        let a = dryAdaptive.stereoBuffer!.floatChannelData![ch]
        try expect((0..<n).allSatisfy { p[$0] == data[ch][$0] && a[$0] == 0 }, "Adaptive 0 必须保留双点源并跳过分解")
    }
    settings.adaptiveAmbientBlend = 1
    for i in 0..<n { data[1][i] = 0 }
    let hardPan = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "Primary/Ambient 失败")
    let pL = hardPan.buffers[0].floatChannelData![0], pR = hardPan.buffers[1].floatChannelData![0]
    let ambient = hardPan.stereoBuffer!.floatChannelData!
    var primaryError: Float = 0
    for i in 0..<n {
        primaryError = max(primaryError, abs(pL[i]-l[i]), abs(pR[i]), abs(ambient[0][i]), abs(ambient[1][i]))
    }
    try expect(primaryError < 2e-5, "硬左声源应保留为 Primary，误差 \(primaryError)")
    for i in 0..<n { data[1][i] = -l[i] }
    let negative = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "反相分离失败")
    let np = negative.buffers[0].floatChannelData![0]
    try expect((0..<n).allSatisfy { abs(np[$0]-l[$0]) < 2e-5 }, "反相信号不应自动视为环境声")
    for i in 0..<n { data[1][i] = r[i] }
    let mixed = try require(SpatialPreprocessor.process(stereo: input, config: .init(settings: settings)), "混合信号分离失败")
    let bed = mixed.stereoBuffer!.floatChannelData!
    for channel in 0..<2 {
        let primary = mixed.buffers[channel].floatChannelData![0]
        try expect((0..<n).allSatisfy {
            abs(primary[$0] + bed[channel][$0] - data[channel][$0]) < 1e-6
                && primary[$0].isFinite && bed[channel][$0].isFinite
        }, "P+A 未能重建输入")
    }
    let gain = SpatialHeadroom.gain(channels: mixed, original: input, ceilingDb: -1)
    try expect(gain > 0 && gain <= 1, "空间余量增益无效")

    let reflections = ImageSourceRoom.firstOrder(dimensions: SIMD3(5, 3, 6), source: SIMD3(1, 1, 1),
        listener: SIMD3(2, 1, 3), reflection: Array(repeating: 0.7, count: 6))
    try expect(reflections.count == 6 && reflections.allSatisfy {
        $0.relativeDelaySeconds >= 0 && $0.gain <= 0.7 && abs(simd_length($0.direction)-1) < 1e-12
    }, "镜像声源反射不正确")
    var fdn = DiffuseFDN(sampleRate: rate, rt60: 0.4, dampingHz: 8000)
    var out = [Double](repeating: 0, count: 8), work = out
    var early = 0.0, late = 0.0
    for i in 0..<48_000 {
        fdn.process(input: i == 0 ? 1 : 0, output: &out, work: &work)
        let e = out.reduce(0) { $0 + $1*$1 }
        if i < 12_000 { early += e }
        if i > 36_000 { late += e }
    }
    try expect(early > 0 && late.isFinite && late < early * 0.01, "FDN 未产生稳定衰减尾部")

    let hrir = try require(DirectionalHRIR(direction: SIMD3(1,0,0), left: [1,0,0], right: [0,0,0.5]), "HRIR 无效")
    let second = try require(DirectionalHRIR(direction: SIMD3(-1,0,0), left: [0.5,0,0], right: [1,0,0]), "HRIR 无效")
    var conv = try require(BinauralConvolver(sampleRate: rate, dataset: [hrir, second], initialDirection: SIMD3(1,0,0)), "双耳卷积初始化失败")
    let impulse = (0..<4).map { conv.process($0 == 0 ? 1 : 0) }
    try expect(impulse[0].left == 1 && impulse[0].right == 0 && impulse[2].right == 0.5, "HRIR 卷积延迟或幅度错误")
    conv.select(direction: SIMD3(-1,0,0), fadeSamples: 4)
    let transition = (0..<6).map { _ in conv.process(1) }
    try expect(transition.allSatisfy { $0.left.isFinite && $0.right.isFinite }
        && abs(transition.last!.left - 0.5) < 1e-12 && abs(transition.last!.right-1) < 1e-12, "HRIR 切换失败")

    var ml = [Double](repeating: 0, count: 256), mr = ml
    ml[50] = 1; mr[62] = 0.5
    let metrics = try require(BinauralMetrics.measure(left: ml, right: mr, sampleRate: rate), "双耳指标失败")
    try expect(abs(metrics.ildDb - 6.0206) < 0.001 && abs((metrics.itdSeconds ?? 0)-12/rate) < 1e-12
        && abs(metrics.iacc-1) < 1e-12, "双耳指标检测结果错误")
    try expect(abs((BinauralMetrics.drrDb(direct: [1], reverberant: [0.1]) ?? 0) - 20) < 1e-10, "DRR 错误")
    print("PASS  Spatial upgrade: FIR true peak, exact fractional delay, streaming invariance, monitor/crossfeed, P/A reconstruction, headroom, image sources, FDN, HRIR FIR")
}
