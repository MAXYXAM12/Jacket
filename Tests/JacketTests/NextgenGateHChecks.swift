import AVFoundation
import JacketCore

func checkCombinationGateH() throws {
    let base = SpatialSettings.adaptiveReference
    let modelVersions = [SpatialModelVersion.legacy, SpatialModelVersion.priorAPES, SpatialModelVersion.paramWiener]
    var count = 0

    for mv in modelVersions {
        for parametric in [false, true] {
            var s = base
            s.layout = .adaptive
            s.adaptiveAmbientBlend = 0.85
            s.primaryAmbientAlgorithm = .covarianceModel
            s.next.ambient = .diffuse
            s.modelVersion = mv
            s.experiments.parametricScene = parametric
            s.normalize()

            let roundTrip = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(s))
            try expect(roundTrip == s, "Gate H: preset JSON round trip mismatch for \(mv)")
            let cfg = SpatialPrepConfig(settings: s)
            try expect(cfg.modelVersion == mv, "Gate H: expected active model \(mv), got \(cfg.modelVersion)")
            try expect(cfg.parametricScene == parametric, "Gate H: parametricScene mismatch")
            if cfg != SpatialPrepConfig(settings: base) {
                try expect(s.change(from: base) == .audio, "Gate H: prep-affecting change not classified .audio")
            }
            count += 1
        }
    }

    var nonAdaptive = base
    nonAdaptive.layout = .directStereo
    nonAdaptive.modelVersion = SpatialModelVersion.paramWiener
    var classicAlgo = base
    classicAlgo.layout = .adaptive
    classicAlgo.adaptiveAmbientBlend = 0.8
    classicAlgo.primaryAmbientAlgorithm = .classic
    classicAlgo.modelVersion = SpatialModelVersion.priorAPES
    var zeroBlend = base
    zeroBlend.layout = .adaptive
    zeroBlend.adaptiveAmbientBlend = 0
    zeroBlend.modelVersion = SpatialModelVersion.paramWiener

    for dc in [nonAdaptive, classicAlgo, zeroBlend] {
        let cfg = SpatialPrepConfig(settings: dc)
        try expect(cfg.modelVersion == SpatialModelVersion.legacy, "Gate H modelVersion should normalize to legacy")
        try expect(!cfg.parametricScene || dc.layout == .adaptive, "Gate H parametric scope")
    }

    let rate = 48_000.0, n = 96_000
    guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
        throw CheckError(message: "Gate H format failed")
    }
    func makeInput() -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i)/rate
            b.floatChannelData![0][i] = Float(0.2*sin(2*Double.pi*330*t) + 0.05*sin(2*Double.pi*2100*t))
            b.floatChannelData![1][i] = Float(0.15*sin(2*Double.pi*330*t + 0.2) + 0.06*sin(2*Double.pi*1700*t))
        }
        return b
    }
    func runPCM(_ s: SpatialSettings) -> [[Float]]? {
        guard let out = SpatialPreprocessor.process(stereo: makeInput(), config: SpatialPrepConfig(settings: s)) else { return nil }
        var planes: [[Float]] = []
        for b in out.buffers { if let d = b.floatChannelData { planes.append(Array(UnsafeBufferPointer(start: d[0], count: n))) } }
        if let a = out.stereoBuffer?.floatChannelData {
            planes.append(Array(UnsafeBufferPointer(start: a[0], count: n)))
            planes.append(Array(UnsafeBufferPointer(start: a[1], count: n)))
        }
        return planes
    }

    var legacyDirect = SpatialSettings.modeDefaults(.directStereo)
    legacyDirect.modelVersion = SpatialModelVersion.legacy
    var v2Direct = legacyDirect
    v2Direct.modelVersion = SpatialModelVersion.paramWiener
    v2Direct.experiments.parametricScene = true
    guard let pLegacy = runPCM(legacyDirect), let pV2 = runPCM(v2Direct) else {
        throw CheckError(message: "Gate H: directStereo PCM preparation failed")
    }
    try expect(pLegacy.count == pV2.count, "Gate H: directStereo bus count changed")
    for i in 0..<pLegacy.count {
        try expect(pLegacy[i].elementsEqual(pV2[i], by: { $0.bitPattern == $1.bitPattern }), "Gate H: non-adaptive layout changed PCM")
    }

    let choices = SpatialModelVersion.selectable
    try expect(choices == [SpatialModelVersion.legacy, SpatialModelVersion.paramWiener, SpatialModelVersion.priorAPES], "P/A model list")
    for choice in choices {
        var s = base
        s.selectPAModel(choice)
        try expect(s.primaryAmbientAlgorithm == .covarianceModel && s.effectiveModelVersion == choice, "selectPAModel")
    }

    var test = base
    test.roomEnabledAcrossLayouts = false
    test.erEnabled = false
    test.selectPAModel(SpatialModelVersion.priorAPES)
    test.primaryImagePreservation = 0
    let initial = try require(runPCM(test), "APES baseline")
    test.primaryImagePreservation = 1
    let protected = try require(runPCM(test), "APES preservation")
    try expect(initial != protected, "APES ignored image preservation")

    test.selectPAModel(SpatialModelVersion.paramWiener)
    test.primaryImagePreservation = 0.35
    try expect(!test.canAdjustPAImage && !SpatialQuickControl.primary.isActive(in: test, effective: SpatialPrepConfig(settings: test)),
               "inactive P2 image control exposed")
    let p2a = try require(runPCM(test), "P2 baseline")
    test.primaryStatisticalShrinkage = 0.9
    let p2b = try require(runPCM(test), "P2 shrinkage")
    try expect(p2a != p2b && p2b.allSatisfy { $0.allSatisfy { $0.isFinite } }, "P2 statistical shrinkage missing from PCM")

    for mv in [SpatialModelVersion.legacy, SpatialModelVersion.priorAPES, SpatialModelVersion.paramWiener] {
        var s = base
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.modelVersion = mv
        guard let pcm = runPCM(s) else { throw CheckError(message: "Gate H: adaptive \(mv) nil") }
        for plane in pcm { try expect(plane.allSatisfy { $0.isFinite }, "Gate H: non-finite PCM") }
    }
    print("PASS Gate H surviving P/A versions, flags, deactivation, PCM and parameter effects (\(count) combos)")
    try checkParametricWienerP2Integration()
}
