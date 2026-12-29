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
        s.directionalFocus = 0
        s.primaryImagePreservation = 0.35
        s.primaryTransientProtection = 0.65
        s.primaryBassProtection = 0.6
        s.primaryImbalanceConstraint = 0.85
        s.primaryAmbientLearning = 0.9
        s.primaryStatisticalShrinkage = 0.65
        s.stabilizeCenter = true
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
        s.next.refinement = .off
        s.next.understand = false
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

    private static func setRefine(_ s: inout SpatialSettings, _ mode: RefinementMode, sustain: Bool = false, continuity: Bool = false) {
        s.next.refinement = mode
        s.next.sustainProtectionEnabled = sustain
        s.experiments.refineContinuity = continuity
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
            "refine:v1", "refine:p2", "refine:apes",
            "layout", "ambientRoute:v1", "ambientRoute:p2", "ambientRoute:apes", "frontStructure:v1", "frontStructure:p2", "frontStructure:apes",
            "roomEngine", "roomEngineDS", "roomScales", "roomCalibratedFeatures", "roomJacketFeatures",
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
            var pv2 = baselineSettings(modelKey: "v1")
            pv2.modelVersion = SpatialModelVersion.posteriorWiener
            out.append(cand("posteriorWiener", "统一后验 Wiener v2（隐藏）", stage, pv2))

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
            var s1 = b; s1.next.multiResolution = true
            out.append(cand("v1.multiRes", "v1 + 多分辨率", stage, s1))
            var s2 = b; s2.next.confidenceProtectionEnabled = true
            out.append(cand("v1.confProtect", "v1 + 主声置信保护", stage, s2))
            var s3 = b; s3.stabilizeCenter = false
            out.append(cand("v1.noStabilize", "v1 关闭稳定中央声像", stage, s3))
            var s4 = b; s4.experiments.stateSpacePrior = true
            out.append(cand("v1.stateSpace", "v1 + E7 状态空间先验", stage, s4))
            var s5 = b; s5.directionalFocus = 0.4; s5.primaryImagePreservation = 0.4
            out.append(cand("v1.focus0.4", "v1 + 方向聚焦 0.4（ip0.4）", stage, s5))
            var s6 = b; s6.primaryTransientProtection = 0.95
            out.append(cand("v1.trans0.95", "v1 起音保护 0.95", stage, s6))
            var s7 = b; s7.primaryTransientProtection = 0.3
            out.append(cand("v1.trans0.3", "v1 起音保护 0.3", stage, s7))
            var s8 = b; s8.primaryBassProtection = 0.92
            out.append(cand("v1.bass0.92", "v1 低频保护 0.92", stage, s8))
            var s9 = b; s9.primaryBassProtection = 0.25
            out.append(cand("v1.bass0.25", "v1 低频保护 0.25", stage, s9))
            var s10 = b; s10.primaryStatisticalShrinkage = 0.9
            out.append(cand("v1.shrink0.9", "v1 统计收缩 0.9", stage, s10))
            var s11 = b; s11.primaryStatisticalShrinkage = 0.2
            out.append(cand("v1.shrink0.2", "v1 统计收缩 0.2", stage, s11))
            return out

        case "refine":
            var out: [SpatialStageCandidate] = []
            let b = baselineSettings(modelKey: modelKey)
            let mTag = modelKey.uppercased()
            out.append(cand("\(modelKey).off", "\(mTag) 无精修", stage, b))
            var s1 = b; setRefine(&s1, .nmf)
            out.append(cand("\(modelKey).nmf", "\(mTag) NMF", stage, s1))
            var s2 = b; setRefine(&s2, .wpe, sustain: false)
            out.append(cand("\(modelKey).wpe", "\(mTag) WPE", stage, s2))
            var s3 = b; setRefine(&s3, .wpe, sustain: true)
            out.append(cand("\(modelKey).wpeSus", "\(mTag) WPE+持续音保护", stage, s3))
            var s4 = b; setRefine(&s4, .combined, sustain: false)
            out.append(cand("\(modelKey).combined", "\(mTag) NMF+WPE", stage, s4))
            var s5 = b; setRefine(&s5, .combined, sustain: true)
            out.append(cand("\(modelKey).combinedSus", "\(mTag) NMF+WPE+持续音保护", stage, s5))
            var s6 = b; setRefine(&s6, .nmf, sustain: false, continuity: true)
            out.append(cand("\(modelKey).nmfCont", "\(mTag) NMF+跨窗连续", stage, s6))
            var s7 = b; setRefine(&s7, .wpe, sustain: true, continuity: true)
            out.append(cand("\(modelKey).wpeSusCont", "\(mTag) WPE+持续保护+跨窗连续", stage, s7))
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

            var bed = SpatialSettings()
            bed.enabled = true; bed.layout = .ambienceBed; bed.sideGain = 1; bed.centerGain = 1
            bed.next.backend = .hrtfHQ; bed.roomEnabledAcrossLayouts = false; bed.erEnabled = false
            bed.trackingEnabled = false; bed.manualYawEnabled = false; bed.outputLimiter = false
            bed.speakerRadiusMeters = 1.5; bed.distanceReferenceMeters = 1.5; bed.distanceRolloffFactor = 0
            bed.normalize()
            out.append(cand("layout.ambienceBed", "立体声环境床（无分解）", stage, bed))

            var cf = SpatialSettings()
            cf.enabled = true; cf.layout = .crossfeed
            cf.naturalCrossfeedDb = -12; cf.naturalDelayMs = 0.28; cf.naturalCutoffHz = 1800
            cf.trackingEnabled = false; cf.manualYawEnabled = false; cf.outputLimiter = false
            cf.normalize()
            out.append(cand("layout.crossfeed", "独立 Crossfeed（扬声器串音）", stage, cf))

            var nat = ds
            nat.layout = .speakerNatural
            nat.naturalCrossfeedDb = -12; nat.naturalDelayMs = 0.28; nat.naturalCutoffHz = 1800
            nat.normalize()
            out.append(cand("layout.speakerNatural", "自然音箱（旧版隐藏）", stage, nat))
            return out

        case "ambientRoute":
            var out: [SpatialStageCandidate] = []
            for r in [AmbientRoute.points, AmbientRoute.bed, AmbientRoute.quad, AmbientRoute.diffuse, AmbientRoute.multiband] {
                var s = baselineSettings(modelKey: modelKey)
                s.next.ambient = r
                s.next.diffusionAmount = 0.8
                out.append(cand("route.\(r.rawValue)", "环境路由 \(r.rawValue)", stage, s))
            }
            var sCov = baselineSettings(modelKey: modelKey)
            sCov.next.ambient = .multiband; sCov.next.diffusionAmount = 0.8
            sCov.next.directionalSendCovarianceEnabled = true; sCov.next.covarianceStrength = 0.4
            out.append(cand("route.multiband.sendCov", "分频扩散 + 发送协方差 0.4", stage, sCov))

            var sResCov = baselineSettings(modelKey: modelKey)
            sResCov.next.ambient = .multiband; sResCov.next.diffusionAmount = 0.8
            sResCov.next.directionalSendCovarianceEnabled = false; sResCov.next.covarianceStrength = 0.4
            out.append(cand("route.multiband.resCov", "分频扩散 + 残余协方差 0.4", stage, sResCov))

            var sPar = baselineSettings(modelKey: modelKey)
            sPar.next.ambient = .diffuse; sPar.experiments.parametricScene = true; sPar.next.diffusionAmount = 0.7
            out.append(cand("route.diffuse.parametric", "四向扩散 + E6 参数声源映射", stage, sPar))
            return out

        case "frontStructure":
            var out: [SpatialStageCandidate] = []
            out.append(cand("front.pair", "双音箱（无精修）", stage, baselineSettings(modelKey: modelKey)))
            var pNmf = baselineSettings(modelKey: modelKey); pNmf.next.refinement = .nmf
            out.append(cand("front.pairNmf", "双音箱 + NMF（LCR 等成本对照）", stage, pNmf))

            var five = baselineSettings(modelKey: modelKey); five.next.fiveDirections = true
            five.next.diffusionAmount = 0.5
            out.append(cand("front.five", "五方向（无 NMF）", stage, five))
            var fiveN = five; fiveN.next.refinement = .nmf
            out.append(cand("front.fiveNmf", "五方向 + NMF", stage, fiveN))

            for amt in [0.25, 0.35, 0.50, 0.75, 1.0] {
                var s = baselineSettings(modelKey: modelKey)
                s.next.refinement = .nmf
                s.next.independentCenter = true
                s.next.centerAllocation = amt
                out.append(cand("front.lcr\(Int(amt * 100))", String(format: "独立中置 LCR %.0f%%（+NMF）", amt * 100), stage, s))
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

            var sJk = makeBase(); applyRoomEngine(&sJk, .jacket)
            out.append(cand("room.jacket", "Jacket 内嵌 ER+LR", stage, sJk))
            var sJkEr = makeBase(); applyRoomEngine(&sJkEr, .jacket, lateEnabled: false)
            out.append(cand("room.jacketEROnly", "Jacket 仅早反射（晚混响关）", stage, sJkEr))

            var sAp = makeBase(); applyRoomEngine(&sAp, .apple)
            out.append(cand("room.apple", "Apple Reverb", stage, sAp))

            var sRays = makeBase(); applyRoomEngine(&sRays, .rays)
            out.append(cand("room.rays", "镜像反射 + Apple Reverb", stage, sRays))

            var sCal = makeBase(); applyRoomEngine(&sCal, .calibrated)
            out.append(cand("room.calibrated", "分频镜像 + Jacket 晚混响（基础）", stage, sCal))
            var sCalB = sCal; sCalB.next.jointRoomBudget = true
            out.append(cand("room.calibrated.budget", "分频镜像 + 联动预算", stage, sCalB))

            var sFull = makeBase(); applyRoomEngine(&sFull, .calibrated)
            sFull.next.jointRoomBudget = true; sFull.next.fdnEnabled = true
            sFull.next.extraReflections = true; sFull.next.staggeredReflections = true
            sFull.next.lateSendBudgetEnabled = true
            out.append(cand("room.calibrated.full", "分频镜像全特性（预算+FDN+二阶+微时差+发送预算）", stage, sFull))
            return out

        case "roomScales":
            var out: [SpatialStageCandidate] = []
            for eng in [RoomEngine.jacket, RoomEngine.apple] {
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
            out.append(cand("cal.base", "分频镜像基础（无附加开关）", stage, calBase()))

            var a1 = calBase(); a1.next.jointRoomBudget = true
            out.append(cand("cal.add.budget", "+ 联动预算", stage, a1))
            var a2 = calBase(); a2.next.fdnEnabled = true
            out.append(cand("cal.add.fdn", "+ 八向 FDN", stage, a2))
            var a3 = calBase(); a3.next.lateSendBudgetEnabled = true
            out.append(cand("cal.add.lateSendBudget", "+ 晚场发送预算", stage, a3))
            var a4 = calBase(); a4.next.extraReflections = true
            out.append(cand("cal.add.extraRefl", "+ 二阶反射", stage, a4))
            var a5 = calBase(); a5.next.staggeredReflections = true
            out.append(cand("cal.add.staggered", "+ 微时差", stage, a5))

            func fullCal() -> SpatialSettings {
                var s = calBase()
                s.next.jointRoomBudget = true; s.next.fdnEnabled = true
                s.next.lateSendBudgetEnabled = true; s.next.extraReflections = true; s.next.staggeredReflections = true
                return s
            }
            out.append(cand("cal.full", "全特性开启", stage, fullCal()))
            var r1 = fullCal(); r1.next.jointRoomBudget = false
            out.append(cand("cal.full.noBudget", "全特性 − 联动预算", stage, r1))
            var r2 = fullCal(); r2.next.fdnEnabled = false
            out.append(cand("cal.full.noFDN", "全特性 − 八向 FDN", stage, r2))
            var r3 = fullCal(); r3.next.lateSendBudgetEnabled = false
            out.append(cand("cal.full.noLateSendBudget", "全特性 − 晚场发送预算", stage, r3))
            var r4 = fullCal(); r4.next.extraReflections = false
            out.append(cand("cal.full.noExtraRefl", "全特性 − 二阶反射", stage, r4))
            var r5 = fullCal(); r5.next.staggeredReflections = false
            out.append(cand("cal.full.noStaggered", "全特性 − 微时差", stage, r5))
            var r6 = calBase(); r6.next.lateEnabled = false
            out.append(cand("cal.noLate", "关闭晚混响（仅分频镜像早反射）", stage, r6))
            return out

        case "roomJacketFeatures":
            var out: [SpatialStageCandidate] = []
            func jkBase() -> SpatialSettings {
                var s = baselineSettings(modelKey: modelKey)
                applyRoomEngine(&s, .jacket)
                return s
            }
            out.append(cand("jk.base", "Jacket 标准房间", stage, jkBase()))
            var b1 = jkBase(); b1.next.lateEnabled = false
            out.append(cand("jk.noLate", "Jacket 关晚混响", stage, b1))
            for tp in [0.2, 0.5, 0.85] {
                var s = jkBase(); s.transientProtection = tp
                out.append(cand(String(format: "jk.transient%.2f", tp), String(format: "Jacket 房间瞬态保护 %.2f", tp), stage, s))
            }
            for lv in [-30.0, -22.0, -14.0] {
                var s = jkBase(); s.lateLevelDb = lv
                out.append(cand(String(format: "jk.lateLevel%d", Int(lv)), "Jacket 晚场电平 \(Int(lv)) dB", stage, s))
            }
            for damp in [3000.0, 6000.0, 10000.0] {
                var s = jkBase(); s.lateDampingHz = damp
                out.append(cand(String(format: "jk.damp%d", Int(damp)), "Jacket 阻尼 \(Int(damp)) Hz", stage, s))
            }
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
            for bk in [SpatialBackend.hrtfHQ, SpatialBackend.automatic] {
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
