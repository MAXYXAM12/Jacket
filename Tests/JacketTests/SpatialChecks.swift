import AVFoundation
import Foundation
import JacketCore

/// 空间音频核心链路的客观检查：
/// 1) M/S 拆分与重建精度；2) 零相位高频搁架（低频不动、高频按标称衰减、无相位漂移）；
/// 3) directStereo 直通拆分；4) 真实 SpatialRenderer + AVAudioEnvironmentNode(HRTFHQ)
///    离线渲染下，listener yaw ±45° 的左右耳能量摆幅；5) 设置持久化归一化。
func checkSpatialAudio() throws {
    try checkSpatialSplitAndShelf()
    try checkSpatialDirectAndBed()
    try checkSpatialRendererHeadTurn()
    try checkSpatialSettingsCodable()
    print("PASS  空间音频：M/S 拆分 · 零相位高频侧搁架 · 三路 HRTF 离线渲染转头摆幅 · 参数归一化")
}

private func makeStereoBuffer(
    rate: Double,
    frames: Int,
    left: (Int) -> Float,
    right: (Int) -> Float
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = buffer.floatChannelData!
    for i in 0..<frames {
        data[0][i] = left(i)
        data[1][i] = right(i)
    }
    return buffer
}

private func checkSpatialSplitAndShelf() throws {
    let rate = 48_000.0
    let frames = 48_000
    let stereo = makeStereoBuffer(
        rate: rate,
        frames: frames,
        left: { i in 0.4 * Float(sin(2 * .pi * 1000 * Double(i) / rate)) },
        right: { i in 0.3 * Float(sin(2 * .pi * 3000 * Double(i) / rate)) }
    )

    // ---- M/S 拆分（关闭柔化，cg = sg = 1）----
    let config = SpatialPrepConfig(
        layout: .msThree,
        centerGain: 1.0,
        sideGain: 1.0,
        hfSoftenEnabled: false,
        hfSoftenFcHz: 5500,
        hfSoftenDb: 0
    )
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
        let expectedM = (l + r) / 2
        let expectedS = (l - r) / 2
        maxErr = max(maxErr, abs(Double(m[i]) - expectedM))
        maxErr = max(maxErr, abs(Double(s[i]) - expectedS))
        maxErr = max(maxErr, abs(Double(n[i]) + expectedS))
        // 重建：M + S = L, M − S = R
        maxErr = max(maxErr, abs(Double(m[i]) + Double(s[i]) - l))
        maxErr = max(maxErr, abs(Double(m[i]) - Double(s[i]) - r))
    }
    try expect(maxErr < 2e-6, "M/S 拆分与重建误差过大：\(maxErr)")

    // ---- 高频侧搁架：1000 Hz 不动，12000 Hz 按标称 −6 dB，且保持零相位 ----
    // 用 L = sin(1000), R = sin(12000) ⇒ M 只有 1k、S 同时含 1k 与 12k 分量（−6 dB 衰减后测 S 的频谱）。
    let shelfFrames = 96_000
    let stereo2 = makeStereoBuffer(
        rate: rate,
        frames: shelfFrames,
        left: { i in 0.5 * Float(sin(2 * .pi * 1000 * Double(i) / rate)) },
        right: { i in 0.5 * Float(sin(2 * .pi * 12_000 * Double(i) / rate)) }
    )
    let shelfConfig = SpatialPrepConfig(
        layout: .msThree,
        centerGain: 1.0,
        sideGain: 1.0,
        hfSoftenEnabled: true,
        hfSoftenFcHz: 4000,
        hfSoftenDb: -6.0
    )
    guard let shelfChannels = SpatialPreprocessor.process(stereo: stereo2, config: shelfConfig) else {
        throw CheckError(message: "SpatialPreprocessor(shelf) 返回 nil")
    }
    let sFiltered = Array(UnsafeBufferPointer(start: shelfChannels.buffers[1].floatChannelData![0], count: shelfFrames))
    // raw S = (sin1k − sin12k)/2 ⇒ 每分量幅度 0.25
    let mag1000 = goertzelMagnitude(sFiltered, freqHz: 1000, rate: rate)
    let mag12000 = goertzelMagnitude(sFiltered, freqHz: 12_000, rate: rate)
    let db1000 = 20 * log10(max(mag1000, 1e-12) / 0.25)
    let db12000 = 20 * log10(max(mag12000, 1e-12) / 0.25)
    try expect(abs(db1000) < 0.25, "高频搁架在 1 kHz 处不应改变增益（实测 \(db1000) dB）")
    try expect(abs(db12000 - (-6.0)) < 0.8, "高频搁架在 12 kHz 应约 −6 dB（实测 \(db12000) dB）")

    // 零相位验证：正反向各滤一遍后，对称结构的输入 → 输出仍满足线性相位（群时延为零）。
    // 用两段相同正弦（1 kHz）中间做对比：输出相对输入无相移，则 Goertzel 相位差 ≈ 0。
    let probeFrames = 48_000
    let raw = (0..<probeFrames).map { 0.5 * Float(sin(2 * .pi * 1000 * Double($0) / rate)) }
    var filtered = raw
    filtered.withUnsafeMutableBufferPointer { pointer in
        SpatialPreprocessor.applyZeroPhaseHighShelf(
            pointer.baseAddress!, count: probeFrames, sampleRate: rate, cutoffHz: 4000, netGainDb: -6
        )
    }
    // 比较跳过瞬态后的中间段与输入：零相位滤波器输出应与输入同相（相位差 < 1°）。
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
    let rate = 48_000.0
    let frames = 4800
    let stereo = makeStereoBuffer(
        rate: rate, frames: frames,
        left: { _ in 0.25 }, right: { _ in -0.5 }
    )
    let direct = SpatialPreprocessor.process(
        stereo: stereo,
        config: SpatialPrepConfig(layout: .directStereo, centerGain: 1, sideGain: 1,
                                  hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0)
    )
    guard let direct else { throw CheckError(message: "directStereo 预处理返回 nil") }
    try expect(direct.buffers.count == 2, "directStereo 应输出 2 条 mono 缓冲")
    try expect(abs(direct.buffers[0].floatChannelData![0][100] - 0.25) < 1e-6, "directStereo L 拷贝错误")
    try expect(abs(direct.buffers[1].floatChannelData![0][100] + 0.5) < 1e-6, "directStereo R 拷贝错误")

    let bed = SpatialPreprocessor.process(
        stereo: stereo,
        config: SpatialPrepConfig(layout: .ambienceBed, centerGain: 1, sideGain: 1,
                                  hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0)
    )
    guard let bed else { throw CheckError(message: "ambienceBed 预处理返回 nil") }
    try expect(bed.buffers.isEmpty, "ambienceBed 不应生成额外缓冲（复用 stereo buffer）")
}

/// 用真实 SpatialRenderer + AVAudioEnvironmentNode(HRTFHQ) 在手动渲染模式下做端到端转头测试。
@MainActor
private func runHeadTurnRender() throws {
    let rate = 48_000.0
    let frames = 144_000  // 3 s（保证三次测量都有音频）
    // 用两路独立的伪随机宽带噪声模拟真实音乐的 L/R（相干纯音会在 M/S 布局里产生
    // 相位抵消，使总能量方向与真实音乐相反，不适合验证转头方向）。
    func noise(_ i: Int, _ seed: UInt64) -> Float {
        var x = UInt64(bitPattern: Int64(i)) &* 6364136223846793005 &+ seed
        x ^= x >> 33
        x = x &* 0xff51afd7ed558ccd
        x ^= x >> 33
        return Float(Double(Int64(bitPattern: x) >> 40) / Double(1 << 23))
    }
    let stereo = makeStereoBuffer(
        rate: rate, frames: frames,
        left: { i in 0.12 * noise(i, 0x9E3779B97F4A7C15) },
        right: { i in 0.12 * noise(i, 0xD1B54A32D192ED03) }
    )
    let config = SpatialPrepConfig(
        layout: .msThree, centerGain: 0.95, sideGain: 1.35,
        hfSoftenEnabled: false, hfSoftenFcHz: 5500, hfSoftenDb: 0
    )
    guard let channels = SpatialPreprocessor.process(stereo: stereo, config: config) else {
        throw CheckError(message: "SpatialPreprocessor(headturn) 返回 nil")
    }

    let engine = AVAudioEngine()
    let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let renderer = SpatialRenderer(engine: engine)
    try engine.enableManualRenderingMode(.offline, format: outFormat, maximumFrameCount: 4096)
    renderer.connect(layout: .msThree, outputFormat: stereo.format)
    engine.prepare()
    try engine.start()

    var settings = SpatialSettings()
    settings.enabled = true
    settings.layout = .msThree
    settings.yawSign = 1
    settings.pitchSign = 1
    settings.rollSign = 1
    settings.smoothing = 1
    settings.maxYawDeg = 60
    settings.erEnabled = false
    settings.sideAzimuthDeg = 55
    settings.centerGain = 0.95
    settings.sideGain = 1.35
    settings.speakerRadiusMeters = 1.5
    settings.distanceReferenceMeters = 1.5
    settings.manualYawEnabled = false
    renderer.apply(settings)

    renderer.schedule(
        channels: channels,
        stereoBuffer: stereo,
        layout: .msThree,
        offset: 0,
        completion: {}
    )
    renderer.play()

    let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 4096)!
    func measure(yaw: Double) throws -> Double {
        renderer.resetListener()
        renderer.ingestPose(yaw: yaw, pitch: 0, roll: 0)
        // 丢弃 0.05 s 让 HRTF 内部状态稳定
        var discarded = 0
        while discarded < Int(rate * 0.05) {
            let count = AVAudioFrameCount(min(4096, Int(rate * 0.05) - discarded))
            let status = try engine.renderOffline(count, to: out)
            if status == .error { throw CheckError(message: "renderOffline 失败") }
            discarded += Int(out.frameLength)
        }
        var ll = 0.0, rr = 0.0
        var rendered = 0
        while rendered < Int(rate * 0.3) {
            let count = AVAudioFrameCount(min(4096, Int(rate * 0.3) - rendered))
            let status = try engine.renderOffline(count, to: out)
            if status == .error { throw CheckError(message: "renderOffline 失败") }
            let data = out.floatChannelData!
            for i in 0..<Int(out.frameLength) {
                ll += Double(data[0][i]) * Double(data[0][i])
                rr += Double(data[1][i]) * Double(data[1][i])
            }
            rendered += Int(out.frameLength)
        }
        return ll + rr > 0 ? 100 * ll / (ll + rr) : 50
    }

    let leftAtZero = try measure(yaw: 0)
    let leftAtPlus = try measure(yaw: 45)
    let leftAtMinus = try measure(yaw: -45)
    renderer.stop()
    engine.stop()

    print(String(format: "  HRTF 离线渲染：左耳占比 yaw 0 = %.1f%% · +45° = %.1f%% · −45° = %.1f%%",
                 leftAtZero, leftAtPlus, leftAtMinus))
    // 真实 HRTF 数据集左右耳并不完全镜像，yaw 0 允许有小幅偏移。
    try expect(abs(leftAtZero - 50) < 8, "yaw 0 左右耳应基本平衡，实测左占比 \(leftAtZero)%")
    try expect(leftAtPlus > leftAtZero + 6, "yaw +45 左耳占比应明显上升（\(leftAtZero)% → \(leftAtPlus)%）")
    try expect(leftAtMinus < leftAtZero - 6, "yaw −45 左耳占比应明显下降（\(leftAtZero)% → \(leftAtMinus)%）")
}

private func checkSpatialRendererHeadTurn() throws {
    try MainActor.assumeIsolated {
        try runHeadTurnRender()
    }
}

private func checkSpatialSettingsCodable() throws {
    var s = SpatialSettings()
    s.sideAzimuthDeg = 999
    s.sideGain = -5
    s.hfSoftenDb = 3
    s.yawSign = -0.2
    s.smoothing = 7
    s.normalize()
    try expect(s.sideAzimuthDeg == 90, "sideAzimuthDeg 应钳到 90")
    try expect(s.sideGain == 0, "sideGain 应钳到 0")
    try expect(s.hfSoftenDb == 0, "hfSoftenDb 应钳到 0")
    try expect(s.yawSign == -1, "yawSign 应规整为 ±1")
    try expect(s.smoothing == 1, "smoothing 应钳到 1")

    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SpatialSettings.self, from: data)
    try expect(decoded == s, "SpatialSettings 编解码应保持一致")

    // One-Euro 滤波：阶跃输入应收敛且不超调。
    var filter = OneEuroFilter(minCutoff: 1.0, beta: 0.0, derivativeCutoff: 1.0)
    var output = 0.0
    for step in 0..<120 {
        output = filter.filter(20.0, timestamp: Double(step) / 60.0)
    }
    try expect(abs(output - 20.0) < 0.5, "One-Euro 阶跃响应未收敛：\(output)")
}

// MARK: - 真实 AudioPlayer 集成探针（--spatial-live）

/// 端到端走一遍 Jacket 的 AudioPlayer：临时 WAV → 44.1k 2× 升频 → 空间准备 →
/// 三路 HRTF 播放 → seek → 实时调参 → 需要重载的参数变化（保持进度）→ 关空间回立体声。
func runSpatialLiveProbe() throws {
    try MainActor.assumeIsolated {
        try runSpatialLiveProbeOnMain()
    }
}

@MainActor
private func runSpatialLiveProbeOnMain() throws {
    // 1) 生成 3 秒测试 WAV（44.1 kHz / 2ch / Float32）
    let rate = 44_100.0
    let frames = Int(rate * 3)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("jacket-spatial-probe.wav")
    try? FileManager.default.removeItem(at: url)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: rate,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]
    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = buffer.floatChannelData!
    for i in 0..<frames {
        data[0][i] = 0.15 * Float(sin(2 * .pi * 440 * Double(i) / rate))
        data[1][i] = 0.15 * Float(sin(2 * .pi * 660 * Double(i) / rate))
    }
    // 写文件的 AVAudioFile 必须在函数返回后释放，文件尾才会落盘。
    let writeProbe: () throws -> Void = {
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }
    try writeProbe()
    defer { try? FileManager.default.removeItem(at: url) }

    let track = Track(
        path: url.path,
        title: "Spatial Probe",
        artist: "Test",
        album: "Test",
        format: "WAV",
        duration: 3,
        sampleRate: rate,
        channels: 2
    )

    func pump(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
    func waitUntil(_ timeout: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    let player = AudioPlayer()
    player.upsamplingEnabled = true
    player.upsamplingFactor = 2
    player.normalizationEnabled = false
    player.updateSpatialSettings { s in
        s.enabled = true
        s.layout = .msThree
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = 35
        s.erEnabled = true
        s.erPreset = .mediumRoom
        s.hfSoftenEnabled = true
        s.sideAzimuthDeg = 55
    }

    player.play(track, queue: [track])
    let started = waitUntil(20) { player.isPlaying && !player.isLoading }
    try expect(started, "空间模式播放未启动：\(player.errorMessage ?? "-")")
    pump(1.0)
    try expect(player.currentTime > 0.4, "空间模式播放进度未推进：\(player.currentTime)")
    try expect(player.spatialRenderSummary.contains("空间图已连接"), "空间图未连接：\(player.spatialRenderSummary)")
    print(String(format: "  live: 空间播放 t=%.2fs · %@", player.currentTime, player.spatialRenderSummary))

    // seek
    player.seek(to: 1.2)
    pump(0.8)
    try expect(player.isPlaying, "seek 后未继续播放")
    try expect(player.currentTime > 1.1, "seek 后进度异常：\(player.currentTime)")

    // 实时参数（不重载）
    player.updateSpatialSettings { $0.sideAzimuthDeg = 65 }
    pump(0.4)
    try expect(player.isPlaying, "实时调参后播放中断")

    // 需要重新准备缓冲的参数（保持进度重载）
    let timeBeforeReload = player.currentTime
    player.updateSpatialSettings { $0.sideGain = 1.2 }
    pump(0.3)
    let reloaded = waitUntil(25) { player.isPlaying && !player.isLoading }
    try expect(reloaded, "改侧增益后重载未恢复播放：\(player.errorMessage ?? "-")")
    pump(0.5)
    try expect(player.currentTime >= timeBeforeReload - 0.3,
               "重载后进度未保持：before=\(timeBeforeReload) after=\(player.currentTime)")

    // 关空间回立体声（重载）
    player.updateSpatialSettings { $0.enabled = false }
    let backToStereo = waitUntil(25) { player.isPlaying && !player.isLoading }
    try expect(backToStereo, "关闭空间后重载未恢复播放：\(player.errorMessage ?? "-")")
    try expect(player.spatialStatusText.contains("未启用"), "状态未回到未启用：\(player.spatialStatusText)")
    pump(0.5)
    try expect(player.currentTime > 0, "立体声回退后进度异常")

    player.stop()
    pump(0.2)
    print("PASS  真实 AudioPlayer 集成：升频→空间准备→三路 HRTF 播放→seek→实时调参→重载保持进度→关空间回立体声")
}
