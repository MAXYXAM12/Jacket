import AVFAudio
import Foundation

public enum OfflineHRIRPlayback {
    public static func supports(_ settings: SpatialSettings) -> Bool {
        blockers(settings: settings).isEmpty
    }

    /// Exact settings reasons preventing custom HRIR/BRIR playback from
    /// replacing the selected Apple backend. Shared by playback diagnostics
    /// and the settings UI so a fallback is never silent.
    public static func blockers(settings s: SpatialSettings,
                         outputSampleRate: Double? = nil,
                         datasetSampleRate: Double? = nil) -> [String] {
        var reasons: [String] = []
        if !s.enabled { reasons.append("空间音频总开关未开启") }
        if s.layout != .directStereo { reasons.append("渲染模式需为「\(SpatialLayout.directStereo.title)」（当前为「\(s.layout.title)」）") }
        if s.effectiveRoomEnabled { reasons.append("房间/反射已开启（请在「房间」页关闭房间开关）") }
        if s.trackingEnabled { reasons.append("自动头动追踪已开启（请将听者姿态设为「固定正前方」）") }
        if s.manualYawEnabled { reasons.append("手动偏航测试已开启（请将听者姿态设为「固定正前方」）") }
        if s.outputLimiter { reasons.append("Apple Peak Limiter 已开启（开启限幅器会回退到 HRTF HQ）") }
        if let outputSampleRate, let datasetSampleRate, abs(outputSampleRate - datasetSampleRate) >= 0.5 {
            reasons.append(String(format: "HRIR 采样率与输出不匹配（HRIR %.0f Hz，输出 %.0f Hz）", datasetSampleRate, outputSampleRate))
        }
        return reasons
    }

    static func render(_ audio: PreparedAudio, dataset: ReferenceBinauralDataset,
                       headphone: ReferenceBinauralDataset.HeadphoneProfile? = nil,
                       settings: SpatialSettings, protect: Bool = true, cancelled: () -> Bool) throws -> PreparedAudio {
        let format = audio.buffer.format
        guard abs(dataset.sampleRate - format.sampleRate) < 0.5 else {
            throw AudioPipelineError.conversionFailed("HRIR 采样率与输出不匹配")
        }
        let count = Int(audio.buffer.frameLength)
        guard count > 0, Double(count) / format.sampleRate <= 600, format.channelCount == 2,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let source = audio.buffer.floatChannelData else {
            throw AudioPipelineError.conversionFailed("自定义 HRIR 只支持 10 分钟以内的双声道 Float32 本地曲目")
        }
        guard !cancelled() else { throw AudioPipelineError.cancelled }
        // Purely angular reference: no distance/room model is layered on top.
        let angle = settings.sideAzimuthDeg * .pi / 180
        let left = SIMD3<Double>(-sin(angle), 0, -cos(angle))
        let right = SIMD3<Double>(sin(angle), 0, -cos(angle))
        var renderer = try OfflineHRIRRenderer(reference:dataset,left:left,right:right,headphone:headphone,
                                               blockSize: { if case .brir = dataset { return 1024 }; return 256 }())
        let lengthWithTail = count + renderer.tailFrames
        guard lengthWithTail < Int(AVAudioFrameCount.max),
              let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(lengthWithTail)),
              let destination = result.floatChannelData else {
            throw AudioPipelineError.conversionFailed("无法为自定义双耳渲染分配输出缓冲")
        }
        result.frameLength = AVAudioFrameCount(lengthWithTail)
        let n = renderer.blockSize
        var l = Array(repeating: 0.0, count: n), r = l
        var out = Array(repeating: l, count: 4)
        var peak = 0.0
        for start in stride(from: 0, to: lengthWithTail, by: n) {
            guard !cancelled() else { throw AudioPipelineError.cancelled }
            let length = min(n, lengthWithTail - start)
            for j in 0..<n {
                l[j] = start + j < count ? Double(source[0][start + j]) : 0
                r[j] = start + j < count ? Double(source[1][start + j]) : 0
            }
            guard renderer.process(left: l, right: r, outputs: &out) else {
                throw AudioPipelineError.invalidSource
            }
            for j in 0..<length {
                let a = 0.5 * (out[0][j] + out[2][j]), b = 0.5 * (out[1][j] + out[3][j])
                guard abs(a) <= Double(Float.greatestFiniteMagnitude),
                      abs(b) <= Double(Float.greatestFiniteMagnitude) else { throw AudioPipelineError.invalidSource }
                peak = max(peak, max(abs(a), abs(b)))
                destination[0][start + j] = Float(a)
                destination[1][start + j] = Float(b)
            }
        }
        if protect && peak > 1 {
            let gain = Float(1 / peak)
            for i in 0..<lengthWithTail {
                if i % 4096 == 0 && cancelled() { throw AudioPipelineError.cancelled }
                destination[0][i] *= gain
                destination[1][i] *= gain
            }
        }
        return PreparedAudio(buffer: result, analysis: audio.analysis, sourceSampleRate: audio.sourceSampleRate,
            filterInfo: audio.filterInfo, dspStats: audio.dspStats, preparationMs: audio.preparationMs,
            truncatedFrames: audio.truncatedFrames, usesPreparedBinauralBuffer: true)
    }
}
