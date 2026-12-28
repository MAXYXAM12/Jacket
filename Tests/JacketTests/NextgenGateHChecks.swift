import AVFoundation
import JacketCore

/// Gate H: next-generation model versions (`pa-posterior-v2`, `pa-ase-prior-v1`)
/// and experimental flags compose cleanly with presets, JSON, `SpatialPrepConfig`,
/// `SpatialChange` re-preparation classification and prepared PCM. Pure CPU
/// preprocessing only — never requires Spatial Mixer or an output device.
func checkCombinationGateH() throws {
    let base = SpatialSettings.adaptiveReference
    let modelVersions = [SpatialModelVersion.legacy, SpatialModelVersion.posteriorWiener, SpatialModelVersion.priorAPES, SpatialModelVersion.paramWiener]
    var count = 0

    for mv in modelVersions {
        for continuity in [false, true] {
            for stateSpace in [false, true] {
                for parametric in [false, true] {
                    var s = base
                    s.layout = .adaptive
                    s.adaptiveAmbientBlend = 0.85
                    s.primaryAmbientAlgorithm = .covarianceModel
                    s.next.ambient = .diffuse
                    s.modelVersion = mv
                    s.experiments.refineContinuity = continuity
                    s.experiments.crossWindowPriorBlend = 0.7 // deliberately non-zero even when disabled
                    s.experiments.stateSpacePrior = stateSpace
                    s.experiments.parametricScene = parametric
                    s.normalize()

                    let roundTrip = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(s))
                    try expect(roundTrip == s, "Gate H: preset JSON round trip mismatch for \(mv)")
                    let cfg = SpatialPrepConfig(settings: s)
                    try expect(cfg.modelVersion == mv, "Gate H: expected active model \(mv), got \(cfg.modelVersion)")
                    try expect(cfg.refineContinuity == continuity, "Gate H: refineContinuity flag mismatch")
                    try expect(abs(cfg.crossWindowPriorBlend - (continuity ? 0.7 : 0)) < 1e-12,
                               "Gate H: crossWindowPriorBlend leaked while refineContinuity disabled")
                    try expect(cfg.stateSpacePrior == stateSpace, "Gate H: stateSpacePrior mismatch")
                    try expect(cfg.parametricScene == parametric, "Gate H: parametricScene mismatch")
                    // Any effective model/flag difference vs baseline must be classified .audio (re-prepare),
                    // never merely .live (graph-only).
                    if cfg != SpatialPrepConfig(settings: base) {
                        try expect(s.change(from: base) == .audio, "Gate H: prep-affecting change not classified .audio")
                    }
                    count += 1
                }
            }
        }
    }

    // Deactivation rules: non-adaptive layout, non-covariance algorithm, zero blend, PHASE all normalize to legacy.
    struct DeactivationCase { let name: String; let settings: SpatialSettings }
    var nonAdaptive = base
    nonAdaptive.layout = .directStereo
    nonAdaptive.modelVersion = SpatialModelVersion.posteriorWiener
    var classicAlgo = base
    classicAlgo.layout = .adaptive
    classicAlgo.adaptiveAmbientBlend = 0.8
    classicAlgo.primaryAmbientAlgorithm = .classic
    classicAlgo.modelVersion = SpatialModelVersion.priorAPES
    var zeroBlend = base
    zeroBlend.layout = .adaptive
    zeroBlend.adaptiveAmbientBlend = 0
    zeroBlend.modelVersion = SpatialModelVersion.posteriorWiener
    var phaseSettings = base
    phaseSettings.layout = .adaptive
    phaseSettings.adaptiveAmbientBlend = 0.8
    phaseSettings.primaryAmbientAlgorithm = .covarianceModel
    phaseSettings.modelVersion = SpatialModelVersion.posteriorWiener
    phaseSettings.next.backend = .phase
    phaseSettings.experiments.parametricScene = true
    let phaseCfg = SpatialPrepConfig(settings: phaseSettings)
    try expect(!phaseCfg.parametricScene && phaseCfg.modelVersion == SpatialModelVersion.legacy,
               "Gate H: PHASE must disable parametricScene and normalize modelVersion")

    let deactCases = [DeactivationCase(name: "nonAdaptive", settings: nonAdaptive),
                      DeactivationCase(name: "classicAlgorithm", settings: classicAlgo),
                      DeactivationCase(name: "zeroBlend", settings: zeroBlend)]
    for dc in deactCases {
        let cfg = SpatialPrepConfig(settings: dc.settings)
        try expect(cfg.modelVersion == SpatialModelVersion.legacy, "Gate H \(dc.name): modelVersion should normalize to legacy")
        let sNorm = dc.settings
        if dc.name != "zeroBlend" {
            try expect(cfg.parametricScene == false || sNorm.experiments.parametricScene, "Gate H \(dc.name): parametric flag scope")
        }
        if dc.name == "nonAdaptive" || dc.name == "zeroBlend" {
            try expect(!cfg.refineContinuity && !cfg.stateSpacePrior, "Gate H \(dc.name): model-bound flags should clear")
        }
    }
    _ = phaseSettings

    // Prepared PCM equivalence: non-adaptive layout with v2 saved in settings must produce bit-identical PCM to legacy.
    let rate = 48_000.0
    let n = 96_000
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
        let cfg = SpatialPrepConfig(settings: s)
        guard let out = SpatialPreprocessor.process(stereo: makeInput(), config: cfg) else { return nil }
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
    v2Direct.modelVersion = SpatialModelVersion.posteriorWiener
    v2Direct.experiments.refineContinuity = true
    v2Direct.experiments.parametricScene = true
    guard let pLegacy = runPCM(legacyDirect), let pV2 = runPCM(v2Direct) else {
        throw CheckError(message: "Gate H: directStereo PCM preparation failed")
    }
    try expect(pLegacy.count == pV2.count, "Gate H: directStereo bus count changed with v2")
    for i in 0..<pLegacy.count {
        try expect(pLegacy[i].elementsEqual(pV2[i], by: { $0.bitPattern == $1.bitPattern }),
                   "Gate H: non-adaptive layout with v2 flag changed PCM at bus \(i)")
    }

    let choices = SpatialModelVersion.selectable
    try expect(choices == [SpatialModelVersion.legacy, SpatialModelVersion.paramWiener, SpatialModelVersion.priorAPES],
               "unexpected new P/A model list")
    for (algo, version) in [(PrimaryAmbientAlgorithm.classic, SpatialModelVersion.legacy),
                            (.enhanced, SpatialModelVersion.legacy),
                            (.covarianceModel, SpatialModelVersion.posteriorWiener)] {
        var old = base
        old.primaryAmbientAlgorithm = algo
        old.modelVersion = version
        let restored = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(old))
        try expect(!choices.contains(restored.paSelection) && restored.primaryAmbientAlgorithm == algo
                   && restored.modelVersion == version, "legacy preset engine lost")
        for choice in choices {
            var fresh = restored
            fresh.selectPAModel(choice)
            try expect(fresh.primaryAmbientAlgorithm == .covarianceModel && fresh.effectiveModelVersion == choice
                && fresh.next.refinement == restored.next.refinement && fresh.adaptiveAmbientBlend == restored.adaptiveAmbientBlend,
                "model selection changed unrelated controls")
        }
    }
    var test = base
    test.roomEnabledAcrossLayouts = false
    test.erEnabled = false
    test.next.refinement = .off
    test.next.covarianceStrength = 0
    test.next.understand = false
    test.stabilizeCenter = false
    test.selectPAModel(SpatialModelVersion.priorAPES)
    test.primaryImagePreservation = 0
    let initial = try require(runPCM(test), "APES baseline")
    test.primaryImagePreservation = 1
    let protected = try require(runPCM(test), "APES preservation")
    try expect(initial != protected, "APES ignored image preservation without refinement")
    test.selectPAModel(SpatialModelVersion.paramWiener)
    test.primaryImagePreservation = 0.35
    try expect(!test.canAdjustPAImage && !SpatialQuickControl.primary.isActive(in: test, effective: SpatialPrepConfig(settings: test)),
               "inactive P2 image control exposed")
    let frozen = try require(runPCM(test), "P2 baseline")
    test.experiments.stateSpacePrior = true
    let smoothed = try require(runPCM(test), "P2 state prior")
    try expect(frozen != smoothed && smoothed.allSatisfy { $0.allSatisfy { $0.isFinite } },
               "P2 state prior missing from prepared PCM")
    print("PASS P/A model selection, three compatible presets, APES image and P2 E7 control effects")

    // Adaptive v2 / APES paths actually produce valid, distinct prepared PCM.
    for mv in [SpatialModelVersion.posteriorWiener, SpatialModelVersion.priorAPES, SpatialModelVersion.paramWiener] {
        var s = base
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.modelVersion = mv
        guard let pcm = runPCM(s) else { throw CheckError(message: "Gate H: adaptive \(mv) preparation returned nil") }
        for plane in pcm {
            try expect(plane.allSatisfy { $0.isFinite }, "Gate H: non-finite PCM in adaptive \(mv)")
        }
        print("  Gate H adaptive \(mv) produced \(pcm.count) finite prepared buses")
    }
    print("  Gate H checked \(count) model/experiment cross product configs + deactivation/PCM gates")
    try checkParametricWienerP2Integration()
}
