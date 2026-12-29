import AVFoundation
import Foundation
import JacketCore

/// Cross-feature combination gate for spatial settings/model integration.
/// Every new effective mapping must prove that it composes with preset
/// canonicalization, partial JSON decoding, effective DSP configuration,
/// playback scheduling, change classification and actual prepared PCM.
func checkCombinationGate() throws {
    try gateEffectiveMappingProperties()
    print("PASS Combination A: effective Mid/Side mapping bounds, exact no-op and scoped writes")
    try gatePresetAndJSONCompatibility()
    print("PASS Combination B: bundled presets, partial/legacy JSON and portable round trips")
    try gateConfigurationMatrix()
    print("PASS Combination C: cross-feature effective configuration and scheduling matrix")
    try gatePreparedPCMEquivalence()
    print("PASS Combination D: AudioPipeline PCM, headroom and non-adaptive isolation")
    try gateRoomStageInvariants()
    print("PASS Combination E: calibrated early/late gain separation invariants")
    try gateUINestedComposition()
    print("PASS Combination F: UI effective controls, geometry points, center recovery and quick undo")
    try gateModelVersionAndGovernance()
    print("PASS Combination G: modelVersion canonicalization, per-layout azimuth memory, experiment flags and preset warnings")
    try checkCombinationGateH()
    print("PASS Combination H: next-generation model versions and experiment flag cross-product gates")
}

private final class PrefixEnds: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []
    func append(_ value: Int) { lock.lock(); storage.append(value); lock.unlock() }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return storage }
}

private struct GateRNG {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

private func stripAmbientSendFields(_ s: SpatialSettings) throws -> NSDictionary {
    let data = try JSONEncoder().encode(s)
    guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw CheckError(message: "settings JSON root")
    }
    root.removeValue(forKey: "adaptiveAmbientBlend")
    var next = root["next"] as? [String: Any] ?? [:]
    next.removeValue(forKey: "midSend")
    next.removeValue(forKey: "sideSend")
    root["next"] = next
    return root as NSDictionary
}

private func gateEffectiveMappingProperties() throws {
    let edges = [0.0, 1e-12, 1e-6, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]
    var pairs: [(Double, Double)] = []
    for a in edges { for b in edges { pairs.append((a, b)) } }
    var rng = GateRNG(state: 0xC0FFEE154)
    for _ in 0..<20_000 { pairs.append((rng.unit(), rng.unit())) }

    for (targetM, targetS) in pairs {
        var s = SpatialSettings.adaptiveReference
        s.enabled = true; s.layout = .adaptive
        s.adaptiveAmbientBlend = rng.unit(); s.next.midSend = rng.unit(); s.next.sideSend = rng.unit()
        s.next.ambient = AmbientRoute.allCases[Int(rng.next() % UInt64(AmbientRoute.allCases.count))]
        s.sideAzimuthDeg = 20 + rng.unit() * 40

        // Exact no-op write-back must never alter a single stored bit or trigger preparation.
        let untouched = s
        s.setEffectiveAmbientMidSend(s.effectiveAmbientMidSend)
        s.setEffectiveAmbientSideSend(s.effectiveAmbientSideSend)
        try expect(s == untouched && s.change(from: untouched) == .live &&
                   SpatialPrepConfig(settings: s) == SpatialPrepConfig(settings: untouched),
                   "same-value effective write-back caused a state/preparation change")

        // Non-finite inputs never mutate state.
        for bad in [Double.nan, .infinity, -.infinity] {
            var badCopy = untouched
            badCopy.setEffectiveAmbientMidSend(bad); badCopy.setEffectiveAmbientSideSend(bad)
            try expect(badCopy == untouched, "non-finite effective send mutated settings")
        }

        // Set Side then Mid, and keep unrelated settings byte-identical.
        var edited = untouched
        edited.setEffectiveAmbientSideSend(targetS)
        edited.setEffectiveAmbientMidSend(targetM)
        try expect(abs(edited.effectiveAmbientMidSend - targetM) < 1e-12 &&
                   abs(edited.effectiveAmbientSideSend - targetS) < 1e-12,
                   "effective pair after sequential edit mismatch")
        try expect(edited.adaptiveAmbientBlend >= 0 && edited.adaptiveAmbientBlend <= 1 &&
                   edited.next.midSend >= 0 && edited.next.midSend <= 1 &&
                   edited.next.sideSend >= 0 && edited.next.sideSend <= 1,
                   "stored fields escaped [0, 1]")
        try expect(edited.adaptiveAmbientBlend >= max(targetM, targetS) - 1e-12,
                   "blend too small to hold requested ratios")
        if untouched.adaptiveAmbientBlend > 0 {
            try expect(edited.adaptiveAmbientBlend >= untouched.adaptiveAmbientBlend,
                       "effective edit lowered blend or risked P/A bypass")
        }
        // Edit order from the SAME starting point must converge to one stored triple.
        var midFirst = untouched
        midFirst.setEffectiveAmbientMidSend(targetM); midFirst.setEffectiveAmbientSideSend(targetS)
        var sideFirst = untouched
        sideFirst.setEffectiveAmbientSideSend(targetS); sideFirst.setEffectiveAmbientMidSend(targetM)
        try expect(abs(midFirst.adaptiveAmbientBlend - sideFirst.adaptiveAmbientBlend) < 1e-12 &&
                   abs(midFirst.next.midSend - sideFirst.next.midSend) < 1e-12 &&
                   abs(midFirst.next.sideSend - sideFirst.next.sideSend) < 1e-12,
                   "setter order did not converge to one stored triple")
        try expect(try stripAmbientSendFields(edited) == stripAmbientSendFields(untouched),
                   "effective send setter modified unrelated settings fields")

        // Idempotent on fixed-point: repeating same setter pair changes nothing further.
        let fixed = edited
        edited.setEffectiveAmbientMidSend(targetM)
        edited.setEffectiveAmbientSideSend(targetS)
        try expect(edited == fixed && edited.change(from: fixed) == .live,
                   "repeating target setter was not idempotent")

        // Reaching the exact same explicit targets from unrelated starting pairs
        // must converge to identical canonical stored triples.
        var fromLow = untouched
        fromLow.adaptiveAmbientBlend = 0.2; fromLow.next.midSend = 0.1; fromLow.next.sideSend = 0.2
        fromLow.setEffectiveAmbientMidSend(targetM); fromLow.setEffectiveAmbientSideSend(targetS)
        var fromHigh = untouched
        fromHigh.adaptiveAmbientBlend = 0.95; fromHigh.next.midSend = 0.9; fromHigh.next.sideSend = 0.8
        fromHigh.setEffectiveAmbientMidSend(targetM); fromHigh.setEffectiveAmbientSideSend(targetS)
        try expect(abs(fromLow.effectiveAmbientMidSend - fromHigh.effectiveAmbientMidSend) < 1e-12 &&
                   abs(fromLow.effectiveAmbientSideSend - fromHigh.effectiveAmbientSideSend) < 1e-12,
                   "independent starts disagree on effective pair")
    }

    // Boundary out-of-range values clamp cleanly.
    var clamped = SpatialSettings.adaptiveReference
    clamped.setEffectiveAmbientMidSend(4); clamped.setEffectiveAmbientSideSend(-2)
    try expect(clamped.effectiveAmbientMidSend == 1 && clamped.effectiveAmbientSideSend == 0,
               "out-of-range effective sends not clamped")
}

private func gatePresetAndJSONCompatibility() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let experiments = root.appendingPathComponent("Experiments", isDirectory: true)
    let folders = (try? FileManager.default.contentsOfDirectory(at: experiments, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
    var presetFiles: [URL] = []
    for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let dir = folder.appendingPathComponent("Presets", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        presetFiles += files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    try expect(presetFiles.count >= 40, "expected bundled preset corpus not found at \(root.path) (found \(presetFiles.count))")

    var rng = GateRNG(state: 99_154)
    for file in presetFiles {
        let original = try ListeningPreset.imported(Data(contentsOf: file), existing: [])
        var edited = original
        // Mix S1 edits with unrelated fields that a user might touch in one draft session.
        edited.spatial.setEffectiveAmbientMidSend(rng.unit())
        edited.spatial.next.ambient = .multiband
        edited.spatial.next.diffusionAmount = rng.unit() * 0.8
        edited.spatial.setEffectiveAmbientSideSend(rng.unit())
        edited.spatial.primaryImagePreservation = 0.2 + rng.unit() * 0.7
        edited.name = "组合-" + original.name
        let data = try edited.exported()
        let text = String(decoding: data, as: UTF8.self)
        for obsolete in ["yawSign", "erLevelDb", "hfSoftenEnabled", "legacyNaturalCrossfeed"] {
            try expect(!text.contains("\"\(obsolete)\""), "portable JSON kept obsolete key \(obsolete)")
        }
        let round = try ListeningPreset.imported(data, existing: [])
        try expect(round.spatial == edited.spatial, "preset round-trip changed S1 edits: \(file.lastPathComponent)")
        try expect(SpatialPrepConfig(settings: round.spatial) == SpatialPrepConfig(settings: edited.spatial),
                   "preset round-trip changed effective config")
        try expect(round.spatial.effectiveAmbientMidSend == edited.spatial.effectiveAmbientMidSend &&
                   round.spatial.effectiveAmbientSideSend == edited.spatial.effectiveAmbientSideSend,
                   "preset round-trip changed effective M/S values")

        // Partial next JSON and legacy keys decoded directly through SpatialSettings.
        let partial = Data(#"{"enabled":true,"layout":"adaptive","adaptiveAmbientBlend":0.4,"yawSign":-1,"next":{"midSend":0.25,"hfSoftenEnabled":true}}"#.utf8)
        var p = try JSONDecoder().decode(SpatialSettings.self, from: partial)
        p.setEffectiveAmbientSideSend(0.3)
        p.setEffectiveAmbientMidSend(0.5)
        let encoded = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(SpatialSettings.self, from: encoded)
        try expect(decoded == p, "partial legacy JSON re-encoded unequal after S1")
    }
}

private func gateConfigurationMatrix() throws {
    let layouts: [SpatialLayout] = [.adaptive, .directStereo, .msThree, .ambienceBed, .crossfeed]
    let backends: [SpatialBackend] = [.hrtfHQ, .automatic, .phase]
    let algorithms: [PrimaryAmbientAlgorithm] = [.covarianceModel, .enhanced, .classic]
    var count = 0

    for layout in layouts {
        for backend in backends {
            for algorithm in algorithms {
                for ambient in AmbientRoute.allCases {
                    var base = SpatialSettings.adaptiveReference
                    base.enabled = true; base.layout = layout
                    base.next.backend = backend; base.primaryAmbientAlgorithm = algorithm
                    base.next.ambient = ambient

                    for variant in 0..<12 {
                        var s = base
                        s.roomEnabledAcrossLayouts = variant % 2 == 0
                        switch variant {
                        case 0: break
                        case 1:
                            s.next.diffusionAmount = 0; s.next.covarianceStrength = 0.8
                            s.next.directionalSendCovarianceEnabled = true
                        case 2:
                            s.next.diffusionAmount = 0.7; s.next.covarianceStrength = 0.8
                            s.next.directionalSendCovarianceEnabled = true
                        case 3:
                            s.primaryImagePreservation = 1; s.directionalFocus = 0.9
                            s.next.covarianceStrength = 0.9
                        case 4:
                            s.next.independentCenter = false; s.next.nmfEnabled = false
                            s.chooseFront(.center)
                        case 5:
                            s.chooseFront(.five)
                        case 6:
                            s.chooseFront(.center); s.next.centerAllocation = 0
                        case 7:
                            s.next.room = .calibrated; s.sideReverbBlend = 0
                            s.next.lateEnabled = true; s.next.jointRoomBudget = true
                            s.next.fdnEnabled = variant % 4 == 3
                        case 8:
                            s.next.room = .apple; s.sideReverbBlend = 0; s.next.lateEnabled = true
                        case 9:
                            s.bassMonoHz = 250; s.sideMidCrossoverHz = 600; s.hfSoftenFcHz = 900
                            s.normalize()
                        case 10:
                            s.streamingAnalysis = true; s.progressiveStart = true
                        default:
                            s.outputLimiter = true; s.trackingEnabled = true
                        }
                        try checkOneCombination(s, label: "L=\(layout.rawValue) B=\(backend.rawValue) A=\(algorithm.rawValue) V=\(variant)")
                        count += 1
                    }

                    // Independent peak/normalization scheduling cross-product on each combo.
                    for peak in [false, true] {
                        for norm in [false, true] {
                            try sScheduleCheck(base, peak: peak, norm: norm)
                        }
                    }
                }
            }
        }
    }
    print("  Combination matrix checked \(count) configurations (+ scheduling cross products)")
}

private func sScheduleCheck(_ s: SpatialSettings, peak: Bool, norm: Bool) throws {
    let plan = PlaybackPlan(s, peakProtection: peak, normalization: norm)
    let expectedAppend = plan.progressiveBlockReason == nil && s.progressiveStart
    try expect(plan.canAppend == expectedAppend,
               "PlaybackPlan.canAppend disagrees with progressiveBlockReason/start")
    if plan.canAppend {
        try expect(plan.spatial != nil && (plan.streaming || SpatialPrepConfig(settings: s).refine),
                   "canAppend enabled without refinement or streaming")
    }
}

private func checkOneCombination(_ input: SpatialSettings, label: String) throws {
    let s = input
    let cfg = SpatialPrepConfig(settings: s)
    try expect(cfg.bassMonoHz < cfg.sideMidCrossoverHz && cfg.sideMidCrossoverHz < cfg.hfSoftenFcHz,
               "\(label): SpatialPrepConfig crossovers not ascending")
    try expect(!(cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0),
               "\(label): covariance active in both residual and send stages")
    if s.primaryImagePreservation >= 1 {
        try expect(cfg.covarianceStrength == 0 && cfg.directionalSendCovariance == 0 &&
                   SpatialPrepConfig(settings: s).effectiveFocus == 0,
                   "\(label): image preservation=1 left directional processing active")
    }
    if !s.hasModel {
        try expect(cfg.refinement == .off, "\(label): refinement active without covariance model")
    }
    try expect(!cfg.fdnEnabled || cfg.separateTail, "\(label): FDN active without separate tail")
    for value in [cfg.midSend, cfg.sideSend, cfg.covarianceStrength, cfg.directionalSendCovariance, cfg.effectiveFocus] {
        try expect(value.isFinite, "\(label): non-finite effective parameter")
    }
    if !s.hasArtificialRoomWetSignal && s.effectiveRoomEnabled {
        try expect(s.roomLabel == "无湿声", "\(label): room label disagrees with zero wet signal")
    }
    if s.layout != .adaptive || s.primaryAmbientAlgorithm != .covarianceModel {
        try expect(s.ambientAzimuths.isEmpty || s.layout == .adaptive, "\(label): ambient azimuth outside adaptive")
    }
    // Actual ambient geometry constant and UI helper share one source of truth.
    if s.hasPA && (s.effectiveAmbient == .diffuse || (s.effectiveAmbient == .multiband && s.next.diffusionAmount > 0)) {
        try expect(s.ambientAzimuths.count == 4 &&
                   s.ambientAzimuths[2] == -SpatialSettings.secondaryAmbientPointAzimuthDeg &&
                   s.ambientAzimuths[3] == SpatialSettings.secondaryAmbientPointAzimuthDeg,
                   "\(label): second ambient pair geometry mismatch")
    }
    try expect(!s.signalPath.contains("nan") && !s.signalPath.isEmpty, "\(label): signalPath invalid")
    try expect(s.change(from: s) == .live, "\(label): identity change was not .live")

    // Same-value effective slider write-back must not cause .audio reload anywhere.
    var touched = s
    touched.setEffectiveAmbientMidSend(s.effectiveAmbientMidSend)
    touched.setEffectiveAmbientSideSend(s.effectiveAmbientSideSend)
    try expect(touched == s && SpatialPrepConfig(settings: touched) == cfg &&
               touched.change(from: s) == .live, "\(label): no-op effective edit triggered config/preparation")

    // Center slider zero and recovery path compose with chooseFront.
    if variantIsCenterCandidate(s) {
        var z = s
        z.next.centerAllocation = 0
        try expect(!z.usesIndependentCenter && SpatialPrepConfig(settings: z).centerAllocation == 0,
                   "\(label): zero center allocation still active")
        z.chooseFront(.center)
        try expect(z.next.centerAllocation == 0.5 && z.next.nmfEnabled && z.usesIndependentCenter,
                   "\(label): reselecting center did not recover 0.5 allocation")
    }
}

private func variantIsCenterCandidate(_ s: SpatialSettings) -> Bool {
    s.layout == .adaptive && s.hasModel && !s.usesPhase
}

private func makeSyntheticSpatialFile(rate: Double, seconds: Double) throws -> URL {
    let count = Int(rate * seconds)
    let format = AudioPipeline.makeOutputFormat(targetSampleRate: rate)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
          let planes = buffer.floatChannelData else { throw AudioPipelineError.invalidSource }
    buffer.frameLength = AVAudioFrameCount(count)
    var state: UInt64 = 0xBEEF154
    for i in 0..<count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let noise = Double(Int32(truncatingIfNeeded: state >> 32)) / Double(Int32.max) * 0.025
        let t = Double(i) / rate
        let env = 0.75 + 0.25 * sin(2 * Double.pi * 0.7 * t)
        let mid = (0.22 * sin(2 * Double.pi * 196 * t) + 0.12 * sin(2 * Double.pi * 392 * t)) * env
        let side = 0.08 * sin(2 * Double.pi * 530 * t) * (i < count / 2 ? 1 : -1)
        planes[0][i] = Float(mid + side + noise)
        planes[1][i] = Float(mid - side * 0.8 + noise * 0.9)
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("jacket-combo-\(UUID().uuidString).caf")
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
    return url
}

private func pcmMaxRelativeDifference(_ lhs: [AVAudioPCMBuffer], _ rhs: [AVAudioPCMBuffer]) throws -> Double {
    try expect(lhs.count == rhs.count, "PCM buffer list count mismatch")
    var maxDiff = 0.0
    for (a, b) in zip(lhs, rhs) {
        try expect(a.frameLength == b.frameLength && a.format.channelCount == b.format.channelCount,
                   "PCM buffer shape mismatch")
        guard let pa = a.floatChannelData, let pb = b.floatChannelData else { continue }
        let frames = Int(a.frameLength)
        for c in 0..<Int(a.format.channelCount) {
            for i in stride(from: 0, to: frames, by: 3) {
                maxDiff = max(maxDiff, abs(Double(pa[c][i]) - Double(pb[c][i])))
            }
        }
    }
    return maxDiff
}

private func relativeRMS(_ lhs: AVAudioPCMBuffer, _ rhs: AVAudioPCMBuffer) -> Double {
    guard let a = lhs.floatChannelData, let b = rhs.floatChannelData, lhs.frameLength == rhs.frameLength else { return 1 }
    let n = Int(lhs.frameLength)
    var err = 0.0, ref = 0.0
    for c in 0..<Int(lhs.format.channelCount) {
        for i in 0..<n {
            let x = Double(a[c][i]), d = x - Double(b[c][i])
            err += d * d; ref += x * x
        }
    }
    return ref > 0 ? sqrt(err / ref) : (err == 0 ? 0 : 1)
}

private func comparePreparedSpatial(_ a: PreparedAudio, _ b: PreparedAudio, label: String) throws {
    try expect(a.buffer.frameLength == b.buffer.frameLength &&
               abs(a.spatialHeadroomGain - b.spatialHeadroomGain) < 1e-5 &&
               relativeRMS(a.buffer, b.buffer) < 1e-6, "\(label): stereo buffer or headroom mismatch")
    switch (a.spatial, b.spatial) {
    case (nil, nil): return
    case let (sa?, sb?):
        try expect(sa.layout == sb.layout, "\(label): spatial layout mismatch")
        let maxBus = try pcmMaxRelativeDifference(sa.buffers, sb.buffers)
        try expect(maxBus < 1e-5, "\(label): front source PCM differs (\(maxBus))")
        switch (sa.stereoBuffer, sb.stereoBuffer) {
        case (nil, nil): break
        case let (x?, y?): try expect(relativeRMS(x, y) < 1e-6, "\(label): stereo buffer differs")
        default: throw CheckError(message: "\(label): stereoBuffer optional mismatch")
        }
        if !sa.routed.isEmpty {
            try expect(sa.routed.count == sb.routed.count, "\(label): routed count mismatch")
            for (x, y) in zip(sa.routed, sb.routed) {
                try expect(relativeRMS(x, y) < 1e-6, "\(label): routed ambient PCM differs")
            }
        }
        switch (sa.lateBed, sb.lateBed) {
        case (nil, nil): break
        case let (x?, y?): try expect(relativeRMS(x, y) < 1e-6, "\(label): late PCM differs")
        default: throw CheckError(message: "\(label): lateBed optional mismatch")
        }
    default:
        throw CheckError(message: "\(label): spatial optional mismatch")
    }
}

private func gatePreparedPCMEquivalence() throws {
    let url = try makeSyntheticSpatialFile(rate: 48_000, seconds: 4.6)
    defer { try? FileManager.default.removeItem(at: url) }

    var templates: [SpatialSettings] = []
    var basic = SpatialSettings.adaptiveReference
    basic.enabled = true; basic.layout = .adaptive; basic.next.backend = .hrtfHQ
    basic.primaryAmbientAlgorithm = .covarianceModel
    basic.adaptiveAmbientBlend = 0.45; basic.next.midSend = 0.7; basic.next.sideSend = 0.9
    basic.erEnabled = false
    templates.append(basic)

    var cov = basic
    cov.next.ambient = .multiband; cov.next.diffusionAmount = 0.65
    cov.next.covarianceStrength = 0.5; cov.next.directionalSendCovarianceEnabled = true
    cov.next.covarianceStrength = 0.4
    templates.append(cov)

    var center = cov
    center.chooseFront(.center); center.next.centerAllocation = 0.4
    templates.append(center)

    var five = basic
    five.chooseFront(.five)
    templates.append(five)

    for (index, template) in templates.enumerated() {
        let m0 = template.effectiveAmbientMidSend
        let s0 = template.effectiveAmbientSideSend
        // Different stored triple (blend, mid, side) producing the exact same effective pair.
        var equivalent = template
        equivalent.adaptiveAmbientBlend = 1.0
        equivalent.next.midSend = m0
        equivalent.next.sideSend = s0
        // Drive back through public setters from unrelated perturbation.
        var viaSetters = template
        viaSetters.adaptiveAmbientBlend = 0.9; viaSetters.next.midSend = 0.9; viaSetters.next.sideSend = 0.2
        viaSetters.setEffectiveAmbientMidSend(m0)
        viaSetters.setEffectiveAmbientSideSend(s0)
        viaSetters.setEffectiveAmbientMidSend(m0)

        for protection in [false, true] {
            let a = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: protection,
                                              ceilingDb: -1, spatial: SpatialPrepConfig(settings: template))
            for (candidate, tag) in [(equivalent, "explicit-equivalent"), (viaSetters, "setter-equivalent")] {
                // SpatialPrepConfig intentionally keeps the raw triple (public consumers
                // multiply config.midSend * config.adaptiveAmbientBlend themselves), so
                // equivalent parameterizations are verified at the acoustic/PCM layer.
                try expect(abs(candidate.effectiveAmbientMidSend - m0) < 1e-12 &&
                           abs(candidate.effectiveAmbientSideSend - s0) < 1e-12,
                           "equivalent candidate missed effective target")
                let b = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: protection,
                                                  ceilingDb: -1, spatial: SpatialPrepConfig(settings: candidate))
                try comparePreparedSpatial(a, b, label: "T\(index) prot=\(protection) \(tag)")
            }
        }

        // Windowed path (offlineWindows true, no live prefix needed).
        var streamA = template; streamA.streamingAnalysis = true
        var streamB = viaSetters; streamB.streamingAnalysis = true
        let ends1 = PrefixEnds(), ends2 = PrefixEnds()
        let w1 = PreparationWork(expectsMusic: false, prefix: { _, end in ends1.append(end) })
        let w2 = PreparationWork(expectsMusic: false, prefix: { _, end in ends2.append(end) })
        let sa = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: false,
                                           ceilingDb: -1, spatial: SpatialPrepConfig(settings: streamA), work: w1)
        let sb = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: false,
                                           ceilingDb: -1, spatial: SpatialPrepConfig(settings: streamB), work: w2)
        try expect(!ends1.values.isEmpty && ends1.values == ends1.values.sorted() &&
                   Set(ends1.values).count == ends1.values.count, "windowed prefix ends not strictly increasing")
        try expect(ends1.values == ends2.values, "equivalent parameterizations published different prefix boundaries")
        try comparePreparedSpatial(sa, sb, label: "T\(index) windowed")
    }

    // On non-adaptive layouts S1 edits must stay completely inert for SpatialPrepConfig and PCM.
    var stereo = SpatialSettings.modeDefaults(.directStereo)
    stereo.enabled = true; stereo.next.backend = .hrtfHQ; stereo.erEnabled = false
    var stereoEdited = stereo
    stereoEdited.setEffectiveAmbientMidSend(0.7)
    stereoEdited.setEffectiveAmbientSideSend(0.2)
    try expect(SpatialPrepConfig(settings: stereoEdited) == SpatialPrepConfig(settings: stereo) &&
               stereoEdited.change(from: stereo) == .live, "non-adaptive S1 edit invalidated audio prep")
    let p1 = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: false,
                                       ceilingDb: -1, spatial: SpatialPrepConfig(settings: stereo))
    let p2 = try AudioPipeline.prepare(url: url, targetSampleRate: 48_000, peakProtection: false,
                                       ceilingDb: -1, spatial: SpatialPrepConfig(settings: stereoEdited))
    try comparePreparedSpatial(p1, p2, label: "non-adaptive S1 isolation")
}

private func gateRoomStageInvariants() throws {
    // Calibrated room: LateField uses send=1 and lateGain; sideReverbBlend only gates early mirrors.
    var a = SpatialSettings.modeDefaults(.directStereo)
    a.enabled = true; a.next.backend = .hrtfHQ; a.next.room = .calibrated
    a.roomEnabledAcrossLayouts = true; a.next.lateEnabled = true
    a.next.jointRoomBudget = false
    a.sideReverbBlend = 0
    var b = a; b.sideReverbBlend = 0.85
    let ca = SpatialPrepConfig(settings: a), cb = SpatialPrepConfig(settings: b)
    try expect(ca.separateTail && cb.separateTail && ca.lateLevelDb == cb.lateLevelDb &&
               a.hasArtificialRoomWetSignal && b.hasArtificialRoomWetSignal &&
               a.roomLabel == "仅晚场", "calibrated late level coupled to early send contrary to DSP")

    // With joint budget enabled and wet power above -9 dB, early send enters the
    // shared trim cap and therefore moves the effective late level (late + trim).
    var j = a; j.next.jointRoomBudget = true; j.earlyLevelDb = 12; j.lateLevelDb = 0
    j.sideReverbBlend = 1.0
    var j2 = j; j2.sideReverbBlend = 0.01
    let trimHot = DirectionalRoom.wetTrimDB(j), trimCold = DirectionalRoom.wetTrimDB(j2)
    try expect(trimHot < 0 && trimCold > trimHot &&
               SpatialPrepConfig(settings: j).lateLevelDb == j.lateLevelDb + trimHot &&
               SpatialPrepConfig(settings: j2).lateLevelDb == j2.lateLevelDb + trimCold &&
               SpatialPrepConfig(settings: j).lateLevelDb != SpatialPrepConfig(settings: j2).lateLevelDb,
               "joint budget cap above -9 dB should link ER send and effective late level")
}

private func gateUINestedComposition() throws {
    var rng = GateRNG(state: 0xF00D65)
    let routeCases: [(AmbientRoute, Double, Int)] = [
        (.points, 0, 2), (.diffuse, 0, 4), (.multiband, 0, 2), (.multiband, 0.6, 4)
    ]
    for (route, diffusion, expectedPoints) in routeCases {
        for _ in 0..<40 {
            var s = SpatialSettings.adaptiveReference
            s.enabled = true; s.layout = .adaptive; s.next.backend = .hrtfHQ
            s.primaryAmbientAlgorithm = .covarianceModel
            s.adaptiveAmbientBlend = 0.5; s.next.midSend = 0.7; s.next.sideSend = 0.9
            s.next.ambient = route; s.next.diffusionAmount = diffusion
            let m = rng.unit(), sd = rng.unit()
            s.setEffectiveAmbientMidSend(m)
            s.setEffectiveAmbientSideSend(sd)
            s.normalize()
            try expect(s.hasPA && s.ambientAzimuths.count == expectedPoints &&
                       (expectedPoints != 4 || abs(s.ambientAzimuths[2] + SpatialSettings.secondaryAmbientPointAzimuthDeg) < 1e-9),
                       "S1 edit changed expected ambient point geometry")
            // Both effective sends to zero keep P/A on and intentionally unpoint the ambient bus.
            s.setEffectiveAmbientMidSend(0)
            s.setEffectiveAmbientSideSend(0)
            try expect(s.hasPA && s.adaptiveAmbientBlend > 0 && s.ambientAzimuths.isEmpty &&
                       s.next.midSend == 0 && s.next.sideSend == 0 &&
                       SpatialPrepConfig(settings: s).midSend == 0 && SpatialPrepConfig(settings: s).sideSend == 0,
                       "zero effective sends bypassed P/A or left non-zero send")
        }
    }

    // Analysis page global send strength scales both effective sends proportionally.
    var g = SpatialSettings.adaptiveReference
    g.enabled = true; g.layout = .adaptive; g.adaptiveAmbientBlend = 0.4
    g.next.midSend = 0.5; g.next.sideSend = 0.75
    g.adaptiveAmbientBlend = 0.8
    try expect(abs(g.effectiveAmbientMidSend - 0.4) < 1e-12 && abs(g.effectiveAmbientSideSend - 0.6) < 1e-12,
               "global send strength did not scale effective pair proportionally")
    g.setEffectiveAmbientMidSend(0.1)
    try expect(abs(g.effectiveAmbientMidSend - 0.1) < 1e-12 && abs(g.effectiveAmbientSideSend - 0.6) < 1e-12 &&
               g.adaptiveAmbientBlend == 0.8, "effective Mid edit disturbed scaled Side or blend")
    let beforeOff = g
    g.adaptiveAmbientBlend = 0
    try expect(!g.hasPA && g.change(from: beforeOff) == .audio,
               "explicit global send strength zero did not take P/A bypass preparation path")

    // Center slider at 0 vs NMF off have distinct recovery paths matching stageSection.
    var c = SpatialSettings.adaptiveReference
    c.enabled = true; c.layout = .adaptive; c.next.backend = .hrtfHQ
    c.primaryAmbientAlgorithm = .covarianceModel
    c.chooseFront(.center)
    try expect(c.usesIndependentCenter && c.frontLayout == .center, "chooseFront center setup failed")
    c.next.centerAllocation = 0
    try expect(!c.usesIndependentCenter && c.next.independentCenter && c.frontLayout == .pair,
               "zero center allocation state mismatch")
    c.next.centerAllocation = 0.25
    try expect(c.usesIndependentCenter && abs(c.next.centerAllocation - 0.25) < 1e-12,
               "slider raise from zero failed to reactivate independent center")
    c.next.nmfEnabled = false
    c.next.centerAllocation = 0.3
    try expect(!c.usesIndependentCenter, "independent center active without NMF")
    c.chooseFront(.center)
    try expect(c.usesIndependentCenter && c.next.nmfEnabled && abs(c.next.centerAllocation - 0.3) < 1e-12,
               "chooseFront center recovery did not re-enable NMF")

    // SpatialQuickControl edits and scoped restores never clobber S1 effective sends.
    var q = g
    q.setEffectiveAmbientMidSend(0.27); q.setEffectiveAmbientSideSend(0.41)
    let snapshot = q
    for control in SpatialQuickControl.allCases {
        q = snapshot
        control.set(control.range.upperBound, in: &q)
        try expect(abs(q.effectiveAmbientMidSend - 0.27) < 1e-12 &&
                   abs(q.effectiveAmbientSideSend - 0.41) < 1e-12,
                   "quick control \(control) modified S1 effective sends")
        control.restore(from: snapshot, in: &q)
        try expect(abs(q.effectiveAmbientMidSend - 0.27) < 1e-12 &&
                   abs(q.effectiveAmbientSideSend - 0.41) < 1e-12,
                   "quick control restore disturbed S1 sends")
    }
}


private func gateModelVersionAndGovernance() throws {
    // Legacy JSON without new keys: v1 model, default experiments, slots mirror stored angle.
    var seed = SpatialSettings.modeDefaults(.directStereo)
    seed.enabled = true; seed.sideAzimuthDeg = 42
    let fullData = try JSONEncoder().encode(seed)
    guard var root = try JSONSerialization.jsonObject(with: fullData) as? [String: Any] else {
        throw CheckError(message: "settings root")
    }
    root.removeValue(forKey: "modelVersion")
    root.removeValue(forKey: "experiments")
    root.removeValue(forKey: "layoutAzimuths")
    let strippedData = try JSONSerialization.data(withJSONObject: root)
    let decoded = try JSONDecoder().decode(SpatialSettings.self, from: strippedData)
    try expect(decoded.modelVersion == SpatialModelVersion.legacy && decoded.experiments == SpatialExperimentOptions() &&
               decoded.layoutAzimuths.direct == 42 && decoded.layoutAzimuths.msThree == 42 && decoded.layoutAzimuths.adaptive == 42 &&
               decoded.sideAzimuthDeg == 42, "legacy JSON migration defaults wrong")
    let redecoded = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(decoded))
    try expect(redecoded == decoded, "migrated settings JSON round-trip not exact")

    // Per-layout angle memory through selectLayout and preset JSON round trips.
    var geo = SpatialSettings()
    geo.enabled = true
    geo.selectLayout(.directStereo); geo.sideAzimuthDeg = 35
    geo.selectLayout(.msThree); geo.sideAzimuthDeg = 46
    geo.selectLayout(.adaptive); geo.sideAzimuthDeg = 22
    geo.selectLayout(.directStereo)
    try expect(geo.sideAzimuthDeg == 35, "directStereo remembered angle not restored")
    geo.selectLayout(.msThree)
    try expect(geo.sideAzimuthDeg == 46, "msThree remembered angle not restored")
    let preset = ListeningPreset(name: "几何版本", spatial: geo, upsampling: false, factor: 2, converter: .jacket,
        filter: .standard, normalization: false, targetLUFS: -16, peakProtection: true, ceilingDB: -1)
    let presetRound = try ListeningPreset.imported(preset.exported(), existing: [])
    try expect(presetRound.spatial == (try preset.validated().spatial) &&
               presetRound.spatial.sideAzimuthDeg == 46 &&
               presetRound.spatial.layoutAzimuths.direct == 35 &&
               presetRound.spatial.layoutAzimuths.adaptive == 22,
               "per-layout angle memory lost in portable preset round-trip")

    // modelVersion canonicalization and .audio invalidation.
    var base = SpatialSettings.adaptiveReference
    base.enabled = true; base.layout = .adaptive; base.next.backend = .hrtfHQ
    base.primaryAmbientAlgorithm = .covarianceModel
    base.adaptiveAmbientBlend = 0.6
    base.modelVersion = SpatialModelVersion.posteriorWiener
    try expect(base.effectiveModelVersion == SpatialModelVersion.posteriorWiener &&
               SpatialPrepConfig(settings: base).modelVersion == SpatialModelVersion.posteriorWiener &&
               base.change(from: SpatialSettings.adaptiveReference) == .audio,
               "posterior v2 did not enter effective prep config / audio change")
    var classicV2 = base; classicV2.primaryAmbientAlgorithm = .classic
    var legacyClassic = classicV2; legacyClassic.modelVersion = SpatialModelVersion.legacy
    try expect(classicV2.effectiveModelVersion == SpatialModelVersion.legacy &&
               SpatialPrepConfig(settings: classicV2) == SpatialPrepConfig(settings: legacyClassic),
               "posterior v2 config leaked into classic algorithm")
    var phaseV2 = base; phaseV2.next.backend = .phase
    try expect(phaseV2.effectiveModelVersion == SpatialModelVersion.legacy, "posterior v2 active under PHASE")
    var unknownV = base; unknownV.modelVersion = "bogus-version"
    unknownV.normalize()
    try expect(unknownV.modelVersion == SpatialModelVersion.legacy, "unknown modelVersion not normalized")

    // Experiment flags canonicalize on active prerequisites only.
    let legacyBase = base
    func cfgChanged(_ mutate: (inout SpatialSettings) -> Void) -> Bool {
        var s = legacyBase; mutate(&s)
        return SpatialPrepConfig(settings: s) != SpatialPrepConfig(settings: legacyBase)
    }
    try expect(!cfgChanged { $0.experiments.softYawLimit = true },
               "renderer softYawLimit should be live, not offline prep config")
    var soft = legacyBase; soft.experiments.softYawLimit = true
    try expect(soft.change(from: legacyBase) == .live, "softYawLimit change not classified live")
    // Cross-window B(f) prior smoothing belongs to decomposition and works even
    // when NMF/WPE refine is off; it only turns off for non-model or bypassed P/A.
    var priorOnly = legacyBase; priorOnly.experiments.refineContinuity = true
    try expect(SpatialPrepConfig(settings: priorOnly) != SpatialPrepConfig(settings: legacyBase) &&
               priorOnly.change(from: legacyBase) == .audio,
               "refineContinuity prior smoothing should invalidate audio prep on model")
    var nonModelBase = legacyBase; nonModelBase.primaryAmbientAlgorithm = .enhanced
    var nonModelExp = nonModelBase; nonModelExp.experiments.refineContinuity = true
    try expect(SpatialPrepConfig(settings: nonModelExp) == SpatialPrepConfig(settings: nonModelBase),
               "refineContinuity should canonicalize off for non-covariance algorithm")
    var blendLow = priorOnly; blendLow.experiments.crossWindowPriorBlend = 0.2
    try expect(SpatialPrepConfig(settings: blendLow) != SpatialPrepConfig(settings: priorOnly) &&
               !cfgChanged { $0.experiments.crossWindowPriorBlend = 0.1 },
               "crossWindowPriorBlend canonicalization wrong")
    var nonAdaptive = SpatialSettings.modeDefaults(.msThree)
    var nonAdaptiveExp = nonAdaptive; nonAdaptiveExp.experiments.parametricScene = true
    try expect(SpatialPrepConfig(settings: nonAdaptiveExp) == SpatialPrepConfig(settings: nonAdaptive),
               "parametricScene leaked into non-adaptive prep config")
    var noMusic = legacyBase; noMusic.next.understand = false
    var noMusicExp = noMusic; noMusicExp.experiments.nonBlockingMusicPrior = true
    try expect(SpatialPrepConfig(settings: noMusicExp) == SpatialPrepConfig(settings: noMusic),
               "nonBlockingMusicPrior active while understand is off")
    var withMusic = legacyBase; withMusic.next.understand = true
    var withMusicExp = withMusic; withMusicExp.experiments.nonBlockingMusicPrior = true
    try expect(SpatialPrepConfig(settings: withMusicExp) != SpatialPrepConfig(settings: withMusic),
               "nonBlockingMusicPrior ignored when understand is on")

    // Soft yaw limiter properties: identity below knee, monotonic, bounded, odd symmetric.
    let limit = 60.0
    try expect(SpatialSettings.softLimitedYaw(0, limit: limit) == 0 &&
               abs(SpatialSettings.softLimitedYaw(40, limit: limit) - 40) < 1e-12, "soft yaw linear zone wrong")
    var previous = -1000.0
    for i in stride(from: -360.0, through: 360.0, by: 1.0) {
        let y = SpatialSettings.softLimitedYaw(i, limit: limit)
        try expect(y.isFinite && abs(y) < limit && y > previous, "soft yaw not strictly monotonic or unbounded")
        try expect(abs(y + SpatialSettings.softLimitedYaw(-i, limit: limit)) < 1e-9, "soft yaw not odd-symmetric")
        previous = y
    }
    let eps = 1e-5
    let dPlus = (SpatialSettings.softLimitedYaw(42 + eps, limit: limit) - SpatialSettings.softLimitedYaw(42 - eps, limit: limit)) / (2*eps)
    try expect(abs(dPlus - 1) < 1e-4, "soft yaw knee not C1 continuous")

    // Preset safety warnings, net early dB and FDN cost estimates.
    var risky = preset
    risky.peakProtection = false
    var riskySpatial = risky.spatial
    riskySpatial.outputLimiter = false
    riskySpatial.modelVersion = SpatialModelVersion.posteriorWiener
    risky.spatial = riskySpatial
    var protectedCurrent = riskySpatial
    protectedCurrent.outputLimiter = true
    protectedCurrent.modelVersion = preset.spatial.modelVersion
    let cmp = risky.comparison(with: protectedCurrent, peakProtection: true)
    try expect(cmp.safetyWarnings.count == 2 && cmp.summaryLines.contains { $0.contains("限幅") || $0.contains("模型") },
               "switching protections off must warn and keep version/limiter summary diff")
    let cmpLinear = risky.comparison(with: riskySpatial, peakProtection: false)
    try expect(cmpLinear.safetyWarnings.isEmpty,
               "applying linear preset while already in linear mode must not repeat warnings")
    var er = SpatialSettings.modeDefaults(.directStereo)
    er.sideReverbBlend = 0.4; er.earlyLevelDb = -12
    try expect(er.earlyNetSendDb.map { abs($0 - (-12 + 20*log10(0.4))) < 1e-9 } == true,
               "earlyNetSendDb formula mismatch")
    er.sideReverbBlend = 0
    try expect(er.earlyNetSendDb == nil, "zero early send should be nil dB")
    try expect(abs(SpatialSettings.fdnExtraCacheMiB(durationSeconds: 60, sampleRate: 96_000) -
                   2*SpatialSettings.fdnExtraCacheMiB(durationSeconds: 60, sampleRate: 48_000)) < 1e-9,
               "FDN cost should double from 48 to 96 kHz")
    print("  Limiter info: " + AppleLimiterInfo.thresholdSummary)
}
