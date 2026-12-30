import Foundation

/// Curated multi-stage candidate sets built directly against Swift properties
/// (never fragile raw JSON private keys) for corpus benchmark elimination.
public enum SpatialStageCatalog {
    public static func modelVersion(for key: String) -> String {
        switch key.lowercased() {
        case "p2": return SpatialModelVersion.paramWiener
        case "apes": return SpatialModelVersion.priorAPES
        default: return SpatialModelVersion.legacy
        }
    }

    /// Neutral linear testbed: flat EQ, unit gains, distance rolloff 0, room off,
    /// tracking off, linear output (peakProtection false, limiter off) since the
    /// user's Core Audio stage supplies downstream digital attenuation.
    public static func baselineSettings(modelKey: String = "v1") -> SpatialSettings {
        var s = SpatialSettings()
        s.enabled = true
        s.layout = .adaptive
        s.modelVersion = modelVersion(for: modelKey)
        s.primaryAmbientAlgorithm = .covarianceModel
        s.adaptiveAmbientBlend = 1.0
        s.next.midSend = 0.7
        s.next.sideSend = 0.9
        s.next.ambient = .points
        s.next.ambientAngle = 112
        s.next.backend = .hrtfHQ
        s.sideAzimuthDeg = 30
        s.sideGain = 1.0
        s.centerGain = 1.0
        s.sideLowGainDb = 0
        s.sideMidGainDb = 0
        s.sideUpperMidGainDb = 0
        s.sideHighGainDb = 0
        s.sideReverbBlend = 0
        s.centerReverbBlend = 0
        s.bassMonoEnabled = false
        s.primaryImagePreservation = 0.35
        s.primaryImbalanceConstraint = 0.85
        s.primaryAmbientLearning = 0.9
        s.primaryStatisticalShrinkage = 0.65
        s.speakerRadiusMeters = 1.5
        s.sideDistanceFactor = 1
        s.centerDistanceFactor = 1
        s.distanceReferenceMeters = 1.5
        s.distanceRolloffFactor = 0
        s.sideElevationMeters = 0
        s.centerElevationMeters = 0
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.next.adaptiveRoom = false
        s.next.backend = .hrtfHQ
        s.outputLimiter = false
        s.trackingEnabled = false
        s.manualYawEnabled = false
        s.manualYawDeg = 0
        s.streamingAnalysis = false
        s.normalize()
        return s
    }

    private static func cand(_ id: String, _ label: String, _ stage: String, _ s: SpatialSettings,
                             peakProtection: Bool = false, limiter: Bool = false) -> SpatialStageCandidate {
        var out = s
        out.outputLimiter = limiter
        out.normalize()
        return SpatialStageCandidate(id: id, label: label, stage: stage, settings: out,
                                     peakProtection: peakProtection, ceilingDb: -1.0, outputLimiter: limiter)
    }

    private static func applyRoomEngine(_ s: inout SpatialSettings, _ engine: RoomEngine, scale: SpatialReverbPreset = .mediumRoom,
                                        sideBlend: Double = 0.25, lateLevelDb: Double = -22, lateRt60: Double = 0.9,
                                        lateEnabled: Bool = true, earlyLevelDb: Double = -20) {
        s.roomEnabledAcrossLayouts = true
        s.next.room = engine
        s.erPreset = scale
        s.sideReverbBlend = sideBlend
        s.centerReverbBlend = 0.12
        s.lateLevelDb = lateLevelDb
        s.earlyLevelDb = earlyLevelDb
        s.lateRt60Seconds = lateRt60
        s.lateDampingHz = 6500
        s.next.lateEnabled = lateEnabled
        s.next.adaptiveRoom = true
    }

    public static func stageKeys() -> [String] {
        var keys = [
            "paModel", "paFlagsV1",
            "layout", "ambientRoute:v1", "ambientRoute:p2", "ambientRoute:apes", "frontStructure:v1", "frontStructure:p2", "frontStructure:apes",
            "roomEngine", "roomEngineDS", "roomScales", "roomCalibratedFeatures",
            "outputProtection", "backend", "streaming", "presets", "presetsLinear"
        ]
        keys.sort()
        return keys
    }

    public static func stageCandidates(for key: String, presetDir: String? = nil) -> [SpatialStageCandidate] {
        let parts = key.split(separator: ":").map(String.init)
        let base = parts[0]
        let modelKey = parts.count > 1 ? parts[1] : "v1"
        let stage = key

        switch base {
        case "paModel":
            var out: [SpatialStageCandidate] = []
            for (id, mk, title) in [
                ("v1", "v1", "协方差 v1"),
                ("p2", "p2", "Wiener P2"),
                ("apes", "apes", "方向先验 APES")
            ] {
                out.append(cand(id, title, stage, baselineSettings(modelKey: mk)))
            }

            var enh = baselineSettings(modelKey: "v1")
            enh.primaryAmbientAlgorithm = .enhanced
            out.append(cand("enhanced", "稳健 Wiener（enhanced）", stage, enh))

            var pca = baselineSettings(modelKey: "v1")
            pca.primaryAmbientAlgorithm = .classic
            out.append(cand("classic", "经典 PCA（classic）", stage, pca))

            var bypass = baselineSettings(modelKey: "v1")
            bypass.adaptiveAmbientBlend = 0
            out.append(cand("noDecomp", "不分解（blend=0 旁路）", stage, bypass))
            return out

        case "paFlagsV1":
            var out: [SpatialStageCandidate] = []
            let b = baselineSettings(modelKey: "v1")
            out.append(cand("v1.base", "v1 基线", stage, b))
            var s2 = b; s2.next.confidenceProtectionEnabled = true
            out.append(cand("v1.confProtect", "v1 + 主声置信保护", stage, s2))
            var s10 = b; s10.primaryStatisticalShrinkage = 0.9
            out.append(cand("v1.shrink0.9", "v1 统计收缩 0.9", stage, s10))
            var s11 = b; s11.primaryStatisticalShrinkage = 0.2
            out.append(cand("v1.shrink0.2", "v1 统计收缩 0.2", stage, s11))
            var s12 = b; s12.primaryAmbientLearning = 0.5
            out.append(cand("v1.learning0.5", "v1 环境学习 0.5", stage, s12))
            return out

        case "layout":
            var out: [SpatialStageCandidate] = []
            let ad = baselineSettings(modelKey: modelKey)
            out.append(cand("layout.adaptive", "自适应空间增强（P/A）", stage, ad))

            var ds = SpatialSettings()
            ds.enabled = true; ds.layout = .directStereo; ds.sideAzimuthDeg = 30; ds.sideGain = 1; ds.centerGain = 1
            ds.next.backend = .hrtfHQ; ds.roomEnabledAcrossLayouts = false; ds.erEnabled = false
            ds.trackingEnabled = false; ds.manualYawEnabled = false; ds.outputLimiter = false
            ds.speakerRadiusMeters = 1.5; ds.distanceReferenceMeters = 1.5; ds.distanceRolloffFactor = 0
            ds.normalize()
            out.append(cand("layout.directStereo", "虚拟双音箱 ±30°", stage, ds))

            var ms = SpatialSettings()
            ms.enabled = true; ms.layout = .msThree; ms.sideAzimuthDeg = 40
            ms.sideGain = 1; ms.centerGain = 1; ms.bassMonoEnabled = false
            ms.sideLowGainDb = 0; ms.sideMidGainDb = 0; ms.sideUpperMidGainDb = 0; ms.sideHighGainDb = 0
            ms.next.backend = .hrtfHQ; ms.roomEnabledAcrossLayouts = false; ms.erEnabled = false
            ms.trackingEnabled = false; ms.manualYawEnabled = false; ms.outputLimiter = false
            ms.speakerRadiusMeters = 1.5; ms.distanceReferenceMeters = 1.5; ms.distanceRolloffFactor = 0
            ms.normalize()
            out.append(cand("layout.msThree", "M/S 三路（±40°）", stage, ms))

            var cf = SpatialSettings()
            cf.enabled = true; cf.layout = .crossfeed
            cf.naturalCrossfeedDb = -12; cf.naturalDelayMs = 0.28; cf.naturalCutoffHz = 1800
            cf.trackingEnabled = false; cf.manualYawEnabled = false; cf.outputLimiter = false
            cf.normalize()
            out.append(cand("layout.crossfeed", "独立 Crossfeed（扬声器串音）", stage, cf))

            return out

        case "ambientRoute":
            var out: [SpatialStageCandidate] = []
            for r in AmbientRoute.selectableRoutes {
                var s = baselineSettings(modelKey: modelKey)
                s.next.ambient = r
                s.next.diffusionAmount = 0.8
                out.append(cand("route.\(r.rawValue)", "环境路由 \(r.rawValue)", stage, s))
            }
            var sPar = baselineSettings(modelKey: modelKey)
            sPar.next.ambient = .diffuse; sPar.experiments.parametricScene = true; sPar.next.diffusionAmount = 0.7
            out.append(cand("route.diffuse.parametric", "四向扩散 + E6 参数声源映射", stage, sPar))
            return out

        case "frontStructure":
            var out: [SpatialStageCandidate] = []
            out.append(cand("front.pair", "双音箱（基础 P/A）", stage, baselineSettings(modelKey: modelKey)))
            for amt in [0.35, 0.50, 0.75] {
                var s = baselineSettings(modelKey: modelKey)
                s.next.independentCenter = true
                s.next.centerAllocation = amt
                out.append(cand("front.lcr\(Int(amt * 100))", String(format: "独立中置 LCR %.0f%%（纯 DSP 相干中置）", amt * 100), stage, s))
            }
            return out

        case "roomEngine", "roomEngineDS":
            let lay: SpatialLayout = base == "roomEngineDS" ? .directStereo : .adaptive
            func makeBase() -> SpatialSettings {
                if lay == .directStereo {
                    var ds = SpatialSettings()
                    ds.enabled = true; ds.layout = .directStereo; ds.sideAzimuthDeg = 30; ds.sideGain = 1; ds.centerGain = 1
                    ds.next.backend = .hrtfHQ; ds.roomEnabledAcrossLayouts = false; ds.erEnabled = false
                    ds.trackingEnabled = false; ds.manualYawEnabled = false; ds.outputLimiter = false
                    ds.speakerRadiusMeters = 1.5; ds.distanceReferenceMeters = 1.5; ds.distanceRolloffFactor = 0
                    ds.normalize()
                    return ds
                }
                return baselineSettings(modelKey: modelKey)
            }
            var out: [SpatialStageCandidate] = []
            out.append(cand("room.off", "房间关闭（干房）", stage, makeBase()))

            var sAp = makeBase(); applyRoomEngine(&sAp, .apple)
            out.append(cand("room.apple", "Apple Reverb（中房尺度）", stage, sAp))
            var sApLight = makeBase(); applyRoomEngine(&sApLight, .apple, scale: .smallRoom, sideBlend: 0.12, lateLevelDb: -24)
            out.append(cand("room.apple.light", "Apple Reverb（轻小房间）", stage, sApLight))

            var sCal = makeBase(); applyRoomEngine(&sCal, .calibrated)
            out.append(cand("room.calibrated", "分频镜像 + 独立晚混响（基础）", stage, sCal))
            var sCalFdn = makeBase(); applyRoomEngine(&sCalFdn, .calibrated); sCalFdn.next.fdnEnabled = true
            out.append(cand("room.calibrated.fdn", "分频镜像 + 八向 FDN 晚混响", stage, sCalFdn))
            return out

        case "roomScales":
            var out: [SpatialStageCandidate] = []
            for eng in [RoomEngine.apple] {
                for sc in SpatialReverbPreset.selectableScales {
                    var s = baselineSettings(modelKey: modelKey)
                    applyRoomEngine(&s, eng, scale: sc)
                    out.append(cand("scale.\(eng.rawValue).\(sc.rawValue)", "\(eng.rawValue) · \(sc.title)", stage, s))
                }
            }
            out.append(cand("scale.off", "房间关闭对照", stage, baselineSettings(modelKey: modelKey)))
            return out

        case "roomCalibratedFeatures":
            func calBase() -> SpatialSettings {
                var s = baselineSettings(modelKey: modelKey)
                applyRoomEngine(&s, .calibrated)
                return s
            }
            var out: [SpatialStageCandidate] = []
            out.append(cand("cal.base", "分频镜像 + Schroeder 独立晚场", stage, calBase()))
            var fdn = calBase(); fdn.next.fdnEnabled = true
            out.append(cand("cal.fdn", "分频镜像 + 八向 FDN 晚混响", stage, fdn))
            var earlyOnly = calBase(); earlyOnly.next.lateEnabled = false
            out.append(cand("cal.earlyOnly", "分频镜像仅早反射（独立晚场关）", stage, earlyOnly))
            return out

        case "outputProtection":
            var out: [SpatialStageCandidate] = []
            for (baseId, s) in [
                ("apes", baselineSettings(modelKey: "apes")),
                ("direct", candDirectNeutral())
            ] {
                for pp in [false, true] {
                    for lim in [false, true] {
                        let id = "out.\(baseId).pp\(pp ? 1 : 0).lim\(lim ? 1 : 0)"
                        out.append(cand(id, "\(baseId) 余量保护=\(pp) 限幅=\(lim)", stage, s, peakProtection: pp, limiter: lim))
                    }
                }
            }
            return out

        case "backend":
            var out: [SpatialStageCandidate] = []
            for bk in [SpatialBackend.hrtfHQ] {
                var s = baselineSettings(modelKey: modelKey)
                s.next.backend = bk
                out.append(cand("backend.\(bk.rawValue)", "渲染后端 \(bk.rawValue)", stage, s))
            }
            return out

        case "streaming":
            var out: [SpatialStageCandidate] = []
            for st in [false, true] {
                var s = baselineSettings(modelKey: modelKey)
                s.streamingAnalysis = st
                out.append(cand("streaming.\(st ? 1 : 0)", "流式分块分析 streamingAnalysis=\(st)", stage, s))
            }
            return out

        case "presets", "presetsLinear":
            let overridePP: Bool? = base == "presetsLinear" ? false : nil
            let overrideLim: Bool? = base == "presetsLinear" ? false : nil
            var out: [SpatialStageCandidate] = []
            if let dir = presetDir {
                let fm = FileManager.default
                let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
                for f in files.filter({ $0.hasSuffix(".json") }).sorted() {
                    let u = URL(fileURLWithPath: dir).appendingPathComponent(f)
                    if let data = try? Data(contentsOf: u), let p = try? JSONDecoder().decode(ListeningPreset.self, from: data).validated() {
                        out.append(SpatialStageCandidate(preset: p, stage: stage, id: "preset.\(p.name.prefix(5).trimmingCharacters(in: CharacterSet.alphanumerics.inverted))",
                                                         overridePeakProtection: overridePP, overrideOutputLimiter: overrideLim))
                    }
                }
            }
            // Reference controls evaluated under same corpus reference.
            out.append(cand("ctrl.adaptiveRef", "对照：自适应参考默认参数", stage, SpatialSettings.adaptiveReference,
                            peakProtection: overridePP ?? true, limiter: overrideLim ?? false))
            var clean30 = SpatialSettings()
            clean30.enabled = true; clean30.layout = .directStereo; clean30.sideAzimuthDeg = 30
            clean30.next.backend = .hrtfHQ; clean30.roomEnabledAcrossLayouts = false; clean30.erEnabled = false
            clean30.trackingEnabled = false; clean30.outputLimiter = false
            clean30.normalize()
            out.append(cand("ctrl.clean30", "对照：干声双音箱 ±30° HRTF", stage, clean30))
            return out

        default:
            return []
        }
    }

    private static func candDirectNeutral() -> SpatialSettings {
        var ds = SpatialSettings()
        ds.enabled = true; ds.layout = .directStereo; ds.sideAzimuthDeg = 30
        ds.next.backend = .hrtfHQ; ds.roomEnabledAcrossLayouts = false; ds.erEnabled = false
        ds.trackingEnabled = false; ds.manualYawEnabled = false; ds.outputLimiter = false
        ds.normalize()
        return ds
    }

    public static func allCatalog(presetDir: String) -> [String: [SpatialStageCandidate]] {
        var out: [String: [SpatialStageCandidate]] = [:]
        for key in stageKeys() {
            out[key] = stageCandidates(for: key, presetDir: presetDir)
        }
        return out
    }
}
