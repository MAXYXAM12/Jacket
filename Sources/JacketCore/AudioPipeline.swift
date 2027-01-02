import Accelerate
import AVFoundation
import Foundation

/// Final measured custom binaural PCM, with separately reported baked gains.
public struct BinauralPostProcessing: Sendable {
    public let analysis: AudioAnalysis
    public let staticGainDb: Double
    public let minimumLimiterGainDb: Double
    public let ceilingDb: Double
}
public final class PreparedAudio {
    public let buffer: AVAudioPCMBuffer
    public let analysis: AudioAnalysis
    public let sourceSampleRate: Double
    public let filterInfo: FilterKernelInfo?
    public let dspStats: DSPProcessingStats?
    /// Wall-clock time from decode start to the finished Float32 output buffer.
    public let preparationMs: Double
    /// Frames advertised by the container that the decoder could not emit.
    /// Non-zero means a short fade was applied to the tail.
    public let truncatedFrames: Int
    /// 空间音频分支的离线产物（M/S 三路或 L/R 两路 mono 缓冲）；非空间模式为 nil。
    public let spatial: SpatialChannels?
    /// Static post-preparation attenuation, independent of transport volume.
    public let spatialHeadroomGain: Float
    public let usesPreparedBinauralBuffer: Bool
    public let trace: PreparedTrace?
    public let binauralPostProcessing: BinauralPostProcessing?

    public init(
        buffer: AVAudioPCMBuffer,
        analysis: AudioAnalysis,
        sourceSampleRate: Double = 0,
        filterInfo: FilterKernelInfo? = nil,
        dspStats: DSPProcessingStats? = nil,
        preparationMs: Double = 0,
        truncatedFrames: Int = 0,
        spatial: SpatialChannels? = nil,
        spatialHeadroomGain: Float = 1,
        usesPreparedBinauralBuffer: Bool = false,
        trace: PreparedTrace? = nil,
        binauralPostProcessing: BinauralPostProcessing? = nil
    ) {
        self.buffer = buffer
        self.analysis = analysis
        self.sourceSampleRate = sourceSampleRate
        self.filterInfo = filterInfo
        self.dspStats = dspStats
        self.preparationMs = preparationMs
        self.truncatedFrames = truncatedFrames
        self.spatial = spatial
        self.spatialHeadroomGain = spatialHeadroomGain
        self.usesPreparedBinauralBuffer = usesPreparedBinauralBuffer
        self.trace = trace
        self.binauralPostProcessing = binauralPostProcessing
    }

    public var duration: Double {
        Double(buffer.frameLength) / buffer.format.sampleRate
    }
}

public enum AudioPipelineError: LocalizedError {
    case invalidSource
    case trackTooLong
    case cancelled
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSource:
            return "无法读取这个音频文件的 PCM 数据。"
        case .trackTooLong:
            return "原型版无法将这个超长音频载入内存。"
        case .cancelled:
            return "准备已取消。"
        case .conversionFailed(let message):
            return "音频转换失败：\(message)"
        }
    }
}

public enum AudioPipeline {
    /// Fallback / idle engine rate before any track is loaded.
    public static let targetSampleRate = SampleRateFamilyPolicy.idleRate
    public static let sampleRate: Double = targetSampleRate
    public static let channelCount: AVAudioChannelCount = 2

    /// Exact 2x family-preserving upsampling targets:
    /// 44.1 kHz → 88.2 kHz, 48 kHz → 96 kHz. Sources already at or above
    /// those rates (or exotic rates) pass through at their native rate.
    public static func targetSampleRate(forSourceRate sourceRate: Double, factor: Int = 2) -> Double {
        SampleRateFamilyPolicy.target(sourceRate: sourceRate, factor: factor)
    }

    /// Limit cross-family conversion to common, bounded rational ratios.
    public static func canUseFixed96(_ sourceRate: Double) -> Bool {
        SampleRateFamilyPolicy.canUseFixed96(sourceRate)
    }

    public static func makeOutputFormat(targetSampleRate: Double = targetSampleRate) -> AVAudioFormat {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: channelCount,
            interleaved: false
        )!
    }

    /// A FLAC container can advertise more frames than the decoder can emit:
    /// the final packet only carries padding, and Core Audio rejects it with
    /// EOF (-39) or an opaque `_GenericObjCError` through the ObjC bridge.
    /// Those mean "end of audio", not "broken file". A generic error is only
    /// trusted inside the final block, so damage mid-file is still reported.
    public static func isEndOfStreamRead(
        _ error: Error,
        remainingFrames: Int,
        blockFrames: Int = 65_536
    ) -> Bool {
        let ns = error as NSError
        guard remainingFrames >= 0 && remainingFrames <= blockFrames else { return false }
        if ns.domain == NSOSStatusErrorDomain, ns.code == -39 {
            return true
        }
        if ns.domain == "Foundation._GenericObjCError" {
            return remainingFrames <= blockFrames
        }
        return false
    }

    /// Recommended playback chain, in order:
    /// 1 decode → Float64, 2/3 DSP + FIR resample with Float64 accumulation,
    /// 4 peak detection on the final Float64 samples, 5 optional static gain,
    /// 6 single Float32 conversion, 7 Core Audio output.
    /// Peak monitoring is always on; gain management and limiting are opt-in
    /// and never inserted into the chain by default.
    public static func prepare(
        url: URL,
        targetSampleRate: Double = targetSampleRate,
        filter: UpsamplingFilter = .polySincExt2,
        designSpec: FilterDesignSpec? = nil,
        peakProtection: Bool,
        ceilingDb: Double,
        normalizationEnabled: Bool = false,
        targetLufs: Double = -14,
        deferPeakCeiling: Bool = false,
        spatial: SpatialPrepConfig? = nil,
        appleMastering: Bool = false,
        converter: SRCMode? = nil,
        work: PreparationWork? = nil,
        spatialExportTailSeconds: Double = 0,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> PreparedAudio {
        let startedAt = Date()
        work?.stage("读取音频格式与 SRC 设计")
        let probe = try AVAudioFile(forReading: url)
        let sourceRate = probe.processingFormat.sampleRate
        let sourceChannels = Int(probe.processingFormat.channelCount)
        guard sourceRate > 0, sourceChannels > 0, probe.length > 0 else {
            throw AudioPipelineError.invalidSource
        }

        let needsResampling = abs(sourceRate - targetSampleRate) > 0.5
        let mode: SRCMode = needsResampling ? (converter ?? (appleMastering ? .mastering : .jacket)) : .jacket
        let useApple = mode != .jacket
        let kernel: FilterKernel? = needsResampling && !useApple
            ? PolyphaseResampler.makeKernel(
                inputRate: sourceRate,
                outputRate: targetSampleRate,
                filter: filter,
                designSpec: designSpec
            )
            : nil
        if needsResampling, !useApple, kernel == nil {
            throw AudioPipelineError.conversionFailed("滤波器未通过通带或阻带校验，请调整设计参数或改用 Apple 转换器")
        }
        let up = kernel?.upFactor ?? 1
        let down = kernel?.downFactor ?? 1
        let totalFrames = useApple ? Int(Double(probe.length)*targetSampleRate/sourceRate) : Int(probe.length) * up / down
        guard totalFrames > 0, totalFrames < Int(AVAudioFrameCount.max) else {
            throw AudioPipelineError.trackTooLong
        }

        let tailFrames = spatial != nil && work?.prefix == nil && spatialExportTailSeconds.isFinite
            ? Int((min(8, max(0, spatialExportTailSeconds)) * targetSampleRate).rounded(.up)) : 0
        guard totalFrames <= Int(AVAudioFrameCount.max) - tailFrames else { throw AudioPipelineError.trackTooLong }
        let format = makeOutputFormat(targetSampleRate: targetSampleRate)
        let usesWindowedPath = spatial?.streaming == true && (work?.prefix != nil || work?.offlineWindows == true)
        // Keep very long rolling PCM on disk rather than in heap buffers.
        // Short tracks retain the ordinary memory path.
        let diskBacked = usesWindowedPath && Double(totalFrames) / targetSampleRate >= 30
        guard let buffer = PreparedPCMAllocator.make(format, frames: AVAudioFrameCount(totalFrames + tailFrames),
                                                     diskBacked: diskBacked),
              buffer.floatChannelData != nil else {
            if diskBacked {
                throw AudioPipelineError.conversionFailed("无法为长曲分块播放分配本地临时空间。请检查可用磁盘空间。")
            }
            throw AudioPipelineError.trackTooLong
        }
        buffer.frameLength = AVAudioFrameCount(totalFrames)

        var gainDb = 0.0
        var analysis: AudioAnalysis
        var written = 0
        if peakProtection || normalizationEnabled {
            // Both optional gain stages need whole-track statistics before a
            // single render can be written. One measurement pass serves both:
            // loudness normalisation sets the target gain and the ceiling acts
            // as a hard upper bound, so a quiet track is never boosted into
            // clipping and a loud one is never made quieter than necessary.
            work?.stage("整曲干声峰值与响度测量")
            let measured = try renderPass(
                url: url,
                targetRate: targetSampleRate,
                kernel: kernel, converter: mode,
                destination: nil,
                gainDb: 0,
                totalFrames: totalFrames,
                ceilingDb: ceilingDb,
                isCancelled: isCancelled
            )
            analysis = measured.analysis
            if peakProtection {
                gainDb = min(gainDb, analysis.preGainDb)
            }
            if normalizationEnabled, analysis.loudnessLufs.isFinite {
                let loudnessGain = targetLufs - analysis.loudnessLufs
                let ceilingHeadroom = deferPeakCeiling ? 0 : ceilingDb - analysis.truePeakDb
                gainDb = min(gainDb, loudnessGain, ceilingHeadroom)
            }
            if abs(gainDb) < 0.0001 { gainDb = 0 }
        }
        let rolling: WindowedPreparation?
        if let spatial, let work, usesWindowedPath {
            do {
                rolling = try WindowedPreparation(stereo:buffer,config:spatial,work:work,tailFrames:tailFrames,
                                                  diskBacked:diskBacked,cancelled:isCancelled)
            } catch {
                if diskBacked {
                    throw AudioPipelineError.conversionFailed("空间声道的本地临时空间不足或不可用。")
                }
                throw error
            }
            work.stage(diskBacked ? "流式解码与空间分析 · 磁盘暂存" : "流式解码与空间分析")
        } else {
            rolling = nil
        }
        func trace(_ complete: Bool, channels: SpatialChannels?) -> PreparedTrace {
            PreparedTrace.build(sourceChannels:sourceChannels,rate:sourceRate,target:targetSampleRate,
                converter:mode,kernel:kernel?.info,direct:false,rolling:usesWindowedPath,disk:diskBacked,
                progressive:work?.prefix != nil,peak:peakProtection,normalization:normalizationEnabled,config:spatial,
                buffer:complete ? buffer : nil,channels:complete ? channels : nil)
        }
        func publish(_ end:Int) {
            guard !peakProtection, let rolling, let callback = work?.prefix, !isCancelled() else { return }
            callback(PreparedAudio(buffer:buffer,analysis:AudioAnalysis(),sourceSampleRate:sourceRate,
                filterInfo:kernel?.info,preparationMs:Date().timeIntervalSince(startedAt)*1000,
                truncatedFrames:0,spatial:rolling.output,trace:trace(false,channels:nil)),end)
        }
        if rolling == nil { work?.stage(needsResampling ? "解码、SRC 与静态电平" : "同率解码与静态电平") }
        let rendered = try renderPass(
            url: url,
            targetRate: targetSampleRate,
            kernel: kernel, converter: mode,
            destination: buffer,
            onFrames: { try rolling?.consume($0,final:false,publish:publish) },
            gainDb: gainDb,
            totalFrames: totalFrames,
            ceilingDb: ceilingDb,
            isCancelled: isCancelled
        )
        analysis = rendered.analysis
        analysis.gainAppliedDb = gainDb < -0.0001 ? gainDb : 0
        written = rendered.writtenFrames
        buffer.frameLength = AVAudioFrameCount(max(0, min(written, totalFrames)))
        if rendered.truncatedFrames > 0 {
            applyTailFade(buffer, sampleRate: targetSampleRate)
        }

        if tailFrames > 0 {
            let end = Int(buffer.frameLength)
            guard end > 0, let data = buffer.floatChannelData else { throw AudioPipelineError.invalidSource }
            buffer.frameLength = AVAudioFrameCount(end + tailFrames)
            for channel in 0..<Int(format.channelCount) {
                data[channel].advanced(by:end).update(repeating:0,count:tailFrames)
            }
        }

        // 空间音频离线预处理：在升频后的 stereo Float32 缓冲上做 M/S 拆分 /
        // 增益等空间预处理；如启用峰值保护，随后检查生成的声源并预留 HRTF 余量。
        var spatialChannels: SpatialChannels?
        var spatialHeadroomGain: Float = 1
        var objectSummary:String?
        if let options = spatial?.objectOptions {
            work?.startedSpatial = true
            do {
                objectSummary = try R9.prepare(buffer,options:options,ceiling:peakProtection ? ceilingDb : nil,
                    cancel:isCancelled,report:{ work?.stage($0) })
            } catch R9.Failure.cancelled {
                throw AudioPipelineError.cancelled
            } catch {
                throw AudioPipelineError.conversionFailed("R9 对象场景处理失败（支持 44.1 / 48 / 88.2 / 96 / 176.4 / 192 kHz）· " + String(describing:error))
            }
        } else if let rolling {
            try rolling.consume(written,final:true,publish:publish)
            spatialChannels = rolling.output
        } else if let spatial {
            work?.stage("空间预处理 · " + spatial.layout.title)
            work?.startedSpatial = true
            spatialChannels = SpatialPreprocessor.process(stereo:buffer,config:spatial,
                work:work,onPrefix:nil,tailFrames:tailFrames,isCancelled:isCancelled)
            if isCancelled() { throw AudioPipelineError.cancelled }
            guard let spatialChannels else { throw AudioPipelineError.conversionFailed("空间预处理失败") }
        }
        if peakProtection, let spatialChannels {
            work?.stage("整曲空间声源余量检查")
            spatialHeadroomGain = SpatialHeadroom.gain(channels: spatialChannels, original: buffer,
                ceilingDb: ceilingDb, programFrames:written, isCancelled: isCancelled)
        }
        if isCancelled() { throw AudioPipelineError.cancelled }

        work?.stage("记录已准备 PCM 的抽样诊断")
        var completedTrace = trace(true,channels:spatialChannels)
        if let objectSummary { completedTrace.spatialParameters.append(objectSummary) }
        let dspElapsedMs = Date().timeIntervalSince(startedAt) * 1000
        let blockSize = 8_192
        let blockCount = max(1, Int(ceil(Double(buffer.frameLength) / Double(blockSize))))
        let dspStats = DSPProcessingStats(
            durationMs: dspElapsedMs,
            blockCount: blockCount,
            blockSizeFrames: blockSize
        )
        return PreparedAudio(
            buffer: buffer,
            analysis: analysis,
            sourceSampleRate: sourceRate,
            filterInfo: kernel?.info,
            dspStats: dspStats,
            preparationMs: Date().timeIntervalSince(startedAt) * 1000,
            truncatedFrames: rendered.truncatedFrames,
            spatial: spatialChannels,
            spatialHeadroomGain: spatialHeadroomGain,
            usesPreparedBinauralBuffer: objectSummary != nil,
            trace: completedTrace
        )
    }

    /// Direct Float32 path for the built-in jack with every opt-in DSP stage
    /// disabled. Int16/Int24 → Float32 is still done by Core Audio (dithering
    /// explicitly off), but the intermediate Float64 block, FIR and analyser
    /// are skipped entirely. The device is already fed as 32-bit float, so no
    /// integer quantisation is introduced at the endpoint either.
    public static func prepareDirect(url: URL, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> PreparedAudio {
        let startedAt = Date()
        let file = try AVAudioFile(forReading: url)
        let sourceRate = file.processingFormat.sampleRate
        guard sourceRate > 0, file.length > 0 else { throw AudioPipelineError.invalidSource }
        let format = makeOutputFormat(targetSampleRate: sourceRate)
        let frames = Int(file.length)
        guard frames > 0, frames < Int(AVAudioFrameCount.max),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let destination = output.floatChannelData else {
            throw AudioPipelineError.trackTooLong
        }
        var converter: AVAudioConverter?
        let input = file.processingFormat
        if input.channelCount != 2 || input.commonFormat != .pcmFormatFloat32 || input.isInterleaved {
            guard let mix = AVAudioConverter(from:input,to:format) else { throw AudioPipelineError.invalidSource }
            mix.downmix = true
            mix.dither = false
            converter = mix
        }
        let source = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: ChunkDecoder.blockFrames
        )
        guard let source else { throw AudioPipelineError.invalidSource }
        var analyzer = DSPProcessor.StreamAnalyzer(
            sampleRate: sourceRate,
            totalFrames: frames,
            channelCount: 2,
            ceilingDb: -1
        )
        let scratchCapacity = Int(ChunkDecoder.blockFrames) + 64
        var scratchLeft = [Double](repeating: 0, count: scratchCapacity)
        var scratchRight = [Double](repeating: 0, count: scratchCapacity)
        var written = 0
        var truncated = 0
        while file.framePosition < file.length {
            if isCancelled() { throw AudioPipelineError.cancelled }
            let remaining = file.length - file.framePosition
            let count = AVAudioFrameCount(min(AVAudioFramePosition(ChunkDecoder.blockFrames), remaining))
            do {
                try file.read(into: source, frameCount: count)
            } catch {
                if isEndOfStreamRead(error, remainingFrames: Int(remaining)) {
                    truncated = Int(remaining)
                    break
                }
                throw AudioPipelineError.conversionFailed(ChunkDecoder.describe(error))
            }
            let rendered: AVAudioPCMBuffer
            if let converter {
                guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count + 64) else {
                    throw AudioPipelineError.invalidSource
                }
                var supplied = false
                var conversionError: NSError?
                let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
                    if supplied {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    outStatus.pointee = .haveData
                    return source
                }
                if let conversionError {
                    throw AudioPipelineError.conversionFailed(conversionError.localizedDescription)
                }
                guard status != .error else { throw AudioPipelineError.conversionFailed("解码 status \(status.rawValue)") }
                rendered = converted
            } else {
                rendered = source
            }
            let count2 = Int(rendered.frameLength)
            guard count2 > 0, let data = rendered.floatChannelData else {
                throw AudioPipelineError.conversionFailed("解码器在文件结束前停止输出")
            }
            let room = frames - written
            let take = min(count2, room)
            guard take > 0 else { break }
            for channel in 0..<2 {
                let from = min(channel, Int(rendered.format.channelCount) - 1)
                memcpy(
                    destination[channel].advanced(by: written),
                    data[from],
                    take * MemoryLayout<Float>.stride
                )
            }
            // Metering still runs on the Float32 samples themselves, but it
            // never changes or round-trips them through the playback buffer.
            // That keeps LUFS / dBTP / waveform available on the direct path.
            let leftSource = data[min(0, Int(rendered.format.channelCount) - 1)]
            let rightSource = data[min(1, Int(rendered.format.channelCount) - 1)]
            scratchLeft.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                vDSP_vspdp(leftSource, 1, base, 1, vDSP_Length(take))
            }
            scratchRight.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                vDSP_vspdp(rightSource, 1, base, 1, vDSP_Length(take))
            }
            analyzer.append([
                Array(scratchLeft[0..<take]),
                Array(scratchRight[0..<take])
            ])
            written += take
        }
        guard written > 0 else { throw AudioPipelineError.invalidSource }
        truncated = max(truncated, frames - written)
        output.frameLength = AVAudioFrameCount(written)
        if truncated > 0 { applyTailFade(output, sampleRate: sourceRate) }
        return PreparedAudio(
            buffer: output,
            analysis: analyzer.finish(),
            sourceSampleRate: sourceRate,
            filterInfo: nil,
            dspStats: DSPProcessingStats(
                durationMs: Date().timeIntervalSince(startedAt) * 1000,
                blockCount: max(1, written / Int(ChunkDecoder.blockFrames)),
                blockSizeFrames: Int(ChunkDecoder.blockFrames)
            ),
            preparationMs: Date().timeIntervalSince(startedAt) * 1000,
            truncatedFrames: truncated,
            trace: PreparedTrace.build(sourceChannels:Int(file.processingFormat.channelCount),rate:sourceRate,target:sourceRate,converter:.jacket,kernel:nil,direct:true,rolling:false,disk:false,progressive:false,peak:false,normalization:false,config:nil,buffer:output)
        )
    }

    /// On-demand analysis for a track that is not currently playing. Streams
    /// the file in blocks; no playback buffer is built and no whole-track
    /// Float64 array is created.
    public static func analyze(url: URL, ceilingDb: Double = -1.0) throws -> AudioAnalysis {
        let probe = try AVAudioFile(forReading: url)
        let sourceRate = probe.processingFormat.sampleRate
        guard sourceRate > 0, probe.length > 0 else {
            return AudioAnalysis()
        }
        let result = try renderPass(
            url: url,
            targetRate: sourceRate,
            kernel: nil,
            destination: nil,
            gainDb: 0,
            totalFrames: Int(probe.length),
            ceilingDb: ceilingDb
        )
        return result.analysis
    }

    private struct PassResult {
        let analysis: AudioAnalysis
        let writtenFrames: Int
        /// Frames the container advertised but the decoder could not emit.
        let truncatedFrames: Int
    }

    /// One streaming pass: decode → Float64 FIR → analysis → optional static
    /// gain → single Float32 write. Peak memory is one block plus the final
    /// Float32 buffer, independent of how the intermediate stage is shaped.
    private static func renderPass(
        url: URL,
        targetRate: Double,
        kernel: FilterKernel?,
        converter: SRCMode = .jacket,
        destination: AVAudioPCMBuffer?,
        onFrames: ((Int) throws -> Void)? = nil,
        gainDb: Double,
        totalFrames: Int,
        ceilingDb: Double,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> PassResult {
        let decoder = try ChunkDecoder(url: url)
        let renderer = PolyphaseResampler.PolyphaseStreamRenderer(kernel: kernel, channelCount: 2)
        var analyzer = DSPProcessor.StreamAnalyzer(
            sampleRate: targetRate,
            totalFrames: totalFrames,
            channelCount: 2,
            ceilingDb: ceilingDb
        )
        let gain = gainDb < -0.0001 ? pow(10.0, gainDb / 20.0) : 1.0
        var written = 0
        let destinationData = destination?.floatChannelData
        let capacity = destination.map { min(totalFrames,Int($0.frameCapacity)) } ?? 0
        var renderSeconds = 0.0
        var analysisSeconds = 0.0
        var writeSeconds = 0.0

        func emit(_ output: [[Double]]) throws {
            guard let first = output.first, !first.isEmpty else { return }
            let analysisStart = Date()
            analyzer.append(output)
            analysisSeconds += Date().timeIntervalSince(analysisStart)
            guard let destinationData else { return }
            let writeStart = Date()
            let frames = min(first.count, max(0, capacity - written))
            guard frames > 0 else { return }
            for channel in 0..<2 {
                let source = channel < output.count ? output[channel] : output[0]
                if gain == 1.0 {
                    source.withUnsafeBufferPointer { pointer in
                        guard let base = pointer.baseAddress else { return }
                        vDSP_vdpsp(
                            base,
                            1,
                            destinationData[channel].advanced(by: written),
                            1,
                            vDSP_Length(frames)
                        )
                    }
                } else {
                    var scaled = [Double](repeating: 0, count: frames)
                    var factor = gain
                    vDSP_vsmulD(source, 1, &factor, &scaled, 1, vDSP_Length(frames))
                    scaled.withUnsafeBufferPointer { pointer in
                        guard let base = pointer.baseAddress else { return }
                        vDSP_vdpsp(
                            base,
                            1,
                            destinationData[channel].advanced(by: written),
                            1,
                            vDSP_Length(frames)
                        )
                    }
                }
            }
            written += frames
            writeSeconds += Date().timeIntervalSince(writeStart)
            try onFrames?(written)
        }

        if converter != .jacket {
            try AppleSRC.render(mode:converter,url:url,rate:targetRate,limit:totalFrames,cancelled:isCancelled,emit:emit)
            return PassResult(analysis:analyzer.finish(),writtenFrames:written,truncatedFrames:0)
        }
        while let input = try decoder.next() {
            // A superseded track load stops here instead of holding another
            // whole-track Float32 buffer alive until it finishes.
            if isCancelled() { throw AudioPipelineError.cancelled }
            let renderStart = Date()
            let output = renderer.process(input)
            renderSeconds += Date().timeIntervalSince(renderStart)
            try emit(output)
        }
        // Flush the half-window of outputs withheld at the file tail.
        let tailStart = Date()
        let tail = renderer.finish()
        renderSeconds += Date().timeIntervalSince(tailStart)
        try emit(tail)

        if ProcessInfo.processInfo.environment["JACKET_TIME"] == "1" {
            print(String(
                format: "TIME render %.1fs · analyze %.1fs · write %.1fs",
                renderSeconds, analysisSeconds, writeSeconds
            ))
        }
        return PassResult(
            analysis: analyzer.finish(),
            writtenFrames: written,
            truncatedFrames: decoder.truncatedFrames
        )
    }

    /// Some FLAC files declare a frame count that includes the decoder's
    /// trailing padding, and Core Audio cannot emit the final partial packet
    /// (it reports EOF). A short fade over the last few milliseconds keeps the
    /// truncated tail from clicking.
    private static func applyTailFade(_ buffer: AVAudioPCMBuffer, sampleRate: Double) {
        let total = Int(buffer.frameLength)
        let count = min(total, max(2, Int((0.010 * sampleRate).rounded())))
        guard count > 1, let data = buffer.floatChannelData else { return }
        var ramp = [Float](repeating: 0, count: count)
        for index in 0..<count {
            ramp[index] = 1 - Float(index) / Float(count - 1)
        }
        for channel in 0..<Int(buffer.format.channelCount) {
            let start = data[channel].advanced(by: total - count)
            vDSP_vmul(start, 1, ramp, 1, start, 1, vDSP_Length(count))
        }
    }
}

/// Reads an audio file in fixed-size blocks and hands back planar Float64.
/// Keeps memory flat regardless of track length.
final class ChunkDecoder {
    static let blockFrames: AVAudioFrameCount = 65_536

    private let file: AVAudioFile
    private let converter: AVAudioConverter?
    private let inputBuffer: AVAudioPCMBuffer
    private let outputBuffer: AVAudioPCMBuffer
    private var reachedEnd = false
    /// Frames the container advertised but the decoder refused to emit.
    private(set) var truncatedFrames = 0

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        self.file = file
        let sourceFormat = file.processingFormat
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw AudioPipelineError.invalidSource
        }
        let chunk = ChunkDecoder.blockFrames
        guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: chunk) else {
            throw AudioPipelineError.invalidSource
        }
        inputBuffer = input

        let isPlainStereo = sourceFormat.commonFormat == .pcmFormatFloat32
            && !sourceFormat.isInterleaved
            && Int(sourceFormat.channelCount) == 2
        if isPlainStereo {
            converter = nil
            outputBuffer = input
        } else {
            guard let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceFormat.sampleRate,
                channels: 2,
                interleaved: false
            ), let conversion = AVAudioConverter(from: sourceFormat, to: target),
                let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunk + 64) else {
                throw AudioPipelineError.invalidSource
            }
            conversion.downmix = true
            conversion.dither = false
            converter = conversion
            outputBuffer = output
        }
    }

    func next() throws -> [[Double]]? {
        guard !reachedEnd else { return nil }
        let remaining = file.length - file.framePosition
        guard remaining > 0 else {
            reachedEnd = true
            return nil
        }
        let frames = AVAudioFrameCount(min(AVAudioFramePosition(ChunkDecoder.blockFrames), remaining))
        do {
            try file.read(into: inputBuffer, frameCount: frames)
        } catch {
            // A FLAC stream can advertise more frames than the decoder can
            // emit: the last packet only holds the padded remainder, and
            // Core Audio refuses it with EOF (-39) or, through the Objective-C
            // bridge, with an opaque `_GenericObjCError`. That is the end of
            // the audio, not a broken file, so finish the stream instead of
            // failing the whole track.
            if ChunkDecoder.isEndOfStream(error, remaining: remaining) {
                reachedEnd = true
                truncatedFrames = Int(remaining)
                return nil
            }
            throw AudioPipelineError.conversionFailed(ChunkDecoder.describe(error))
        }
        guard inputBuffer.frameLength > 0 else {
            reachedEnd = true
            guard remaining <= AVAudioFramePosition(ChunkDecoder.blockFrames) else {
                throw AudioPipelineError.conversionFailed("音频文件在预计结束前停止解码")
            }
            truncatedFrames = Int(remaining)
            return nil
        }

        if let converter {
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return self.inputBuffer
            }
            if let conversionError {
                throw AudioPipelineError.conversionFailed(conversionError.localizedDescription)
            }
            guard status != .error else {
                throw AudioPipelineError.conversionFailed("解码 status \(status.rawValue)")
            }
            guard outputBuffer.frameLength > 0, let data = outputBuffer.floatChannelData else {
                throw AudioPipelineError.conversionFailed("声道转换未生成 PCM")
            }
            let count = Int(outputBuffer.frameLength)
            return (0..<2).map { channel in
                (0..<count).map { Double(data[channel][$0]) }
            }
        }

        guard let data = inputBuffer.floatChannelData else { return nil }
        let count = Int(inputBuffer.frameLength)
        let channels = Int(inputBuffer.format.channelCount)
        if channels == 1 {
            let mono = (0..<count).map { Double(data[0][$0]) }
            return [mono, mono]
        }
        return (0..<2).map { channel in
            (0..<count).map { Double(data[min(channel, channels - 1)][$0]) }
        }
    }

    /// True when a read failure really means "no more audio left".
    static func isEndOfStream(_ error: Error, remaining: AVAudioFramePosition) -> Bool {
        AudioPipeline.isEndOfStreamRead(error, remainingFrames: Int(remaining))
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSOSStatusErrorDomain {
            return "解码器返回错误 \(ns.code)"
        }
        return ns.localizedDescription
    }
}
