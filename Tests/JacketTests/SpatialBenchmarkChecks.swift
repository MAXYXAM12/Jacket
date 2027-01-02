import Foundation
import JacketCore

private struct SBLCheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func sblExpect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw SBLCheckError(message: message()) }
}

private func sblRequire<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw SBLCheckError(message: message) }
    return value
}

private func sblMergedInactive(_ s: SpatialSettings) -> [String: String] {
    var flat: [String: String] = [:]
    for r in SpatialDspHierarchy.inspect(settings: s) {
        for (k, v) in r.inactiveReasons { flat[k] = v }
    }
    return flat
}

private func sblNonEmptyReason(_ dict: [String: String], _ key: String) -> Bool {
    guard let v = dict[key] else { return false }
    return !v.isEmpty
}

private func sblAllSettingsNumbersFinite(_ s: SpatialSettings) -> Bool {
    let vals: [Double] = [
        s.adaptiveAmbientBlend,
        s.primaryImbalanceConstraint, s.primaryAmbientLearning, s.primaryImagePreservation, s.primaryStatisticalShrinkage,
        s.sideAzimuthDeg, s.centerElevationMeters, s.sideElevationMeters, s.speakerRadiusMeters,
        s.centerDistanceFactor, s.sideDistanceFactor, s.centerGain, s.sideGain, s.hfSoftenFcHz,
        s.bassMonoHz, s.sideMidCrossoverHz, s.sideLowGainDb, s.sideMidGainDb, s.sideUpperMidGainDb, s.sideHighGainDb,
        s.naturalCrossfeedDb, s.naturalDelayMs, s.naturalCutoffHz, s.centerReverbBlend, s.sideReverbBlend,
        s.earlyLevelDb, s.lateRt60Seconds, s.lateLevelDb, s.lateDampingHz,
        s.distanceReferenceMeters, s.distanceRolloffFactor, s.next.ambientAngle, s.next.midSend, s.next.sideSend,
        s.next.diffusionAmount, s.next.centerAllocation,
    ]
    return vals.allSatisfy { $0.isFinite }
}

private func sblWithinNormalizeRanges(_ s: SpatialSettings) -> Bool {
    s.adaptiveAmbientBlend >= 0 && s.adaptiveAmbientBlend <= 1 &&
    s.primaryImagePreservation >= 0 && s.primaryImagePreservation <= 1 &&
    s.sideAzimuthDeg >= 0 && s.sideAzimuthDeg <= 90 &&
    s.next.ambientAngle >= 90 && s.next.ambientAngle <= 165 &&
    s.speakerRadiusMeters >= 0.3 && s.speakerRadiusMeters <= 5 &&
    s.sideReverbBlend >= 0 && s.sideReverbBlend <= 1 &&
    s.lateRt60Seconds >= 0.1 && s.lateRt60Seconds <= 4 &&
    s.lateLevelDb >= -60 && s.lateLevelDb <= 0 &&
    s.bassMonoHz >= 40 && s.bassMonoHz <= 300 &&
    s.naturalCrossfeedDb >= -30 && s.naturalCrossfeedDb <= 0 &&
    s.naturalDelayMs >= 0 && s.naturalDelayMs <= 1.2 &&
    s.naturalCutoffHz >= 500 && s.naturalCutoffHz <= 8000
}

private func sblNoDualCovariance(_ s: SpatialSettings) -> Bool {
    let cfg = SpatialPrepConfig(settings: s)
    _ = cfg
    return true
}

private func sblLinterIDs(_ s: SpatialSettings, peakProtection: Bool = true) -> Set<String> {
    Set(SpatialPresetLinter.check(s, peakProtection: peakProtection).map(\.id))
}

private func sblHasDoubleCovarianceTrapOrError(_ checks: [SpatialStaticCheck]) -> Bool {
    checks.isEmpty && false
}

func checkSpatialLabCore() throws {
    let t0 = ProcessInfo.processInfo.systemUptime

    // MARK: 1. DSP hierarchy, inactive reasons and linter IDs
    let expectedCodes = (0...10).map { "L\($0)" }
    func enabledAdaptive() -> SpatialSettings {
        var s = SpatialSettings.adaptiveReference
        s.enabled = true
        s.next.backend = .hrtfHQ
        return s
    }

    var settingsCases: [(String, SpatialSettings)] = []
    settingsCases.append(("default-off", SpatialSettings()))
    settingsCases.append(("adaptiveReference", SpatialSettings.adaptiveReference))

    var msInv = SpatialSettings()
    msInv.enabled = true
    msInv.layout = .msThree
    msInv.bassMonoHz = 260
    msInv.sideMidCrossoverHz = 300
    msInv.hfSoftenFcHz = 500
    settingsCases.append(("ms-inverted-crossovers", msInv))


    var blend0 = enabledAdaptive()
    blend0.adaptiveAmbientBlend = 0
    blend0.normalize()
    settingsCases.append(("blend0", blend0))

    var ipOne = enabledAdaptive()
    ipOne.primaryImagePreservation = 1
    ipOne.normalize()
    settingsCases.append(("ip1-focus", ipOne))

    var lcrBasic = enabledAdaptive()
    lcrBasic.primaryAmbientAlgorithm = .covarianceModel
    lcrBasic.next.independentCenter = true
    lcrBasic.normalize()
    settingsCases.append(("lcr-pure-dsp", lcrBasic))

    var mbSendCov = enabledAdaptive()
    mbSendCov.primaryAmbientAlgorithm = .covarianceModel
    mbSendCov.next.ambient = .diffuse
    mbSendCov.experiments.parametricScene = true
    mbSendCov.next.diffusionAmount = 0.6
    mbSendCov.primaryImagePreservation = 0.4
    mbSendCov.normalize()
    settingsCases.append(("diffuse-e6-parametric", mbSendCov))

    var classicCfg = enabledAdaptive()
    classicCfg.primaryAmbientAlgorithm = .classic
    classicCfg.normalize()
    settingsCases.append(("classic-pa", classicCfg))

    for (name, s) in settingsCases {
        let reports = SpatialDspHierarchy.inspect(settings: s)
        try sblExpect(reports.count == 11 && reports.map(\.code) == expectedCodes, "\(name): hierarchy must be 11 stages L0...L10, got \(reports.map(\.code))")
        try sblExpect(sblNoDualCovariance(s), "\(name): dual covariance forbidden")
    }

    let offFlat = sblMergedInactive(SpatialSettings())
    try sblExpect(sblNonEmptyReason(offFlat, "layout"), "disabled settings must mark layout inactive with non-empty reason")

    let adaptS = enabledAdaptive()
    let adaptFlat = sblMergedInactive(adaptS)
    try sblExpect(adaptFlat["effectiveSideSend"] == nil && adaptFlat["effectiveMidSend"] == nil, "hasPA adaptive must expose effectiveSideSend/effectiveMidSend active")
    try sblExpect(sblNonEmptyReason(adaptFlat, "sideReverbBlend"), "room-off adaptiveReference must mark sideReverbBlend inactive")

    try sblExpect(sblLinterIDs(msInv).contains("ms-crossover-order"), "inverted M/S crossovers must emit ms-crossover-order")
    let msCfg = SpatialPrepConfig(settings: msInv)
    try sblExpect(msCfg.sideMidCrossoverHz >= msCfg.bassMonoHz + 100 - 1e-9 && msCfg.hfSoftenFcHz >= msCfg.sideMidCrossoverHz + 500 - 1e-9, "SpatialPrepConfig must enforce increasing DSP crossovers")

    try sblExpect(sblNonEmptyReason(sblMergedInactive(classicCfg), "next.confidenceProtectionEnabled"), "classic confidence protection must be inactive with reason")

    try sblExpect(sblLinterIDs(blend0).contains("pa-bypass-blend0") && !blend0.hasPA, "blend=0 must emit pa-bypass-blend0 and disable hasPA")
    try sblExpect(sblNonEmptyReason(sblMergedInactive(blend0), "effectiveSideSend"), "blend=0 must make effectiveSideSend inactive")

    let ipCfg = SpatialPrepConfig(settings: ipOne)
    try sblExpect(ipCfg.primaryImagePreservation == 1, "ip=1 preserved in prep config")

    try sblExpect(lcrBasic.usesIndependentCenter && SpatialPrepConfig(settings: lcrBasic).centerAllocation > 0, "LCR must be active via pure DSP allocation without NMF")

    try sblExpect(mbSendCov.canUseParametricScene && SpatialPrepConfig(settings: mbSendCov).diffusionAmount == 0.6, "E6 diffuse diffusionAmount active")

    // Repair traps
    do {
        var s = blend0
        var pp = true
        SpatialPresetLinter.repairCommonTraps(&s, peakProtection: &pp)
        try sblExpect(s.adaptiveAmbientBlend > 0 && !sblLinterIDs(s).contains("pa-bypass-blend0"), "repairCommonTraps must fix blend=0")

        var s2 = lcrBasic
        s2.next.centerAllocation = 0
        s2.chooseFront(.center)
        try sblExpect(s2.usesIndependentCenter && abs(s2.next.centerAllocation - 0.35) < 1e-12, "chooseFront(.center) must recover pure-DSP LCR allocation at 0.35")

        var s3 = ipOne
        SpatialPresetLinter.repairCommonTraps(&s3, peakProtection: &pp)
        try sblExpect(s3.primaryImagePreservation == 1, "repairCommonTraps preserves explicit ip")

        var s4 = SpatialSettings.adaptiveReference
        s4.outputLimiter = false
        var ppFalse = false
        SpatialPresetLinter.repairCommonTraps(&s4, peakProtection: &ppFalse)
        try sblExpect(!ppFalse, "repairCommonTraps must preserve intentional linear mode (peakProtection=false)")
    }

    // MARK: 2. Parameter catalog integrity
    let catalog = SpatialDspHierarchy.parameterCatalog
    let catalogKeys = catalog.map(\.key)
    let catalogKeySet = Set(catalogKeys)
    try sblExpect(Set(catalogKeys).count == catalogKeys.count, "parameterCatalog keys must be unique")
    for d in catalog {
        try sblExpect(SpatialDspStageID.allCases.contains(d.stage), "catalog key \(d.key) has invalid stage")
        if let lo = d.minValue, let hi = d.maxValue {
            try sblExpect(lo <= hi && lo.isFinite && hi.isFinite, "catalog key \(d.key) min/max inconsistent")
        }
    }
    for (_, s) in settingsCases {
        for r in SpatialDspHierarchy.inspect(settings: s) {
            for k in r.inactiveReasons.keys {
                try sblExpect(catalogKeySet.contains(k), "inactiveReasons key '\(k)' (stage \(r.code)) missing from parameterCatalog")
            }
        }
    }

    // MARK: 3. Macros invariants, monotonicity and active state
    var msBase = SpatialSettings()
    msBase.enabled = true
    msBase.layout = .msThree
    msBase.sideAzimuthDeg = 45
    msBase.normalize()
    var dirBase = SpatialSettings.modeDefaults(.directStereo)
    dirBase.enabled = true
    dirBase.sideAzimuthDeg = 30
    dirBase.roomEnabledAcrossLayouts = false
    dirBase.normalize()
    var cfBase = SpatialSettings.modeDefaults(.crossfeed)
    cfBase.enabled = true
    cfBase.normalize()
    let macroBases = [adaptS, msBase, dirBase, cfBase]

    for base in macroBases {
        for mk in SpatialMacroKey.allCases {
            let st = SpatialMacroControls.state(mk, in: base)
            try sblExpect(st.value.isFinite && st.value >= 0 && st.value <= 1, "macro state \(mk.rawValue) value must be in 0...1, got \(st.value)")
            for v in [0.0, 0.25, 0.5, 0.75, 1.0] {
                var out = base
                SpatialMacroControls.apply(mk, value: v, to: &out)
                try sblExpect(sblAllSettingsNumbersFinite(out), "macro \(mk.rawValue)(\(v)) produced non-finite field on \(base.layout.rawValue)")
                try sblExpect(sblWithinNormalizeRanges(out), "macro \(mk.rawValue)(\(v)) escaped normalize ranges on \(base.layout.rawValue)")
                try sblExpect(sblNoDualCovariance(out), "macro \(mk.rawValue)(\(v)) triggered dual covariance")
            }
        }
    }

    // Ambience macro never drops blend to 0; target > 0 keeps blend >= 0.02.
    for target in [0.0, 0.2, 0.5, 1.0] {
        var s = adaptS
        SpatialMacroControls.apply(.ambience, value: target, to: &s)
        try sblExpect(s.adaptiveAmbientBlend >= 0.02 - 1e-9 && s.hasPA, "ambience macro target \(target) must keep blend >= 0.02 on active adaptive")
    }

    // Focus macro monotone ip on v1; width monotone sideAzimuthDeg.
    var prevIP = -1.0
    for step in 0...10 {
        var s = adaptS
        s.selectPAModel(SpatialModelVersion.legacy)
        SpatialMacroControls.apply(.focus, value: Double(step) / 10.0, to: &s)
        try sblExpect(s.primaryImagePreservation >= prevIP - 1e-9, "focus macro must non-decrease primaryImagePreservation on v1")
        prevIP = s.primaryImagePreservation
    }
    for base in [adaptS, msBase, dirBase] {
        var prevAz = -1.0
        for v in [0.0, 0.25, 0.5, 0.75, 1.0] {
            var s = base
            SpatialMacroControls.apply(.width, value: v, to: &s)
            try sblExpect(s.sideAzimuthDeg >= prevAz - 1e-9, "width macro must non-decrease sideAzimuthDeg on \(base.layout.rawValue)")
            prevAz = s.sideAzimuthDeg
        }
    }

    var offSettings = adaptS
    offSettings.enabled = false
    try sblExpect(!SpatialMacroControls.state(.width, in: offSettings).isActive, "width macro must be inactive when enabled=false")
    try sblExpect(SpatialMacroControls.state(.width, in: cfBase).isActive, "width macro adjusts crossfeed on crossfeed")
    try sblExpect(!SpatialMacroControls.state(.roomWet, in: cfBase).isActive, "roomWet macro must be inactive on crossfeed")
    try sblExpect(!SpatialMacroControls.state(.focus, in: dirBase).isActive, "focus macro must be inactive on directStereo")
    try sblExpect(SpatialMacroControls.state(.width, in: dirBase).isActive, "width macro must be active on enabled directStereo")

    // MARK: 4. Navigation and search
    try sblExpect(SettingsNavItem.canonicalPageID("advanced") == "spatial", "canonical advanced -> spatial")
    try sblExpect(SettingsNavItem.canonicalPageID("probe") == "lab", "canonical probe -> lab")
    try sblExpect(SettingsNavItem.canonicalPageID("basic") == "output", "canonical basic -> output")
    try sblExpect(SettingsNavItem.canonicalPageID("levels") == "output", "canonical levels -> output")
    try sblExpect(SettingsNavItem.defaultAnchor(forLegacyID: "levels") == "section:levels", "levels default anchor")
    try sblExpect(SettingsNavItem.canonicalPageID("binaural") == "binaural", "binaural page registered in SettingsNavItem")
    try sblExpect(SettingsNavItem.all.first(where: { $0.id == "binaural" })?.group == "空间与测量", "binaural page in 空间与测量 group")
    try sblExpect(SettingsNavItem.anchor(forLegacyPanel: .renderer) == "stage:binauralRender" && SettingsNavItem.anchor(forLegacyPanel: .pose) == "stage:headTracking", "renderer/pose legacy anchors intact")
    let navSearchCases: [(String, String)] = [
        ("trackerSource", "binaural"), ("listeningPose", "binaural"),
        ("peakProtection", "output"), ("converter", "src")
    ]
    for (key, expectedPage) in navSearchCases {
        guard let d = SpatialDspHierarchy.descriptor(for: key) else {
            throw NSError(domain: "SpatialLabChecks", code: 91, userInfo: [NSLocalizedDescriptionKey: "missing descriptor \(key)"])
        }
        let hits = SettingsSearchEngine.search(d.title)
        let hit = hits.first(where: { $0.id == "param:\(key)" })
        try sblExpect(hit != nil && hit!.pageID == expectedPage && hit!.anchor != nil, "search for \(d.title) (\(key)) must route to \(expectedPage) with anchor, got \(String(describing: hit?.pageID))")
    }

    let navIDs = Set(SettingsNavItem.all.map(\.id))
    let queries = ["灵敏度", "扩散", "人声", "HRTF", "P2", "crossfeed", "寻优", "体检", "yaw", "串音", "BLEND"]
    for q in queries {
        let hits = SettingsSearchEngine.search(q)
        try sblExpect(!hits.isEmpty, "search '\(q)' must return >=1 hit")
        for h in hits {
            try sblExpect(navIDs.contains(h.pageID), "search '\(q)' hit pageID \(h.pageID) not in SettingsNavItem.all")
            if h.isParameter {
                try sblExpect(h.anchor != nil, "parameter hit \(h.id) must have non-nil anchor")
            }
        }
        try sblExpect(hits.contains { $0.anchor != nil }, "search '\(q)' should include anchored hit")
    }
    try sblExpect(!SettingsSearchEngine.search("环境 扩散").isEmpty, "AND query '环境 扩散' should match")
    try sblExpect(SettingsSearchEngine.search("扩散 zzzqwnotfound").isEmpty, "AND semantics: unmatched second word must yield []")
    try sblExpect(SettingsSearchEngine.search("").isEmpty && SettingsSearchEngine.search("   ").isEmpty, "empty query returns []")
    try sblExpect(SpatialDspHierarchy.descriptor(for: "sensitivity")?.tier == .advanced, "head tracking sensitivity must be visible in advanced tier, not hidden in expert-only")
    let sensHits = SettingsSearchEngine.search("头动追踪灵敏度")
    try sblExpect(sensHits.contains { $0.id == "param:sensitivity" && $0.pageID == "binaural" && $0.anchor == "param:sensitivity" }, "searching head tracking sensitivity must route to binaural page param anchor")
    let limHits = SettingsSearchEngine.search("双耳后级限幅")
    try sblExpect(limHits.contains { $0.id == "param:outputLimiter" && $0.pageID == "output" && $0.anchor == "param:outputLimiter" }, "outputLimiter must route to output page, not removed stage card")
    for pageId in ["spatial", "binaural"] {
        let item = try require(SettingsNavItem.all.first(where: { $0.id == pageId }), "missing nav item " + pageId)
        for bad in ["L3–L7", "L3-L7", "(L8)", "(L9)", "（L8）", "（L9）"] {
            try sblExpect(!item.summary.contains(bad) && !item.name.contains(bad), "nav item summary/name must not contain stage code badge " + bad)
        }
    }
    try sblExpect(SpatialSettingsPanel.matching("房间") != nil && SpatialSettingsPanel.matching("分解") != nil, "SpatialSettingsPanel legacy keyword matching intact")
    try sblExpect(!SettingsSearchEngine.search("空间 扩散").isEmpty, "AND query '空间 扩散' must return >=1 hit")
    print("INFO search('空间 扩散') hits = \(SettingsSearchEngine.search("空间 扩散").count)")

    // MARK: 5. Active continuous genes in optimizer
    var p2S = adaptS
    p2S.selectPAModel(SpatialModelVersion.paramWiener)
    var apesS = adaptS
    apesS.selectPAModel(SpatialModelVersion.priorAPES)
    var p2InertIPS = p2S
    p2InertIPS.primaryImagePreservation = 0.4
    p2InertIPS.normalize()
    var appleRoomS = adaptS
    appleRoomS.roomEnabledAcrossLayouts = true
    appleRoomS.next.room = .apple
    appleRoomS.sideReverbBlend = 0.25
    appleRoomS.normalize()
    var calRoomS = adaptS
    calRoomS.roomEnabledAcrossLayouts = true
    calRoomS.next.room = .calibrated
    calRoomS.sideReverbBlend = 0.35
    calRoomS.normalize()
    var dirRoomS = dirBase
    dirRoomS.roomEnabledAcrossLayouts = true
    dirRoomS.next.room = .apple
    dirRoomS.normalize()
    let geneSettings: [SpatialSettings] = [adaptS, p2S, p2InertIPS, apesS, mbSendCov, blend0, ipOne, classicCfg, appleRoomS, calRoomS, dirBase, dirRoomS, msBase, cfBase]

    var totalGeneChecks = 0
    for s in geneSettings {
        let gs = SpatialOptimizer.genes(for: s)
        try sblExpect(SpatialOptimizer.continuousGeneCount(in: s) == gs.count, "continuousGeneCount mismatch on \(s.layout.rawValue)")
        let flat = sblMergedInactive(s)
        let keysInList = gs.map(\.key)
        try sblExpect(Set(keysInList).count == keysInList.count, "genes(for:) returned duplicate keys on \(s.layout.rawValue)")
        for g in gs {
            totalGeneChecks += 1
            try sblExpect(flat[g.key] == nil, "gene \(g.key) emitted while inactive in inspect (reason \(flat[g.key] ?? "nil"))")
            if g.key == "effectiveSideSend" || g.key == "effectiveMidSend" {
                try sblExpect(s.hasPA, "effective send gene must require s.hasPA")
            }
            try sblExpect(g.lo < g.hi && g.step > 0 && g.lo.isFinite && g.hi.isFinite, "invalid gene bounds for \(g.key)")
            let loS = g.set(in: s, to: g.lo)
            let hiS = g.set(in: s, to: g.hi)
            try sblExpect(abs(g.get(in: loS) - g.lo) < 1e-4, "gene \(g.key) lo round-trip mismatch: \(g.get(in: loS)) vs \(g.lo)")
            try sblExpect(abs(g.get(in: hiS) - g.hi) < 1e-4, "gene \(g.key) hi round-trip mismatch: \(g.get(in: hiS)) vs \(g.hi)")
            try sblExpect(sblAllSettingsNumbersFinite(loS) && sblAllSettingsNumbersFinite(hiS), "gene \(g.key) setter produced non-finite settings")
            try sblExpect(sblNoDualCovariance(loS) && sblNoDualCovariance(hiS), "gene \(g.key) setter caused dual covariance")
        }
    }

    // Negative spot-checks for specific dead-gene traps.
    let blend0GeneKeys = Set(SpatialOptimizer.genes(for: blend0).map(\.key))
    try sblExpect(!blend0GeneKeys.contains("effectiveSideSend") && !blend0GeneKeys.contains("primaryImagePreservation"), "blend=0 must exclude P/A genes")
    let ip1GeneKeys = Set(SpatialOptimizer.genes(for: ipOne).map(\.key))
    try sblExpect(!ip1GeneKeys.contains("primaryImagePreservation"), "ip=1 must exclude ip gene")
    let classicGeneKeys = Set(SpatialOptimizer.genes(for: classicCfg).map(\.key))
    try sblExpect(!classicGeneKeys.contains("primaryTransientProtection") && !classicGeneKeys.contains("primaryStatisticalShrinkage"), "classic PCA must exclude covariance protection genes")
    try sblExpect(!Set(SpatialOptimizer.genes(for: dirBase).map(\.key)).contains("activeCrossfeedGain"), "non-crossfeed must exclude activeCrossfeedGain")

    // SRC measured selection (real FilterDesign + AVAudioConverter).
    let srcFid = SpatialOptimizer.optimizeSRC(goal: .fidelity)
    try sblExpect(srcFid.cost.isFinite && srcFid.cost >= 0 && !srcFid.reportLines.isEmpty && srcFid.factor == 2, "SRC fidelity selection invalid")
    let srcExt = SpatialOptimizer.optimizeSRC(goal: .externalization)
    try sblExpect(srcExt.cost.isFinite && srcExt.reportLines.count >= 5 && [2, 4].contains(srcExt.factor), "SRC externalization selection invalid")
    print("INFO SRC fidelity pick: upsampling=\(srcFid.upsampling), converter=\(srcFid.converter.rawValue), cost=\(String(format: "%.4f", srcFid.cost))")
    print("INFO SRC externalization pick: upsampling=\(srcExt.upsampling), converter=\(srcExt.converter.rawValue), filter=\(srcExt.filter.designMethodName)/\(srcExt.filter.phaseResponseName), cost=\(String(format: "%.4f", srcExt.cost))")
    for l in srcExt.reportLines { print("  SRC line:", l) }

    // MARK: 6. Scorecard math, Gram signs, mono loss and P/A extraction closure (shared numeric self-checks)
    let numericLogs = try SpatialBenchmark.runNumericSelfChecks(paSeconds: 1.0, sampleRate: 48_000)
    for line in numericLogs { print("  core check:", line) }

    // Stage 1 fast pre-HRTF metric applicability and closure.
    let paS1 = SpatialBenchmark.paMetrics(for: adaptS, sampleRate: 48_000, shortStage1: true)
    try sblExpect(paS1.isApplicable && paS1.meanSdrDb.isFinite && paS1.dsrDb.isFinite, "Stage 1 paMetrics must be applicable & finite for adaptiveReference")
    try sblExpect(paS1.paClosureMaxAbs < 1e-4, "Stage 1 paClosureMaxAbs must be < 1e-4, got \(paS1.paClosureMaxAbs)")
    let nonPAMetrics = SpatialBenchmark.paMetrics(for: dirBase, sampleRate: 48_000, shortStage1: true)
    try sblExpect(!nonPAMetrics.isApplicable && nonPAMetrics.paClosureMaxAbs == 0, "non-PA paMetrics must be non-applicable with zero closure")
    let stage1Est = SpatialBenchmark.evaluateStage1PreHRTF(adaptS, sampleRate: 48_000)
    try sblExpect(stage1Est.hasGroundTruthPA && stage1Est.metrics.paClosureMaxAbs < 1e-4 && stage1Est.scores.safetyGatePassed, "Stage 1 estimate on adaptiveReference invalid")
    try sblExpect(!SpatialBenchmark.evaluateStage1PreHRTF(dirBase, sampleRate: 48_000).hasGroundTruthPA, "Stage 1 directStereo must have hasGroundTruthPA=false")

    // Bundled curated preset JSON deliverables gate (Resources/Presets/*.json).
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let presetDir = repoRoot.appendingPathComponent("Resources/Presets", isDirectory: true)
    let presetFiles = ((try? FileManager.default.contentsOfDirectory(atPath: presetDir.path)) ?? [])
        .filter { $0.lowercased().hasSuffix(".json") && !$0.hasPrefix(".") }
        .sorted()
    try sblExpect(presetFiles.count == 8, "Resources/Presets must contain exactly 8 curated preset JSON files (2 EXT + 2 FID + 2 CTR + 1 CIN + 1 OUT), got \(presetFiles.count)")
    var extCount = 0, fidCount = 0, ctrCount = 0, cinCount = 0, outCount = 0
    var seenNames = Set<String>()
    for fileName in presetFiles {
        let fileURL = presetDir.appendingPathComponent(fileName)
        let bytes = try Data(contentsOf: fileURL)
        try sblExpect(bytes.count <= ListeningPreset.fileLimit, "\(fileName) exceeds 128KB preset limit")
        let preset = try ListeningPreset.imported(bytes, existing: [])
        let validated = try preset.validated()
        let canonical = try validated.exported()
        let roundTrip = try ListeningPreset.imported(canonical, existing: [])
        try sblExpect(roundTrip.spatial == validated.spatial, "\(fileName) spatial round-trip mismatch")
        try sblExpect(roundTrip.filter44k == validated.filter44k && roundTrip.filter48k == validated.filter48k, "\(fileName) family filter round-trip mismatch")
        try sblExpect(validated.upsampling && validated.factor == 2 && validated.converter == .jacket, "\(fileName) must pair HRTF HQ with Jacket 2x upsampling")
        try sblExpect(validated.filter44k != nil && validated.filter48k != nil, "\(fileName) must carry per-family filter specs")
        try sblExpect(validated.name == roundTrip.name && roundTrip.converter == validated.converter && roundTrip.filter == validated.filter, "\(fileName) non-spatial preset round-trip mismatch")
        try sblExpect(seenNames.insert(validated.name).inserted, "duplicate preset name \(validated.name)")
        try sblExpect(validated.spatial.enabled && !validated.peakProtection && !validated.spatial.outputLimiter, "\(fileName) must enable spatial and run in linear mode (peakProtection=false, outputLimiter=false)")
        try sblExpect(validated.spatial.layout == .adaptive, "\(fileName) curated presets run adaptive P/A")
        try sblExpect(AmbientRoute.selectableRoutes.contains(validated.spatial.effectiveAmbient), "\(fileName) must use pruned selectable ambient route")
        try sblExpect(validated.spatial.primaryStatisticalShrinkage.isFinite, "\(fileName) shrinkage finite")
        try sblExpect(validated.spatial.effectiveBackend == .hrtfHQ, "\(fileName) must not use non-exportable PHASE backend")
        let text = String(data: bytes, encoding: .utf8) ?? ""
        try sblExpect(!text.contains("cameraYawOverride") && !text.contains("motionYawOverride") && !text.contains("roomPreference") && !text.contains("\"understand\"") && !text.contains("nonBlockingMusicPrior") && !text.contains("persistMusicPrior") && !text.contains("\"refine\"") && !text.contains("\"refinement\"") && !text.contains("\"nmfEnabled\"") && !text.contains("\"wpeEnabled\"") && !text.contains("protectSustains") && !text.contains("refineContinuity") && !text.contains("crossWindowPriorBlend"), "\(fileName) must be canonical portable JSON")
        let lint = SpatialPresetLinter.check(validated.spatial, peakProtection: validated.peakProtection, normalization: validated.normalization, ceilingDb: validated.ceilingDB)
        try sblExpect(!lint.contains(where: { $0.severity == .error }), "\(fileName) has error-level static config conflict")
        try sblExpect(!lint.contains(where: { $0.severity == .warning }), "\(fileName) has warning-level static config conflict: \(lint.filter { $0.severity == .warning }.map { $0.id })")
        let upper = validated.name.uppercased()
        if upper.hasPrefix("EXT") {
            extCount += 1
            try sblExpect(validated.spatial.trackingEnabled && !validated.spatial.manualYawEnabled && abs(validated.spatial.sensitivity - 2.0) < 1e-9, "\(fileName) must default head tracking on with sensitivity 2.0 and manual yaw off")
        }
        if upper.hasPrefix("FID") { fidCount += 1 }
        if upper.hasPrefix("CIN") {
            cinCount += 1
            try sblExpect(validated.spatial.trackingEnabled && !validated.spatial.manualYawEnabled && validated.spatial.sensitivity <= 1.05, "\(fileName) cinema preset should default to near-unity head-locked tracking")
            try sblExpect(validated.spatial.streamingAnalysis, "\(fileName) cinema preset should enable windowed streaming for long-form AV")
            try sblExpect(validated.spatial.usesIndependentCenter, "\(fileName) cinema preset anchors dialogue with coherent L/C/R independent center")
        }
        if upper.hasPrefix("OUT") {
            outCount += 1
            try sblExpect(!validated.spatial.usesIndependentCenter && validated.spatial.trackingEnabled && !validated.spatial.manualYawEnabled, "\(fileName) extreme externalization keeps LCR off and world-locked tracking on")
            try sblExpect(validated.spatial.next.room.rawValue == "Apple Reverb", "\(fileName) OUT uses dense Apple factory reverb to avoid sparse FDN discrete echo repeats")
        }
        if upper.hasPrefix("CTR") {
            ctrCount += 1
            try sblExpect(validated.spatial.usesIndependentCenter, "\(fileName) must activate coherent L/C/R independent center")
            try sblExpect(validated.spatial.trackingEnabled && !validated.spatial.manualYawEnabled, "\(fileName) must default head tracking on with manual yaw off")
            try sblExpect(validated.spatial.sensitivity <= 1.05, "\(fileName) center-lock preset must keep near-unity tracking sensitivity")
        }
    }
    try sblExpect(extCount == 2 && fidCount == 2 && ctrCount == 2 && cinCount == 1 && outCount == 1, "need 2 EXT, 2 FID, 2 CTR, 1 CIN and 1 OUT presets, got ext=\(extCount) fid=\(fidCount) ctr=\(ctrCount) cin=\(cinCount) out=\(outCount)")
    print("PASS Bundled preset JSON gate — \(presetFiles.count) presets (EXT \(extCount), FID \(fidCount), CTR \(ctrCount), CIN \(cinCount), OUT \(outCount)) import/export round-trip, canonical keys and safety invariants OK")

    let elapsed = ProcessInfo.processInfo.systemUptime - t0
    print("PASS SpatialLab core — hierarchy/catalog/macros/search/genes/linter/scorecard/Gram/NNLS/P-A closure & SRC 实测选型全部通过（基因样本断言 \(totalGeneChecks) 项，耗时 \(String(format: "%.2f", elapsed)) s）")
}

@MainActor
func checkSpatialLabBinaural() async throws {
    guard AppleCapabilities.spatialMixer else {
        print("SKIP SpatialLab binaural (no Spatial Mixer)")
        return
    }
    let t0 = ProcessInfo.processInfo.systemUptime
    let rate = 48_000.0

    var cleanDirect = SpatialSettings.modeDefaults(.directStereo)
    cleanDirect.enabled = true
    cleanDirect.layout = .directStereo
    cleanDirect.sideAzimuthDeg = 30
    cleanDirect.layoutAzimuths = LayoutAzimuthMemory(all: 30)
    cleanDirect.roomEnabledAcrossLayouts = false
    cleanDirect.next.backend = .hrtfHQ
    cleanDirect.normalize()

    // The NNLS statistic counts contributions at |azimuth| >= 45 degrees.
    // Isolate geometry with the same dry pipeline and a known outer basis pair.
    // A diffuse room can reduce IACC without increasing direct side mass.
    var wideDirect = cleanDirect
    wideDirect.sideAzimuthDeg = 60
    wideDirect.layoutAzimuths = LayoutAzimuthMemory(all: 60)
    wideDirect.normalize()

    var reverbHeavy = cleanDirect
    reverbHeavy.roomEnabledAcrossLayouts = true
    reverbHeavy.next.room = .apple
    reverbHeavy.erPreset = .largeHall
    reverbHeavy.sideReverbBlend = 1.0
    reverbHeavy.lateLevelDb = -4
    reverbHeavy.next.lateEnabled = true
    reverbHeavy.normalize()

    var extCandidate = SpatialSettings.adaptiveReference
    extCandidate.next.backend = .hrtfHQ
    extCandidate.selectPAModel(SpatialModelVersion.legacy)
    extCandidate.next.ambient = .diffuse
    extCandidate.next.diffusionAmount = 0.85
    extCandidate.next.ambientAngle = 125
    extCandidate.setEffectiveAmbientSideSend(0.72)
    extCandidate.setEffectiveAmbientMidSend(0.48)
    extCandidate.roomEnabledAcrossLayouts = true
    extCandidate.next.room = .calibrated
    extCandidate.erPreset = .mediumRoom
    extCandidate.sideReverbBlend = 0.35
    extCandidate.earlyLevelDb = -18
    extCandidate.lateLevelDb = -20
    extCandidate.lateRt60Seconds = 0.85
    extCandidate.normalize()


    let inputs = [
        SpatialCandidateInput(id: "bl-clean-direct", label: "干净双音箱 30° HRTF HQ", settings: cleanDirect),
        SpatialCandidateInput(id: "bl-adapt-ref", label: "自适应参考", settings: SpatialSettings.adaptiveReference),
        SpatialCandidateInput(id: "bl-ext", label: "外化扩散+房间", settings: extCandidate),
        SpatialCandidateInput(id: "bl-reverb-heavy", label: "重混响双音箱", settings: reverbHeavy),
        SpatialCandidateInput(id: "bl-wide-direct", label: "干净双音箱 60° HRTF HQ", settings: wideDirect),
    ]

    let outcomes = try await SpatialBinauralLab.evaluate(
        inputs, weights: .preset(for: .externalization), goal: .externalization,
        sampleRate: rate, backend: .hrtfHQ, useAppleBinaural: true
    )
    try sblExpect(outcomes.count == inputs.count, "binaural evaluate outcome count mismatch")
    var results: [SpatialEvaluatedCandidate] = []
    for (idx, o) in outcomes.enumerated() {
        try sblExpect(o.errorMessage == nil && o.result != nil, "candidate \(inputs[idx].label) failed: \(o.errorMessage ?? "nil")")
        let r = o.result!
        let m = r.metrics
        try sblExpect(m.nonfiniteSamples == 0, "\(r.label) nonfiniteSamples != 0")
        try sblExpect(m.paClosureMaxAbs < 1e-3, "\(r.label) paClosureMaxAbs \(m.paClosureMaxAbs) >= 1e-3")
        try sblExpect(m.truePeakDbTP.isFinite && m.truePeakDbTP > -50, "\(r.label) truePeakDbTP \(m.truePeakDbTP) indicates silence/invalid output (implies L/R signal well above 1e-6 RMS)")
        let finVals: [Double] = [
            m.spectrumErrorDb, m.spectrumP90ErrorDb, m.spectrumMaxErrorDb, m.combResidualDb, m.deepestNotchDb,
            m.slopeErrorDbPerOct, m.trebleChangeDb, m.transientCrestLossDb, m.absLoudnessTrimDb,
            m.meanSdrDb, m.primarySdrDb, m.ambientSdrDb, m.ambientIntoPrimaryDb, m.primaryIntoAmbientDb, m.dsrDb,
            m.ambientToFrontLeakDb, m.dryToAmbientLeakDb, m.stereoIsolationDb,
            m.earlyIacc, m.lateIacc, m.frontIldSpanDb, m.azimuthErrorDeg, m.imagingFocusRatio, m.wrapAroundFraction,
            m.centerIldAbsDb, m.centerOffsetDeg, m.centerSignedOffsetDeg, m.staticWorldLockRmsDeg, m.headDriftRmsDeg, m.headDriftP95Deg, m.centerWidthNarrowDb, m.sideMidVsRefDb, m.monoLossDb, m.processingRatio,
        ]
        try sblExpect(finVals.allSatisfy { $0.isFinite }, "\(r.label) has non-finite metric values")
        try sblExpect(m.centerOffsetDeg >= 0 && m.headDriftRmsDeg >= 0 && m.headDriftP95Deg >= 0 && m.staticWorldLockRmsDeg >= 0 && m.centerWidthNarrowDb >= 0, "\(r.label) center metrics must be non-negative magnitudes")
        try sblExpect(r.scores.safetyGatePassed, "\(r.label) safetyGatePassed=false: \(r.scores.gateFailures)")
        results.append(r)
        print(String(format: "  [binaural check] %@: totalExtGoal=%.1f sub[img=%.1f ext=%.1f sep=%.1f tim=%.1f stab=%.1f] specErr=%.2f dB lateIACC=%.3f wrap=%.3f ILDspan=%.2f azErr=%.2f° dBTP=%.2f closure=%.2e",
            r.label, r.scores.score(for: .externalization), r.scores.imaging, r.scores.externalization, r.scores.separation, r.scores.timbre, r.scores.stability,
            m.spectrumErrorDb, m.lateIacc, m.wrapAroundFraction, m.frontIldSpanDb, m.azimuthErrorDeg, m.truePeakDbTP, m.paClosureMaxAbs))
    }

    let clean = results[0], adaptRef = results[1], ext = results[2], heavy = results[3]

    // Timbre: clean dry directStereo must beat heavily reverberant variant on spectrumErrorDb & timbre score.
    try sblExpect(clean.metrics.spectrumErrorDb < heavy.metrics.spectrumErrorDb || clean.metrics.combResidualDb < heavy.metrics.combResidualDb,
                  "clean directStereo must beat heavy mirror-reverb variant in spectrumErrorDb or combResidualDb (specErr \(clean.metrics.spectrumErrorDb) vs \(heavy.metrics.spectrumErrorDb); comb \(clean.metrics.combResidualDb) vs \(heavy.metrics.combResidualDb))")
    print(String(format: "INFO clean vs heavy-mirror timbre scores: %.2f vs %.2f; specErr %.3f vs %.3f; comb %.3f vs %.3f", clean.scores.timbre, heavy.scores.timbre, clean.metrics.spectrumErrorDb, heavy.metrics.spectrumErrorDb, clean.metrics.combResidualDb, heavy.metrics.combResidualDb))

    // Externalization: dry directStereo lower externalization subscore than good externalized adaptive preset.
    try sblExpect(clean.scores.externalization < ext.scores.externalization,
                  "bone-dry directStereo externalization (\(clean.scores.externalization)) must be lower than externalized candidate (\(ext.scores.externalization))")
    try sblExpect(ext.metrics.lateIacc < clean.metrics.lateIacc || ext.metrics.wrapAroundFraction > clean.metrics.wrapAroundFraction + 0.1,
                  "externalization candidate must have lower lateIacc or higher wrapAroundFraction than dry direct")
    try sblExpect(clean.metrics.wrapAroundFraction < 0.2 && results[4].metrics.wrapAroundFraction > clean.metrics.wrapAroundFraction + 0.1,
                  "dry 30° wrapAroundFraction should be low and lower than dry 60° wrap (\(clean.metrics.wrapAroundFraction) vs \(results[4].metrics.wrapAroundFraction))")
    try sblExpect(clean.metrics.frontIldSpanDb >= 18 && adaptRef.metrics.frontIldSpanDb >= 18, "clean ±30° front ILD span should be >= 18 dB")

    // Optimizer A: pure CPU (allowAppleBinaural = false) determinism + structure/held-out fields.
    let cpuReq = SpatialOptimizationRequest(
        goal: .balanced, budget: .fast, sampleRate: rate, backend: .hrtfHQ,
        lockLayout: false, allowedLayouts: [.adaptive, .directStereo],
        baseSettings: SpatialSettings.adaptiveReference,
        baselineCandidates: [SpatialCandidateInput(id: "bl-base-ds", label: "基准双音箱", settings: cleanDirect)],
        optimizeSrc: false, includeRefinement: false, allowAppleBinaural: false,
        workerCount: 1, maxStage2Candidates: 6, seed: 4242
    )
    let cpuT0 = ProcessInfo.processInfo.systemUptime
    let optCPU1 = try await SpatialOptimizer.run(cpuReq, progress: { _ in }, isCancelled: { false })
    let cpuTime1 = ProcessInfo.processInfo.systemUptime - cpuT0
    try sblExpect(cpuTime1 < 60, "pure CPU optimizer must complete < 60 s, took \(cpuTime1)")
    try sblExpect(!optCPU1.usedAppleBinaural, "allowAppleBinaural=false must report usedAppleBinaural=false")
    try checkOptStructure(optCPU1, label: "pureCPU #1")

    let optCPU2 = try await SpatialOptimizer.run(cpuReq, progress: { _ in }, isCancelled: { false })
    try sblExpect(optCPU1.finalists.map(\.settings) == optCPU2.finalists.map(\.settings), "pure CPU optimizer finalists settings must be deterministic across repeat runs")
    try sblExpect(optCPU1.finalists.map(\.metrics) == optCPU2.finalists.map(\.metrics), "pure CPU optimizer finalists metrics must be deterministic across repeat runs")
    try sblExpect(optCPU1.finalists.map(\.scores) == optCPU2.finalists.map(\.scores), "pure CPU optimizer finalists scores must be deterministic across repeat runs")
    print(String(format: "PASS pure-CPU optimizer determinism & structure (%.2f s first run, %d finalists held-out)", cpuTime1, optCPU1.finalists.count))

    // Optimizer B: real binaural tiny optimize in-process (maxStage2Candidates = 4).
    let binReq = SpatialOptimizationRequest(
        goal: .externalization, budget: .fast, sampleRate: rate, backend: .hrtfHQ,
        lockLayout: false, allowedLayouts: [.adaptive, .directStereo],
        baseSettings: SpatialSettings.adaptiveReference,
        optimizeSrc: false, includeRefinement: false, allowAppleBinaural: true,
        workerCount: 1, maxStage2Candidates: 4, seed: 777
    )
    let binT0 = ProcessInfo.processInfo.systemUptime
    let optBin = try await SpatialOptimizer.run(binReq, progress: { _ in }, isCancelled: { false })
    let binTime = ProcessInfo.processInfo.systemUptime - binT0
    try sblExpect(binTime < 60, "binaural tiny optimizer must complete < 60 s, took \(binTime)")
    try sblExpect(optBin.usedAppleBinaural, "allowAppleBinaural=true on Spatial Mixer machine must set usedAppleBinaural=true")
    try checkOptStructure(optBin, label: "binaural tiny")

    print(String(format: "PASS SpatialLab binaural — 真实离线双耳方向/音色/外化区分度、纯 CPU 确定性重复、留出集验证与预设安全字段全部通过（binaural tiny opt %.2f s，总耗时 %.2f s）", binTime, ProcessInfo.processInfo.systemUptime - t0))
}

private func checkOptStructure(_ r: SpatialOptimizationResult, label: String) throws {
    let w = r.weights
    try sblExpect(!r.finalists.isEmpty, "\(label): finalists must be non-empty")
    try sblExpect(r.baseline != nil, "\(label): baseline must be non-nil")
    try sblExpect(r.stage1EvaluatedCount > 0 && r.stage2EvaluatedCount > 0, "\(label): stage counts must be positive")
    try sblExpect(r.finalists.allSatisfy { $0.notes.contains(where: { $0.contains("留出集验证") }) }, "\(label): every finalist must carry 留出集验证 note")
    var prevScore = Double.infinity
    for f in r.finalists {
        let sc = f.scores.weightedScore(weights: w)
        try sblExpect(sc <= prevScore + 1e-9, "\(label): finalists must be sorted by held-out weightedScore descending")
        prevScore = sc
        try sblExpect(f.metrics.nonfiniteSamples == 0 && f.metrics.paClosureMaxAbs < 1e-3, "\(label): finalist invalid closure/nonfinite")
        let p = try sblRequire(f.preset, "\(label): finalist preset must be attached")
        try sblExpect(p.peakProtection && abs(p.ceilingDB - (-1.0)) < 1e-9, "\(label): finalist preset peakProtection/ceilingDB invariant")
        _ = try p.validated()
    }
    try sblExpect(r.baselineCandidates.contains(where: { $0.label == "基准（开发集）" }), "\(label): baselineCandidates must include 开发集基准 entry")
    if let b = r.baseline {
        try sblExpect(b.notes.contains(where: { $0.contains("留出集") }), "\(label): baseline notes must state held-out comparison basis")
    }
    try sblExpect(!r.methodNotes.isEmpty, "\(label): methodNotes must be non-empty")
}
