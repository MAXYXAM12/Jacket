import AVFAudio
import Foundation

public struct PresetComparison: Equatable, Sendable {
    public var summaryLines: [String]
    public var safetyWarnings: [String]
}

public extension ListeningPreset {
    /// Human-readable diff summary for the apply confirmation dialog, plus
    /// explicit warnings when a preset turns off protection stages.
    func comparison(with current: SpatialSettings, peakProtection currentPeakProtection: Bool) -> PresetComparison {
        var lines: [String] = []
        if spatial.layout != current.layout {
            lines.append("方案：\(current.layout.title) → \(spatial.layout.title)")
        }
        if spatial.paSelection != current.paSelection {
            lines.append("分解模型偏好：\(current.savedPAModelTitle) → \(spatial.savedPAModelTitle)")
        } else if spatial.effectivePAModelTitle != current.effectivePAModelTitle {
            lines.append("实际分解模型：\(current.effectivePAModelTitle) → \(spatial.effectivePAModelTitle)")
        }
        if spatial.effectiveRoomEngine != current.effectiveRoomEngine || spatial.roomEnabledAcrossLayouts != current.roomEnabledAcrossLayouts {
            lines.append("房间引擎/开关：\(current.roomLabel) → \(spatial.roomLabel)")
        }
        if spatial.outputLimiter != current.outputLimiter {
            lines.append("双耳后级限幅：\(current.outputLimiter ? "开" : "关") → \(spatial.outputLimiter ? "开" : "关")")
        }
        if peakProtection != currentPeakProtection {
            lines.append("整曲峰值保护：\(currentPeakProtection ? "开" : "关") → \(peakProtection ? "开" : "关")")
        }
        return PresetComparison(summaryLines: lines, safetyWarnings: safetyWarnings(current: current, peakProtection: currentPeakProtection))
    }

    /// Notes shown only when applying the preset switches protection stages off
    /// relative to the current state. Linear presets assume Core Audio post-stage
    /// digital headroom handles peaks above 0 dBTP.
    func safetyWarnings(current: SpatialSettings, peakProtection currentPeakProtection: Bool) -> [String] {
        var warnings: [String] = []
        if currentPeakProtection && !peakProtection {
            warnings.append("将从开启切换为关闭「整曲峰值余量」：不做前级静态衰减与整曲预扫描，超出 0 dBTP 的余量由 Core Audio 后级衰减承担。")
        }
        if current.outputLimiter && !spatial.outputLimiter {
            warnings.append("将从开启切换为关闭「双耳后级限幅」，链路按纯线性 DSP 输出。")
        }
        return warnings
    }
}

public extension SpatialSettings {
    /// Exact pre-reverb early reflection send offset in dB relative to unit
    /// dry input (same formula as `SpatialRoomProcessor.earlyTaps` offset).
    var earlyNetSendDb: Double? {
        guard sideReverbBlend > 0 else { return nil }
        return earlyLevelDb + DirectionalRoom.wetTrimDB(self) + 20 * log10(sideReverbBlend)
    }

    /// Estimated extra FDN feedback buffer cost following the documented
    /// ~66 MiB/min at 48 kHz (~132 MiB/min at 96 kHz) scaling.
    static func fdnExtraCacheMiB(durationSeconds: Double?, sampleRate: Double) -> Double {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        let seconds = (durationSeconds ?? 0).isFinite && (durationSeconds ?? 0) > 0 ? durationSeconds! : 60
        return 66.0 * (seconds / 60.0) * (rate / 48_000.0)
    }

    static func fdnCostDescription(durationSeconds: Double?, sampleRate: Double) -> String {
        let mib = fdnExtraCacheMiB(durationSeconds: durationSeconds, sampleRate: sampleRate)
        let rateText = sampleRate.isFinite && sampleRate > 0 ? String(format: "%.0f kHz", sampleRate / 1000) : "输出率"
        let durationText: String
        if let d = durationSeconds, d.isFinite, d > 0 {
            let total = Int(d.rounded())
            durationText = String(format: "本曲 %d:%02d", total / 60, total % 60)
        } else {
            durationText = "按每分钟折算"
        }
        let sizeText = mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.0f MiB", mib)
        let hint = (durationSeconds ?? 0) > 300 || sampleRate >= 96_000
            ? "；长曲或高采样率建议优先双声道晚场" : ""
        return "\(durationText) · \(rateText)：预计增加 \(sizeText) 反馈缓存 + 8 个 HRTF 晚场点声源\(hint)。"
    }

    /// S3: list which stages actually participate in the effective prep config.
    var activeAnalysisStages: [String] {
        let cfg = SpatialPrepConfig(settings: self)
        var stages = [effectivePAModelTitle]
        if !hasPA { return ["P/A 旁路（直接双音箱）"] }
        stages.append("有效 Mid \(String(format: "%.3f", effectiveAmbientMidSend)) / Side \(String(format: "%.3f", effectiveAmbientSideSend)) 发送")
        if cfg.stateSpacePrior { stages.append("E7 先验平滑") }
        if cfg.multiResolution { stages.append("多分辨率") }
        if cfg.refine { stages.append("精修 " + cfg.refinement.label) }
        if cfg.protectSustains { stages.append("持续音保护") }
        if cfg.covarianceStrength > 0 { stages.append(String(format: "残余目标协方差 %.3f", cfg.covarianceStrength)) }
        if cfg.directionalSendCovariance > 0 { stages.append(String(format: "发送级协方差 %.3f", cfg.directionalSendCovariance)) }
        if cfg.understand { stages.append(AppleCapabilities.music ? "已请求乐器辅助" : "乐器辅助不可用，使用纯 DSP") }
        if primaryAmbientAlgorithm == .covarianceModel && modelVersion != effectiveModelVersion {
            stages.append("已保存的离线模型当前不生效（需协方差模型 + 自适应 P/A + 非 PHASE）")
        }
        return stages
    }

    /// S9 read-only clarity protection summary across pages.
    var clarityProtectionSummary: String {
        String(format: "分解主声瞬态保留 %.2f · 扩散瞬态保护 %.2f · 房间湿声瞬态抑制 %.2f · WPE 持续音保护 %@ · 晚场中低频避让 %@",
               primaryTransientProtection, next.diffusionTransient, transientProtection,
               next.sustainProtectionEnabled && next.refinement.usesWPE ? "开" : "关",
               next.lateSendBudgetEnabled ? "开" : "关")
    }
}

public enum AppleLimiterInfo {
    /// Reads the actual Peak Limiter component's default threshold parameter
    /// from its parameter tree. Never modifies audio or global settings.
    public static let thresholdSummary: String = {
        guard AppleCapabilities.limiter else { return "系统未提供 Apple Peak Limiter" }
        let effect = AVAudioUnitEffect(audioComponentDescription: AppleCapabilities.limiterComponent)
        guard let params = effect.auAudioUnit.parameterTree?.allParameters as? [AUParameter] else {
            return "组件参数树不可读（使用系统默认阈值）"
        }
        if let threshold = params.first(where: { $0.identifier.lowercased().contains("threshold") || $0.displayName.lowercased().contains("threshold") || $0.displayName.contains("阈值") }) {
            return String(format: "组件自身 Threshold = %.2f dB（parameterTree 实测默认值）", threshold.value)
        }
        return "组件参数树未找到 Threshold 标签（使用系统组件默认阈值）"
    }()
}
