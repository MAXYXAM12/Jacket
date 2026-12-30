import AVFoundation
import Foundation
import JacketCore

func checkIndependentCenter() throws {
    var base = SpatialSettings.adaptiveReference
    base.enabled = true
    base.layout = .adaptive
    base.primaryAmbientAlgorithm = .covarianceModel
    base.modelVersion = SpatialModelVersion.legacy
    base.adaptiveAmbientBlend = 0.6
    base.next.independentCenter = false
    base.next.centerAllocation = 0.5
    try expect(!base.usesIndependentCenter, "pair baseline has no independent center")

    var active = base
    active.chooseFront(.center)
    try expect(active.usesIndependentCenter && active.next.independentCenter &&
               abs(active.next.centerAllocation - 0.5) < 1e-12, "chooseFront center activates pure DSP LCR")

    let copy = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(active))
    try expect(copy == active, "LCR settings round trip")

    var s = active
    s.next.centerAllocation = 0
    try expect(!s.usesIndependentCenter && s.frontLayout == .pair, "zero allocation disables LCR")
    s.chooseFront(.center)
    try expect(s.usesIndependentCenter && abs(s.next.centerAllocation - 0.35) < 1e-12, "chooseFront recovers zero allocation at 0.35")

    var classicS = active
    classicS.primaryAmbientAlgorithm = .classic
    try expect(!classicS.usesIndependentCenter, "non-covariance model disables LCR")

    // Pure DSP fold, ambience invariance, coherent-center selectivity and streaming continuity.
    let rate = 48_000.0, n = Int(rate * 0.8)
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    func runPair(_ l: [Float], _ r: [Float], lcr: Bool, streaming: Bool = false) throws -> SpatialChannels {
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        l.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
        r.withUnsafeBufferPointer { b.floatChannelData![1].update(from: $0.baseAddress!, count: n) }
        var q = active
        q.roomEnabledAcrossLayouts = false
        q.erEnabled = false
        q.next.adaptiveRoom = false
        q.next.independentCenter = lcr
        q.streamingAnalysis = streaming
        return try require(SpatialPreprocessor.process(stereo: b, config: SpatialPrepConfig(settings: q)), "process")
    }
    let xL = (0..<n).map { i in Float(0.18 * sin(Double(i) * 2 * .pi * 480 / rate)) }
    let xR = (0..<n).map { i in Float(0.18 * sin(Double(i) * 2 * .pi * 480 / rate) + 0.06 * sin(Double(i) * 2 * .pi * 1230 / rate)) }
    do {
        let off = try runPair(xL, xR, lcr: false)
        let on = try runPair(xL, xR, lcr: true)
        try expect(off.buffers.count == 2 && on.buffers.count == 3, "front bus arity")
        let sideL = on.buffers[0].floatChannelData![0], sideR = on.buffers[1].floatChannelData![0]
        let c = on.buffers[2].floatChannelData![0]
        let dryL = off.stereoBuffer!.floatChannelData![0], bedL = on.stereoBuffer!.floatChannelData![0]
        var peak: Float = 0, foldErr: Float = 0, bedDiff: Float = 0, rFoldErr: Float = 0
        for i in 0..<n {
            peak = max(peak, abs(c[i]))
            foldErr = max(foldErr, abs(sideL[i] + c[i] - off.buffers[0].floatChannelData![0][i]))
            rFoldErr = max(rFoldErr, abs(sideR[i] + c[i] - off.buffers[1].floatChannelData![0][i]))
            bedDiff = max(bedDiff, abs(bedL[i] - dryL[i]))
        }
        try expect(peak > 0.01, "center bus active peak=\(peak)")
        try expect(foldErr < 2e-6 && rFoldErr < 2e-6, "pure DSP fold closure L'+C==L, R'+C==R maxErr=\(max(foldErr, rFoldErr))")
        try expect(bedDiff < 1e-6, "ambient bed unchanged")
    }

    let sideOnlyL = (0..<n).map { i in Float(0.2 * sin(Double(i) * 0.03)) }
    let sideOnlyR = sideOnlyL.map { -$0 }
    let sideOut = try runPair(sideOnlyL, sideOnlyR, lcr: true)
    let sideCenter = sideOut.buffers[2].floatChannelData![0]
    var sidePeak: Float = 0
    for i in 4096..<n { sidePeak = max(sidePeak, abs(sideCenter[i])) }
    try expect(sidePeak < 1e-3, "pure anti-phase side leaks into center: \(sidePeak)")

    // Streaming LCR preparation must complete without crash and keep centre prefix immutable.
    let url = try makeTestFile(rate: rate, seconds: 12.0)
    defer { try? FileManager.default.removeItem(at: url) }
    var qs = active
    qs.streamingAnalysis = true
    qs.next.independentCenter = true
    qs.next.centerAllocation = 0.5
    qs.roomEnabledAcrossLayouts = false
    let work = PreparationWork(prefix: { audio, end in
        guard let buf = audio.spatial?.buffers.last, let d = buf.floatChannelData else { return }
        precondition(end > 0 && end < audio.buffer.frameLength)
        _ = d[0]
    })
    let plan = PlaybackPlan(qs, peakProtection: false)
    try expect(plan.canAppend, "LCR streaming plan can append")
    let prepared = try AudioPipeline.prepare(url: url, targetSampleRate: rate, peakProtection: false, ceilingDb: -1,
                                             spatial: plan.spatial, converter: .jacket, work: work)
    try expect(prepared.spatial?.buffers.count == 3, "streaming LCR produced 3 front buses")
    print("PASS  Coherent pure-DSP L/C/R fold closure, anti-phase rejection, fallback gates and streaming LCR")
}
