import AVFAudio
import Foundation
import JacketCore

func checkMappedPCMReference() throws {
    let rate = 48_000.0
    let frames: AVAudioFrameCount = 32_768
    let format = AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
    let slice = try autoreleasepool { () throws -> AVAudioPCMBuffer in
        let parent = try require(PreparedPCMAllocator.make(format,frames:frames,diskBacked:true), "file-backed PCM")
        try expect(parent.frameCapacity == frames && parent.frameLength == frames, "mapped frame capacity")
        let data = try require(parent.floatChannelData, "mapped plane pointers")
        for i in 0..<Int(frames) {
            try expect(data[0][i] == 0 && data[1][i] == 0, "mapped PCM pre-zeroed")
            data[0][i] = Float(i) / 65_536
            data[1][i] = -data[0][i]
        }
        return try require(PCMWindow.view(parent,start:123,end:371), "mapped slice")
    }
    // After the parent's local scope and autorelease pool end, the view must
    // still own both the mapping and the descriptor needed to read its planes.
    let planes = try require(slice.floatChannelData, "mapped slice planes")
    try expect(slice.frameLength == 248 && planes[0][0] == Float(123)/65_536 &&
               planes[1][247] == -Float(370)/65_536, "mapped slice frame and plane identity")
    print("PASS file-backed planar PCM allocation and slice")
}
