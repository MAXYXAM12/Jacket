import Darwin
import AVFAudio
import Foundation

/// Opted into by the long, windowed preparation path only. Each plane stays
/// in one planar mapping, keeping compatibility with prepared-buffer views.
public enum PreparedPCMAllocator {
    static func cool(_ buffer: AVAudioPCMBuffer, from: Int, to: Int) {
        guard from >= 0, to <= Int(buffer.frameLength), let data = buffer.floatChannelData else { return }
        let page = Int(getpagesize())
        for c in 0..<Int(buffer.format.channelCount) {
            let base = Int(bitPattern:data[c])
            let lo = (base + 4*from + page - 1) / page * page
            let hi = (base + 4*to) / page * page
            if hi > lo, let address = UnsafeMutableRawPointer(bitPattern:lo) {
                // MADV_DONTNEED alone can retain dirty file-backed pages on
                // macOS. Write back and evict complete pages on the producer
                // thread. Never use MS_KILLPAGES: a seek needs exact samples.
                if msync(address,hi-lo,MS_SYNC | MS_INVALIDATE) != 0 {
                    _ = madvise(address,hi-lo,MADV_DONTNEED)
                }
            }
        }
    }

    public static func make(_ format: AVAudioFormat, frames: AVAudioFrameCount,
                     diskBacked: Bool = false) -> AVAudioPCMBuffer? {
        guard diskBacked else { return AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) }
        guard frames > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved, (1...32).contains(Int(format.channelCount)) else { return nil }
        let stride = MemoryLayout<Float>.stride
        let channelBytes = Int(frames) * stride
        guard channelBytes <= Int(UInt32.max),
              let backing = PrivatePCMStorage(bytes: channelBytes * Int(format.channelCount)) else { return nil }
        let descriptor = RetainedPCMBufferList(channels: format.channelCount)
        let list = descriptor.list
        for i in 0..<list.count {
            list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(channelBytes),
                                  mData: backing.base.advanced(by: i * channelBytes))
        }
        guard let result = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer,
            deallocator: { [backing, descriptor] _ in withExtendedLifetime((backing, descriptor)) {} }) else { return nil }
        result.frameLength = frames
        return result
    }
}
