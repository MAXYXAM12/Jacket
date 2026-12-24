import AVFoundation
import Accelerate

/// Use the same converter, including its latency and EOS drain, for
/// measurement and final rendering. Read only what the converter requested.
enum AppleMastering {
    static func render(url: URL, rate: Double, limit: Int, cancelled: () -> Bool,
                       emit: ([[Double]]) throws -> Void) throws {
        let file = try AVAudioFile(forReading:url)
        let fmt = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let block: AVAudioFrameCount = 16384
        guard let src = AVAudioConverter(from:file.processingFormat,to:fmt),
              let input = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:block),
              let output = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:block)
        else { throw AudioPipelineError.conversionFailed("无法创建 Apple Mastering SRC") }
        src.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        src.sampleRateConverterQuality = AVAudioQuality.max.rawValue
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
                throw AudioPipelineError.conversionFailed("Apple Mastering SRC 失败")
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
