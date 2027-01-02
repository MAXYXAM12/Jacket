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
        if rate == 48000 || rate == 96000 {
            let input = dir.appendingPathComponent("input-\(Int(rate)).caf")
            do {
                let f = try AVAudioFile(forWriting:input,settings:fmt.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
                try f.write(from:src)
            }
            let dest = dir.appendingPathComponent("output-\(Int(rate)).wav")
            let result = try await SpatialWAVExport.write(source:input,to:dest,settings:SpatialExportSettings(spatial:s))
            try expect(result.samplePeak > 0 && !result.usedCustomRenderer && result.frames == Int64(n),"Apple HQ offline export")
            print("Next HQ export",rate,result.frames,result.samplePeak)
            let file = try AVAudioFile(forReading: dest)
            let buf = try require(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(n)),"read back HQ")
            try file.read(into:buf)
            let pcm = try require(buf.floatChannelData,"read back planes")
            try expect(Int(buf.frameLength) == n && file.processingFormat.sampleRate == rate,"HQ export rate and duration")
            for hz in [100.0,1500.0] {
                var power = 0.0
                for channel in 0..<2 {
                    var re = 0.0, im = 0.0
                    for i in Int(rate*0.1)..<Int(rate*0.5) {
                        let phase = 2*Double.pi*hz*Double(i)/rate
                        let value = Double(pcm[channel][i])
                        re += value*cos(phase)
                        im += value*sin(phase)
                    }
                    power += re*re + im*im
                }
                let amplitude = sqrt(2*power)/(rate*0.4)
                try expect(amplitude.isFinite && amplitude > 1e-6,"missing test frequency")
                print("Next HQ tone",rate,hz,amplitude)
            }
        }
        for i in 0..<n { x[1][i] = -x[0][i] }
        let anti = try require(SpatialPreprocessor.process(stereo:src,config:config),"anti")
        let null = anti.buffers[0].floatChannelData![0]
        try expect((0..<n).allSatisfy { null[$0] == 0 },"anti-phase rejected")
        try expect(SpatialPreprocessor.process(stereo:src,config:config,isCancelled:{true}) == nil,"cancel")
    }
    var r9 = SpatialSettings()
    r9.activateObjectScene()
    let saved = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(r9))
    try expect(saved.usesObjectScene && saved.effectiveBackend == .hrtfHQ,"object preset")
    try expect(saved.requiresPreparation(comparedTo:s),"distinct R10 cache")
    var changed = saved
    changed.experiments.objectSpread = 0
    try expect(changed.requiresPreparation(comparedTo:saved),"R9 width invalidation")
    for rate in [48000,96000] {
        let input = dir.appendingPathComponent("input-\(rate).caf")
        let dest = dir.appendingPathComponent("R9-\(rate).wav")
        let options = SpatialExportSettings(spatial:saved)
        let prepared = try await SpatialWAVExport.prepare(input,settings:options)
        try expect(prepared.usesPreparedBinauralBuffer && prepared.spatial == nil,"pre-render exactly once")
        let result = try await SpatialWAVExport.write(source:input,to:dest,settings:options)
        try expect(result.samplePeak>0 && !result.usedCustomRenderer,"Apple HQ objects")
        let file = try AVAudioFile(forReading:dest)
        let out = try require(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:prepared.buffer.frameLength),"read R9")
        try file.read(into:out)
        try expect(out.frameLength==prepared.buffer.frameLength && file.processingFormat.sampleRate==Double(rate),"R9 length")
        var peak:Float = 0
        for c in 0..<2 {
            let a = prepared.buffer.floatChannelData![c], b = out.floatChannelData![c]
            for i in 0..<Int(out.frameLength) { peak = max(peak,abs(a[i]-b[i])) }
        }
        print("R9CHECK playback/export",rate,peak)
        try expect(peak<1e-5,"R9 offline repeatability")
    }
    if let study = ProcessInfo.processInfo.environment["JACKET_R11_STUDY"] { try await checkR11(study) }
    print("PASS Next R10 and R9 objects")
}
