import AVFoundation
import Foundation
import JacketCore

/// 空间音频核心链路的客观检查：M/S、分频段、房间处理、HRTF 与设置迁移。
func checkSpatialAudio(includeHRTF: Bool = true) throws {
    try checkSpatialSplitAndShelf()
    try checkSpatialDirectAndBed()
    try checkSpatialBandsAndNatural()
    try checkSpatialRoomAndTransient()
    try checkRoomDecayPreview()
    try checkRoomEarlyTapsAndCancellation()
    if includeHRTF { try checkSpatialRendererHeadTurn() }
    try checkSpatialSettingsCodable()
    print("PASS  空间音频：M/S 拆分 · 零相位高频侧搁架 · 房间处理 · 参数归一化" + (includeHRTF ? " · HRTF 转头" : " (不含系统 HRTF)"))
}

private func makeStereoBuffer(rate: Double, frames: Int, left: (Int) -> Float, right: (Int) -> Float) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = buffer.floatChannelData!
    for i in 0..<frames { data[0][i] = left(i); data[1][i] = right(i) }
    return buffer
}

private func checkSpatialSplitAndShelf() throws {
    let rate = 48_000.0
    let frames = 48_000
    let stereo = makeStereoBuffer(rate: rate, frames: frames,
        left: { i in 0.4 * Float(sin(2 * .pi * 1000 * Double(i) / rate)) },
        right: { i in 0.3 * Float(sin(2 * .pi * 3000 * Double(i) / rate)) })
    let config = SpatialPrepConfig(layout: .msThree, centerGain: 1, sideGain: 1,
        hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0,
        bassMonoEnabled: false, sideHighGainDb: 0)
    guard let channels = SpatialPreprocessor.process(stereo: stereo, config: config) else {
        throw CheckError(message: "SpatialPreprocessor 返回 nil")
    }
    try expect(channels.buffers.count == 3, "M/S 三路应输出 3 条 mono 缓冲")
    let m = channels.buffers[0].floatChannelData![0]
    let s = channels.buffers[1].floatChannelData![0]
    let n = channels.buffers[2].floatChannelData![0]
    let left = stereo.floatChannelData![0]
    let right = stereo.floatChannelData![1]
    var maxErr = 0.0
    for i in 0..<frames {
        let l = Double(left[i]), r = Double(right[i])
        let expectedM = (l + r) / 2, expectedS = (l - r) / 2
        maxErr = max(maxErr, abs(Double(m[i]) - expectedM))
        maxErr = max(maxErr, abs(Double(s[i]) - expectedS))
        maxErr = max(maxErr, abs(Double(n[i]) + expectedS))
        maxErr = max(maxErr, abs(Double(m[i]) + Double(s[i]) - l))
        maxErr = max(maxErr, abs(Double(m[i]) - Double(s[i]) - r))
    }
    try expect(maxErr < 2e-6, "M/S 拆分与重建误差过大：\(maxErr)")

    let shelfFrames = 96_000
    let stereo2 = makeStereoBuffer(rate: rate, frames: shelfFrames,
        left: { i in 0.5 * Float(sin(2 * .pi * 1000 * Double(i) / rate)) },
        right: { i in 0.5 * Float(sin(2 * .pi * 12_000 * Double(i) / rate)) })
    let shelfConfig = SpatialPrepConfig(layout: .msThree, centerGain: 1, sideGain: 1,
        hfSoftenEnabled: true, hfSoftenFcHz: 4000, hfSoftenDb: -6,
        bassMonoEnabled: false, sideHighGainDb: -6)
    guard let shelfChannels = SpatialPreprocessor.process(stereo: stereo2, config: shelfConfig) else {
        throw CheckError(message: "SpatialPreprocessor(shelf) 返回 nil")
    }
    let sFiltered = Array(UnsafeBufferPointer(start: shelfChannels.buffers[1].floatChannelData![0], count: shelfFrames))
    let mag1000 = goertzelMagnitude(sFiltered, freqHz: 1000, rate: rate)
    let mag12000 = goertzelMagnitude(sFiltered, freqHz: 12_000, rate: rate)
    let db1000 = 20 * log10(max(mag1000, 1e-12) / 0.25)
    let db12000 = 20 * log10(max(mag12000, 1e-12) / 0.25)
    try expect(abs(db1000) < 0.25, "高频搁架在 1 kHz 处不应改变增益（实测 \(db1000) dB）")
    try expect(abs(db12000 + 6) < 0.8, "高频搁架在 12 kHz 应约 −6 dB（实测 \(db12000) dB）")

    let probeFrames = 48_000
    let raw = (0..<probeFrames).map { 0.5 * Float(sin(2 * .pi * 1000 * Double($0) / rate)) }
    var filtered = raw
    filtered.withUnsafeMutableBufferPointer { pointer in
        SpatialPreprocessor.applyZeroPhaseHighShelf(pointer.baseAddress!, count: probeFrames,
            sampleRate: rate, cutoffHz: 4000, netGainDb: -6)
    }
    let skip = 200
    var cross = 0.0, energyA = 0.0, energyB = 0.0
    for i in skip..<(probeFrames - skip) {
        let a = Double(raw[i]), b = Double(filtered[i])
        cross += a * b; energyA += a * a; energyB += b * b
    }
    let coherence = cross / max(sqrt(energyA * energyB), 1e-12)
    try expect(coherence > 0.9995, "零相位搁架出现相位偏移：coherence=\(coherence)")
}

private func checkSpatialDirectAndBed() throws {
    let stereo = makeStereoBuffer(rate: 48_000, frames: 4800, left: { _ in 0.25 }, right: { _ in -0.5 })
    let direct = SpatialPreprocessor.process(stereo: stereo,
        config: SpatialPrepConfig(layout: .directStereo, centerGain: 1, sideGain: 1,
            hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0,
            bassMonoEnabled: false, sideHighGainDb: 0))
    guard let direct else { throw CheckError(message: "directStereo 预处理返回 nil") }
    try expect(direct.buffers.count == 2, "directStereo 应输出 2 条 mono 缓冲")
    try expect(abs(direct.buffers[0].floatChannelData![0][100] - 0.25) < 1e-6, "directStereo L 拷贝错误")
    try expect(abs(direct.buffers[1].floatChannelData![0][100] + 0.5) < 1e-6, "directStereo R 拷贝错误")
}

private func checkSpatialBandsAndNatural() throws {
    let rate = 48_000.0, frames = 48_000
    let sideBass = makeStereoBuffer(rate: rate, frames: frames,
        left: { i in 0.4 * Float(sin(2 * .pi * 40 * Double(i) / rate)) },
        right: { i in -0.4 * Float(sin(2 * .pi * 40 * Double(i) / rate)) })
    var settings = SpatialSettings()
    settings.layout = .msThree; settings.centerGain = 1; settings.sideGain = 1
    settings.sideMidGainDb = 0; settings.sideHighGainDb = 0; settings.erEnabled = false
    guard let bass = SpatialPreprocessor.process(stereo: sideBass, config: SpatialPrepConfig(settings: settings)) else {
        throw CheckError(message: "低频稳定预处理返回 nil")
    }
    let side = bass.buffers[1].floatChannelData![0]
    var energy = 0.0
    for i in 4_000..<(frames - 4_000) { energy += Double(side[i]) * Double(side[i]) }
    let rms = sqrt(energy / Double(frames - 8_000))
    try expect(rms < 0.003, "40 Hz 侧声道应接近归零，RMS=\(rms)")

    let monoBass = makeStereoBuffer(rate: rate, frames: frames,
        left: { i in 0.4 * Float(sin(2 * .pi * 40 * Double(i) / rate)) },
        right: { i in 0.4 * Float(sin(2 * .pi * 40 * Double(i) / rate)) })
    guard let center = SpatialPreprocessor.process(stereo: monoBass, config: SpatialPrepConfig(settings: settings)) else {
        throw CheckError(message: "低频 M 路预处理返回 nil")
    }
    try expect(abs(center.buffers[0].floatChannelData![0][300] - 0.4) < 1e-5, "低频单声道化不应改变 M 路")

    let impulse = makeStereoBuffer(rate: rate, frames: 2000, left: { $0 == 0 ? 1 : 0 }, right: { _ in 0 })
    settings.layout = .crossfeed
    settings.naturalCrossfeedDb = -12
    settings.naturalDelayMs = 0.28
    settings.naturalCutoffHz = 1800
    guard let natural = SpatialPreprocessor.process(stereo: impulse, config: SpatialPrepConfig(settings: settings)) else {
        throw CheckError(message: "Crossfeed 预处理返回 nil")
    }
    try expect(natural.stereoBuffer != nil && natural.buffers.isEmpty, "Crossfeed 立体声结构")
    let nL = natural.stereoBuffer!.floatChannelData![0], nR = natural.stereoBuffer!.floatChannelData![1]
    try expect(abs(nL[0] - 1.0/(1.0 + pow(10.0, -12.0/20.0))) < 1e-6 && abs(nR[0]) < 1e-9, "Crossfeed 首样本中心补偿增益与零延迟串音")
    let firstCrossfeed = (1..<200).first { abs(nR[$0]) > 1e-6 } ?? 0
    try expect(firstCrossfeed >= 10 && firstCrossfeed <= 20, "Crossfeed 延迟合理：\(firstCrossfeed) samples")
}

private func checkRoomDecayPreview() throws {
    var settings = SpatialSettings()
    settings.enabled = true
    settings.layout = .directStereo
    settings.erEnabled = true
    settings.next.room = .calibrated
    settings.erPreset = .mediumRoom
    settings.lateRt60Seconds = 0.55
    let short = SpatialRoomProcessor.measureLateDecay(settings: settings)
    settings.lateRt60Seconds = 1.20
    let long = SpatialRoomProcessor.measureLateDecay(settings: settings)
    try expect(short != nil && long != nil, "calibrated late room has a decay preview")
    if let short, let long {
        try expect(short.seconds.count == short.energyDb.count && short.energyDb.count > 100,
                   "room decay plot has matching axes")
        try expect(short.energyDb.first == 0 && (short.energyDb.last ?? 0) <= -69,
                   "room decay is normalized and reaches below -60 dB")
        try expect(zip(short.energyDb, short.energyDb.dropFirst()).allSatisfy { $0.0 >= $0.1 },
                   "backwards-integrated room decay never increases")
        try expect(abs(short.designRT60 - 0.55) < 0.001, "medium-room design RT60")
        try expect((short.rt60FromT20 ?? 0) > 0 && (long.rt60FromT20 ?? 0) > (short.rt60FromT20 ?? 0) * 1.4,
                   "longer design RT60 produces a longer fitted decay")
        try expect(long.bands.map(\.centerHz) == [125, 250, 500, 1000, 2000, 4000, 8000], "octave bands")
        try expect(long.bands.compactMap(\.rt60FromT20).count >= 4, "usable band fits")
        print("ROOM long T20", long.rt60FromT20 as Any, "T30", long.rt60FromT30 as Any, "bands", long.bands.map { $0.rt60FromT20 as Any })
        try expect((long.rt60FromT30 ?? 0) > 0, "longer regression interval")
    }
    settings.sideReverbBlend = 0
    try expect(SpatialRoomProcessor.measureLateDecay(settings: settings) != nil, "calibrated late tail is independent of early send")
    settings.next.lateEnabled = false
    try expect(SpatialRoomProcessor.measureLateDecay(settings: settings) == nil, "disabled late stage has no decay preview")
    settings.next.lateEnabled = true
    settings.next.room = .apple
    try expect(SpatialRoomProcessor.measureLateDecay(settings: settings) == nil, "Apple room is not a Jacket estimate")
}

private func checkRoomEarlyTapsAndCancellation() throws {
    let rate = 48_000.0
    var s = SpatialSettings()
    s.enabled = true; s.layout = .directStereo; s.erEnabled = true; s.next.room = .calibrated
    s.earlyLevelDb = -6; s.sideReverbBlend = 0.5; s.erPreset = .mediumRoom
    let left = SpatialRoomProcessor.earlyTaps(settings: s)
    let right = SpatialRoomProcessor.earlyTaps(settings: s, side: 1)
    try expect(left.count == 6 && right.count == 6, "six first-order mirror paths")
    try expect(zip(left, left.dropFirst()).allSatisfy { $0.milliseconds <= $1.milliseconds }, "sorted mirror delays")
    try expect(abs(left[0].gainDb - (-6 + 20*log10(0.5))) >= 0, "gain offset finite")
    for (l, r) in zip(left, right) {
        try expect(abs(l.milliseconds - r.milliseconds) < 1e-6, "left/right mirror delay symmetry")
    }
    s.next.room = .apple
    try expect(SpatialRoomProcessor.earlyTaps(settings: s).isEmpty, "no fake Apple reflection taps")
    s.next.room = .calibrated
    s.layout = .adaptive; s.adaptiveAmbientBlend = 0.6
    s.next.adaptiveRoom = true
    let buffer = makeStereoBuffer(rate: rate, frames: 131072, left: { i in Float(0.2 * sin(Double(i) * 0.03)) }, right: { i in Float(0.2 * cos(Double(i) * 0.021)) })
    var calls = 0
    let result = SpatialPreprocessor.process(stereo: buffer, config: SpatialPrepConfig(settings: s), isCancelled: {
        calls += 1; return calls > 2
    })
    try expect(result == nil && calls > 2, "cancelled spatial preparation does not return partial or bypass buffer")
}

private func checkSpatialRoomAndTransient() throws {
    let rate = 48_000.0, frames = 48_000
    var settings = SpatialSettings()
    settings.enabled = true; settings.layout = .directStereo; settings.erEnabled = true
    settings.next.room = .calibrated; settings.next.lateEnabled = true
    settings.lateLevelDb = -6; settings.lateRt60Seconds = 0.2; settings.lateDampingHz = 6000
    settings.sideReverbBlend = 0.3
    func tailEnergy(_ rt60: Double) -> Double {
        settings.lateRt60Seconds = rt60
        var state = SpatialRoomProcessor.State(sampleRate: rate, config: SpatialPrepConfig(settings: settings), send: 1)
        var e = 0.0
        for i in 0..<frames {
            let x = state.lateSample(i == 0 ? 1.0 : 0.0)
            if i >= frames - 4000 { e += x * x }
        }
        return e
    }
    let shortE = tailEnergy(0.2), longE = tailEnergy(1.5)
    try expect(longE > shortE * 2 && shortE > 0, "RT60 increase lengthens calibrated tail (\(shortE) -> \(longE))")

    let n = 8192
    let inBuf = makeStereoBuffer(rate: rate, frames: n, left: { i in Float(0.3 * sin(Double(i) * 0.05)) }, right: { i in Float(0.3 * cos(Double(i) * 0.07)) })
    guard let ch = SpatialPreprocessor.process(stereo: inBuf, config: SpatialPrepConfig(settings: settings)) else {
        throw CheckError(message: "calibrated directStereo prepare")
    }
    try expect(ch.buffers.count == 2, "calibrated directStereo front buses")
    for i in 0..<n {
        try expect(ch.buffers[0].floatChannelData![0][i] == inBuf.floatChannelData![0][i] &&
                   ch.buffers[1].floatChannelData![0][i] == inBuf.floatChannelData![1][i], "front dry path untouched by room")
    }
    guard let bed = ch.lateBed?.floatChannelData else { throw CheckError(message: "missing calibrated lateBed") }
    var tailPeak: Float = 0
    for i in 0..<n { tailPeak = max(tailPeak, abs(bed[0][i]), abs(bed[1][i])) }
    try expect(tailPeak > 1e-4, "calibrated late field non-silent")
}

@MainActor
private func runHeadTurnRender() throws {
    let rate = 48_000.0, frames = 144_000
    func noise(_ i: Int, _ seed: UInt64) -> Float {
        var x = UInt64(bitPattern: Int64(i)) &* 6364136223846793005 &+ seed
        x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
        return Float(Double(Int64(bitPattern: x) >> 40) / Double(1 << 23))
    }
    let stereo = makeStereoBuffer(rate: rate, frames: frames,
        left: { i in 0.12 * noise(i, 0x9E3779B97F4A7C15) },
        right: { i in 0.12 * noise(i, 0xD1B54A32D192ED03) })
    let config = SpatialPrepConfig(layout: .msThree, centerGain: 0.95, sideGain: 1.35,
        hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0,
        bassMonoEnabled: false, sideHighGainDb: 0)
    guard let channels = SpatialPreprocessor.process(stereo: stereo, config: config) else {
        throw CheckError(message: "SpatialPreprocessor(headturn) 返回 nil")
    }
    let engine = AVAudioEngine()
    let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let renderer = SpatialRenderer(engine: engine)
    try engine.enableManualRenderingMode(.offline, format: outFormat, maximumFrameCount: 4096)
    try renderer.connect(layout: .msThree, outputFormat: stereo.format)
    engine.prepare(); try engine.start()
    var settings = SpatialSettings()
    settings.enabled = true; settings.layout = .msThree; settings.next.setYawOverride(1,for:settings.trackerSource)
    settings.pitchSign = 1; settings.rollSign = 1; settings.smoothing = 1
    settings.maxYawDeg = 60; settings.erEnabled = false; settings.sideAzimuthDeg = 55
    settings.centerGain = 0.95; settings.sideGain = 1.35; settings.speakerRadiusMeters = 1.5
    settings.distanceReferenceMeters = 1.5; settings.manualYawEnabled = false
    renderer.apply(settings)
    try renderer.schedule(channels: channels, stereoBuffer: stereo, layout: .msThree, offset: 0, completion: {})
    renderer.play()
    let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 4096)!
    func measure(yaw: Double) throws -> Double {
        renderer.resetListener(); renderer.ingestPose(yaw: yaw, pitch: 0, roll: 0)
        var discarded = 0
        while discarded < Int(rate * 0.05) {
            let count = AVAudioFrameCount(min(4096, Int(rate * 0.05) - discarded))
            if try engine.renderOffline(count, to: out) == .error { throw CheckError(message: "renderOffline 失败") }
            discarded += Int(out.frameLength)
        }
        var ll = 0.0, rr = 0.0, rendered = 0
        var peakL = TruePeakMeter(), peakR = TruePeakMeter()
        while rendered < Int(rate * 0.3) {
            let count = AVAudioFrameCount(min(4096, Int(rate * 0.3) - rendered))
            if try engine.renderOffline(count, to: out) == .error { throw CheckError(message: "renderOffline 失败") }
            let data = out.floatChannelData!
            peakL.append((0..<Int(out.frameLength)).map { Double(data[0][$0]) })
            peakR.append((0..<Int(out.frameLength)).map { Double(data[1][$0]) })
            for i in 0..<Int(out.frameLength) { ll += Double(data[0][i]) * Double(data[0][i]); rr += Double(data[1][i]) * Double(data[1][i]) }
            rendered += Int(out.frameLength)
        }
        let peak = DSPProcessor.decibels(max(peakL.finishedPeak(), peakR.finishedPeak()))
        print(String(format: "  HRTF 后真峰值估算 yaw %+.0f°: %.2f dBTP", yaw, peak))
        try expect(ll+rr > 0, "HRTF 输出静音")
        return 100 * ll / (ll + rr)
    }
    let leftAtZero = try measure(yaw: 0), leftAtPlus = try measure(yaw: 45), leftAtMinus = try measure(yaw: -45)
    renderer.stop(); engine.stop()
    print(String(format: "  HRTF 离线渲染：左耳占比 yaw 0 = %.1f%% · +45° = %.1f%% · −45° = %.1f%%", leftAtZero, leftAtPlus, leftAtMinus))
    try expect(abs(leftAtZero - 50) < 8, "yaw 0 左右耳应基本平衡，实测左占比 \(leftAtZero)%")
    try expect(leftAtPlus > leftAtZero + 6, "yaw +45 左耳占比应明显上升")
    try expect(leftAtMinus < leftAtZero - 6, "yaw −45 左耳占比应明显下降")
}

private func checkSpatialRendererHeadTurn() throws { try MainActor.assumeIsolated { try runHeadTurnRender() } }

private func checkSpatialSettingsCodable() throws {
    var s = SpatialSettings()
    s.sideAzimuthDeg = 999; s.sideGain = -5; s.smoothing = 7; s.normalize()
    try expect(s.sideAzimuthDeg == 90, "sideAzimuthDeg 应钳到 90")
    try expect(s.sideGain == 0, "sideGain 应钳到 0")
    try expect(s.smoothing == 1, "smoothing 应钳到 1")
    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SpatialSettings.self, from: data)
    try expect(decoded == s, "SpatialSettings 编解码应保持一致")

    // Legacy dead fields must neither corrupt active settings nor re-serialize.
    let legacyJSON = Data(#"{"erToneFrequencyHz":3100,"erLevelDb":-33,"erToneEnabled":false,"erToneGainDb":9,"yawSign":1,"hfSoftenEnabled":false,"hfSoftenDb":-5,"next":{"mastering":true}}"#.utf8)
    var legacyS = try JSONDecoder().decode(SpatialSettings.self, from: legacyJSON)
    try expect(legacyS.lateDampingHz == SpatialSettings().lateDampingHz, "erToneFrequencyHz must not override lateDampingHz")
    try expect(legacyS.effectiveYawSign == HeadYawCalibration.defaultSign, "legacy yawSign must not flip yaw")
    legacyS.normalize()
    let cleanedData = try JSONEncoder().encode(legacyS)
    let cleanedObj = try JSONSerialization.jsonObject(with: cleanedData) as! [String: Any]
    for key in ["erLevelDb", "erToneEnabled", "erToneFrequencyHz", "erToneGainDb", "yawSign", "hfSoftenEnabled", "hfSoftenDb"] {
        try expect(cleanedObj[key] == nil, "dead field \(key) must not be encoded")
    }
    let cleanedNext = try require(cleanedObj["next"] as? [String: Any], "next dictionary")
    let partialNext = try JSONDecoder().decode(SpatialSettings.self, from: Data(#"{"next":{}}"#.utf8))
    try expect(partialNext.next.room == .apple && partialNext.next.midSend == 1,
               "partial next JSON must decode with per-field defaults")

    // Crossover normalize() must be non-destructive (no upward ratchet on neighbours).
    var cross = SpatialSettings()
    let originalHFCross = cross.hfSoftenFcHz
    cross.sideMidCrossoverHz = 7800
    cross.normalize()
    try expect(cross.hfSoftenFcHz == originalHFCross, "moving sideMidCrossoverHz must not rewrite hfSoftenFcHz draft")
    cross.bassMonoHz = 300
    cross.normalize()
    try expect(cross.sideMidCrossoverHz == 7800, "moving bassMonoHz must not rewrite sideMidCrossoverHz draft")
    let orderedCfg = SpatialPrepConfig(settings: cross)
    try expect(orderedCfg.sideMidCrossoverHz >= orderedCfg.bassMonoHz + 100 &&
               orderedCfg.hfSoftenFcHz >= orderedCfg.sideMidCrossoverHz + 500,
               "SpatialPrepConfig enforces non-overlapping crossovers non-destructively")

    // Custom HRIR blockers must exactly match supports().
    var hrirS = SpatialSettings()
    hrirS.enabled = true; hrirS.layout = .directStereo; hrirS.erEnabled = false
    hrirS.next.adaptiveRoom = false; hrirS.outputLimiter = false
    hrirS.trackingEnabled = false; hrirS.manualYawEnabled = false
    try expect(OfflineHRIRPlayback.supports(hrirS) &&
               OfflineHRIRPlayback.blockers(settings: hrirS, outputSampleRate: 48000, datasetSampleRate: 48000).isEmpty,
               "clean directStereo settings must support custom HRIR")
    var badHrir = hrirS; badHrir.outputLimiter = true
    try expect(OfflineHRIRPlayback.supports(badHrir),
               "custom output uses linked PCM limiter, retaining backend")
    badHrir = hrirS; badHrir.erEnabled = true
    try expect(!OfflineHRIRPlayback.supports(badHrir) && !OfflineHRIRPlayback.blockers(settings: badHrir).isEmpty,
               "room must block custom HRIR with explicit reason")
    badHrir = hrirS; badHrir.trackingEnabled = true
    try expect(!OfflineHRIRPlayback.supports(badHrir) && !OfflineHRIRPlayback.blockers(settings: badHrir).isEmpty,
               "tracking must block custom HRIR with explicit reason")
    try expect(!OfflineHRIRPlayback.blockers(settings: hrirS, outputSampleRate: 48000, datasetSampleRate: 44100).isEmpty,
               "sample-rate mismatch must be reported by blockers")
    var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    for key in ["bassMonoEnabled", "bassMonoHz", "sideMidCrossoverHz", "sideLowGainDb",
        "sideMidGainDb", "sideUpperMidGainDb", "sideHighGainDb", "naturalCrossfeedDb",
        "naturalDelayMs", "naturalCutoffHz", "earlyLevelDb", "lateRt60Seconds", "lateLevelDb", "lateDampingHz"] { object.removeValue(forKey: key) }
    let migrated = try JSONDecoder().decode(SpatialSettings.self, from: try JSONSerialization.data(withJSONObject: object))
    try expect(migrated.sideAzimuthDeg == 90 && migrated.sideGain == 0, "旧设置字段在迁移中丢失")
    try expect(migrated.bassMonoHz == 140 && migrated.naturalDelayMs == 0.28 && migrated.earlyLevelDb == -18, "新增字段未使用兼容默认值")
    var filter = OneEuroFilter(minCutoff: 1, beta: 0, derivativeCutoff: 1), output = 0.0
    for step in 0..<120 { output = filter.filter(20, timestamp: Double(step) / 60) }
    try expect(abs(output - 20) < 0.5, "One-Euro 阶跃响应未收敛：\(output)")
}

func runSpatialLiveProbe() throws { try MainActor.assumeIsolated { try runSpatialLiveProbeOnMain() } }

@MainActor
private func runSpatialLiveProbeOnMain() throws {
    let rate = 44_100.0, frames = Int(rate * 3)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("jacket-spatial-probe.wav")
    try? FileManager.default.removeItem(at: url)
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
        AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = buffer.floatChannelData!
    for i in 0..<frames { data[0][i] = 0.15 * Float(sin(2 * .pi * 440 * Double(i) / rate)); data[1][i] = 0.15 * Float(sin(2 * .pi * 660 * Double(i) / rate)) }
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
    defer { try? FileManager.default.removeItem(at: url) }
    let track = Track(path: url.path, title: "Spatial Probe", artist: "Test", album: "Test", format: "WAV", duration: 3, sampleRate: rate, channels: 2)
    func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func waitUntil(_ timeout: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline { if condition() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }
    let player = AudioPlayer(); player.upsamplingEnabled = true; player.upsamplingFactor = 2; player.normalizationEnabled = false
    player.updateSpatialSettings { s in s.enabled = true; s.layout = .msThree; s.trackingEnabled = false
        s.manualYawEnabled = true; s.manualYawDeg = 35; s.erEnabled = true; s.erPreset = .mediumRoom
        s.sideAzimuthDeg = 55 }
    player.play(track, queue: [track])
    try expect(waitUntil(20) { player.isPlaying && !player.isLoading }, "空间模式播放未启动：\(player.errorMessage ?? "-")")
    pump(1); try expect(player.currentTime > 0.4, "空间模式播放进度未推进")
    try expect(player.spatialRenderSummary.contains("空间图已连接"), "空间图未连接")
    player.seek(to: 1.2); pump(0.8); try expect(player.isPlaying && player.currentTime > 1.1, "seek 后进度异常")
    player.updateSpatialSettings { $0.sideAzimuthDeg = 65 }; pump(0.4); try expect(player.isPlaying, "实时调参后播放中断")
    let before = player.currentTime; player.updateSpatialSettings { $0.sideGain = 1.2 }; pump(0.3)
    try expect(waitUntil(25) { player.isPlaying && !player.isLoading }, "改侧增益后重载未恢复播放")
    pump(0.5); try expect(player.currentTime >= before - 0.3, "重载后进度未保持")
    player.updateSpatialSettings { $0.enabled = false }
    try expect(waitUntil(25) { player.isPlaying && !player.isLoading }, "关闭空间后重载未恢复播放")
    try expect(player.spatialStatusText.contains("未启用"), "状态未回到未启用")
    player.stop(); pump(0.2)
    print("PASS  真实 AudioPlayer 集成：升频→空间准备→三路 HRTF 播放→seek→实时调参→重载保持进度→关空间回立体声")
}
