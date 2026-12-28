import AVFoundation
import Foundation

/// Observations of the prepared PCM, captured by the preparation worker.
/// This value is carried with the audio, rather than reconstructed from preferences.
public struct PCMObservation: Codable, Equatable, Sendable {
    public let label: String
    public let rate: Double
    public let channels: Int
    public let frames: Int
    public let sampledPeakDBFS: [Double]
    public let sampledRMSDBFS: [Double]
    public let nonfiniteSamples: Int

    static func sample(_ buffer: AVAudioPCMBuffer, label: String) -> Self {
        let count = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        var peak = [Double](), rms = [Double](), bad = 0
        if let data = buffer.floatChannelData, count > 0 {
            let step = max(1, count / 8192)
            for c in 0..<channels {
                var m = 0.0, sum = 0.0, n = 0
                for i in stride(from:0,to:count,by:step) {
                    let v = Double(data[c][i])
                    if !v.isFinite { bad += 1; continue }
                    m = max(m,abs(v)); sum += v*v; n += 1
                }
                peak.append(20*log10(max(1e-15,m)))
                rms.append(10*log10(max(1e-30,sum/Double(max(n,1)))))
            }
        }
        return .init(label:label,rate:buffer.format.sampleRate,channels:channels,frames:count,
                     sampledPeakDBFS:peak,sampledRMSDBFS:rms,nonfiniteSamples:bad)
    }
}

public struct PreparedTrace: Codable, Equatable, Sendable {
    public let sourceChannels: Int
    public let src: String
    public let precision: String
    public let scheduling: String
    public var staticGain: String
    public let analysis: String
    public var scene: String
    public let room: String
    public var observations: [PCMObservation]
    public var customBinaural: String?
    public var spatialParameters: [String]

    static func build(sourceChannels: Int, rate: Double, target: Double, converter: SRCMode,
                      kernel: FilterKernelInfo?, direct: Bool, rolling: Bool, disk: Bool,
                      progressive: Bool, peak: Bool, normalization: Bool, config c: SpatialPrepConfig?,
                      buffer: AVAudioPCMBuffer? = nil, channels: SpatialChannels? = nil) -> Self {
        let src = abs(rate-target)<0.5 ? "同率旁路" : kernel?.summary ?? converter.title
        let scheduling = rolling ? (disk ? "分块分析 · 磁盘暂存" : "分块分析 · 内存") :
            (progressive ? "整曲分析 · 分段交付" : "整曲准备")
        var layout = "原始立体声", analysis = "旁路", room = "无离线房间", fields = [String]()
        if let c {
            layout = c.layout.title
            if c.layout == .adaptive {
                analysis = c.adaptiveAmbientBlend == 0 ? "P/A 旁路（强度 0）" :
                    c.primaryAmbientAlgorithm.title + (c.refine ? " · " + c.refinement.label : "")
                if c.adaptiveAmbientBlend > 0 && c.primaryAmbientAlgorithm == .covarianceModel {
                    fields.append("分解版本 " + SpatialModelVersion.title(c.modelVersion))
                    if c.stateSpacePrior { fields.append("E7 先验平滑") }
                }
                if c.adaptiveAmbientBlend > 0 {
                    layout = (c.fiveDirections ? "五方向" : c.centerAllocation > 0 ? "独立中置" : "双音箱") + " + " + c.ambient.rawValue
                    fields += [String(format:"环境强度 %.3f · Mid %.3f · Side %.3f",c.adaptiveAmbientBlend,c.midSend,c.sideSend),
                               String(format:"声像保真 %.3f · 方向聚焦有效 %.3f · 残余 / 发送级协方差 %.3f / %.3f",c.primaryImagePreservation,c.effectiveFocus,c.covarianceStrength,c.directionalSendCovariance),
                               "多分辨率 \(c.multiResolution ? "开" : "关") · 置信保护 \(c.confidenceProtection ? "开" : "关") · 乐器辅助请求 \(c.understand ? "开" : "关")"]
                }
            }
            if c.layout == .msThree {
                analysis = "M/S · 四段互补零相位分频"
                fields += [String(format:"实际分频 %.0f / %.0f / %.0f Hz · Mid ×%.2f · Side ×%.2f",c.bassMonoHz,c.sideMidCrossoverHz,c.hfSoftenFcHz,c.centerGain,c.sideGain)]
            }
            if c.layout.usesCrossfeed { analysis = "Crossfeed · 低通与对侧延迟" }
            if c.roomEnabled && (c.sideReverbBlend > 0 || (c.layout == .msThree && c.centerReverbBlend > 0)) { room = c.roomLateEnabled ? "Jacket ER + LR" : "Jacket ER" }
            if c.separateTail { room = c.fdnEnabled ? "独立八向 FDN" : "独立双声道晚场" }
        }
        var measurements: [PCMObservation] = []
        if let buffer { measurements.append(.sample(buffer,label:"SRC / 静态电平之后（双声道）")) }
        if let channels {
            let labels = channels.layout == .msThree ? ["Mid 中置", "Side 左", "−Side 右"] :
                ["前左 L", "前右 R", "前中 C", "内左", "内右"]
            for (i,b) in channels.buffers.enumerated() {
                measurements.append(.sample(b,label:i < labels.count ? labels[i] : "前方声源 #\(i+1)"))
            }
            if let b=channels.stereoBuffer {
                let name = channels.layout == .crossfeed ? "Crossfeed 输出" :
                    channels.layout == .ambienceBed ? "立体声环境床输出" : "录音环境声双声道"
                measurements.append(.sample(b,label:name))
            }
            for (i,b) in channels.routed.enumerated() { measurements.append(.sample(b,label:"环境路由 #\(i+1)")) }
            if let b=channels.lateBed { measurements.append(.sample(b,label:"独立晚场")) }
        }
        return .init(sourceChannels:sourceChannels,src:src,precision:direct ? "Float32 直通 PCM" :
            (abs(rate-target)<0.5 ? "Float64 分块计算 → Float32 PCM" :
                converter == .jacket ? "Float64 FIR 累加 → Float32 PCM" : "Apple SRC（内部精度由系统决定）→ Float32 PCM"),
            scheduling:scheduling,staticGain:peak || normalization ?
                [peak ? "干声峰值余量" : "",normalization ? "整曲向下归一化" : ""].filter{ !$0.isEmpty }.joined(separator:" + ") : "关闭",
            analysis:analysis,scene:layout,room:room,observations:measurements,spatialParameters:fields)
    }
}

public struct PipelineEvent: Codable, Equatable, Sendable {
    public let elapsedMS: Double
    public let message: String
}
public struct PipelineRow: Codable, Equatable, Sendable, Identifiable {
    public let title: String
    public let state: String
    public let detail: String
    public var id: String { title }
    public init(_ title:String, _ state:String, _ detail:String) {
        self.title=title; self.state=state; self.detail=detail
    }
}
public struct PipelineReport: Codable, Sendable {
    public let rows: [PipelineRow]
    public let events: [PipelineEvent]
    public let observations: [PCMObservation]
    public let spatialParameters: [String]
}
