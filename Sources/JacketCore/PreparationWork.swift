import Foundation

public final class PreparationWork: @unchecked Sendable {
    var offlineWindows = false
    var startedSpatial = false
    private let onStage: @Sendable (String) -> Void
    public let prefix: ((PreparedAudio, Int) -> Void)?
    let streamingGate: StreamingDecodeGate?
    public init(stage: @escaping @Sendable (String) -> Void = { _ in },
                prefix: ((PreparedAudio, Int) -> Void)? = nil,
                streamingGate: StreamingDecodeGate? = nil) {
        self.onStage = stage
        self.prefix = prefix
        self.streamingGate = streamingGate
    }
    public func stage(_ name: String) { onStage(name) }
}

/// A snapshot shared by the player and the settings summary. A growing prefix
/// is safe only when final gain is already known and the player accepts appends.
public struct PlaybackPlan: Equatable, Sendable {
    public let spatial: SpatialPrepConfig?
    public let canAppend: Bool
    public let reason: String
    public let streaming: Bool
    public let streamingBlockReason: String?
    public let progressiveBlockReason: String?
    public let measuresWholeTrackFirst: Bool
    public var summary: String {
        if streaming {
            if !canAppend { return "分块分析 · " + reason }
            return measuresWholeTrackFirst ? "整曲电平测量 → 分块分析 → 渐进起播" : "分块分析 · 渐进起播"
        }
        return reason
    }
    public init(_ s: SpatialSettings, peakProtection: Bool, normalization: Bool = false) {
        let cfg = s.enabled ? SpatialPrepConfig(settings:s) : nil
        spatial = cfg
        let modelBlock: String?
        if !s.enabled { modelBlock = "空间音频已关闭" }
        else if s.layout != .adaptive { modelBlock = "仅适用于自适应空间增强模式" }
        else if !s.hasModel { modelBlock = "在「P/A 分解」启用协方差模型并将分解强度设为非零" }
        else { modelBlock = nil }
        let phaseBlock = s.enabled && s.usesPhase
        streamingBlockReason = phaseBlock ? "PHASE 实时引擎采用整曲批次排程" : modelBlock
        measuresWholeTrackFirst = peakProtection || normalization
        streaming = !phaseBlock && (cfg?.streaming == true)
        if phaseBlock { progressiveBlockReason = "PHASE 采用完整准备后排程（支持暂停、继续与跳转）" }
        else if let modelBlock { progressiveBlockReason = modelBlock }
        else if peakProtection { progressiveBlockReason = "需要关闭电平页的整曲峰值余量" }
        else if !streaming { progressiveBlockReason = "需要流式分块分析" }
        else { progressiveBlockReason = nil }
        if s.enabled && s.usesObjectScene { reason = "动态对象分析与 Apple HRTF HQ 整曲预渲染" }
        else if phaseBlock { reason = "PHASE 实时引擎采用整曲批次排程" }
        else if let block = progressiveBlockReason { reason = peakProtection ? block : "整曲准备" }
        else if !s.progressiveStart { reason = "已选择完整准备后播放" }
        else { reason = "" }
        canAppend = reason.isEmpty
    }
}

public enum SpatialChange: Equatable {
    case live, graph, audio
}

public extension SpatialSettings {
    /// A graph edit must not invalidate analysis buffers that have identical
    /// preparation inputs.
    func change(from old: SpatialSettings, accumulating: Bool = false) -> SpatialChange {
        guard requiresPreparation(comparedTo:old) else { return .live }
        guard enabled, old.enabled, SpatialPrepConfig(settings:self) == SpatialPrepConfig(settings:old) else { return .audio }
        return .graph
    }
    var signalPath: String {
        guard enabled else { return "原始立体声" }
        if layout == .crossfeed { return "L/R → Crossfeed → 双声道输出" }
        if usesObjectScene { return "R9 场景分析 → 多对象反演 → 中心与边缘 + 立体声底层 → Apple HRTF HQ" }
        var steps: [String] = []
        switch layout {
        case .adaptive:
            if adaptiveAmbientBlend > 0 {
                let c = SpatialPrepConfig(settings: self)
                steps.append("P/A · " + effectivePAModelTitle)
                if c.confidenceProtection { steps.append("120–800 Hz 主声保护") }
                steps.append("M/S 发送")
                if usesIndependentCenter { steps.append("L/C/R 独立中置") }
                else if next.independentCenter { steps.append("前方双音箱（中置未启用）") }
                steps.append(effectiveAmbient.rawValue)
            } else { steps.append("仅前方双音箱") }
        default: steps.append(layout.title)
        }
        if effectiveRoomEnabled { steps.append(usesPhase ? "PHASE 空间混响" : effectiveRoomEngine.rawValue) }
        if SpatialPrepConfig(settings:self).fdnEnabled { steps.append("八向 FDN") }
        steps.append(effectiveBackend.rawValue)
        return steps.joined(separator:" → ")
    }
}
