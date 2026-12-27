import AVFoundation
import Darwin
import Foundation

/// Applied parameters captured once, independent of subsequent playback changes.
public struct SpatialExportSettings: Sendable {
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
    let reference: ReferenceBinauralDataset?
    let headphone: ReferenceBinauralDataset.HeadphoneProfile?

    public init(spatial: SpatialSettings, audition: PrimaryAmbientAudition = .combined,
                upsample: Bool = false, fixed96: Bool = false, factor: Int = 2,
                converter: SRCMode = .jacket, design: FilterDesignSpec = .standard,
                protection: Bool = false, ceilingDb: Double = -1, normalization: Bool = false,
                targetLufs: Double = -14, reference: ReferenceBinauralDataset? = nil,
                headphone: ReferenceBinauralDataset.HeadphoneProfile? = nil) {
        var fixed = spatial
        fixed.trackingEnabled = false
        self.spatial = fixed; self.audition = audition
        self.upsample = upsample; self.fixed96 = fixed96; self.factor = factor
        self.converter = converter; self.design = design
        self.protection = protection; self.ceilingDb = ceilingDb
        self.normalization = normalization; self.targetLufs = targetLufs
        self.reference = OfflineHRIRPlayback.supports(fixed) ? reference : nil
        self.headphone = headphone
    }
}

public enum SpatialWAVExport {
    public struct Result: Sendable {
        public let frames: Int64
        public let sampleRate: Double
        public let samplePeak: Float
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
        let prep = Task.detached(priority:.userInitiated) { try await prepare(source, settings:settings) }
        let audio = try await withTaskCancellationHandler {
            try await prep.value
        } onCancel: { prep.cancel() }
        try Task.checkCancellation()

        let staging = destination.deletingLastPathComponent().appendingPathComponent(".Jacket-export-" + UUID().uuidString,
                                                                                    isDirectory:true)
        try fm.createDirectory(at:staging, withIntermediateDirectories:false,
                               attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:staging) }
        let partial = staging.appendingPathComponent("render.wav")
        let result = try await render(audio, settings:settings, to:partial, progress:progress)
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

    private static func prepare(_ source:URL, settings s:SpatialExportSettings) async throws -> PreparedAudio {
        guard s.spatial.enabled, !s.spatial.usesPhase else { throw failure("请启用兼容的空间渲染后端。") }
        let file = try AVAudioFile(forReading:source)
        let sourceRate = file.processingFormat.sampleRate
        guard sourceRate.isFinite, sourceRate > 0, file.length > 0 else { throw AudioPipelineError.invalidSource }
        let rate = !s.upsample ? sourceRate : (s.fixed96 && AudioPipeline.canUseFixed96(sourceRate)
            ? 96_000 : AudioPipeline.targetSampleRate(forSourceRate:sourceRate,factor:s.factor))
        let frames = Double(file.length) * rate / sourceRate
        guard rate.isFinite, (8_000...384_000).contains(rate), frames <= 64_000_000 else {
            throw failure("曲目在当前采样率下过长，或采样率不受支持。请降低导出采样率后重试。")
        }

        let spatial = SpatialPrepConfig(settings:s.spatial)
        let config = s.spatial
        let tail = config.effectiveRoomEnabled
            ? min(8,max(2, 2 * config.erPreset.roomScale * config.lateRt60Seconds + 0.4)) : 0
        let music = spatial.understand ? await AppleWorker.guidance(source) : MusicGuidance()
        try Task.checkCancellation()
        let spec = s.design.compatibleWithConversion(inputRate:sourceRate,outputRate:rate)
        let mode = s.upsample ? s.converter : .jacket
        let audio = try AudioPipeline.prepare(url:source,targetSampleRate:rate,filter:spec.resolvedFilter,
             designSpec:spec,peakProtection:s.protection,ceilingDb:s.ceilingDb,normalizationEnabled:s.normalization,
             targetLufs:s.targetLufs,spatial:spatial,converter:mode,music:music,spatialExportTailSeconds:tail,
             isCancelled:{ Task.isCancelled })
        guard audio.truncatedFrames == 0 else { throw failure("源文件未完整解码，已停止导出，以免生成不完整的 WAV。") }

        if let reference = s.reference {
            // An explicit custom renderer must not silently export a different
            // sound when its dataset and the requested file rate disagree.
            let headphone = s.headphone.flatMap { abs($0.sampleRate-reference.sampleRate) < 0.01 ? $0 : nil }
            return try OfflineHRIRPlayback.render(audio,dataset:reference,headphone:headphone,
                                                  settings:config,cancelled:{Task.isCancelled})
        }
        return audio
    }

    @MainActor private static func render(_ audio:PreparedAudio, settings s:SpatialExportSettings,
                                          to url:URL, progress:(Progress)->Void) async throws -> Result {
        let format = audio.buffer.format
        let total = Int(audio.buffer.frameLength)
        let block: AVAudioFrameCount = 4096
        guard total > 0, format.channelCount == 2, !format.isInterleaved,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:block)
        else { throw AudioPipelineError.invalidSource }
        let wavSettings: [String:Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let engine = AVAudioEngine()
        var renderer: SpatialRenderer?
        if !audio.usesPreparedBinauralBuffer {
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:block)
            renderer = SpatialRenderer(engine:engine)
        }
        defer { renderer?.stop(); engine.stop(); renderer?.disconnect() }
        if let renderer {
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
                if renderer != nil {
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
                    guard let chunk = PCMWindow.view(audio.buffer,start:offset,end:offset+Int(count)) else {
                        throw AudioPipelineError.invalidSource
                    }
                    out = chunk
                }
                guard let data = out.floatChannelData else { throw AudioPipelineError.invalidSource }
                for c in 0..<2 {
                    for i in 0..<Int(count) {
                        let sample = data[c][i]
                        guard sample.isFinite else { throw failure("导出检测到非有限采样，已停止。") }
                        peak = max(peak,abs(sample))
                    }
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
        return Result(frames:Int64(total),sampleRate:format.sampleRate,samplePeak:peak,
                      usedCustomRenderer:audio.usesPreparedBinauralBuffer)
    }

    private static func failure(_ message:String) -> AudioPipelineError { .conversionFailed(message) }
}
