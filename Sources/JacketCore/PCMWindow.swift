import AVFAudio
import Foundation

/// Owns the variable-length descriptor separately from the audio samples.
final class RetainedPCMBufferList {
    let list: UnsafeMutableAudioBufferListPointer

    init(channels: AVAudioChannelCount) {
        list = AudioBufferList.allocate(maximumBuffers: Int(channels))
    }

    deinit { free(list.unsafeMutablePointer) }
}

/// Immutable view into prepared planar Float32 audio. The deallocator holds
/// the original buffer (and its backing allocation) for as long as a player
/// or PHASE stream references this window, including after a track change.
public enum PCMWindow {
    public static func view(_ source: AVAudioPCMBuffer, start: Int = 0, end: Int? = nil, channel: Int? = nil) -> AVAudioPCMBuffer? {
        guard start >= 0, start < Int(source.frameLength) else { return nil }
        let limit = end ?? Int(source.frameLength)
        guard limit > start, limit <= Int(source.frameLength) else { return nil }
        let count = limit-start
        guard count > 0, count <= Int(UInt32.max)/4,
              !source.format.isInterleaved, source.format.commonFormat == .pcmFormatFloat32,
              let data = source.floatChannelData else { return nil }
        let channels = Int(source.format.channelCount)
        if let channel, !(0..<channels).contains(channel) { return nil }
        if start == 0 && limit == Int(source.frameLength) && channel == nil { return source }
        let format = channel == nil ? source.format : AVAudioFormat(standardFormatWithSampleRate:source.format.sampleRate,channels:1)
        guard let format else { return nil }
        let descriptor = RetainedPCMBufferList(channels: format.channelCount)
        let list = descriptor.list
        for i in 0..<list.count {
            list[i] = AudioBuffer(mNumberChannels:1,mDataByteSize:UInt32(count*4),
                                  mData:UnsafeMutableRawPointer(data[channel ?? i].advanced(by:start)))
        }
        guard let result = AVAudioPCMBuffer(pcmFormat:format,bufferListNoCopy:list.unsafePointer,
            deallocator:{ [source, descriptor] _ in withExtendedLifetime((source, descriptor)) {} }) else { return nil }
        result.frameLength = AVAudioFrameCount(count)
        return result
    }
}
