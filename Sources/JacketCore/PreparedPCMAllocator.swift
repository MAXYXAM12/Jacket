import AVFAudio
import Foundation

/// Opted into by the long, windowed preparation path only. Each plane stays
/// in one planar mapping, keeping compatibility with prepared-buffer views.
public enum PreparedPCMAllocator {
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
