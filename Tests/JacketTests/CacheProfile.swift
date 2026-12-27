import AVFAudio
import Darwin
import Foundation
import JacketCore

/// Start a new process per duration so ru_maxrss is comparable. Simulate
/// immediate consumption, not physical playback or Core Audio scheduling.
func profileCache(seconds: Int) throws {
    guard [60,300,3600].contains(seconds) else { throw AudioPipelineError.invalidSource }
    let temp = FileManager.default.temporaryDirectory
    let space = try FileManager.default.attributesOfFileSystem(forPath:temp.path)
    let free = (space[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    let required = Int64(seconds) * (48_000*2 + 96_000*19) * 4
    guard free > required + 4*1024*1024*1024 else {
        throw AudioPipelineError.conversionFailed("Insufficient temporary space for the M5 cache profile")
    }
    let url = temp.appendingPathComponent(UUID().uuidString+".caf")
    defer { try? FileManager.default.removeItem(at:url) }
    let fmt = AudioPipeline.makeOutputFormat(targetSampleRate:48_000)
    do {
        var settings = fmt.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        let b = try require(AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:48000),"cache fixture")
        let d = try require(b.floatChannelData,"stereo fixture")
        b.frameLength = b.frameCapacity
        for i in 0..<48000 {
            let t = 2.0*Double.pi*Double(i)/48000
            d[0][i] = Float(0.13*cos(180*t)+0.06*sin(843*t))
            d[1][i] = Float(0.13*cos(180*t)+0.06*sin(991*t))
        }
        for _ in 0..<seconds { try file.write(from:b) }
    }
    let preset = URL(fileURLWithPath:"Experiments/014/Presets/M5.json")
    var s = try ListeningPreset.imported(Data(contentsOf:preset),existing:[]).spatial
    s.streamingAnalysis = true
    let start = ProcessInfo.processInfo.systemUptime
    var count = 0, reference = [Float]()
    func stats(_ n: Int) {
        var res = rusage()
        getrusage(RUSAGE_SELF,&res)
        print(seconds,n/96000,ProcessInfo.processInfo.systemUptime-start,res.ru_maxrss/1048576,"MiB peak RSS")
        fflush(stdout)
    }
    let gate = StreamingDecodeGate(leadSeconds:12)
    let work = PreparationWork(expectsMusic:false,prefix:{ audio,n in
        gate.orient(to:Double(n)/96000)
        if count == 0, let ptr = audio.spatial?.buffers.first?.floatChannelData?[0] {
            reference = Array(UnsafeBufferPointer(start:ptr,count:min(65536,n)))
        }
        count += 1
        if count == 1 || count%5 == 0 { stats(n) }
    },streamingGate:gate)
    let audio = try AudioPipeline.prepare(url:url,targetSampleRate:96000,filter:FilterDesignSpec.standard.resolvedFilter,
        designSpec:.standard,peakProtection:false,ceilingDb:-1,spatial:SpatialPrepConfig(settings:s),work:work)
    let ptr = try require(audio.spatial?.buffers.first?.floatChannelData?[0],"front left")
    try expect(!reference.isEmpty && reference.elementsEqual(UnsafeBufferPointer(start:ptr,count:reference.count)),
               "earlier pages must be unchanged after eviction")
    stats(Int(audio.buffer.frameLength))
}
