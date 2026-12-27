import AVFoundation
import Foundation

/// A static, non-dynamic gain calculated *after* spatial preparation. Summing
/// source peaks is conservative for a unit-gain mix. A reserve covers unknown
/// HRTF filter gain, but this is NOT a final-output clipping guarantee.
public enum SpatialHeadroom {
    public static func gain(channels: SpatialChannels, original: AVAudioPCMBuffer,
                            ceilingDb: Double, programFrames: Int? = nil, isCancelled: () -> Bool = { false }) -> Float {
        let reserveDb = channels.layout == .crossfeed ? 0.0 : 6.0
        let ceiling = pow(10.0, (ceilingDb - reserveDb) / 20)
        var peakSum = 0.0
        var scratch = [Double](repeating: 0, count: 4096)
        let prepared = channels.buffers + (channels.lateBed.map { [$0] } ?? []) + (channels.routed.isEmpty ? (channels.stereoBuffer.map { [$0] } ?? []) : channels.routed)
        for buffer in prepared.isEmpty ? [original] : prepared {
            guard let samples = buffer.floatChannelData else { return 0 }
            for ch in 0..<Int(buffer.format.channelCount) {
                var meter = TruePeakMeter()
                let frames = min(Int(buffer.frameLength),programFrames ?? Int.max)
                for offset in stride(from: 0, to: frames, by: scratch.count) {
                    if isCancelled() { return 0 }
                    let count = min(scratch.count, frames - offset)
                    for i in 0..<count { scratch[i] = Double(samples[ch][offset + i]) }
                    scratch.withUnsafeBufferPointer {
                        meter.append(UnsafeBufferPointer(start: $0.baseAddress!, count: count))
                    }
                }
                let peak = meter.finishedPeak()
                if channels.layout == .crossfeed {
                    peakSum = max(peakSum, peak)
                } else {
                    peakSum += peak
                }
            }
        }
        guard peakSum.isFinite else { return 0 }
        return Float(peakSum > ceiling ? ceiling / peakSum : 1)
    }
}
