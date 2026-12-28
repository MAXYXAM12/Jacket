import AVFoundation
import Darwin
import CryptoKit
import Foundation

/// Applied parameters captured once, independent of subsequent playback changes.
public struct SpatialExportSettings: Codable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case spatial, audition, upsample, fixed96, factor, converter, design, protection
        case ceilingDb, normalization, targetLufs, plannedRate
    }
    let plannedRate: Double?
    var plan: PlaybackPlan { PlaybackPlan(spatial,peakProtection:protection,normalization:normalization) }
    public var summary: String {
        let apple = spatial.effectiveBackend.rawValue
        let backend = spatial.layout == .crossfeed ? "Crossfeed" : reference == nil ? apple : "HRIR / BRIR"
        let room = spatial.hasArtificialRoomWetSignal ? spatial.effectiveRoomEngine.rawValue : "无人工房间"
        let yaw = spatial.layout.usesHeadTracking && spatial.manualYawEnabled ? spatial.manualYawDeg : 0
        let rate = plannedRate.map { String(format:"%.4g kHz", $0 / 1000) } ?? "按源文件"
        let gain = (protection ? "静态余量" : "无静态余量") + (normalization ? " · 向下归一化" : "")
        return "\(backend) · \(room) · \(audition.title)混音 · 固定 \(Int(yaw))°\n\(rate) · \(upsample ? converter.title : "原采样率") · \(gain)\n\(plan.streaming ? "与播放相同的分块分析" : "整曲分析") · 32 位浮点 WAV · 不含播放音量或动态头追"
    }

    let spatial: SpatialSettings
    let audition: PrimaryAmbientAudition
    let upsample: Bool
    let fixed96: Bool
    let factor: Int
    let converter: SRCMode
    let design: FilterDesignSpec
    let protection: Bool
    let ceilingDb: Double
    let normalization: Bool
    let targetLufs: Double
    private(set) var reference: ReferenceBinauralDataset? = nil
    private(set) var headphone: ReferenceBinauralDataset.HeadphoneProfile? = nil

    public init(spatial: SpatialSettings, plannedRate: Double? = nil, audition: PrimaryAmbientAudition = .combined,
                upsample: Bool = false, fixed96: Bool = false, factor: Int = 2,
                converter: SRCMode = .jacket, design: FilterDesignSpec = .standard,
                protection: Bool = false, ceilingDb: Double = -1, normalization: Bool = false,
                targetLufs: Double = -14, reference: ReferenceBinauralDataset? = nil,
                headphone: ReferenceBinauralDataset.HeadphoneProfile? = nil) {
        self.plannedRate = plannedRate
        var fixed = spatial
        fixed.trackingEnabled = false
        self.spatial = fixed; self.audition = audition
        self.upsample = upsample; self.fixed96 = fixed96; self.factor = factor
        self.converter = converter; self.design = design
        self.protection = protection; self.ceilingDb = ceilingDb
        self.normalization = normalization; self.targetLufs = targetLufs
        self.reference = OfflineHRIRPlayback.supports(spatial) ? reference : nil
        self.headphone = headphone
    }
}

public enum SpatialWAVExport {
    public struct Result: Codable, Sendable {
        public let frames: Int64
        public let sampleRate: Double
        public let samplePeak: Float
        public let signalPath: String
        public let usedCustomRenderer: Bool
    }

    public enum Progress: Sendable {
        case preparing
        case rendering(Double)
    }

    /// Offline rendering stays independent of the playback engine and physical
    /// output. Only a fully written WAV is moved into the requested location.
    @MainActor public static func write(source: URL, to destination: URL, settings: SpatialExportSettings,
                                        allowReplacing: Bool = false, progress: (Progress) -> Void = { _ in }) async throws -> Result {
        let fm = FileManager.default
        guard source.isFileURL, destination.isFileURL, destination.pathExtension.lowercased() == "wav",
              source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL
        else { throw failure("导出文件必须是不同于源文件的本地 WAV。") }

        let sourceAccess = source.startAccessingSecurityScopedResource()
        let targetAccess = destination.startAccessingSecurityScopedResource()
        defer {
            if targetAccess { destination.stopAccessingSecurityScopedResource() }
            if sourceAccess { source.stopAccessingSecurityScopedResource() }
        }
        let replacesExisting = fm.fileExists(atPath: destination.path)
        if replacesExisting {
            guard allowReplacing else { throw failure("目标文件已存在，请选择新名称。") }
            let key: Set<URLResourceKey> = [.fileResourceIdentifierKey, .isRegularFileKey]
            let src = try source.resourceValues(forKeys:key)
            let dst = try destination.resourceValues(forKeys:key)
            guard dst.isRegularFile == true,
                  !(src.fileResourceIdentifier?.isEqual(dst.fileResourceIdentifier) ?? false)
            else { throw failure("不能覆盖源文件或非普通文件。") }
        }

        progress(.preparing)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".Jacket-export-" + UUID().uuidString,
                                                                                    isDirectory:true)
        try fm.createDirectory(at:staging, withIntermediateDirectories:false,
                               attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:staging) }
        let partial = staging.appendingPathComponent("render.wav")
        let result: Result
        if settings.reference == nil && settings.spatial.layout != .crossfeed {
            // Only the child touches Apple's offline graph. An ObjC exception
            // cannot tear down playback or replace an existing destination.
            result = try await isolated(source, partial, settings, progress)
        } else {
            let prep = Task.detached(priority:.userInitiated) { try await prepare(source, settings:settings) }
            let audio = try await withTaskCancellationHandler {
                try await prep.value
            } onCancel: { prep.cancel() }
            try Task.checkCancellation()
            result = try await render(audio, settings:settings, to:partial, progress:progress)
        }
        try Task.checkCancellation()

        // Same-volume rename commits atomically. If a file has appeared at a
        // previously unused name, moveItem refuses to replace it.
        if replacesExisting {
            try partial.withUnsafeFileSystemRepresentation { from in
                try destination.withUnsafeFileSystemRepresentation { to in
                    guard let from, let to, rename(from,to) == 0 else {
                        throw failure("无法替换所选 WAV，原文件未删除。")
                    }
                }
            }
        } else {
            try fm.moveItem(at:partial,to:destination)
        }
        return result
    }

    @MainActor private static func isolated(_ source: URL, _ partial: URL, _ settings: SpatialExportSettings,
                                             _ progress: (Progress)->Void) async throws -> Result {
        guard let base = Bundle.main.executableURL?.deletingLastPathComponent() else { throw failure("找不到导出助手") }
        let dir = partial.deletingLastPathComponent()
        try JSONEncoder().encode(settings).write(to:dir.appendingPathComponent("settings"))
        let process = Process()
        process.executableURL = base.appendingPathComponent("JacketAnalyzer")
        process.arguments = ["export",source.path,partial.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let status = dir.appendingPathComponent("fraction")
        var last = -1.0
        while process.isRunning {
            if Task.isCancelled {
                if process.isRunning { process.terminate() }
                while process.isRunning { await Task.yield() }
                throw CancellationError()
            }
            if let data = try? Data(contentsOf:status), let f = Double(String(decoding:data,as:UTF8.self)), f > last {
                progress(.rendering(f)); last = f
            }
            try? await Task.sleep(nanoseconds:80_000_000)
        }
        try Task.checkCancellation()
        let response = dir.appendingPathComponent("result")
        guard process.terminationStatus == 0, let data = try? Data(contentsOf:response) else {
            throw failure("离线渲染助手异常退出，请检查 Apple 音频组件。原文件已保留。")
        }
        guard let result = try? JSONDecoder().decode(Result.self,from:data) else {
            throw failure(String(decoding:data,as:UTF8.self))
        }
        if last < 0 { progress(.rendering(0)) }
        progress(.rendering(1))
        return result
    }

    @MainActor public static func worker(source: URL, partial: URL) async throws {
        let dir = partial.deletingLastPathComponent()
        let response = dir.appendingPathComponent("result")
        do {
            let settings = try JSONDecoder().decode(SpatialExportSettings.self,from:Data(contentsOf:dir.appendingPathComponent("settings")))
            guard !settings.spatial.usesPhase, AppleCapabilities.spatialMixer else {
                throw failure("PHASE 或当前系统组件不支持离线双耳渲染。")
            }
            let audio = try await prepare(source,settings:settings)
            var last = -1.0
            let result = try await render(audio,settings:settings,to:partial) { update in
                if case .rendering(let f) = update, f-last >= 0.01 {
                    last = f
                    try? Data(String(f).utf8).write(to:dir.appendingPathComponent("fraction"),options:.atomic)
                }
            }
            try JSONEncoder().encode(result).write(to:response,options:.atomic)
        } catch {
            try Data(error.localizedDescription.utf8).write(to:response,options:.atomic)
        }
    }

    @_spi(Validation) public static func prepare(_ source:URL, settings s:SpatialExportSettings) async throws -> PreparedAudio {
        guard s.spatial.enabled, !s.spatial.usesPhase else { throw failure("请启用兼容的空间渲染后端。") }
        let file = try AVAudioFile(forReading:source)
        let sourceRate = file.processingFormat.sampleRate
        guard sourceRate.isFinite, sourceRate > 0, file.length > 0 else { throw AudioPipelineError.invalidSource }
        let rate = s.plannedRate ?? (!s.upsample ? sourceRate : (s.fixed96 && AudioPipeline.canUseFixed96(sourceRate)
            ? 96_000 : AudioPipeline.targetSampleRate(forSourceRate:sourceRate,factor:s.factor)))
        let frames = Double(file.length) * rate / sourceRate
        // Offline windows use preallocated disk planes. Reserve at least
        // eight seconds for the tail and stay below the RIFF 32-bit size.
        let limit: Double = s.plan.streaming ? 520_000_000 : 64_000_000
        guard rate.isFinite, (8_000...384_000).contains(rate), frames <= limit else {
            throw failure("超过当前分析模式的导出上限，或采样率不受支持。请降低采样率或使用分块分析。")
        }
        if s.reference != nil && frames > rate*600 {
            throw failure("自定义 HRIR / BRIR 导出限 10 分钟以内。")
        }

        guard let spatial = s.plan.spatial else { throw AudioPipelineError.invalidSource }
        let work = PreparationWork(expectsMusic:spatial.understand)
        work.offlineWindows = s.plan.streaming
        let config = s.spatial
        let tail = config.hasArtificialRoomWetSignal && config.layout != .crossfeed
            ? min(8,max(2, 2 * config.erPreset.roomScale * config.lateRt60Seconds + 0.4)) : 0
        let music = spatial.understand ? await AppleWorker.guidance(source) : MusicGuidance()
        work.supply(music)
        try Task.checkCancellation()
        let spec = (s.converter == .jacket ? s.design : .standard).compatibleWithConversion(inputRate:sourceRate,outputRate:rate)
        let mode = s.upsample ? s.converter : .jacket
        func run(_ mode: SRCMode) throws -> PreparedAudio {
            try AudioPipeline.prepare(url:source,targetSampleRate:rate,filter:spec.resolvedFilter,
             designSpec:spec,peakProtection:s.protection && s.reference == nil,ceilingDb:s.ceilingDb,normalizationEnabled:s.normalization,
             targetLufs:s.targetLufs,deferPeakCeiling:s.reference != nil,spatial:s.reference == nil ? spatial : nil,converter:mode,music:music,work:work,spatialExportTailSeconds:tail,
             isCancelled:{ Task.isCancelled })
        }
        let audio: PreparedAudio
        do { audio = try run(mode) }
        catch {
            guard mode != .jacket, !work.startedSpatial, abs(rate-sourceRate) > 0.5, !Task.isCancelled else { throw error }
            audio = try run(.jacket)
        }
        guard audio.truncatedFrames == 0 else { throw failure("源文件未完整解码，已停止导出，以免生成不完整的 WAV。") }

        if let reference = s.reference {
            // An explicit custom renderer must not silently export a different
            // sound when its dataset and the requested file rate disagree.
            let headphone = s.headphone.flatMap { abs($0.sampleRate-reference.sampleRate) < 0.01 ? $0 : nil }
            return try OfflineHRIRPlayback.render(audio,dataset:reference,headphone:headphone,
                                                  settings:config,protect:s.protection || s.normalization,ceilingDb:s.ceilingDb,cancelled:{Task.isCancelled})
        }
        return audio
    }

    @MainActor private static func render(_ audio:PreparedAudio, settings s:SpatialExportSettings,
                                          to url:URL, progress:(Progress)->Void) async throws -> Result {
        let format = audio.buffer.format
        let total = Int(audio.buffer.frameLength)
        if let space = try? FileManager.default.attributesOfFileSystem(forPath:url.deletingLastPathComponent().path),
           let free = space[.systemFreeSize] as? NSNumber, free.int64Value < Int64(total)*8 + 1_048_576 {
            throw failure("目标磁盘空间不足，无法写入完整的双声道浮点 WAV。")
        }
        let block: AVAudioFrameCount = 4096
        guard total > 0, format.channelCount == 2, !format.isInterleaved,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:block)
        else { throw AudioPipelineError.invalidSource }
        let wavSettings: [String:Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let crossfeed = s.spatial.layout == .crossfeed
        let direct = crossfeed ? audio.spatial?.stereoBuffer : audio.buffer
        let graph = !audio.usesPreparedBinauralBuffer && !crossfeed
        let engine = graph ? AVAudioEngine() : nil
        var renderer: SpatialRenderer?
        if let engine {
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:block)
            renderer = SpatialRenderer(engine:engine)
        }
        defer { renderer?.stop(); engine?.stop(); renderer?.disconnect() }
        if let renderer, let engine {
            renderer.apply(s.spatial)
            try renderer.connect(layout:s.spatial.layout,outputFormat:format)
            renderer.setHeadroomGain(audio.spatialHeadroomGain)
            renderer.setAdaptiveAudition(s.audition)
            engine.prepare()
            try engine.start()
            try renderer.schedule(channels:audio.spatial,stereoBuffer:audio.buffer,
                                  layout:s.spatial.layout,offset:0,completion:{})
            renderer.restoreListener()
            renderer.play()
        }

        var expected = SHA256()
        var peak: Float = 0
        // This scope releases AVAudioFile to finalize the header before rename.
        do {
            let file = try AVAudioFile(forWriting:url,settings:wavSettings,commonFormat:.pcmFormatFloat32,interleaved:false)
            progress(.rendering(0))
            var offset = 0
            while offset < total {
                try Task.checkCancellation()
                let count = AVAudioFrameCount(min(Int(block),total-offset))
                let out: AVAudioPCMBuffer
                if let engine {
                    var rendered = false
                    for _ in 0..<8 {
                        switch try engine.renderOffline(count,to:buffer) {
                        case .success:
                            guard buffer.frameLength == count else { throw failure("离线渲染输出不完整。") }
                            rendered = true
                        case .cannotDoInCurrentContext:
                            await Task.yield()
                            try Task.checkCancellation()
                        case .insufficientDataFromInputNode, .error:
                            throw failure("空间渲染未能写出完整的音频。")
                        @unknown default:
                            throw failure("系统返回了未知的离线渲染状态。")
                        }
                        if rendered { break }
                    }
                    guard rendered else { throw failure("离线渲染暂不可用，请重试。") }
                    out = buffer
                } else {
                    guard let direct, let chunk = PCMWindow.view(direct,start:offset,end:offset+Int(count)) else {
                        throw AudioPipelineError.invalidSource
                    }
                    out = chunk
                }
                guard let data = out.floatChannelData else { throw AudioPipelineError.invalidSource }
                for c in 0..<2 {
                    for i in 0..<Int(count) {
                        if crossfeed { data[c][i] *= audio.spatialHeadroomGain }
                        let sample = data[c][i]
                        guard sample.isFinite else { throw failure("导出检测到非有限采样，已停止。") }
                        peak = max(peak,abs(sample))
                    }
                }
                for c in 0..<2 {
                    expected.update(bufferPointer:UnsafeRawBufferPointer(start:data[c],count:Int(count)*4))
                }
                try file.write(from:out)
                offset += Int(count)
                if offset == total || (offset/Int(block)) % 12 == 0 {
                    progress(.rendering(Double(offset)/Double(total)))
                    // The existing Apple graph is MainActor-isolated. Yield to
                    // the run loop between short blocks so Cancel can arrive.
                    try await Task.sleep(nanoseconds:1_000_000)
                }
            }
        }
        let check = try AVAudioFile(forReading:url)
        guard check.length == AVAudioFramePosition(total), check.fileFormat.channelCount == 2,
              abs(check.fileFormat.sampleRate-format.sampleRate) < 0.01,
              check.fileFormat.commonFormat == .pcmFormatFloat32
        else { throw failure("导出的 WAV 格式或帧数校验失败。") }
        // Re-read the staged file in identical planar blocks before replacing
        // the destination. A valid header alone cannot detect swapped channels.
        var received = SHA256()
        for offset in stride(from:0,to:total,by:Int(block)) {
            try Task.checkCancellation()
            if offset % (Int(block)*64) == 0 { await Task.yield() }
            let n = min(Int(block), total-offset)
            try check.read(into:buffer,frameCount:AVAudioFrameCount(n))
            guard buffer.frameLength == n, let planes = buffer.floatChannelData else { throw failure("WAV 回读不完整") }
            for c in 0..<2 {
                received.update(bufferPointer:UnsafeRawBufferPointer(start:planes[c],count:n*4))
            }
        }
        guard expected.finalize() == received.finalize() else { throw failure("WAV 回读与渲染 PCM 不一致") }
        var path = audio.effectivePath(settings:s.spatial, converter:s.converter)
        if let reference = s.reference, let hp = s.headphone {
            path += abs(hp.sampleRate-reference.sampleRate) < 0.01 ? " · HpTF" : " · HpTF 采样率不符，已旁路"
        }
        return Result(frames:Int64(total),sampleRate:format.sampleRate,samplePeak:peak,signalPath:path,
                      usedCustomRenderer:audio.usesPreparedBinauralBuffer)
    }

    private static func failure(_ message:String) -> AudioPipelineError { .conversionFailed(message) }
}
