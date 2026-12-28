import Foundation
import JacketCore
import AVFoundation
#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

extension MusicGuidance {
    static func analyze(_ url: URL) async -> MusicGuidance {
        #if canImport(MusicUnderstanding)
        if #available(macOS 27, *) {
            do {
                let session: MusicUnderstandingSession
                do {
                    session = try await MusicUnderstandingSession(asset: AVURLAsset(url:url))
                } catch MusicUnderstandingError.invalidAsset {
                    let reader = try LocalPCM(url:url)
                    let stream = AsyncStream<AVReadOnlyAudioPCMBuffer>(unfolding: { await reader.next() })
                    session = MusicUnderstandingSession(audioProvider:stream)
                }
                let result = try await withTaskCancellationHandler {
                    try await session.analyze(for: [.instrumentActivity, .loudness, .rhythm])
                } onCancel: { Task { await session.cancel() } }
                guard let a = result.instrumentActivity, !a.activity.isEmpty else {
                    return .init(status: "没有乐器活动数据，沿用纯 DSP")
                }
                func points(_ instrument: InstrumentActivityResult.Instrument) -> [Sample] {
                    (a.activity[instrument] ?? []).map { Sample($0.time.seconds, $0.value) }
                }
                var details = ["已取得乐器活动曲线"]
                if let l = result.loudness?.integrated.value, l.isFinite { details.append(String(format:"%.1f LUFS", l)) }
                if let b = result.rhythm?.beatsPerMinute, b.isFinite { details.append(String(format:"%.0f BPM", b)) }
                let v = points(.vocal), d = points(.drum), b = points(.bass)
                if v.isEmpty && d.isEmpty && b.isEmpty { return .init(status: "无可用活动曲线，沿用纯 DSP") }
                details.append("人声 / 鼓 / 贝斯采样点 " + [v.count, d.count, b.count].map { String($0) }.joined(separator: " / "))
                return .init(vocal:v, drum:d, bass:b, status:details.joined(separator:" · "))
            } catch { return .init(status:"Apple 音乐分析不可用，沿用纯 DSP（\(String(describing:error))）") }
        }
        #endif
        return .init(status:"当前系统或 SDK 不支持音乐分析，沿用纯 DSP")
    }
}
#if canImport(MusicUnderstanding)
@available(macOS 27,*)
private actor LocalPCM {
    private let file: AVAudioFile
    init(url: URL) throws { file = try AVAudioFile(forReading:url) }
    func next() -> AVReadOnlyAudioPCMBuffer? {
        guard !Task.isCancelled, file.framePosition < file.length else { return nil }
        return try? file.read(frameCount:AVAudioFrameCount(min(16384,file.length-file.framePosition)))
    }
}
#endif
