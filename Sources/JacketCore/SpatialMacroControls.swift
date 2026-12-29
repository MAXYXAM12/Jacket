import Foundation

public enum SpatialMacroKey: String, Codable, CaseIterable, Sendable {
    case width
    case focus
    case ambience
    case roomWet
    case bassTightness

    public var title: String {
        switch self {
        case .width: return "声场外化与宽度"
        case .focus: return "主体聚焦与清晰度"
        case .ambience: return "环境包围量"
        case .roomWet: return "房间湿润感"
        case .bassTightness: return "低频紧实度"
        }
    }

    public var subtitle: String {
        switch self {
        case .width: return "左小居中贴头 · 右大声场探出头外"
        case .focus: return "左偏环绕氛围 · 右人声与主体扎实居中"
        case .ambience: return "送入环绕/环境总线的比例"
        case .roomWet: return "房间反射与余韵丰满程度"
        case .bassTightness: return "低频单声道化与低频保护"
        }
    }

    public var range: ClosedRange<Double> { 0...1 }
}

public struct SpatialMacroState: Equatable, Sendable {
    public var key: SpatialMacroKey
    public var value: Double
    public var isActive: Bool
    public var inactiveReason: String?
    public var affectsText: String

    public init(key: SpatialMacroKey, value: Double, isActive: Bool, inactiveReason: String?, affectsText: String) {
        self.key = key
        self.value = value
        self.isActive = isActive
        self.inactiveReason = inactiveReason
        self.affectsText = affectsText
    }
}

/// Documented perceptual macro mappings onto existing SpatialSettings fields.
/// Invariants: never crosses adaptiveAmbientBlend to 0 unintentionally, never
/// pushes primaryImagePreservation to 1 unless explicitly requested at exact 1,
/// uses SpatialEffectiveControls for effective send scaling, normalizes on write.
public enum SpatialMacroControls {
    public static func state(_ key: SpatialMacroKey, in s: SpatialSettings) -> SpatialMacroState {
        let v = read(key, in: s)
        let reports = SpatialDspHierarchy.inspect(settings: s, liveInput: false)
        _ = reports
        switch key {
        case .width:
            if !s.enabled { return .init(key: key, value: v, isActive: false, inactiveReason: "空间音频总开关已关闭", affectsText: "开启空间音频后调节声场宽度与外化") }
            if !s.layout.hasPointSources && s.layout != .crossfeed {
                return .init(key: key, value: v, isActive: false, inactiveReason: "当前为环境床布局，声场随听者姿态呈现", affectsText: "切换到双音箱、M/S 或自适应方案后可调宽度")
            }
            return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: s.layout == .adaptive ? "联动前方音箱角、侧后环境角与差异成分环境发送" : (s.layout == .msThree ? "联动音箱方位角与 Side 分频展宽" : "调整前方虚拟音箱夹角"))
        case .focus:
            if s.layout == .adaptive && s.hasModel && s.effectiveModelVersion == SpatialModelVersion.paramWiener {
                let reason = s.canAdjustPAImage ? nil : "P2 基础掩膜固定；滑块仅在开启精修聚焦或分频发送去相关时改变输出"
                return .init(key: key, value: v, isActive: s.canAdjustPAImage, inactiveReason: reason, affectsText: "P2 模式下联动精修聚焦、发送去相关与环境发送量")
            }
            if s.layout == .adaptive && s.hasPA {
                return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: "联动声像保真、共同成分环境发送与中置稳定")
            }
            if s.layout == .msThree {
                return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: "联动 Mid 总电平与 Side 宽度能量")
            }
            return .init(key: key, value: v, isActive: false, inactiveReason: "当前方案不做主体/环境分解，请用「声场外化与宽度」调整", affectsText: "自适应方案下控制主体分离与聚焦")
        case .ambience:
            if s.layout != .adaptive || !s.enabled {
                return .init(key: key, value: v, isActive: false, inactiveReason: "环境包围量需要开启自适应空间增强", affectsText: "控制送入环绕/环境声路的能量比例")
            }
            return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: "等比缩放环境总发送（保持当前 Mid/Side 配比）")
        case .roomWet:
            if !s.enabled || !s.layout.supportsRoom {
                return .init(key: key, value: v, isActive: false, inactiveReason: "当前布局不支持人工房间", affectsText: "控制房间反射与混响尾音发送")
            }
            return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: s.effectiveRoomEnabled ? "联动房间发送量与晚混响/Apple Reverb 电平" : "打开房间开关并设定安全湿声比例")
        case .bassTightness:
            if !s.enabled || (s.layout != .msThree && s.layout != .adaptive) {
                return .init(key: key, value: v, isActive: false, inactiveReason: "低频紧实度在 M/S 三路或自适应方案下可用", affectsText: "M/S 下控制低频单声道分界；自适应下控制低频保护")
            }
            return .init(key: key, value: v, isActive: true, inactiveReason: nil, affectsText: s.layout == .msThree ? "提高低频单声道分界频率，减少低频外飘" : "提高分解低频保护，减少低频被抽到环境")
        }
    }

    public static func read(_ key: SpatialMacroKey, in s: SpatialSettings) -> Double {
        switch key {
        case .width:
            switch s.layout {
            case .adaptive:
                return clamp01((s.sideAzimuthDeg - 24) / 22 * 0.45 + (s.next.ambientAngle - 105) / 40 * 0.3 + (s.effectiveAmbientSideSend - 0.3) / 0.65 * 0.25)
            case .msThree:
                return clamp01((s.sideAzimuthDeg - 25) / 35 * 0.5 + (s.sideMidGainDb + 6) / 14 * 0.5)
            default:
                return clamp01((s.sideAzimuthDeg - 25) / 35)
            }
        case .focus:
            switch s.layout {
            case .adaptive where s.hasModel:
                if s.effectiveModelVersion == SpatialModelVersion.paramWiener {
                    return clamp01(1 - (s.effectiveAmbientSideSend - 0.2) / 0.7)
                }
                return clamp01(1 - (s.primaryImagePreservation - 0.1) / 0.7 * 0.75 - (s.effectiveAmbientSideSend - 0.2) / 0.7 * 0.25)
            case .adaptive:
                return clamp01(1 - s.effectiveAmbientSideSend)
            case .msThree:
                return clamp01(1 - (s.sideMidGainDb + 8) / 16)
            default:
                return 0.5
            }
        case .ambience:
            return clamp01(0.5 * (s.effectiveAmbientMidSend + s.effectiveAmbientSideSend))
        case .roomWet:
            guard s.effectiveRoomEnabled else { return 0 }
            return clamp01(s.sideReverbBlend / 0.7 * 0.6 + max(0, min(1, (s.lateLevelDb + 38) / 30)) * 0.4)
        case .bassTightness:
            if s.layout == .msThree {
                return s.bassMonoEnabled ? clamp01((s.bassMonoHz - 40) / 260) : 0
            }
            return clamp01(s.primaryBassProtection)
        }
    }

    public static func apply(_ key: SpatialMacroKey, value raw: Double, to s: inout SpatialSettings) {
        guard raw.isFinite else { return }
        let v = clamp01(raw)
        switch key {
        case .width:
            switch s.layout {
            case .adaptive:
                s.sideAzimuthDeg = 24 + 22 * v
                s.next.ambientAngle = 105 + 40 * v
                let targetSide = 0.3 + 0.6 * v
                s.setEffectiveAmbientSideSend(targetSide)
                s.normalize()
            case .msThree:
                s.sideAzimuthDeg = 25 + 35 * v
                s.sideMidGainDb = -6 + 10 * v
                s.sideUpperMidGainDb = -6 + 8 * v
                s.sideHighGainDb = -10 + 6 * v
                s.normalize()
            case .crossfeed:
                s.activeCrossfeedGain = -6 - 10 * (1 - v)
                s.normalize()
            default:
                s.sideAzimuthDeg = 25 + 35 * v
                s.normalize()
            }
        case .focus:
            if s.layout == .adaptive && s.hasModel {
                if s.effectiveModelVersion == SpatialModelVersion.paramWiener {
                    s.setEffectiveAmbientSideSend(0.2 + 0.6 * (1 - v))
                    s.setEffectiveAmbientMidSend(min(1, 0.62 - 0.3 * v))
                    if s.next.refinement != .off { s.directionalFocus = 0.5 * v }
                } else {
                    s.primaryImagePreservation = min(0.95, 0.12 + 0.68 * v)
                    let sideTarget = 0.75 - 0.5 * v
                    let midTarget = 0.62 - 0.35 * v
                    s.setEffectiveAmbientSideSend(sideTarget)
                    s.setEffectiveAmbientMidSend(midTarget)
                    if s.effectiveAmbientSideSend < 0.05 { s.setEffectiveAmbientSideSend(0.05) }
                }
            } else if s.layout == .adaptive && s.hasPA {
                let sideTarget = 0.8 - 0.6 * v
                let midTarget = 0.65 - 0.4 * v
                s.setEffectiveAmbientSideSend(sideTarget)
                s.setEffectiveAmbientMidSend(midTarget)
            } else if s.layout == .msThree {
                s.centerGain = 0.85 + 0.2 * v
                s.sideMidGainDb = -8 + 8 * (1 - v)
                s.sideUpperMidGainDb = -8 + 8 * (1 - v)
            }
            s.normalize()
        case .ambience:
            // Scale both effective sends together, preserving their ratio and
            // keeping P/A active without resetting the user's blend factor.
            if s.layout == .adaptive {
                let baseMid = s.effectiveAmbientMidSend
                let baseSide = s.effectiveAmbientSideSend
                let currentMean = 0.5 * (baseMid + baseSide)
                if currentMean > 0.01 {
                    let ratio = v / currentMean
                    s.setEffectiveAmbientMidSend(min(1, baseMid * ratio))
                    s.setEffectiveAmbientSideSend(min(1, baseSide * ratio))
                } else if v > 0.0001 {
                    s.adaptiveAmbientBlend = 1
                    s.next.midSend = min(1, 0.7 * v)
                    s.next.sideSend = min(1, 0.9 * v)
                    s.normalize()
                }
                if v <= 0.0001 {
                    s.setEffectiveAmbientMidSend(0)
                    s.setEffectiveAmbientSideSend(0)
                    if s.adaptiveAmbientBlend <= 0 { s.adaptiveAmbientBlend = 1 }
                    s.normalize()
                }
            }
        case .roomWet:
            if v <= 0.001 {
                s.roomEnabledAcrossLayouts = false
            } else {
                s.roomEnabledAcrossLayouts = true
                s.sideReverbBlend = min(0.75, 0.12 + 0.58 * v)
                s.centerReverbBlend = min(0.45, 0.04 + 0.2 * v)
                s.next.lateEnabled = true
                if s.effectiveRoomEngine == .jacket || s.usesCalibratedRoom {
                    s.lateLevelDb = -34 + 18 * v
                    s.earlyLevelDb = -28 + 14 * v
                } else {
                    s.lateLevelDb = -36 + 24 * v
                }
            }
            s.normalize()
        case .bassTightness:
            if s.layout == .msThree {
                s.bassMonoEnabled = true
                s.bassMonoHz = 40 + 260 * v
            } else {
                s.primaryBassProtection = v
            }
            s.normalize()
        }
    }

    private static func clamp01(_ x: Double) -> Double {
        guard x.isFinite else { return 0 }
        return min(1, max(0, x))
    }
}
