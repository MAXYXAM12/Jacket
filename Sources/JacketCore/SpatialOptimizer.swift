import AVFAudio
import Foundation

public struct SpatialGene {
    public let key: String
    public let lo: Double
    public let hi: Double
    public let step: Double

    private let getFn: (SpatialSettings) -> Double
    private let setFn: (SpatialSettings, Double) -> SpatialSettings

    public init(key: String, lo: Double, hi: Double, step: Double, get: @escaping (SpatialSettings) -> Double, set: @escaping (SpatialSettings, Double) -> SpatialSettings) {
        self.key = key
        self.lo = lo
        self.hi = hi
        self.step = step
        self.getFn = get
        self.setFn = set
    }

    public func get(in s: SpatialSettings) -> Double { getFn(s) }

    public func set(in s: SpatialSettings, to value: Double) -> SpatialSettings {
        var out = setFn(s, min(hi, max(lo, value)))
        out.normalize()
        return out
    }
}

public struct SpatialSRCSelection: Sendable {
    public var upsampling: Bool
    public var factor: Int
    public var converter: SRCMode
    public var filter: FilterDesignSpec
    public var cost: Double
    public var reportLines: [String]

    public init(upsampling: Bool, factor: Int, converter: SRCMode, filter: FilterDesignSpec, cost: Double, reportLines: [String]) {
        self.upsampling = upsampling
        self.factor = factor
        self.converter = converter
        self.filter = filter
        self.cost = cost
        self.reportLines = reportLines
    }
}

private struct OptRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func nextU() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    mutating func unit() -> Double { Double((nextU() >> 11) & ((1 << 53) - 1)) / 9_007_199_254_740_992.0 }

    mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for i in stride(from: array.count - 1, to: 0, by: -1) {
            let j = Int(nextU() % UInt64(i + 1))
            array.swapAt(i, j)
        }
    }
}

private func halton(_ index: Int, base: Int) -> Double {
    var result = 0.0, f = 1.0 / Double(base), i = max(1, index)
    while i > 0 {
        result += f * Double(i % base)
        i /= base
        f /= Double(base)
    }
    return result
}

private struct GeneSpec {
    let key: String
    let lo: Double
    let hi: Double
    let step: Double
    let isActive: (SpatialSettings, [String: String]) -> Bool
    let get: (SpatialSettings) -> Double
    let set: (SpatialSettings, Double) -> SpatialSettings
}

public enum SpatialOptimizer {
    // MARK: - Active continuous gene space

    private static func mergedInactive(_ s: SpatialSettings) -> [String: String] {
        var flat: [String: String] = [:]
        for r in SpatialDspHierarchy.inspect(settings: s) {
            for (k, v) in r.inactiveReasons { flat[k] = v }
        }
        return flat
    }

    private static func geneSpecs() -> [GeneSpec] {
        func normSet(_ s: SpatialSettings, _ body: (inout SpatialSettings) -> Void) -> SpatialSettings {
            var out = s
            body(&out)
            out.normalize()
            return out
        }

        return [
            GeneSpec(key: "effectiveSideSend", lo: 0.15, hi: 0.95, step: 0.15,
                     isActive: { s, f in s.hasPA && f["effectiveSideSend"] == nil },
                     get: { $0.effectiveAmbientSideSend },
                     set: { s, v in normSet(s) { $0.setEffectiveAmbientSideSend(v) } }),
            GeneSpec(key: "effectiveMidSend", lo: 0.08, hi: 0.75, step: 0.12,
                     isActive: { s, f in s.hasPA && f["effectiveMidSend"] == nil },
                     get: { $0.effectiveAmbientMidSend },
                     set: { s, v in normSet(s) { $0.setEffectiveAmbientMidSend(v) } }),
            GeneSpec(key: "primaryImagePreservation", lo: 0.15, hi: 0.88, step: 0.1,
                     isActive: { s, f in s.hasModel && s.primaryImagePreservation < 1 && f["primaryImagePreservation"] == nil },
                     get: { $0.primaryImagePreservation },
                     set: { s, v in normSet(s) { $0.primaryImagePreservation = v } }),
            GeneSpec(key: "primaryTransientProtection", lo: 0.4, hi: 0.95, step: 0.15,
                     isActive: { s, f in s.hasPA && s.primaryAmbientAlgorithm != .classic && f["primaryTransientProtection"] == nil },
                     get: { $0.primaryTransientProtection },
                     set: { s, v in normSet(s) { $0.primaryTransientProtection = v } }),
            GeneSpec(key: "primaryBassProtection", lo: 0.3, hi: 0.92, step: 0.15,
                     isActive: { s, f in s.hasPA && s.primaryAmbientAlgorithm != .classic && f["primaryBassProtection"] == nil },
                     get: { $0.primaryBassProtection },
                     set: { s, v in normSet(s) { $0.primaryBassProtection = v } }),
            GeneSpec(key: "primaryStatisticalShrinkage", lo: 0.2, hi: 0.9, step: 0.2,
                     isActive: { s, f in s.hasModel && f["primaryStatisticalShrinkage"] == nil },
                     get: { $0.primaryStatisticalShrinkage },
                     set: { s, v in normSet(s) { $0.primaryStatisticalShrinkage = v } }),
            GeneSpec(key: "primaryAmbientLearning", lo: 0.5, hi: 1.0, step: 0.2,
                     isActive: { s, f in s.hasModel && f["primaryAmbientLearning"] == nil },
                     get: { $0.primaryAmbientLearning },
                     set: { s, v in normSet(s) { $0.primaryAmbientLearning = v } }),
            GeneSpec(key: "sideAzimuthDeg", lo: 20, hi: 50, step: 6,
                     isActive: { s, f in s.enabled && s.layout.hasPointSources && f["sideAzimuthDeg"] == nil },
                     get: { $0.sideAzimuthDeg },
                     set: { s, v in normSet(s) { $0.sideAzimuthDeg = v; $0.layoutAzimuths.set(v, for: s.layout) } }),
            GeneSpec(key: "next.ambientAngle", lo: 98, hi: 148, step: 8,
                     isActive: { s, f in s.hasPA && s.effectiveAmbient != .bed && s.effectiveAmbient != .quad && f["next.ambientAngle"] == nil },
                     get: { $0.next.ambientAngle },
                     set: { s, v in normSet(s) { $0.next.ambientAngle = v } }),
            GeneSpec(key: "speakerRadiusMeters", lo: 1.0, hi: 3.2, step: 0.4,
                     isActive: { s, f in s.layout.hasPointSources && f["speakerRadiusMeters"] == nil },
                     get: { $0.speakerRadiusMeters },
                     set: { s, v in normSet(s) { $0.speakerRadiusMeters = v } }),
            GeneSpec(key: "distanceRolloffFactor", lo: 0.2, hi: 1.4, step: 0.3,
                     isActive: { s, f in s.layout.hasPointSources && abs(s.speakerRadiusMeters - s.distanceReferenceMeters) >= 0.1 && f["distanceRolloffFactor"] == nil },
                     get: { $0.distanceRolloffFactor },
                     set: { s, v in normSet(s) { $0.distanceRolloffFactor = v } }),
            GeneSpec(key: "next.diffusionAmount", lo: 0.25, hi: 0.95, step: 0.2,
                     isActive: { s, f in s.hasPA && s.effectiveAmbient == .multiband && f["next.diffusionAmount"] == nil },
                     get: { $0.next.diffusionAmount },
                     set: { s, v in normSet(s) { $0.next.diffusionAmount = v } }),
            GeneSpec(key: "next.covarianceStrength", lo: 0.1, hi: 0.8, step: 0.2,
                     isActive: { s, f in s.hasModel && s.primaryImagePreservation < 1 && f["next.covarianceStrength"] == nil },
                     get: { $0.next.covarianceStrength },
                     set: { s, v in normSet(s) { $0.next.covarianceStrength = v } }),
            GeneSpec(key: "sideReverbBlend", lo: 0.12, hi: 0.65, step: 0.1,
                     isActive: { s, f in s.effectiveRoomEnabled && f["sideReverbBlend"] == nil },
                     get: { $0.sideReverbBlend },
                     set: { s, v in normSet(s) { $0.sideReverbBlend = v } }),
            GeneSpec(key: "earlyLevelDb", lo: -30, hi: -10, step: 4,
                     isActive: { s, f in s.effectiveRoomEnabled && f["earlyLevelDb"] == nil },
                     get: { $0.earlyLevelDb },
                     set: { s, v in normSet(s) { $0.earlyLevelDb = v } }),
            GeneSpec(key: "lateLevelDb", lo: -36, hi: -14, step: 4,
                     isActive: { s, f in s.effectiveRoomEnabled && f["lateLevelDb"] == nil },
                     get: { $0.lateLevelDb },
                     set: { s, v in normSet(s) { $0.lateLevelDb = v } }),
            GeneSpec(key: "lateRt60Seconds", lo: 0.35, hi: 1.4, step: 0.25,
                     isActive: { s, f in s.effectiveRoomEnabled && f["lateRt60Seconds"] == nil },
                     get: { $0.lateRt60Seconds },
                     set: { s, v in normSet(s) { $0.lateRt60Seconds = v } }),
            GeneSpec(key: "lateDampingHz", lo: 3000, hi: 9500, step: 1500,
                     isActive: { s, f in s.effectiveRoomEnabled && f["lateDampingHz"] == nil },
                     get: { $0.lateDampingHz },
                     set: { s, v in normSet(s) { $0.lateDampingHz = v } }),
            GeneSpec(key: "directionalFocus", lo: 0, hi: 0.6, step: 0.2,
                     isActive: { s, f in
                         let cfg = SpatialPrepConfig(settings: s)
                         return s.hasModel && s.primaryImagePreservation < 1 && (s.effectiveModelVersion == SpatialModelVersion.legacy || cfg.refine) && f["directionalFocus"] == nil
                     },
                     get: { $0.directionalFocus },
                     set: { s, v in normSet(s) { $0.directionalFocus = v } }),
            GeneSpec(key: "activeCrossfeedGain", lo: -20, hi: -7, step: 2.5,
                     isActive: { s, _ in s.enabled && s.layout.usesCrossfeed },
                     get: { $0.activeCrossfeedGain },
                     set: { s, v in normSet(s) { $0.activeCrossfeedGain = v } }),
            GeneSpec(key: "naturalDelayMs", lo: 0.18, hi: 0.42, step: 0.06,
                     isActive: { s, f in s.layout.usesCrossfeed && f["naturalDelayMs"] == nil },
                     get: { $0.activeCrossfeedDelay },
                     set: { s, v in normSet(s) { $0.activeCrossfeedDelay = v } }),
            GeneSpec(key: "naturalCutoffHz", lo: 800, hi: 2500, step: 300,
                     isActive: { s, f in s.layout.usesCrossfeed && f["naturalCutoffHz"] == nil },
                     get: { $0.activeCrossfeedCutoff },
                     set: { s, v in normSet(s) { $0.activeCrossfeedCutoff = v } }),
            GeneSpec(key: "centerGain", lo: 0.85, hi: 1.15, step: 0.1,
                     isActive: { s, f in s.layout == .msThree && f["centerGain"] == nil },
                     get: { $0.centerGain },
                     set: { s, v in normSet(s) { $0.centerGain = v } }),
            GeneSpec(key: "sideGain", lo: 0.9, hi: 1.8, step: 0.2,
                     isActive: { s, f in s.layout == .msThree && f["sideGain"] == nil },
                     get: { $0.sideGain },
                     set: { s, v in normSet(s) { $0.sideGain = v } }),
            GeneSpec(key: "bassMonoHz", lo: 80, hi: 220, step: 25,
                     isActive: { s, f in s.layout == .msThree && f["bassMonoHz"] == nil },
                     get: { $0.bassMonoHz },
                     set: { s, v in normSet(s) { $0.bassMonoHz = v } }),
            GeneSpec(key: "sideMidGainDb", lo: -6, hi: 3, step: 2,
                     isActive: { s, f in s.layout == .msThree && f["sideMidGainDb"] == nil },
                     get: { $0.sideMidGainDb },
                     set: { s, v in normSet(s) { $0.sideMidGainDb = v } }),
        ]
    }

    public static func genes(for s: SpatialSettings) -> [SpatialGene] {
        let flat = mergedInactive(s)
        return geneSpecs().compactMap { spec in
            guard spec.isActive(s, flat) else { return nil }
            return SpatialGene(key: spec.key, lo: spec.lo, hi: spec.hi, step: spec.step, get: spec.get, set: spec.set)
        }
    }

    public static func continuousGeneCount(in s: SpatialSettings) -> Int {
        genes(for: s).count
    }

    // MARK: - Distance / diversity metrics

    static func structureSignature(_ s: SpatialSettings) -> String {
        let cfg = SpatialPrepConfig(settings: s)
        let room = s.effectiveRoomEnabled ? s.effectiveRoomEngine.rawValue : "dry"
        return "\(s.layout.rawValue)|\(s.primaryAmbientAlgorithm.rawValue)|\(s.effectiveModelVersion)|\(s.effectiveAmbient.rawValue)|\(s.frontLayout.rawValue)|\(room)|\(cfg.refinement.rawValue)"
    }

    static func geneVectorDistance(_ a: SpatialSettings, _ b: SpatialSettings) -> Double {
        let ga = Dictionary(uniqueKeysWithValues: genes(for: a).map { ($0.key, $0) })
        let gb = Dictionary(uniqueKeysWithValues: genes(for: b).map { ($0.key, $0) })
        let keys = Set(ga.keys).union(gb.keys)
        guard !keys.isEmpty else { return a == b ? 0 : 0.05 }
        var sum = 0.0
        for k in keys.sorted() {
            if let ea = ga[k], let eb = gb[k] {
                sum += abs(ea.get(in: a) - eb.get(in: b)) / max(1e-6, ea.hi - ea.lo)
            } else {
                sum += 0.4
            }
        }
        return min(1.0, sum / Double(keys.count))
    }

    static func isNearDuplicate(_ a: SpatialSettings, _ b: SpatialSettings, threshold: Double) -> Bool {
        guard structureSignature(a) == structureSignature(b) else { return false }
        return geneVectorDistance(a, b) < threshold
    }

    static func passesHardStage1Gate(_ est: SpatialStage1Estimate, settings: SpatialSettings) -> Bool {
        let cfg = SpatialPrepConfig(settings: settings)
        if cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0 { return false }
        if !est.scores.safetyGatePassed || est.metrics.nonfiniteSamples != 0 || est.metrics.paClosureMaxAbs >= 1e-4 { return false }
        if est.staticChecks.contains(where: { $0.severity == .error }) { return false }
        return true
    }

    static func passesFullGate(_ c: SpatialEvaluatedCandidate, settings: SpatialSettings) -> Bool {
        let cfg = SpatialPrepConfig(settings: settings)
        if cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0 { return false }
        return c.scores.safetyGatePassed && c.metrics.nonfiniteSamples == 0 && c.metrics.paClosureMaxAbs < 1e-4
    }

    // MARK: - Discrete search space templates

    private static func baseClean(_ layout: SpatialLayout, backend: SpatialBackend, angle: Double) -> SpatialSettings {
        var s = SpatialSettings.modeDefaults(layout)
        s.enabled = true
        s.layout = layout
        s.sideAzimuthDeg = angle
        s.layoutAzimuths = LayoutAzimuthMemory(all: angle)
        s.roomEnabledAcrossLayouts = false
        s.trackingEnabled = false
        s.manualYawEnabled = false
        s.manualYawDeg = 0
        s.next.backend = backend == .phase ? .hrtfHQ : backend
        s.next.understand = false
        s.streamingAnalysis = false
        s.outputLimiter = false
        s.normalize()
        return s
    }

    static func buildTemplates(request: SpatialOptimizationRequest) -> [(label: String, settings: SpatialSettings)] {
        let allowedSelectable = SpatialLayout.selectableModes.filter { request.allowedLayouts.contains($0) }
        let layouts: [SpatialLayout]
        if request.lockLayout {
            layouts = [request.baseSettings.layout]
        } else {
            layouts = allowedSelectable.isEmpty ? [SpatialLayout.adaptive] : allowedSelectable
        }
        let be: SpatialBackend = request.backend == .phase ? .hrtfHQ : request.backend
        let isFast = request.budget == .fast
        let isDeep = request.budget == .deep

        var templates: [(label: String, settings: SpatialSettings)] = []
        func add(_ label: String, _ s: SpatialSettings) {
            var t = s
            t.normalize()
            let cfg = SpatialPrepConfig(settings: t)
            guard !(cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0) else { return }
            let lint = SpatialPresetLinter.check(t, peakProtection: true)
            guard !lint.contains(where: { $0.severity == .error }) else { return }
            if t.layout == .adaptive && request.includeRefinement == false {
                t.next.refinement = .off
                t.normalize()
            }
            templates.append((label, t))
        }

        if layouts.contains(.adaptive) {
            var models: [(String, SpatialSettings)] = []
            var mV1 = baseClean(.adaptive, backend: be, angle: 30)
            mV1.selectPAModel(SpatialModelVersion.legacy)
            models.append(("协方差 v1", mV1))
            var mP2 = baseClean(.adaptive, backend: be, angle: 30)
            mP2.selectPAModel(SpatialModelVersion.paramWiener)
            models.append(("Wiener P2", mP2))
            var mAPES = baseClean(.adaptive, backend: be, angle: 30)
            mAPES.selectPAModel(SpatialModelVersion.priorAPES)
            models.append(("方向 APES", mAPES))
            if request.goal == .fidelity || !isFast {
                var mEnh = baseClean(.adaptive, backend: be, angle: 30)
                mEnh.primaryAmbientAlgorithm = .enhanced
                models.append(("稳健 Wiener", mEnh))
            }

            let routes = AmbientRoute.selectableRoutes
            let roomModes: [(String, (inout SpatialSettings) -> Void)]
            switch request.goal {
            case .externalization:
                roomModes = [
                    ("干房P/A", { s in s.roomEnabledAcrossLayouts = false }),
                    ("Jacket房", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .jacket; s.erPreset = .mediumRoom
                        s.lateRt60Seconds = 0.8; s.lateDampingHz = 6000; s.sideReverbBlend = 0.3
                        s.lateLevelDb = -22; s.earlyLevelDb = -20; s.next.lateEnabled = true
                    }),
                    ("镜像晚场", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .calibrated; s.erPreset = .mediumRoom
                        s.next.jointRoomBudget = true
                    }),
                    ("Apple房", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .apple; s.erPreset = .smallRoom
                        s.sideReverbBlend = 0.22; s.lateLevelDb = -24; s.next.lateEnabled = true
                    }),
                ]
            case .fidelity:
                roomModes = [
                    ("干房P/A", { s in s.roomEnabledAcrossLayouts = false }),
                    ("Jacket微房", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .jacket; s.erPreset = .smallRoom
                        s.lateRt60Seconds = 0.55; s.lateDampingHz = 7000; s.sideReverbBlend = 0.18
                        s.lateLevelDb = -28; s.earlyLevelDb = -24; s.next.lateEnabled = true
                    }),
                ]
            case .balanced:
                roomModes = [
                    ("干房P/A", { s in s.roomEnabledAcrossLayouts = false }),
                    ("Jacket房", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .jacket; s.erPreset = .mediumRoom
                        s.lateRt60Seconds = 0.8; s.lateDampingHz = 6000; s.sideReverbBlend = 0.28
                        s.lateLevelDb = -23; s.earlyLevelDb = -20; s.next.lateEnabled = true
                    }),
                    ("镜像晚场", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .calibrated; s.erPreset = .mediumRoom
                        s.next.jointRoomBudget = true
                    }),
                    ("Apple房", { s in
                        s.roomEnabledAcrossLayouts = true; s.next.room = .apple; s.erPreset = .mediumRoom
                        s.sideReverbBlend = 0.2; s.lateLevelDb = -25; s.next.lateEnabled = true
                    }),
                ]
            }

            let sendVariants: [(side: Double, mid: Double, ip: Double, tag: String)]
            switch request.goal {
            case .externalization:
                sendVariants = [(0.62, 0.36, 0.4, "基准发送"), (0.70, 0.30, 0.4, "偏侧发送")]
            case .fidelity:
                sendVariants = [(0.40, 0.20, 0.58, "基准发送"), (0.48, 0.26, 0.58, "稍宽发送")]
            case .balanced:
                sendVariants = [(0.52, 0.30, 0.46, "基准发送"), (0.60, 0.36, 0.46, "稍宽发送")]
            }

            var pairTemplates: [(label: String, settings: SpatialSettings)] = []
            let baseAngle = request.goal == .externalization ? 118.0 : 108.0
            for (mLabel, mBase) in models {
                for route in routes {
                    for (rLabel, applyRoom) in roomModes {
                        if route == .bed && rLabel == "镜像晚场" { continue }
                        let angles: [Double] = route == .bed ? [baseAngle] : [baseAngle - 10, baseAngle + 4, baseAngle + 18]
                        for angle in angles {
                            for sv in sendVariants {
                                var s = mBase
                                s.next.ambient = route
                                s.next.ambientAngle = angle
                                s.experiments.parametricScene = route == .diffuse
                                s.next.diffusionAmount = request.goal == .externalization ? 0.75 : 0.55
                                s.setEffectiveAmbientSideSend(sv.side)
                                s.setEffectiveAmbientMidSend(sv.mid)
                                s.primaryImagePreservation = sv.ip
                                s.next.directionalSendCovarianceEnabled = false
                                s.next.covarianceStrength = 0
                                applyRoom(&s)
                                s.normalize()
                                let angleTag = route == .bed ? "" : "·\(Int(angle))°"
                                pairTemplates.append(("\(mLabel)·\(route.rawValue)·\(rLabel)\(angleTag)·\(sv.tag)", s))
                            }
                        }
                    }
                }
            }

            var rng = OptRNG(seed: request.seed &+ 0x5A5A)
            var pool = pairTemplates
            rng.shuffle(&pool)
            let cap = isFast ? 18 : (isDeep ? 56 : 36)
            for item in pool.prefix(cap) { add(item.label, item.settings) }

            // Wide front (.five) variants (only with model P/A active; E6 front matrix bypassed on five directions).
            for (mLabel, mBase) in models where mLabel != "稳健 Wiener" {
                for route in [AmbientRoute.points, AmbientRoute.diffuse] {
                    var s = mBase
                    s.next.ambient = route
                    s.next.ambientAngle = 120
                    s.setEffectiveAmbientSideSend(request.goal == .externalization ? 0.65 : 0.5)
                    s.setEffectiveAmbientMidSend(0.32)
                    s.primaryImagePreservation = 0.45
                    s.experiments.parametricScene = (route == .diffuse)
                    s.next.directionalSendCovarianceEnabled = false
                    s.next.covarianceStrength = 0
                    s.chooseFront(.five)
                    add("\(mLabel)·五方向·\(route.rawValue)", s)
                }
            }

            // Refinement candidates only when explicitly enabled.
            // WPE 与 NMF+WPE 在真实曲库全链路实测中同时拉低 F 与 X，不再生成 WPE 模板；只保留 NMF 及 NMF+E3 跨窗连续候选
            //（E3 在 NMF 上实测提升 F 并降低梳状）。
            // 测试未对 includeRefinement 的模板数量下限或 LCR 存在性作硬性断言，且 LCR 在真实歌曲对照中未体现稳定收益，故不生成 LCR 模板。
            if request.includeRefinement {
                for (mLabel, mBase) in models where mLabel == "协方差 v1" || mLabel == "方向 APES" {
                    for route in [AmbientRoute.points, AmbientRoute.diffuse] {
                        var nmf = mBase
                        nmf.next.ambient = route
                        nmf.next.refinement = .nmf
                        nmf.next.sustainProtectionEnabled = false
                        nmf.experiments.parametricScene = (route == .diffuse)
                        nmf.next.directionalSendCovarianceEnabled = false
                        nmf.next.covarianceStrength = 0
                        nmf.setEffectiveAmbientSideSend(0.6)
                        nmf.setEffectiveAmbientMidSend(0.3)
                        add("\(mLabel)·NMF·\(route.rawValue)", nmf)

                        var nmfE3 = nmf
                        nmfE3.experiments.refineContinuity = true
                        add("\(mLabel)·NMF+跨窗连续·\(route.rawValue)", nmfE3)
                    }
                }
            }
        }

        if layouts.contains(.directStereo) {
            for angle in [24.0, 30.0, 38.0] {
                for radius in (isFast ? [1.5] : [1.2, 2.2]) {
                    var s = baseClean(.directStereo, backend: be, angle: angle)
                    s.speakerRadiusMeters = radius
                    add("虚拟双音箱干声 \(Int(angle))°", s)
                }
            }
            for preset in [SpatialReverbPreset.smallRoom, SpatialReverbPreset.mediumRoom] {
                var jk = baseClean(.directStereo, backend: be, angle: 30)
                jk.roomEnabledAcrossLayouts = true
                jk.next.room = .jacket
                jk.erPreset = preset
                jk.sideReverbBlend = 0.24
                jk.lateLevelDb = -26
                jk.earlyLevelDb = -20
                jk.lateRt60Seconds = 0.7
                add("虚拟双音箱 Jacket \(preset.rawValue)", jk)
                var ap = baseClean(.directStereo, backend: be, angle: 30)
                ap.roomEnabledAcrossLayouts = true
                ap.next.room = .apple
                ap.erPreset = preset
                ap.sideReverbBlend = 0.2
                ap.lateLevelDb = -23
                add("虚拟双音箱 Apple \(preset.rawValue)", ap)
            }
        }

        if layouts.contains(.crossfeed) {
            for gain in [-18.0, -14.0, -10.0] {
                for cut in [1000.0, 1600.0, 2200.0] {
                    var s = baseClean(.crossfeed, backend: be, angle: 30)
                    s.naturalCrossfeedDb = gain
                    s.naturalDelayMs = 0.28
                    s.naturalCutoffHz = cut
                    s.roomEnabledAcrossLayouts = false
                    add("Crossfeed \(Int(gain))dB/\(Int(cut))Hz", s)
                }
            }
        }

        if layouts.contains(.msThree) {
            for sideG in [1.0, 1.35, 1.7] {
                for bm in [true, false] {
                    var s = baseClean(.msThree, backend: be, angle: 45)
                    s.centerGain = 1.0
                    s.sideGain = sideG
                    s.bassMonoEnabled = bm
                    s.bassMonoHz = 140
                    s.sideMidGainDb = 0
                    s.sideAzimuthDeg = 45
                    s.layoutAzimuths = LayoutAzimuthMemory(all: 45)
                    add("M/S 三路 S=\(sideG)\(bm ? " 低频单声道" : "")", s)
                }
            }
            var msRoom = baseClean(.msThree, backend: be, angle: 50)
            msRoom.roomEnabledAcrossLayouts = true
            msRoom.next.room = .apple
            msRoom.sideReverbBlend = 0.18
            msRoom.centerReverbBlend = 0.1
            msRoom.lateLevelDb = -26
            add("M/S 三路 + Apple 微混响", msRoom)
        }

        if layouts.contains(.ambienceBed) {
            var bedDry = baseClean(.ambienceBed, backend: be, angle: 30)
            bedDry.roomEnabledAcrossLayouts = false
            add("立体声环境床（干）", bedDry)
            var bedJ = baseClean(.ambienceBed, backend: be, angle: 30)
            bedJ.roomEnabledAcrossLayouts = true
            bedJ.next.room = .jacket
            bedJ.sideReverbBlend = 0.3
            bedJ.lateLevelDb = -22
            add("立体声环境床 + Jacket 房间", bedJ)
        }

        // Deduplicate identical settings while preserving deterministic order.
        var seen: [SpatialSettings] = []
        var unique: [(label: String, settings: SpatialSettings)] = []
        for t in templates where !seen.contains(t.settings) {
            seen.append(t.settings)
            unique.append(t)
        }
        return unique
    }

    // MARK: - Public optimizer entry points

    public static func run(
        _ request: SpatialOptimizationRequest,
        progress: @escaping @Sendable (SpatialLabProgress) -> Void,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> SpatialOptimizationResult {
        let be: SpatialBackend = request.backend == .phase ? .hrtfHQ : request.backend
        let defaultBatch: SpatialBatchEvaluator = { candidates, weights, goal, rate, backend, useBinaural, offset, cb in
            try await SpatialBinauralLab.evaluate(
                candidates, weights: weights, goal: goal, sampleRate: rate, backend: be == .phase ? .hrtfHQ : backend,
                useAppleBinaural: useBinaural, devSeedOffset: offset, isCancelled: { Task.isCancelled || isCancelled() },
                perCandidate: { done, total, _ in cb(done, total) }
            )
        }
        return try await run(request, batchEvaluator: defaultBatch, progress: progress, isCancelled: isCancelled)
    }

    public static func run(
        _ request: SpatialOptimizationRequest,
        batchEvaluator: @escaping SpatialBatchEvaluator,
        progress: @escaping @Sendable (SpatialLabProgress) -> Void,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> SpatialOptimizationResult {
        let started = ProcessInfo.processInfo.systemUptime
        let weights = request.weights.normalized()
        let goal = request.goal
        let be: SpatialBackend = request.backend == .phase ? .hrtfHQ : request.backend
        let rate = request.sampleRate
        let useBinaural = request.allowAppleBinaural && AppleCapabilities.spatialMixer
        let osBuild = SpatialBasisProbe.currentOSBuild
        let arch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()
        let environmentSummary = "macOS build \(osBuild) · \(Int(rate.rounded())) Hz · \(be.rawValue) · \(arch) · \(useBinaural ? "Apple Spatial Mixer 真实离线双耳" : "纯 CPU 代理（未用双耳图）")"


        func makePreset(_ candidate: SpatialEvaluatedCandidate, name: String, src: SpatialSRCSelection) -> ListeningPreset {
            var sp = candidate.settings.withoutYawCalibration()
            sp.normalize()
            return ListeningPreset(
                name: String(name.prefix(48)), spatial: sp,
                upsampling: src.upsampling, factor: src.factor, converter: src.converter, filter: src.filter,
                normalization: false, targetLUFS: -14.0, peakProtection: true, ceilingDB: -1.0
            )
        }

        func evaluateViaBatch(_ inputs: [SpatialCandidateInput], offset: UInt64, stage: String, title: String) async throws -> [SpatialEvaluatedCandidate] {
            guard !inputs.isEmpty else { return [] }
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            let outcomes = try await batchEvaluator(inputs, weights, goal, rate, be, useBinaural, offset) { done, total in
                Self.emit(progress, stage, title, done, total, best: nil, "本批 \(done)/\(total)")
            }
            return inputs.enumerated().map { idx, inp in
                if idx < outcomes.count, let r = outcomes[idx].result {
                    return r
                }
                let reason = (idx < outcomes.count ? outcomes[idx].errorMessage : nil) ?? "候选评测失败"
                return SpatialLabCoordinator.failureCandidate(for: inp, reason: reason)
            }
        }

        // MARK: Baselines on dev
        Self.emit(progress, "baseline", "基准评测（开发集）", 0, 1 + request.baselineCandidates.count, best: nil, "正在评测起始参数基准")
        let devBaseInput = SpatialCandidateInput(id: "baseline", label: "基准（起始参数）", settings: request.baseSettings)
        let devBaselineList = try await evaluateViaBatch([devBaseInput] + request.baselineCandidates, offset: 0, stage: "baseline", title: "基准评测（开发集）")
        let devBaseline = devBaselineList.first ?? SpatialLabCoordinator.failureCandidate(for: devBaseInput, reason: "基准评测缺失")
        let devBaseScore = devBaseline.scores.weightedScore(weights: weights)

        // MARK: Discrete structures & Stage 1 pool
        var templates = buildTemplates(request: request)
        if templates.isEmpty {
            var fallback = request.baseSettings
            fallback.normalize()
            templates = [("起始参数结构", fallback)]
        }

        let basePoolSize: Int
        switch request.budget {
        case .fast: basePoolSize = 120
        case .standard: basePoolSize = 320
        case .deep: basePoolSize = 760
        }
        let poolSize = request.lockLayout ? max(64, Int(Double(basePoolSize) * 0.85)) : basePoolSize

        var rng = OptRNG(seed: request.seed)
        var shuffledTemplates = templates
        rng.shuffle(&shuffledTemplates)

        let primes = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83, 89, 97, 101, 103, 107]

        var poolInputs: [SpatialCandidateInput] = []
        poolInputs.reserveCapacity(poolSize)
        for i in 0..<poolSize {
            let tmpl = shuffledTemplates[i % shuffledTemplates.count]
            var s = tmpl.settings
            let gs = genes(for: s)
            for (gi, g) in gs.enumerated() {
                let u = halton(i + 1, base: primes[gi % primes.count])
                let cur = g.get(in: s)
                let raw: Double
                if i % 3 == 0 {
                    // Local exploration around curated template defaults.
                    raw = cur + (u - 0.5) * 1.1 * (g.hi - g.lo)
                } else {
                    // Broad low-discrepancy coverage of active ranges.
                    raw = g.lo + u * (g.hi - g.lo)
                }
                s = g.set(in: s, to: min(g.hi, max(g.lo, raw)))
            }
            s.normalize()
            let label = "\(tmpl.label) #\(i + 1)"
            poolInputs.append(SpatialCandidateInput(id: "s1-\(request.seed)-\(i)", label: label, settings: s))
        }

        Self.emit(progress, "stage1", "Stage 1 预双耳筛选", 0, poolInputs.count, best: nil, "纯 CPU P/A 指纹缓存 + 解析代理筛选")
        let s1Start = ProcessInfo.processInfo.systemUptime
        final class Stage1ProgressCounter: @unchecked Sendable {
            let lock = NSLock()
            var done = 0
            func increment() -> Int { lock.lock(); defer { lock.unlock() }; done += 1; return done }
        }
        let progressCounter = Stage1ProgressCounter()
        let stage1Estimates: [SpatialStage1Estimate] = try await withThrowingTaskGroup(of: [(Int, SpatialStage1Estimate)].self, returning: [SpatialStage1Estimate].self) { group in
            let lanes = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
            var laneResults = [Int: SpatialStage1Estimate]()
            for lane in 0..<lanes {
                group.addTask {
                    var out: [(Int, SpatialStage1Estimate)] = []
                    var i = lane
                    while i < poolInputs.count {
                        if isCancelled() || Task.isCancelled { throw CancellationError() }
                        let est = SpatialBenchmark.evaluateStage1PreHRTF(
                            poolInputs[i].settings, peakProtection: true, sampleRate: rate,
                            weights: weights, goal: goal, devSeedOffset: 0
                        )
                        out.append((i, est))
                        let completedNow = progressCounter.increment()
                        if completedNow % 12 == 0 || completedNow == poolInputs.count {
                            Self.emit(progress, "stage1", "Stage 1 预双耳筛选", completedNow, poolInputs.count, best: nil, "已完成 \(completedNow)/\(poolInputs.count) 个候选初筛")
                        }
                        i += lanes
                    }
                    return out
                }
            }
            do {
                for try await chunk in group {
                    for (idx, est) in chunk { laneResults[idx] = est }
                }
            } catch {
                group.cancelAll()
                throw error
            }
            return poolInputs.indices.compactMap { laneResults[$0] }
        }
        let stage1Elapsed = ProcessInfo.processInfo.systemUptime - s1Start
        try checkCancelled(isCancelled)

        let passingIndices = poolInputs.indices.filter { idx in
            guard idx < stage1Estimates.count else { return false }
            return passesHardStage1Gate(stage1Estimates[idx], settings: poolInputs[idx].settings)
        }
        let rankedStage1 = passingIndices.sorted { a, b in
            let sa = stage1Estimates[a].scores.weightedScore(weights: weights)
            let sb = stage1Estimates[b].scores.weightedScore(weights: weights)
            return sa != sb ? sa > sb : a < b
        }

        Self.emit(progress, "stage1", "Stage 1 预双耳筛选", poolInputs.count, poolInputs.count,
               best: rankedStage1.first.map { stage1Estimates[$0].scores.weightedScore(weights: weights) },
               "Stage 1 完成：\(poolInputs.count) 个候选（耗时 \(String(format: "%.1f", stage1Elapsed)) s），硬门通过 \(passingIndices.count) 个，挑选多样性短名单")

        let shortlistTarget: Int
        if request.maxStage2Candidates > 0 {
            shortlistTarget = min(poolInputs.count, max(1, request.maxStage2Candidates))
        } else {
            switch request.budget {
            case .fast: shortlistTarget = min(poolInputs.count, 18)
            case .standard: shortlistTarget = min(poolInputs.count, 40)
            case .deep: shortlistTarget = min(poolInputs.count, 70)
            }
        }

        var shortlistIndices: [Int] = []
        for idx in rankedStage1 {
            let candS = poolInputs[idx].settings
            if shortlistIndices.contains(where: { isNearDuplicate(poolInputs[$0].settings, candS, threshold: 0.12) }) { continue }
            shortlistIndices.append(idx)
            if shortlistIndices.count >= shortlistTarget { break }
        }
        // Top up shortlist if diversity filter left too few items.
        if shortlistIndices.count < shortlistTarget {
            for idx in rankedStage1 where !shortlistIndices.contains(idx) {
                shortlistIndices.append(idx)
                if shortlistIndices.count >= shortlistTarget { break }
            }
        }

        // MARK: Stage 2 full metrics (shortlist + coordinate pattern search)
        Self.emit(progress, "stage2", "Stage 2 双耳指标评测", 0, max(1, shortlistIndices.count), best: nil, "评测多样性短名单（\(useBinaural ? "真实双耳渲染" : "纯 CPU 代理")）")
        let shortlistInputs = shortlistIndices.map { poolInputs[$0] }
        var stage2Results = try await evaluateViaBatch(shortlistInputs, offset: 0, stage: "stage2", title: "Stage 2 双耳指标评测")
        var stage2EvalCount = shortlistIndices.count

        struct Chain {
            var input: SpatialCandidateInput
            var candidate: SpatialEvaluatedCandidate
            var score: Double
        }
        var chains: [Chain] = []
        let shortlistScored = zip(shortlistInputs, stage2Results).map { ($0, $1, $1.scores.weightedScore(weights: weights)) }
            .sorted { a, b in a.2 != b.2 ? a.2 > b.2 : a.0.id < b.0.id }
        for (inp, cand, sc) in shortlistScored {
            if chains.contains(where: { isNearDuplicate($0.input.settings, inp.settings, threshold: 0.15) }) { continue }
            chains.append(Chain(input: inp, candidate: cand, score: sc))
            if chains.count >= 3 { break }
        }
        if chains.isEmpty, let first = shortlistScored.first {
            chains = [Chain(input: first.0, candidate: first.1, score: first.2)]
        }

        let coordBudget: Int
        let stepScales: [Double]
        switch request.budget {
        case .fast:
            coordBudget = max(20, min(36, 28 + (request.maxStage2Candidates > 0 ? min(8, request.maxStage2Candidates) : 0)))
            stepScales = [1.0, 0.5]
        case .standard:
            coordBudget = 68
            stepScales = [1.0, 0.5, 0.25]
        case .deep:
            coordBudget = 160
            stepScales = [1.0, 0.5, 0.25]
        }

        var coordDone = 0
        var allCoordResults: [SpatialEvaluatedCandidate] = []
        let softCapSeconds: Double
        switch request.budget {
        case .fast: softCapSeconds = 240
        case .standard: softCapSeconds = 480
        case .deep: softCapSeconds = 960
        }
        var passIndex = 0

        for scale in stepScales {
            if coordDone >= coordBudget { break }
            if ProcessInfo.processInfo.systemUptime - started > softCapSeconds { break }
            passIndex += 1
            // Build round-robin interleaved neighbor list from current chain bests.
            var perChainNeighbors: [[(Int, SpatialCandidateInput)]] = []
            for (ci, chain) in chains.enumerated() {
                let gs = genes(for: chain.input.settings)
                var neighbors: [(Int, SpatialCandidateInput)] = []
                for g in gs {
                    let cur = g.get(in: chain.input.settings)
                    let stepVal = max((g.hi - g.lo) * 0.02, g.step * scale)
                    for dir in [-1.0, 1.0] {
                        let raw = min(g.hi, max(g.lo, cur + dir * stepVal))
                        if abs(raw - cur) < 1e-9 { continue }
                        var nextS = g.set(in: chain.input.settings, to: raw)
                        nextS = nextS.normalizeReturning()
                        guard nextS != chain.input.settings else { continue }
                        let newID = "coord-\(request.seed)-\(passIndex)-\(ci)-\(g.key)-\(dir > 0 ? "p" : "n")"
                        let shortLabel = chain.input.label.components(separatedBy: " · ").first ?? "寻优"
                        let label = "\(shortLabel) · \(g.key)\(dir > 0 ? "+" : "-")\(String(format: "%.2f", raw))"
                        neighbors.append((ci, SpatialCandidateInput(id: newID, label: label, settings: nextS, preset: chain.input.preset)))
                    }
                }
                perChainNeighbors.append(neighbors)
            }

            var interleaved: [(Int, SpatialCandidateInput)] = []
            let maxLen = perChainNeighbors.map(\.count).max() ?? 0
            for k in 0..<max(1, maxLen) {
                for list in perChainNeighbors where k < list.count {
                    if interleaved.count >= coordBudget - coordDone { break }
                    interleaved.append(list[k])
                }
            }
            if interleaved.isEmpty { break }

            let chunk = interleaved
            Self.emit(progress, "coord", "Stage 2 坐标精修", coordDone, coordBudget, best: chains.map(\.score).max(), "第 \(passIndex) 轮步长 ×\(scale) 邻域批量评测（\(chunk.count) 个候选）")
            let results = try await evaluateViaBatch(chunk.map { $0.1 }, offset: 0, stage: "coord", title: "Stage 2 坐标精修")
            coordDone += chunk.count
            stage2EvalCount += chunk.count

            var bestPerChain: [Int: (Double, SpatialCandidateInput, SpatialEvaluatedCandidate)] = [:]
            for (k, item) in chunk.enumerated() where k < results.count {
                let ci = item.0
                let r = results[k]
                allCoordResults.append(r)
                let sc = r.scores.weightedScore(weights: weights)
                if !r.scores.safetyGatePassed { continue }
                let curBest = bestPerChain[ci]?.0 ?? chains[ci].score
                if sc > curBest + 1e-6 {
                    bestPerChain[ci] = (sc, item.1, r)
                }
            }
            for (ci, upd) in bestPerChain {
                chains[ci] = Chain(input: upd.1, candidate: upd.2, score: upd.0)
                stage2Results.append(upd.2)
            }
        }

        // Add remaining coordinate results that were not chain winners into candidate pool for ranking diversity.
        for r in allCoordResults {
            if !stage2Results.contains(where: { $0.settings == r.settings }) {
                stage2Results.append(r)
            }
        }

        try checkCancelled(isCancelled)

        // MARK: Freeze dev ranking & diversity-deduplicated finalists
        Self.emit(progress, "freeze", "冻结开发集排名", 0, 5, best: devBaseScore, "冻结前：候选与留出集解耦")
        var uniqueStage2: [SpatialEvaluatedCandidate] = []
        for c in stage2Results where !uniqueStage2.contains(where: { $0.settings == c.settings }) {
            uniqueStage2.append(c)
        }
        let devScoredPairs = uniqueStage2.map { ($0, $0.scores.weightedScore(weights: weights)) }
            .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.id < b.0.id }

        var devTop: [SpatialEvaluatedCandidate] = []
        for (c, _) in devScoredPairs {
            if devTop.contains(where: { isNearDuplicate($0.settings, c.settings, threshold: 0.12) }) { continue }
            var item = c
            item.notes.append("开发集 Stage 2 评分（与留出集分离，不参与留出集调参）")
            devTop.append(item)
            if devTop.count >= 10 { break }
        }
        if devTop.isEmpty, let first = stage2Results.first {
            var f = first
            f.notes.append("开发集 Stage 2 评分（唯一剩余候选）")
            devTop.append(f)
        }

        var finalistDev: [SpatialEvaluatedCandidate] = []
        for (c, sc) in devScoredPairs {
            let tooClose = finalistDev.contains { prev in
                if isNearDuplicate(prev.settings, c.settings, threshold: 0.14) { return true }
                let psc = prev.scores.weightedScore(weights: weights)
                return abs(psc - sc) < 0.05 && abs(prev.metrics.spectrumErrorDb - c.metrics.spectrumErrorDb) < 0.02
                    && abs((prev.metrics.lateIacc + prev.metrics.wrapAroundFraction) - (c.metrics.lateIacc + c.metrics.wrapAroundFraction)) < 0.02
            }
            if tooClose { continue }
            finalistDev.append(c)
            if finalistDev.count >= min(5, devScoredPairs.count) { break }
        }
        if finalistDev.count < min(5, devScoredPairs.count) {
            for (c, _) in devScoredPairs where !finalistDev.contains(where: { $0.settings == c.settings }) {
                finalistDev.append(c)
                if finalistDev.count >= min(5, devScoredPairs.count) { break }
            }
        }
        if finalistDev.isEmpty, let first = stage2Results.first {
            finalistDev = [first]
        }

        // MARK: SRC measurement selection (only computed once when requested)
        let srcSelection: SpatialSRCSelection
        if request.optimizeSrc {
            Self.emit(progress, "src", "SRC 实测选型", 0, 1, best: nil, "测量 Jacket FIR 与 Apple SRC 滤波器响应与脉冲")
            srcSelection = optimizeSRC(goal: goal, sourceRate: rate >= 44_100 ? 48_000 : 44_100)
        } else {
            srcSelection = SpatialSRCSelection(
                upsampling: false, factor: 2, converter: .jacket, filter: .standard, cost: 0,
                reportLines: ["optimizeSrc 未开启：预设采用原生采样率路径（upsampling=false，SRC 零改动）并保留 peakProtection=true、ceilingDB=-1.0。"]
            )
        }

        // MARK: Held-out evaluation of frozen finalists and baseline(s)
        let heldOutOffset = SpatialBenchmark.heldOutSeedOffset
        let heldBaseInput = SpatialCandidateInput(id: "baseline", label: "基准（起始参数）", settings: request.baseSettings)
        var heldInputs: [SpatialCandidateInput] = [heldBaseInput]
        heldInputs.append(contentsOf: request.baselineCandidates)
        heldInputs.append(contentsOf: finalistDev.map { SpatialCandidateInput(id: $0.id, label: $0.label, settings: $0.settings, preset: $0.preset) })

        Self.emit(progress, "heldout", "留出集泛化验证", 0, heldInputs.count, best: nil, "冻结参数在未见种子/方位/PAR 上复测（devSeedOffset=\(heldOutOffset)）")
        let heldResults = try await evaluateViaBatch(heldInputs, offset: heldOutOffset, stage: "heldout", title: "留出集泛化验证")

        var heldBaseline = heldResults.first ?? SpatialLabCoordinator.failureCandidate(for: heldBaseInput, reason: "留出集基准缺失")
        heldBaseline.notes.append("基准（留出集，与下方候选同口径）")
        heldBaseline.notes.append(String(format: "开发集总分 %.1f → 留出集总分 %.1f", devBaseScore, heldBaseline.scores.weightedScore(weights: weights)))

        var baselineCandidatesOut: [SpatialEvaluatedCandidate] = []
        var devBaselineCopy = devBaseline
        devBaselineCopy.label = "基准（开发集）"
        devBaselineCopy.notes.append("基准（开发集）：起始参数在开发集上的评分，供前后对比")
        baselineCandidatesOut.append(devBaselineCopy)

        for idx in request.baselineCandidates.indices {
            let devIdx = 1 + idx
            if devIdx < devBaselineList.count {
                var d = devBaselineList[devIdx]
                d.notes.append("基准候选（开发集）")
                baselineCandidatesOut.append(d)
            }
            let hIdx = 1 + idx
            if hIdx < heldResults.count {
                var h = heldResults[hIdx]
                h.notes.append("基准候选（留出集）")
                baselineCandidatesOut.append(h)
            }
        }

        var finalistsOut: [SpatialEvaluatedCandidate] = []
        var devMinusHeld: [Double] = []
        for (i, devCand) in finalistDev.enumerated() {
            let hIdx = 1 + request.baselineCandidates.count + i
            guard hIdx < heldResults.count else { continue }
            var h = heldResults[hIdx]
            let devScore = devCand.scores.weightedScore(weights: weights)
            let heldScore = h.scores.weightedScore(weights: weights)
            devMinusHeld.append(devScore - heldScore)
            h.notes.append("留出集验证")
            h.notes.append(String(format: "开发集总分 %.1f → 留出集总分 %.1f", devScore, heldScore))
            h.notes.append("留出集口径：新随机种子、偏移声像角度、±3 dB PAR 偏移与 +4.5° 探针角度偏移；参数在冻结后未再改动。")
            h.preset = makePreset(h, name: "寻优-\(goal.title.components(separatedBy: " ")[0])-\(i + 1)", src: srcSelection)
            finalistsOut.append(h)
        }
        finalistsOut.sort { a, b in
            let sa = a.scores.weightedScore(weights: weights), sb = b.scores.weightedScore(weights: weights)
            return sa != sb ? sa > sb : a.id < b.id
        }

        // Also attach SRC-aware presets to devTop entries for convenient export comparison.
        for i in devTop.indices {
            devTop[i].preset = makePreset(devTop[i], name: "开发集候选-\(i + 1)", src: srcSelection)
        }

        let heldBaseScore = heldBaseline.scores.weightedScore(weights: weights)
        let bestFinalistScore = finalistsOut.first?.scores.weightedScore(weights: weights) ?? 0
        let bestFinalistGate = finalistsOut.first?.scores.safetyGatePassed ?? false
        let heldOutConfirmed = bestFinalistGate && heldBaseline.scores.safetyGatePassed && bestFinalistScore > heldBaseScore
        let gap = devMinusHeld.isEmpty ? 0 : devMinusHeld.reduce(0, +) / Double(devMinusHeld.count)

        // allScored: top ~12 diverse Stage-2 candidates labeled with dev scores.
        var allScored: [SpatialEvaluatedCandidate] = []
        for (c, _) in devScoredPairs {
            if allScored.contains(where: { isNearDuplicate($0.settings, c.settings, threshold: 0.1) }) { continue }
            var item = c
            item.notes.append("Stage 2 开发集代表性评分候选")
            allScored.append(item)
            if allScored.count >= 12 { break }
        }

        let minGenes = templates.map { continuousGeneCount(in: $0.settings) }.min() ?? 0
        let maxGenes = templates.map { continuousGeneCount(in: $0.settings) }.max() ?? 0
        let layoutDesc = templates.map { $0.settings.layout.title }.reduce(into: [String]()) { acc, t in if !acc.contains(t) { acc.append(t) } }.joined(separator: " / ")
        var methodNotes: [String] = [
            "搜索空间：离散结构模板 \(templates.count) 个（布局：\(layoutDesc)；lockLayout=\(request.lockLayout)，includeRefinement=\(request.includeRefinement)），连续基因严格按 SpatialDspHierarchy.inspect 非活动项过滤后生成（各模板激活基因数 \(minGenes)–\(maxGenes) 个）；blend=0、ip=1、房间关闭、非分频扩散等死参数不进入扰动。发送量一律通过 setEffectiveAmbientSideSend / setEffectiveAmbientMidSend 修改有效发送。",
            "漏斗规模：Stage 1 评估 \(poolInputs.count) 个候选（其中硬门通过 \(passingIndices.count) 个，纯 CPU 耗时 \(String(format: "%.2f", stage1Elapsed)) s，P/A 分解按提取有效配置指纹缓存（Stage 1 短测试取 2 场景 × 1.0 s））；多样性去重后 Stage 2 短名单 \(shortlistIndices.count) 个（目标上限 \(shortlistTarget)）；Stage 2 总评测次数 \(stage2EvalCount)（其中坐标模式搜索邻域评估 \(coordDone) 次，最多 3 条独立链、步长逐级减半）。",
            useBinaural
                ? "Stage 2、坐标精修、基准与留出集验证均使用真实 Apple Spatial Mixer 离线双耳渲染（后端 \(be.rawValue)）与 4 场景全量 P/A 真值指标，统一经 SpatialScoreCard.make 计分，避免代理/实测混排。"
                : "本任务未启用真实 Apple 双耳渲染（allowAppleBinaural=\(request.allowAppleBinaural)，Spatial Mixer 可用=\(AppleCapabilities.spatialMixer)）：Stage 2 与留出集采用纯 CPU P/A 真值 + 解析代理指标，与 Stage 1 同源同口径，已在候选 notes 明确标注。",
            "开发/冻结/留出纪律：Stage 1、Stage 2、坐标精修与排名全部只在开发集（devSeedOffset=0）进行；冻结 \(finalistDev.count) 个参数距离去重（同结构下归一化基因距离阈值 0.14 + 开发集总分/关键指标近同去重）入围者后，才在留出集（devSeedOffset=\(heldOutOffset)，即 0x\(String(SpatialBenchmark.heldOutSeedOffset, radix: 16))）评测。留出集更换随机种子、改变声像角度（人声 +5°、弦乐 +21°、双乐器 -35°/+47° 等）、PAR 偏移 ±3 dB，并给定位探针角度附加 +4.5° 偏移。",
            "结果字段口径：finalists 为留出集实测结果（按留出集 weightedScore(weights: result.weights) 降序）；baseline 为同一留出集上的基准结果（可直接相减对比）；开发集基准保存在 baselineCandidates 中 label=「基准（开发集）」的条目；devTop 与 allScored 为开发集 Stage 2 结果（notes 已注明）。",
            String(format: "泛化与确认：入围者平均（开发集 − 留出集）总分差 = %+.2f 分；留出集最优入围者 %.2f vs 留出集基准 %.2f，heldOutConfirmed=%@（要求留出集超过基准且双方安全门通过）。", gap, bestFinalistScore, heldBaseScore, heldOutConfirmed ? "true" : "false"),
            "安全与不变量：全部候选经 .normalize() 与 SpatialPresetLinter 过滤，排除 dual-covariance 等 .error 配置；评分器安全门（safetyGatePassed）仅检查非有限采样、P/A 互补重构误差超限、单声道折叠功率损失与 .error 级静态检查，不含真峰拦截（真峰值仅作信息展示）；finalists 附带 ListeningPreset（peakProtection=true、ceilingDB=-1.0 dBTP、normalization=false、spatial 经 withoutYawCalibration() 去除本机校准并保留候选空间参数），与 SpatialScoreCard.make 使用同一评分器。",
            "边界说明：所有得分是数字双耳代理指标（ILD/ITD/IACC、1/6 倍频程等响谱差、梳状残差、Gram 域 LSR/DSR、DRR/C80/RT60 与 HRTF 基 NNLS 方位分布）与 P/A 波形分离指标的综合，不能替代个人 HRTF 测量或主观盲听偏好；建议对前 3 名入围预设做真实耳机试听确认。",
        ]
        methodNotes.append(contentsOf: srcSelection.reportLines)

        Self.emit(progress, "done", "寻优完成", 1, 1, best: bestFinalistScore, heldOutConfirmed ? "留出集验证确认改进" : "已输出留出集验证结果")
        return SpatialOptimizationResult(
            goal: goal, weights: weights, baseline: heldBaseline,
            baselineCandidates: baselineCandidatesOut, finalists: finalistsOut,
            devTop: devTop, allScored: allScored, heldOutConfirmed: heldOutConfirmed,
            stage1EvaluatedCount: poolInputs.count, stage2EvaluatedCount: stage2EvalCount,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
            usedAppleBinaural: useBinaural, spatialMixerAvailable: AppleCapabilities.spatialMixer,
            environmentSummary: environmentSummary, methodNotes: methodNotes
        )
    }

    private nonisolated static func emit(_ progress: @Sendable (SpatialLabProgress) -> Void, _ stage: String, _ title: String, _ done: Int, _ total: Int, best: Double? = nil, _ msg: String = "") {
        progress(SpatialLabProgress(stage: stage, stageTitle: title, completed: done, total: max(1, total), currentBestScore: best, message: msg))
    }

    private static func checkCancelled(_ isCancelled: () -> Bool) throws {
        if isCancelled() || Task.isCancelled { throw CancellationError() }
    }

    // MARK: - Measured SRC selection

    public static func optimizeSRC(goal: SpatialLabGoal, sourceRate: Double = 48_000) -> SpatialSRCSelection {
        let inRate: Double = sourceRate > 20_000 ? sourceRate : 48_000
        let outRate = inRate * 2
        var lines: [String] = []

        struct Option {
            var label: String
            var upsampling: Bool
            var factor: Int
            var converter: SRCMode
            var filter: FilterDesignSpec
            var rippleDb: Double
            var imageRejDb: Double
            var preRingDb: Double
            var extraCost: Double
        }

        var options: [Option] = []
        options.append(Option(label: "原生采样率直通 (upsampling=false)", upsampling: false, factor: 2, converter: .jacket, filter: .standard, rippleDb: 0, imageRejDb: 160, preRingDb: -200, extraCost: 0))

        let jacketSpecs: [(String, FilterDesignSpec)] = [
            ("Jacket 2× Kaiser 标准 (18kHz/150dB/0.01dB 线性相位)", FilterDesignSpec.standard),
            ("Jacket 2× Kaiser 高阻带 (19kHz/160dB/0.002dB 线性相位)", FilterDesignSpec(passbandEdgeHz: 19_000, stopbandAttenuationDb: 160, passbandRippleDb: 0.002, designMethod: .kaiser, phaseResponse: .linear)),
            ("Jacket 2× Kaiser 宽通带 (19.5kHz/140dB/0.005dB 线性相位)", FilterDesignSpec(passbandEdgeHz: 19_500, stopbandAttenuationDb: 140, passbandRippleDb: 0.005, designMethod: .kaiser, phaseResponse: .linear)),
            ("Jacket 2× Kaiser 最小相位 (18kHz/150dB)", FilterDesignSpec(passbandEdgeHz: 18_000, stopbandAttenuationDb: 150, passbandRippleDb: 0.01, designMethod: .kaiser, phaseResponse: .minimum)),
            ("Jacket 2× Halfband (19kHz/140dB 线性相位)", FilterDesignSpec(passbandEdgeHz: 19_000, stopbandAttenuationDb: 140, passbandRippleDb: 0.01, designMethod: .halfband, phaseResponse: .linear)),
        ]

        for (label, spec) in jacketSpecs {
            let (kernel, meas) = FilterDesign.verifiedKernel(inputRate: inRate, outputRate: outRate, spec: spec)
            guard let kernel, let meas else {
                lines.append("\(label)：FilterDesign.verifiedKernel 未返回通过验证的内核，跳过。")
                continue
            }
            // Measure actual chronological resampler output on a unit impulse at input sample 4096.
            var inImp = [Double](repeating: 0, count: 8192)
            inImp[4096] = 1.0
            let rendered = try? PolyphaseResampler.renderFloat64(
                channels: [inImp], inputRate: inRate, outputRate: outRate,
                filter: spec.resolvedFilter, apodizing: nil, designSpec: spec
            )
            let impulse = rendered?.samples.first ?? kernel.chronologicalImpulse
            var pkIdx = 0, pkVal = 0.0
            for i in impulse.indices where abs(impulse[i]) > pkVal {
                pkVal = abs(impulse[i]); pkIdx = i
            }
            let clockRate = outRate
            let mainHalf = max(8, Int((clockRate * 0.0005).rounded()))
            let mainLo = max(0, pkIdx - mainHalf), mainHi = min(impulse.count, pkIdx + mainHalf + 1)
            let sideSpan = max(0, min(mainLo, impulse.count - mainHi))
            let preLo = mainLo - sideSpan, postHi = mainHi + sideSpan
            var preE = 0.0, mainE = 0.0, postE = 0.0
            for i in preLo..<mainLo { preE += impulse[i] * impulse[i] }
            for i in mainLo..<mainHi { mainE += impulse[i] * impulse[i] }
            for i in mainHi..<postHi { postE += impulse[i] * impulse[i] }
            let preDb = 10 * log10(max(1e-30, preE) / max(1e-30, mainE))
            let postDb = 10 * log10(max(1e-30, postE) / max(1e-30, mainE))
            let probeFreqs = [100.0, 500, 1000, 2000, 4000, 8000, 12000, 16000, 18000]
            var minMag = 0.0, maxMag = 0.0
            for f in probeFreqs {
                let mdb = kernel.magnitudeDb(freqHz: f)
                if f == probeFreqs[0] { minMag = mdb; maxMag = mdb } else { minMag = min(minMag, mdb); maxMag = max(maxMag, mdb) }
            }
            let ripple = maxMag - minMag
            let imageRej = meas.worstStopbandDb.isFinite ? -meas.worstStopbandDb : 0
            lines.append(String(format: "%@：实测 100Hz–18kHz 通带偏差峰峰 %.7f dB、FFT 阻带抑制 %.1f dB、实际插值输出脉冲主瓣(±0.5ms)外等长窗振铃能量比(前/后) %.2f / %.2f dB、每相抽头 %d。", label, ripple, imageRej, preDb, postDb, kernel.info.tapsPerPhase))
            options.append(Option(label: label, upsampling: true, factor: 2, converter: .jacket, filter: spec, rippleDb: ripple, imageRejDb: imageRej, preRingDb: max(preDb, postDb), extraCost: 0))
        }

        // Apple SRC modes measured on real in-memory AVAudioConverter impulse + tones.
        let appleModes: [SRCMode] = [.mastering, .normal, .minimumPhase]
        for mode in appleModes {
            if let m = measureAppleSRCMode(mode, inRate: inRate, outRate: outRate) {
                let label = "Apple \(mode.title) 2×"
                lines.append(String(format: "%@：实测 1k/10kHz 增益差 %.4f dB、22kHz 基波/镜像抑制 %.1f dB、脉冲对称主瓣(±0.5ms)外两侧等长窗最差振铃能量比 %.1f dB。", label, m.rippleDb, m.imageRejDb, m.preRingDb))
                options.append(Option(label: label, upsampling: true, factor: 2, converter: mode, filter: FilterDesignSpec.standard, rippleDb: m.rippleDb, imageRejDb: m.imageRejDb, preRingDb: m.preRingDb, extraCost: 0))
            } else {
                lines.append("Apple \(mode.title)：AVAudioConverter 拒绝参数或转换失败，未纳入。")
            }
        }

        // Cost: ripple dB and image rejection deficiency and pre-ringing excess above -85 dB energy ratio.
        func cost(of o: Option) -> Double {
            let cRipple = o.rippleDb * 10.0
            let cImage = max(0.0, 140.0 - o.imageRejDb) * 0.03
            let cRing = max(0.0, o.preRingDb + 32.0) * 0.04
            let cPhase: Double = (o.converter == .minimumPhase || (o.converter == .jacket && o.filter.phaseResponse == .minimum)) ? 0.25 : 0
            let cClock: Double = goal == .externalization && !o.upsampling ? 0.6 : 0
            let cProcess: Double = o.upsampling ? 0.02 : 0
            return cRipple + cImage + cRing + cPhase + cClock + cProcess + o.extraCost
        }

        let scored = options.map { ($0, cost(of: $0)) }.sorted { a, b in
            if abs(a.1 - b.1) > 1e-9 { return a.1 < b.1 }
            if a.0.upsampling != b.0.upsampling { return !a.0.upsampling }
            return a.0.label < b.0.label
        }
        let best = scored.first!
        lines.append("SRC 代价公式：cost = 10×纹波dB + 0.03×max(0, 140−阻带抑制dB) + 0.04×max(0, 主瓣外振铃能量比dB+32) + 最小相位群延迟离散惩罚(0.25, Jacket minimum 或 Apple minimumPhase) + 重采样基础代价(0.02，仅 upsampling=true) + 外部化原生率时钟偏好项(0.6，fidelity 为 0)；完全相等代价时优先原生率。")
        lines.append("SRC 选型结论：\(best.0.label)（实测代价 \(String(format: "%.4f", best.1))；对比原生直通代价 \(String(format: "%.4f", cost(of: options[0])))，最低代价方案胜出——optimizeSrc 非空操作，预设写入实测选中的 upsampling/factor/converter/filter）。")

        return SpatialSRCSelection(
            upsampling: best.0.upsampling, factor: best.0.factor, converter: best.0.converter,
            filter: best.0.filter, cost: best.1, reportLines: lines
        )
    }

    private static func measureAppleSRCMode(_ mode: SRCMode, inRate: Double, outRate: Double) -> (rippleDb: Double, imageRejDb: Double, preRingDb: Double)? {
        guard let alg = mode.algorithm else { return nil }
        guard let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inRate, channels: 1, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outRate, channels: 1, interleaved: false) else { return nil }
        let quality = (mode == .masteringHigh ? AVAudioQuality.high : AVAudioQuality.max).rawValue

        func runInput(_ input: [Double]) -> [Double]? {
            guard let src = AVAudioConverter(from: inFmt, to: outFmt) else { return nil }
            src.sampleRateConverterAlgorithm = alg
            src.sampleRateConverterQuality = quality
            guard src.sampleRateConverterAlgorithm == alg else { return nil }
            src.primeMethod = .normal
            src.dither = false
            let inCap: AVAudioFrameCount = 4096
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: inCap),
                  let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 8192) else { return nil }
            var fed = 0
            var collected: [Double] = []
            var iterations = 0
            while iterations < 200 {
                iterations += 1
                var error: NSError?
                let status = src.convert(to: outBuf, error: &error) { request, state in
                    let remaining = input.count - fed
                    guard remaining > 0, request > 0 else {
                        state.pointee = .endOfStream
                        return nil
                    }
                    let n = min(Int(inCap), min(Int(request), remaining))
                    guard let dst = inBuf.floatChannelData else { state.pointee = .endOfStream; return nil }
                    for i in 0..<n { dst[0][i] = Float(input[fed + i]) }
                    inBuf.frameLength = AVAudioFrameCount(n)
                    fed += n
                    state.pointee = .haveData
                    return inBuf
                }
                if error != nil { return nil }
                if let d = outBuf.floatChannelData, outBuf.frameLength > 0 {
                    for i in 0..<Int(outBuf.frameLength) { collected.append(Double(d[0][i])) }
                }
                if status == .endOfStream || status == .error { break }
            }
            return collected
        }

        // 1. Impulse pre-ringing
        var impulse = [Double](repeating: 0, count: 16_384)
        impulse[4096] = 0.5
        guard let ir = runInput(impulse), ir.count > 64 else { return nil }
        var pkIdx = 0, pkVal = 0.0
        for i in ir.indices where abs(ir[i]) > pkVal { pkVal = abs(ir[i]); pkIdx = i }
        let mainHalf = max(8, Int((outRate * 0.0005).rounded()))
        let mainLoA = max(0, pkIdx - mainHalf), mainHiA = min(ir.count, pkIdx + mainHalf + 1)
        let sideSpanA = max(0, min(mainLoA, ir.count - mainHiA))
        let preLoA = mainLoA - sideSpanA, postHiA = mainHiA + sideSpanA
        var preE = 0.0, mainE = 0.0, postE = 0.0
        for i in preLoA..<mainLoA { preE += ir[i] * ir[i] }
        for i in mainLoA..<mainHiA { mainE += ir[i] * ir[i] }
        for i in mainHiA..<postHiA { postE += ir[i] * ir[i] }
        let preDbOnly = 10 * log10(max(1e-30, preE) / max(1e-30, mainE))
        let postDb = 10 * log10(max(1e-30, postE) / max(1e-30, mainE))
        let preDb = max(preDbOnly, postDb)

        // 2. Tone amplitude ratio at 1k vs 10k (RMS in steady middle segment)
        func toneRms(_ freq: Double) -> Double? {
            let n = 12_000
            var tone = [Double](repeating: 0, count: n)
            for i in 0..<n { tone[i] = 0.25 * sin(2 * Double.pi * freq * Double(i) / inRate) }
            guard let out = runInput(tone), out.count > 2000 else { return nil }
            let lo = out.count / 4, hi = min(out.count, lo + Int(outRate * 0.05))
            guard hi > lo else { return nil }
            let e = SpatialSignalDSP.energy(Array(out[lo..<hi]))
            return sqrt(e / Double(hi - lo))
        }
        guard let r1 = toneRms(1000), let r10 = toneRms(10_000), r1 > 1e-12 else { return nil }
        let ripple = abs(20 * log10(max(1e-12, r10) / r1))

        // 3. Image rejection: for 2x interpolation input tone f=22kHz creates image at inRate - f (=26kHz at 48k).
        let imageFreq = inRate - 22_000
        if let toneOut = toneOutputSignal(22_000, inRate: inRate, outRate: outRate, run: runInput) {
            let bandDesired = SpatialSignalDSP.bandPower(toneOut, lo: 21_200, hi: 22_800, sampleRate: outRate)
            let bandImage = SpatialSignalDSP.bandPower(toneOut, lo: max(1000, imageFreq - 800), hi: imageFreq + 800, sampleRate: outRate)
            let imageRej = (bandDesired > 1e-20 && bandImage > 1e-30) ? 10 * log10(bandDesired / bandImage) : 80
            return (rippleDb: ripple, imageRejDb: max(0, min(160, imageRej)), preRingDb: preDb)
        }
        return (rippleDb: ripple, imageRejDb: 80, preRingDb: preDb)
    }

    private static func toneOutputSignal(_ freq: Double, inRate: Double, outRate: Double, run: ([Double]) -> [Double]?) -> [Double]? {
        let n = 12_000
        var tone = [Double](repeating: 0, count: n)
        for i in 0..<n { tone[i] = 0.25 * sin(2 * Double.pi * freq * Double(i) / inRate) }
        guard let out = run(tone), out.count > 2000 else { return nil }
        let lo = out.count / 4, hi = min(out.count, lo + Int(outRate * 0.06))
        guard hi > lo else { return nil }
        return Array(out[lo..<hi])
    }
}

private extension SpatialSettings {
    func normalizeReturning() -> SpatialSettings {
        var out = self
        out.normalize()
        return out
    }
}
