import Foundation
import AVFoundation
@_spi(Validation) import JacketCore

// Only enabled explicitly for the matched macOS study, with synthetic fixture files.
@MainActor func checkR11(_ path:String) async throws {
    let root = URL(fileURLWithPath:path)
    let list = try String(contentsOf:root.appendingPathComponent("cases.txt"),encoding:.utf8)
    let names = ["CIN-1","CTR-1","CTR-2","EXT-1","EXT-2","FID-1","FID-2","OUT-1"]
    var models = [(String,SpatialSettings)]()
    for name in names {
        let url = URL(fileURLWithPath:"Resources/Presets/"+name+".json")
        let preset = try ListeningPreset.imported(Data(contentsOf:url),existing:[])
        let s = preset.spatial
        try expect(s.enabled && s.layout == .adaptive && s.adaptiveAmbientBlend>0,"preset split")
        models.append((name,s))
    }
    var old = SpatialSettings(); old.activateObjectScene()
    var trial = old; trial.experiments.anonymousPair = true; trial.normalize()
    let saved = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(trial))
    try expect(saved.experiments.anonymousPair && saved.requiresPreparation(comparedTo:old),"R11 cache")
    var lcr = SpatialSettings(); lcr.activateNextScene()
    var n = 0
    for line in list.split(separator:"\n") {
        let dir = root.appendingPathComponent(String(line))
        let src = dir.appendingPathComponent("mix.wav")
        let file = try AVAudioFile(forReading:src)
        let buf = try require(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)),"input PCM")
        try file.read(into:buf)
        let frames = Int(buf.frameLength)
        for (name,s) in models {
            try autoreleasepool {
                var direct = [SIMD2<Float>](repeating:.zero,count:frames), captured = 0
                let y = SpatialPreprocessor.process(stereo:buf,config:SpatialPrepConfig(settings:s),probe:{ stage,_,range,planes in
                    if stage=="paPrimaryAfterSplit" {
                        for i in range {direct[i] = SIMD2<Float>(planes[0][i],planes[1][i])}
                        captured += range.count
                    }
                })
                try expect(y != nil && captured==frames,"offline primary tap "+name)
                try direct.withUnsafeBytes{try Data($0).write(to:dir.appendingPathComponent(name))}
            }
        }
        if FileManager.default.fileExists(atPath:dir.appendingPathComponent("export").path) {
            for (name,s) in models + [("R10",lcr),("R9",old),("R11",saved)] {
                let dest = dir.appendingPathComponent(name+".wav")
                let result = try await SpatialWAVExport.write(source:src,to:dest,settings:SpatialExportSettings(spatial:s))
                try expect(result.frames>=Int64(frames) && result.samplePeak>0,"export "+name)
                n += 1
            }
        }
    }
    print("R11CHECK native P/A complete, exports",n)
}
