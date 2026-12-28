import Foundation

/// The Apple helper starts at the same time as decode. Its timeline is only
/// needed for the sends, never for covariance estimation or refinement.
public final class PreparationWork: @unchecked Sendable {
    private let condition = NSCondition()
    // Owned by the serial preparation driver. Do not retry SRC after publication.
    var offlineWindows = false
    var startedSpatial = false
    private var timeline: MusicGuidance?
    private var blendStartSeconds: Double?
    private let onStage: @Sendable (String) -> Void
    public let prefix: ((PreparedAudio, Int) -> Void)?
    let streamingGate: StreamingDecodeGate?
    public init(expectsMusic: Bool,
                stage: @escaping @Sendable (String) -> Void = { _ in },
                prefix: ((PreparedAudio, Int) -> Void)? = nil,
                streamingGate: StreamingDecodeGate? = nil) {
        if !expectsMusic { timeline = MusicGuidance() }
        self.onStage = stage
        self.prefix = prefix
        self.streamingGate = streamingGate
    }
    public func stage(_ name: String) { onStage(name) }
    public func supply(_ music: MusicGuidance) {
        condition.lock()
        if timeline == nil { timeline = music }
        condition.broadcast()
        condition.unlock()
    }
    var hasTimeline: Bool {
        condition.lock(); defer { condition.unlock() }
        return timeline != nil
    }
    public var status: String {
        condition.lock(); defer { condition.unlock() }
        return timeline?.status ?? ""
    }
    /// Fixed media-time blend start for non-blocking music prior (B3). Set once
    /// and shared by every subsequent span so `w(t)` is identical everywhere.
    func nonBlockingBlendStart(markAt seconds: Double) -> Double {
        condition.lock()
        defer { condition.unlock() }
        if let existing = blendStartSeconds { return existing }
        blendStartSeconds = seconds
        return seconds
    }

    /// Only invoked on a non-realtime GCD worker, never a render thread.
    func waitForMusic(_ cancelled: () -> Bool) -> MusicGuidance {
        condition.lock()
        defer { condition.unlock() }
        if timeline == nil {
            condition.unlock()
            stage("等待 Apple 乐器活动分析")
            condition.lock()
        }
        while timeline == nil && !cancelled() {
            _ = condition.wait(until:Date(timeIntervalSinceNow:0.05))
        }
        return timeline ?? .init()
    }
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
        return canAppend ? "整曲分析 · 分段交付精修结果" : reason
    }
    public init(_ s: SpatialSettings, peakProtection: Bool, normalization: Bool = false) {
        let cfg = s.enabled ? SpatialPrepConfig(settings:s) : nil
        spatial = cfg
        let phase = s.enabled && s.usesPhase
        let modelBlock: String?
        if !s.enabled { modelBlock = "空间音频已关闭" }
        else if s.layout != .adaptive { modelBlock = "仅适用于自适应空间增强模式" }
        else if !s.hasModel { modelBlock = "在「P/A 分解」启用协方差模型并将分解强度设为非零" }
        else { modelBlock = nil }
        streamingBlockReason = phase ? "PHASE 使用整曲调度" : modelBlock
        measuresWholeTrackFirst = peakProtection || normalization
        streaming = cfg?.streaming == true && !phase
        if phase { progressiveBlockReason = "PHASE 使用整曲调度" }
        else if let modelBlock { progressiveBlockReason = modelBlock }
        else if peakProtection { progressiveBlockReason = "需要关闭电平页的整曲峰值余量" }
        else if !streaming && cfg?.refine != true { progressiveBlockReason = "需要分块分析或 P/A 精修" }
        else { progressiveBlockReason = nil }
        if let block = progressiveBlockReason { reason = phase || peakProtection ? block : "整曲准备" }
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
    /// preparation inputs. PHASE has no growing-buffer scheduler.
    func change(from old: SpatialSettings, accumulating: Bool = false) -> SpatialChange {
        if enabled && old.enabled && usesPhase != old.usesPhase { return .audio } // output clock changes
        guard requiresPreparation(comparedTo:old) else { return .live }
        guard enabled, old.enabled, SpatialPrepConfig(settings:self) == SpatialPrepConfig(settings:old),
              !(accumulating && (usesPhase != old.usesPhase)) else { return .audio }
        return .graph
    }
    var signalPath: String {
        guard enabled else { return "原始立体声" }
        if layout == .crossfeed { return "L/R → Crossfeed → 双声道输出" }
        var steps: [String] = []
        switch layout {
        case .adaptive:
            if adaptiveAmbientBlend > 0 {
                steps.append(primaryAmbientAlgorithm == .covarianceModel && next.refine ? "P/A · " + next.refinement.label : "P/A")
                if modelVersion != SpatialModelVersion.legacy {
                    steps.append(SpatialModelVersion.title(modelVersion))
                }
                if SpatialPrepConfig(settings:self).protectSustains { steps.append("持续音保护") }
                if SpatialPrepConfig(settings:self).effectiveFocus > 0 { steps.append("方向聚焦") }
                let c=SpatialPrepConfig(settings:self)
                if c.multiResolution { steps.append("多分辨率") }
                if c.confidenceProtection { steps.append("120–800 Hz 主声保护") }
                if c.covarianceStrength>0 { steps.append(String(format:"目标协方差 %.3f",c.covarianceStrength)) }
                if c.directionalSendCovariance>0 { steps.append(String(format:"发送级协方差 %.3f",c.directionalSendCovariance)) }
                if next.understand { steps.append("乐器辅助") }
                steps.append("M/S 发送")
                if usesFiveDirections { steps.append("五方向主声") }
                else if next.fiveDirections { steps.append(usesPhase ? "前方双音箱（PHASE 下五方向不生效）" : "前方双音箱（五方向未启用）") }
                else if usesIndependentCenter { steps.append("L/C/R 独立中置") }
                else if next.independentCenter { steps.append("前方双音箱（中置未启用）") }
                steps.append(effectiveAmbient.rawValue)
            } else { steps.append("仅前方双音箱") }
        default: steps.append(layout.title)
        }
        if effectiveRoomEnabled { steps.append(usesPhase ? "PHASE 房间" : effectiveRoomEngine.rawValue) }
        if SpatialPrepConfig(settings:self).fdnEnabled { steps.append("八向 FDN") }
        steps.append(effectiveBackend.rawValue)
        return steps.joined(separator:" → ")
    }
}
