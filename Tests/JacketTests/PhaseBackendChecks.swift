import Foundation
import JacketCore

func checkPhaseBackendContract() throws {
    func pExpect(_ cond: Bool, _ msg: String) throws {
        if !cond { throw CheckError(message: "PHASE contract: " + msg) }
    }

    try pExpect(SpatialBackend.phase.rawValue == "PHASE" && SpatialBackend.allCases.count == 2, "SpatialBackend cases")
    let json = Data("{\"backend\":\"PHASE\"}".utf8)
    let decoded = try JSONDecoder().decode(AppleSpatialOptions.self, from: json)
    try pExpect(decoded.backend == .phase, "JSON backend PHASE decoding")
    let roundTrip = try JSONEncoder().encode(decoded)
    try pExpect(String(data: roundTrip, encoding: .utf8)?.contains("PHASE") == true, "JSON backend PHASE encoding")

    var s = SpatialSettings.adaptiveReference
    s.enabled = true
    s.layout = .adaptive
    s.next.backend = .phase
    s.roomEnabledAcrossLayouts = true
    s.next.room = .apple
    s.sideReverbBlend = 0.4
    s.streamingAnalysis = true
    s.outputLimiter = true
    s.normalize()

    try pExpect(s.canUsePhase && s.usesPhase && s.effectiveBackend == .phase, "adaptive usesPhase")
    try pExpect(!s.usesCalibratedRoom && !s.usesAppleRoomControls, "PHASE excludes Jacket room engines")
    let cfg = SpatialPrepConfig(settings: s)
    try pExpect(!cfg.streaming && !cfg.separateTail && !cfg.fdnEnabled, "PHASE disables streaming/separateTail/fdn prep")

    let plan = PlaybackPlan(s, peakProtection: false, normalization: false)
    try pExpect(!plan.canAppend && !plan.streaming && plan.progressiveBlockReason != nil && plan.reason.contains("PHASE"), "PHASE PlaybackPlan is whole-track batch")

    try pExpect(s.signalPath.contains("PHASE") && s.signalPath.contains("PHASE 空间混响"), "PHASE signalPath summary: \(s.signalPath)")

    var hrtf = s
    hrtf.next.backend = .hrtfHQ
    try pExpect(s.requiresPreparation(comparedTo: hrtf) && hrtf.requiresPreparation(comparedTo: s), "backend switch requires reschedule")
    try pExpect(s.change(from: hrtf) == .audio, "backend switch with different streaming config re-prepares (audio), got \(s.change(from: hrtf))")
    var sNoStream = s
    sNoStream.streamingAnalysis = false
    var hrtfNoStream = sNoStream
    hrtfNoStream.next.backend = .hrtfHQ
    try pExpect(SpatialPrepConfig(settings: sNoStream) == SpatialPrepConfig(settings: hrtfNoStream), "non-streaming SpatialPrepConfig identical across backends")
    try pExpect(sNoStream.change(from: hrtfNoStream) == .graph, "backend switch with identical prep is graph change (reuses P/A buffers), got \(sNoStream.change(from: hrtfNoStream))")

    for layout in [SpatialLayout.msThree, SpatialLayout.crossfeed] {
        var m = s
        m.layout = layout
        try pExpect(!m.canUsePhase && !m.usesPhase && m.effectiveBackend == .hrtfHQ, "\(layout) falls back to HRTF HQ")
        let l8 = try require(SpatialDspHierarchy.inspect(settings: m).first { $0.stageID == .binauralRender }, "missing L8")
        try pExpect(l8.inactiveReasons["next.backend"]?.isEmpty == false, "\(layout) L8 inactiveReason for next.backend")
    }

    let catalog = SpatialDspHierarchy.parameterCatalog.map(\.key)
    let catalogSet = Set(catalog)
    try pExpect(catalog.count == 81 && catalogSet.count == 81 && catalogSet.contains("next.backend"), "catalog must have 81 unique keys including next.backend")
    try pExpect(SpatialDspHierarchy.descriptor(for: "next.backend")?.tier == .simple && SpatialDspHierarchy.descriptor(for: "next.backend")?.stage == .binauralRender, "next.backend descriptor stage/tier")

    let reports = SpatialDspHierarchy.inspect(settings: s, peakProtection: false, liveInput: false)
    let l7 = try require(reports.first { $0.stageID == .roomAcoustics }, "missing L7")
    let l8 = try require(reports.first { $0.stageID == .binauralRender }, "missing L8")
    let l10 = try require(reports.first { $0.stageID == .spatialOutput }, "missing L10")
    for k in ["roomEnabledAcrossLayouts", "erPreset", "sideReverbBlend", "next.lateEnabled"] {
        try pExpect(l7.inactiveReasons[k] == nil, "PHASE effective room key \(k) must not be inactive")
    }
    for k in ["next.room", "lateLevelDb", "centerReverbBlend", "earlyLevelDb", "lateRt60Seconds", "lateDampingHz", "next.fdnEnabled"] {
        try pExpect(l7.inactiveReasons[k]?.isEmpty == false, "PHASE non-read room key \(k) must have inactive reason")
    }
    for r in reports {
        for (k, v) in r.inactiveReasons {
            try pExpect(catalogSet.contains(k) && !v.isEmpty, "inactiveReason key \(k) must be in catalog and non-empty")
        }
    }
    try pExpect(l8.inactiveReasons["next.backend"] == nil && l8.summary.contains("PHASE"), "L8 active PHASE summary/reason")
    try pExpect(l8.warnings.contains { $0.contains("HRTF HQ") && $0.contains("代理") }, "L8 must warn about offline HRTF HQ proxy")
    try pExpect(l10.inactiveReasons["outputLimiter"] != nil, "L10 outputLimiter inactive under PHASE")

    let lint = SpatialPresetLinter.check(s, peakProtection: false)
    try pExpect(lint.contains { $0.id == "phase-realtime-output" && $0.severity == .info }, "linter phase-realtime-output info check")
    try pExpect(!lint.contains { $0.id == "room-engine-fallback" }, "linter must not warn Apple fallback under PHASE")
    var dryS = s
    dryS.sideReverbBlend = 0
    try pExpect(SpatialPresetLinter.check(dryS, peakProtection: false).contains { $0.id == "room-dry-send" && $0.severity == .warning }, "PHASE dry send warning")

    var customL8S = s
    customL8S.layout = .directStereo
    let l8Custom = try require(SpatialDspHierarchy.inspect(settings: customL8S, customBinauralActive: true).first { $0.stageID == .binauralRender }, "missing L8 custom")
    try pExpect(l8Custom.inactiveReasons["next.backend"] != nil, "custom HRIR active -> next.backend inactive")
    let l8Live = try require(SpatialDspHierarchy.inspect(settings: customL8S, liveInput: true).first { $0.stageID == .binauralRender }, "missing L8 live")
    try pExpect(l8Live.inactiveReasons["next.backend"] != nil, "liveInput -> next.backend inactive for PHASE")

    var directPhase = SpatialSettings.modeDefaults(.directStereo)
    directPhase.enabled = true
    directPhase.next.backend = .phase
    directPhase.roomEnabledAcrossLayouts = true
    directPhase.sideReverbBlend = 0.3
    directPhase.next.room = .calibrated
    directPhase.normalize()
    for gs in [s, directPhase] {
        var flat: [String: String] = [:]
        for r in SpatialDspHierarchy.inspect(settings: gs) {
            for (k, v) in r.inactiveReasons { flat[k] = v }
        }
        for g in SpatialOptimizer.genes(for: gs) {
            try pExpect(flat[g.key] == nil, "PHASE gene \(g.key) emitted while inactive")
        }
    }

    for q in ["双耳渲染后端", "PHASE"] {
        let hits = SettingsSearchEngine.search(q)
        try pExpect(hits.contains { $0.id == "param:next.backend" && $0.pageID == "binaural" && $0.tier == .simple && $0.anchor == "param:next.backend" }, "search \(q) must route to binaural simple next.backend, got \(hits.map { "\($0.id)@\($0.pageID)/\($0.anchor ?? "nil")" })")
    }
    try pExpect(SpatialSettingsPanel.matching("PHASE") == .renderer, "SpatialSettingsPanel PHASE keyword -> renderer")

    let preset = ListeningPreset(name: "PHASE Round Trip", spatial: s, upsampling: true, factor: 2, converter: .jacket, filter: FilterDesignSpec.standard, normalization: false, targetLUFS: -14, peakProtection: false, ceilingDB: -1)
    let exported = try preset.exported()
    let imported = try ListeningPreset.imported(exported, existing: [])
    try pExpect(imported.spatial.next.backend == .phase && imported.spatial.usesPhase, "ListeningPreset export/import must preserve PHASE backend")

    print("INFO phase contract offline checks passed (81 catalog keys)")
}
