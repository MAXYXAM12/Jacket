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
                    c.primaryAmbientAlgorithm.title
                if c.adaptiveAmbientBlend > 0 && c.primaryAmbientAlgorithm == .covarianceModel {
                    fields.append("分解版本 " + SpatialModelVersion.title(c.modelVersion))
                }
                if c.adaptiveAmbientBlend > 0 {
                    layout = (c.centerAllocation > 0 ? "L/C/R 三总线" : "双音箱") + " + " + c.ambient.rawValue
                    fields += [String(format:"环境强度 %.3f · Mid %.3f · Side %.3f",c.adaptiveAmbientBlend,c.midSend,c.sideSend),
                               String(format:"声像保真 %.3f · 统计收缩 %.3f",c.primaryImagePreservation,c.primaryStatisticalShrinkage),
                               "置信保护 \(c.confidenceProtection ? "开" : "关")"]
                }
            }
            if let o = c.objectOptions {
                layout = o.anonymous ? "R9 动态对象 · R11 匿名双源" : "R9 动态对象"
                if o.followMotion { fields.append("R12 · 双源共同移动") }
                if o.handoff { fields.append("R12 · 长曲跨场景续接") }
                analysis = "跨频分组 · 交会网络 · MNMF / 复协方差 EM · 多通道 Wiener"
                fields.append(String(format:"对象发送 %.0f%% · 宽度 %.0f%% · ±%.0f°",o.send*100,o.spread*100,o.width))
            } else if let amount = c.nextMix {
                layout = "Next R10 · L/C/R"
                analysis = "时频声像 · 双源 MNMF · R9 交会判断"
                fields.append(String(format:"中置发送上限 %.0f%% · 570–8300 Hz",amount*100))
            } else if c.layout == .msThree {
                analysis = "M/S · 四段互补零相位分频"
                fields += [String(format:"实际分频 %.0f / %.0f / %.0f Hz · Mid ×%.2f · Side ×%.2f",c.bassMonoHz,c.sideMidCrossoverHz,c.hfSoftenFcHz,c.centerGain,c.sideGain)]
            }
            if c.layout.usesCrossfeed { analysis = "Crossfeed · 低通与对侧延迟" }
            if c.separateTail { room = c.fdnEnabled ? "分频镜像 + 八向 FDN 晚场" : "分频镜像 + 独立晚场" }
        }
        var measurements: [PCMObservation] = []
        if let buffer { measurements.append(.sample(buffer,label:c?.objectOptions != nil ? "R9 · Apple HQ 双耳" : "SRC / 静态电平之后（双声道）")) }
        if let channels {
            let labels = c?.nextMix != nil ? ["中置 C","左 L","右 R"] : channels.layout == .msThree ? ["Mid 中置", "Side 左", "−Side 右"] :
                ["前左 L", "前右 R", "前中 C", "内左", "内右"]
            for (i,b) in channels.buffers.enumerated() {
                measurements.append(.sample(b,label:i < labels.count ? labels[i] : "前方声源 #\(i+1)"))
            }
            if let b=channels.stereoBuffer {
                let name = channels.layout == .crossfeed ? "Crossfeed 输出" : "录音环境声双声道"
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
