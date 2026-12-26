import Foundation
import AVFoundation
import JacketCore

@MainActor
func checkLibrarySources() async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.standardizedFileURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let db = temp.appendingPathComponent("Test.json")
    let a = temp.appendingPathComponent("Music")
    let b = temp.appendingPathComponent("Music-2")
    let child = a.appendingPathComponent("唱片")
    let offline = temp.appendingPathComponent("Offline")
    for dir in [child,b] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    let single = a.appendingPathComponent("single.wav")
    let nested = child.appendingPathComponent("nested.wav")
    let sibling = b.appendingPathComponent("sibling.wav")
    let seed = try makeTestFile(rate:44100,seconds:0.1)
    defer { try? fm.removeItem(at:seed) }
    for file in [single,nested,sibling,a.appendingPathComponent("root.wav")] {
        try fm.copyItem(at:seed,to:file)
    }
    let store = LibraryStore(storageURL: db)
    async let first: Void = store.importFiles([a,child,single,single,db])
    async let second: Void = store.importFolder(b)
    _ = await (first,second)
    try expect(store.tracks.count == 4 && store.folders.count == 3, "batch or concurrent import lost")
    let song = try require(store.tracks.first { $0.path == sibling.path }, "missing sibling")
    store.toggleFavorite(song)
    store.recordPlay(trackID:song.id,seconds:20)
    await store.importFiles([a,b,child])
    try expect(store.statusMessage?.contains("新增 0") == true, "duplicate accounting")
    try fm.moveItem(at:b,to:offline)
    await store.rescanFolders(silent:true)
    try expect(store.incompleteFolders.contains(b.path) && store.tracks.count == 4, "offline deletion")
    try fm.moveItem(at:offline,to:b)
    await store.rescanFolders()
    try expect(store.incompleteFolders.isEmpty, "reconnect")
    // Same-volume rename must retain the persistent track identity and history.
    let renamed = b.appendingPathComponent("renamed.wav")
    try fm.moveItem(at:sibling,to:renamed)
    await store.rescanFolders()
    let moved = try require(store.tracks.first { $0.path == renamed.path }, "renamed file not indexed")
    try expect(moved.id == song.id && moved.isFavorite && store.playCount(for:moved) == 1,"rename lost identity")
    try fm.moveItem(at:renamed,to:sibling)
    await store.rescanFolders()
    let session = PlayEvent(trackID:song.id,seconds:12)
    store.recordSession(session)
    var later = session
    later.seconds = 20
    store.recordSession(later)
    store.recordSession(later)
    try expect(store.playCount(for:song) == 2 && store.playEvents.filter { $0.id == session.id }.count == 1,
               "pause/resume inflated play count")
    try expect(store.playEvents.first { $0.id == session.id }?.seconds == 20, "session duration")
    store.flushPersistence()
    let reloaded = LibraryStore(storageURL:db)
    reloaded.removeFolder(a.path)
    try expect(Set(reloaded.tracks.map(\.path)) == Set([single.path,nested.path,sibling.path]), "overlap deletion")
    try expect(reloaded.tracks.contains { $0.id == song.id && $0.isFavorite } && reloaded.playCount(for:song) == 2, "lost history")
    try fm.removeItem(at:nested)
    await reloaded.rescanFolders()
    try expect(reloaded.tracks.count == 2 && fm.fileExists(atPath:single.path), "online deletion")
    reloaded.removeSingle(single.path)
    try expect(reloaded.tracks.count == 1 && fm.fileExists(atPath:single.path), "single removal")
    // Explicitly indexed single-file updates must be rescanned even without a folder source.
    let singles = LibraryStore(storageURL:temp.appendingPathComponent("Singles.json"))
    await singles.importFiles([sibling])
    let oldID = try require(singles.tracks.first, "single").id
    let file = try makeTestFile(rate:48000,seconds:0.2)
    defer { try? fm.removeItem(at:file) }
    try fm.removeItem(at:sibling)
    try fm.copyItem(at:file,to:sibling)
    await singles.rescanFolders()
    try expect(singles.tracks.first?.id == oldID && singles.tracks.first?.sampleRate == 48000,"single refresh id=\(String(describing: singles.tracks.first?.id)) rate=\(String(describing: singles.tracks.first?.sampleRate)) status=\(singles.statusMessage ?? "-")")
    print("PASS  library queue, nested roots, offline recovery, rename identity, sessions, single-file refresh and persistence")
}

func checkClockConversion() throws {
    for fs in [44100.0, 48000, 88200, 96000, 176400, 192000] {
        try expect(AudioPipeline.canUseFixed96(fs), "missing clock")
        let count = 12289
        let left = (0..<count).map { 0.25 * sin(2 * Double.pi * 1000 * Double($0) / fs) }
        var right = [Double](repeating:0,count:count)
        right[0] = 0.2
        right[147*32] = 1
        right[count-1] = -0.25
        for method in [DesignMethod.kaiser, .apodizing, .gaussian] {
            let spec = FilterDesignSpec(designMethod:method)
            let (pcm, designed) = try PolyphaseResampler.renderFloat64(channels:[left,right],inputRate:fs,
                outputRate:96000,filter:spec.resolvedFilter,designSpec:spec)
            if fs == 96000 {
                try expect(designed == nil && pcm == [left,right], "96 kHz not bypassed")
                continue
            }
            let k = try require(designed,"absent rational kernel")
            let response = FilterDesign.measure(kernel:k,spec:spec)
            try expect(response.frequenciesHz.last == 48000 && response.meets(spec), "prototype or display error")
            let stream = PolyphaseResampler.PolyphaseStreamRenderer(kernel:k,channelCount:2)
            var out = [[Double](),[Double]()]
            var pos = 0
            for n in [1,2,3,117,147,1,444,3989,819,1,count] {
                let end = min(count,pos+n)
                let chunk = stream.process([Array(left[pos..<end]),Array(right[pos..<end])])
                for c in 0..<2 { out[c] += chunk[c] }
                pos = end
            }
            let tail = stream.finish()
            for c in 0..<2 {
                out[c] += tail[c]
                try expect(out[c].count == count * 96000 / Int(fs) && pcm[c].count == out[c].count, "length")
                let delta = zip(out[c],pcm[c]).map { abs($0-$1) }.max() ?? 1
                try expect(delta < 1e-11, "chunk mismatch \(fs) \(delta)")
            }
            var err = 0.0
            let omega = 2.0 * Double.pi / 96.0
            for i in 1200..<(out[0].count-1200) {
                let expected = 0.25 * sin(omega * Double(i))
                err = max(err, abs(out[0][i] - expected))
            }
            try expect(err < 1e-6, "1 kHz gain/time error \(err)")
            let peak = out[1].indices.max { abs(out[1][$0]) < abs(out[1][$1]) }!
            let center = Int(Double(147*32)*96000/fs)
            try expect(peak == center, "phase position \(fs)")
            let support = out[1].indices.filter { abs($0-peak)<1000 && abs(out[1][$0]) >= 0.001*abs(out[1][peak]) }
            print(String(format:"PASS  %.0f → 96000 %@ · %d/%d · %d taps/phase · %.2f dB · T60 %.3f / %.3f ms",
                         fs,method.shortName,k.upFactor,k.downFactor,k.info.tapsPerPhase,response.worstStopbandDb,
                         Double(peak-support.first!)/96, Double(support.last!-peak)/96))
        }
    }
    let url = try makeTestFile(rate:44100,seconds:1)
    defer { try? FileManager.default.removeItem(at:url) }
    for mode in SRCMode.allCases {
        let audio = try AudioPipeline.prepare(url:url,targetSampleRate:96000,filter:.parametricKaiser,
            designSpec:.standard,peakProtection:false,ceilingDb:-1,converter:mode)
        try expect(abs(Int(audio.buffer.frameLength)-96000)<=1 && audio.analysis.truePeakDb.isFinite,
                   "PCM duration, \(mode.title) \(audio.buffer.frameLength)")
        print("PASS  44.1 → 96 kHz · \(mode.title) \(audio.buffer.frameLength) frames")
    }
}

/// Compare adaptive direct channels at the same final clock before HRTF.
func checkSpatialOrder() throws {
    let url = try makeTestFile(rate:44100,seconds:2)
    defer { try? FileManager.default.removeItem(at:url) }
    let config = SpatialPrepConfig(settings:.adaptiveReference)
    let native = try AudioPipeline.prepare(url:url,targetSampleRate:44100,peakProtection:false,ceilingDb:-1)
    func direct(_ buffer: AVAudioPCMBuffer) throws -> [[Double]] {
        let scene = try require(SpatialPreprocessor.process(stereo:buffer,config:config),"adaptive process")
        return scene.buffers.prefix(2).map { mono in
            UnsafeBufferPointer(start:mono.floatChannelData![0],count:Int(mono.frameLength)).map(Double.init)
        }
    }
    let low = try direct(native.buffer)
    for rate in [88200.0,96000] {
        let up = try AudioPipeline.prepare(url:url,targetSampleRate:rate,filter:.parametricKaiser,
            designSpec:.standard,peakProtection:false,ceilingDb:-1)
        let before = try direct(up.buffer)
        let after = try PolyphaseResampler.renderFloat64(channels:low,inputRate:44100,outputRate:rate,
            filter:.parametricKaiser,designSpec:.standard).samples
        var power = 0.0, residual = 0.0
        for c in 0..<2 {
            try expect(before[c].count == after[c].count, "order test duration")
            for i in 4096..<(before[c].count-4096) {
                let dx = after[c][i] - before[c][i]
                residual += dx*dx
                power += before[c][i]*before[c][i]
            }
        }
        try expect(power > 0 && residual.isFinite, "invalid order probe")
        print(String(format:"ORDER  %.0f Hz · adaptive direct channel residual %.2f dB relative to SRC-first",rate,10*log10(max(1e-20,residual/power))))
    }
    for method in [DesignMethod.equiripple,.halfband,.apodizing] {
        let spec = FilterDesignSpec(passbandEdgeHz:20000,designMethod:method)
        let start = ProcessInfo.processInfo.systemUptime
        let cold = try require(FilterDesign.verifiedKernel(inputRate:44100,outputRate:88200,spec:spec).kernel,"cold")
        let middle = ProcessInfo.processInfo.systemUptime
        let warm = try require(FilterDesign.verifiedKernel(inputRate:44100,outputRate:88200,spec:spec).kernel,"warm")
        let end = ProcessInfo.processInfo.systemUptime
        try expect(warm.coefficients == cold.coefficients && warm.info.displayName.contains(method.shortName), "cache identity \(warm.info.displayName)")
        print(String(format:"CACHE  %@ · first %.3f ms, repeat %.3f ms",method.shortName,(middle-start)*1000,(end-middle)*1000))
    }
}
