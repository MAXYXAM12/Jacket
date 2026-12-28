import Foundation
import JacketCore
import AVFoundation

// MARK: - Music Understanding runtime bridge
//
// MusicUnderstanding ships no SDK 26.5 module stub and has no Objective-C entry
// point. These declarations bind the public Swift symbols weakly at link time
// (see Sources/LinkStubs/MusicUnderstanding.tbd), so the same binary works on
// macOS 27 whether built with SDK 26.5 or SDK 27.3, and launches safely on older
// systems where the weak framework is absent.

private struct MULocalTimed { var time: CMTime; var value: Float }

/// Opaque backing for `SessionResult` (native size ~296 B). Its first 16 bytes
/// are the `instrumentActivity` field (`ranges` dict ref at +0, `activity` dict
/// ref at +8), matching the framework getter (`ldp x0, x1, [x20]`).
private struct MURawStorage {
    var f0 = 0, f1 = 0, f2 = 0, f3 = 0, f4 = 0, f5 = 0, f6 = 0, f7 = 0
    var f8 = 0, f9 = 0, f10 = 0, f11 = 0, f12 = 0, f13 = 0, f14 = 0, f15 = 0
    var f16 = 0, f17 = 0, f18 = 0, f19 = 0, f20 = 0, f21 = 0, f22 = 0, f23 = 0
    var f24 = 0, f25 = 0, f26 = 0, f27 = 0, f28 = 0, f29 = 0, f30 = 0, f31 = 0
    var f32 = 0, f33 = 0, f34 = 0, f35 = 0, f36 = 0, f37 = 0, f38 = 0, f39 = 0
    var f40 = 0, f41 = 0, f42 = 0, f43 = 0, f44 = 0, f45 = 0, f46 = 0, f47 = 0
    var f48 = 0, f49 = 0, f50 = 0, f51 = 0, f52 = 0, f53 = 0, f54 = 0, f55 = 0
    var f56 = 0, f57 = 0, f58 = 0, f59 = 0, f60 = 0, f61 = 0, f62 = 0, f63 = 0
    var f64 = 0, f65 = 0, f66 = 0, f67 = 0, f68 = 0, f69 = 0, f70 = 0, f71 = 0
    var f72 = 0, f73 = 0, f74 = 0, f75 = 0, f76 = 0, f77 = 0, f78 = 0, f79 = 0
}

private struct MUResultBox { var storage: MURawStorage }

/// `AnalysisType` is a struct wrapping a single `String` (16 B, stride 16).
private struct MUAnalysisTypeValue: Hashable { var rawValue: String }

/// Opaque stand-in for `MusicUnderstandingSession` (an actor class). Never call
/// ARC dealloc on the last reference under this stand-in type: instances are kept
/// alive until process exit (JacketAnalyzer is a one-job subprocess).
private final class MUSessionBridge {
    @_silgen_name("$s18MusicUnderstanding0aB7SessionC5assetACs8Sendable_So7AVAssetCXc_tYaKcfC")
    static func open(asset: AVAsset) async throws -> MUSessionBridge

    @_silgen_name("$s18MusicUnderstanding0aB7SessionC7analyze3forAC0C6ResultVShyAA12AnalysisTypeVG_tYaKFTj")
    func analyze(_ types: Set<MUAnalysisTypeValue>) async throws -> MUResultBox

    @_silgen_name("$s18MusicUnderstanding0aB7SessionC6cancelyyYaFTj")
    func cancelAnalysis() async
}

private enum MUSessionKeepAlive {
    private static var items: [AnyObject] = []
    private static let lock = NSLock()
    static func retain(_ session: AnyObject) {
        lock.lock(); defer { lock.unlock() }
        items.append(session)
    }
}

extension MusicGuidance {
    static func analyze(_ url: URL) async -> MusicGuidance {
        guard #available(macOS 27, *), MusicUnderstandingAvailability.isSupported else {
            return .init(status: "当前系统不支持 Music Understanding（需要 macOS 27 及以上），沿用纯 DSP")
        }
        do {
            var tempURL: URL? = nil
            defer { if let t = tempURL { try? FileManager.default.removeItem(at: t) } }
            let session: MUSessionBridge
            do {
                session = try await MUSessionBridge.open(asset: AVURLAsset(url: url))
            } catch {
                // Asset-based init may reject certain containers/codecs; convert to local PCM CAF and retry.
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Jacket-MU-\(UUID().uuidString).caf")
                do {
                    try convertToLocalPCM(input: url, output: temp)
                    session = try await MUSessionBridge.open(asset: AVURLAsset(url: temp))
                    tempURL = temp
                } catch {
                    try? FileManager.default.removeItem(at: temp)
                    throw error
                }
            }
            MUSessionKeepAlive.retain(session)
            let types = Set([MUAnalysisTypeValue(rawValue: "instrumentActivity"),
                             MUAnalysisTypeValue(rawValue: "loudness"),
                             MUAnalysisTypeValue(rawValue: "rhythm")])
            let result = try await withTaskCancellationHandler {
                try await session.analyze(types)
            } onCancel: {
                Task { await session.cancelAnalysis() }
            }
            let (w0, w1) = withUnsafeBytes(of: result.storage) { raw in
                (raw.load(fromByteOffset: 0, as: UInt.self), raw.load(fromByteOffset: 8, as: UInt.self))
            }
            guard w0 != 0, w1 != 0 else { return .init(status: "没有乐器活动数据，沿用纯 DSP") }
            let raw0 = UnsafeRawPointer(bitPattern: w0)!
            let raw1 = UnsafeRawPointer(bitPattern: w1)!
            var vocal: [Sample] = [], drum: [Sample] = [], bass: [Sample] = []
            do {
                // Retain once for the unretained pointer-to-Dictionary view; inner scope releases it.
                _ = Unmanaged<AnyObject>.fromOpaque(raw1).retain()
                let activity: [String: [MULocalTimed]] = unsafeBitCast(raw1, to: [String: [MULocalTimed]].self)
                func points(_ key: String) -> [Sample] {
                    (activity[key] ?? []).map { Sample(CMTimeGetSeconds($0.time), $0.value) }
                }
                vocal = points("vocal")
                drum = points("drum")
                bass = points("bass")
            }
            // Release the +1 dictionary references owned by the raw SessionResult bytes.
            Unmanaged<AnyObject>.fromOpaque(raw1).release()
            Unmanaged<AnyObject>.fromOpaque(raw0).release()
            if vocal.isEmpty && drum.isEmpty && bass.isEmpty { return .init(status: "无可用活动曲线，沿用纯 DSP") }
            return .init(vocal: vocal, drum: drum, bass: bass, status: "Apple 音乐分析")
        } catch {
            return .init(status: "Apple 音乐分析不可用，沿用纯 DSP（\(String(describing: error))）")
        }
    }
}

private func convertToLocalPCM(input: URL, output: URL) throws {
    let src = try AVAudioFile(forReading: input)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: src.processingFormat.sampleRate,
        AVNumberOfChannelsKey: src.processingFormat.channelCount,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false
    ]
    let dst = try AVAudioFile(forWriting: output, settings: settings)
    while src.framePosition < src.length {
        guard let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: 32768) else { break }
        try src.read(into: buf)
        if buf.frameLength == 0 { break }
        try dst.write(from: buf)
    }
}
