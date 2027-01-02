import AVFoundation
import Foundation
@_spi(Validation) import JacketCore

@MainActor func checkNextScene() async throws {
    try expect(NextModelValidation.validate(),"R9 inference and MNMF disagree with NumPy")
    var s = SpatialSettings()
    s.activateNextScene()
    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SpatialSettings.self,from:data)
    try expect(decoded.usesNextScene && decoded.effectiveBackend == .hrtfHQ, "Next HQ preset round trip")
    let config = SpatialPrepConfig(settings:decoded)
    try expect(config.nextMix == 0.6 && !config.streaming, "Next file route")
    var legacy = s
    legacy.experiments.nextScene = false
    try expect(legacy.requiresPreparation(comparedTo:s), "M/S reprepare")
    legacy.selectLayout(.adaptive)
    try expect(SpatialPrepConfig(settings:legacy).nextMix == nil, "P/A must remain separate")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:dir) }
    for rate in [44100.0,48000.0,96000.0,192000.0] {
        let n = Int(rate*0.55)+37
        let fmt = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let src = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(n)),"input")
        src.frameLength = AVAudioFrameCount(n)
        let x = try require(src.floatChannelData,"planes")
        for i in 0..<n {
            let t = Double(i)*2*Double.pi/rate
            let bass = Float(0.06*sin(100*t))
            let main = Float(0.08*sin(1500*t))
            x[0][i] = main + bass
            x[1][i] = main - bass
        }
        let y = try require(SpatialPreprocessor.process(stereo:src,config:config),"Next PCM")
        try expect(y.buffers.count == 3,"LCR")
        let c = y.buffers[0].floatChannelData![0]
        let l = y.buffers[1].floatChannelData![0]
        let r = y.buffers[2].floatChannelData![0]
        var error: Float = 0
        var center: Float = 0
        for i in 0..<n {
            let q = c[i] / Float(2.0).squareRoot()
            error = max(error,abs(l[i]+q-x[0][i]),abs(r[i]+q-x[1][i]))
            center = max(center,abs(c[i]))
        }
        try expect(error < 0.000001 && center > 0.01,"LCR reconstruction and active center")
        print("Next R10",rate,"remix",error,"center",center)
        if rate == 48000 {
            let input = dir.appendingPathComponent("input.caf")
            do {
                let f = try AVAudioFile(forWriting:input,settings:fmt.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
                try f.write(from:src)
            }
            let dest = dir.appendingPathComponent("output.wav")
            let result = try await SpatialWAVExport.write(source:input,to:dest,settings:SpatialExportSettings(spatial:s))
            try expect(result.samplePeak > 0 && !result.usedCustomRenderer && result.frames == Int64(n),"Apple HQ offline export")
            print("Next HQ export",result.frames,result.samplePeak)
        }
        for i in 0..<n { x[1][i] = -x[0][i] }
        let anti = try require(SpatialPreprocessor.process(stereo:src,config:config),"anti")
        let null = anti.buffers[0].floatChannelData![0]
        try expect((0..<n).allSatisfy { null[$0] == 0 },"anti-phase rejected")
        try expect(SpatialPreprocessor.process(stereo:src,config:config,isCancelled:{true}) == nil,"cancel")
    }
    print("PASS Next R10")
}
