import AVFoundation
import Accelerate

/// Stored independently of room/head-tracking settings. Stable raw values are preference keys.
public enum SRCMode: String, CaseIterable, Codable, Sendable {
    case jacket, mastering, masteringHigh, normal, minimumPhase

    public var title: String {
        switch self {
        case .jacket: return "Jacket FIR"
        case .mastering: return "Apple Mastering · Max"
        case .masteringHigh: return "Apple Mastering · High"
        case .normal: return "Apple Normal · Max"
        case .minimumPhase: return "Apple Minimum Phase · Max"
        }
    }

    public var summary: String {
        switch self {
        case .jacket: return "可调滤波器、相位与带宽。短插值仅用于对照。"
        case .mastering: return "优先保留高频带宽，低电平振铃较长。"
        case .masteringHigh: return "同一 Mastering 算法使用 High 质量档，过渡带稍宽。"
        case .normal: return "常规转换，振铃较短。44.1 kHz 音源的最高频段衰减较早。"
        case .minimumPhase: return "减少主峰前振铃，代价是后振铃、过冲和随频率变化的群延迟。"
        }
    }

    public static func restored(_ value: String?, legacyMastering: Bool) -> SRCMode {
        value.flatMap(SRCMode.init(rawValue:)) ?? (legacyMastering ? .mastering : .jacket)
    }

    var algorithm: String? {
        switch self {
        case .jacket: return nil
        case .mastering, .masteringHigh: return AVSampleRateConverterAlgorithm_Mastering
        case .normal: return AVSampleRateConverterAlgorithm_Normal
        case .minimumPhase: return AVSampleRateConverterAlgorithm_MinimumPhase
        }
    }
}

/// Use the same converter, including its latency and EOS drain, for
/// measurement and final rendering. Read only what the converter requested.
enum AppleSRC {
    static func render(mode: SRCMode, url: URL, rate: Double, limit: Int, cancelled: () -> Bool,
                       emit: ([[Double]]) throws -> Void) throws {
        let file = try AVAudioFile(forReading:url)
        let fmt = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let block: AVAudioFrameCount = 16384
        guard let algorithm = mode.algorithm,
              let src = AVAudioConverter(from:file.processingFormat,to:fmt),
              let input = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:block),
              let output = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:block)
        else { throw AudioPipelineError.conversionFailed("无法创建 \(mode.title)") }
        src.sampleRateConverterAlgorithm = algorithm
        let quality = (mode == .masteringHigh ? AVAudioQuality.high : .max).rawValue
        src.sampleRateConverterQuality = quality
        guard src.sampleRateConverterAlgorithm == algorithm, src.sampleRateConverterQuality == quality else {
            throw AudioPipelineError.conversionFailed("系统未接受所选 Apple 转换参数")
        }
        src.primeMethod = .normal
        src.dither = false
        src.downmix = true
        var count = 0, empty = 0
        while count < limit {
            if cancelled() { throw AudioPipelineError.cancelled }
            var readError: Error?
            var error: NSError?
            let status = src.convert(to:output,error:&error) { request, state in
                let remaining = file.length - file.framePosition
                guard remaining > 0, request > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                do {
                    let n = min(AVAudioFramePosition(min(block,request)),remaining)
                    try file.read(into:input,frameCount:AVAudioFrameCount(n))
                    if input.frameLength > 0 { state.pointee = .haveData; return input }
                } catch { readError = error }
                state.pointee = .endOfStream
                return nil
            }
            if let readError { throw readError }
            if let error { throw error }
            guard status != .error, let data = output.floatChannelData else {
                throw AudioPipelineError.conversionFailed("\(mode.title) 转换失败")
            }
            let frames = min(limit-count, Int(output.frameLength))
            if frames > 0 {
                var audio = [[Double]](repeating:[Double](repeating:0,count:frames),count:2)
                for c in 0..<2 { vDSP_vspdp(data[c],1,&audio[c],1,vDSP_Length(frames)) }
                try emit(audio)
                count += frames
                empty = 0
            } else { empty += 1 }
            if status == .endOfStream || empty > 2 { break }
        }
        guard count > 0, count >= limit-1 else {
            throw AudioPipelineError.conversionFailed("Apple SRC 产生的帧数不足，请切回 Jacket FIR")
        }
    }
}
