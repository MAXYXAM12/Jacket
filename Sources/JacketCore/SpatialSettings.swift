import AVFAudio
import Foundation

// MARK: - 枚举

/// 空间化布局：
/// - `msThree`：M=(L+R)/2 放正前 0°、S=(L−R)/2 放左 −az、−S 放右 +az（默认，朝前 + 宽 + 出脑）
/// - `directStereo`：L 放左 −az、R 放右 +az（更接近传统双音箱，染色少）
/// - `ambienceBed`：原立体声作为环境床整体渲染（无需拆分，旋转时声场整体转动）
public enum SpatialLayout: String, CaseIterable, Codable, Identifiable, Sendable {
    case msThree
    case directStereo
    case ambienceBed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .msThree: return "M/S 三路"
        case .directStereo: return "L/R 直放两路"
        case .ambienceBed: return "立体声环境床"
        }
    }

    public var detail: String {
        switch self {
        case .msThree: return "中置 M 在正前，侧声道 S 在 ±方位角（需要离线拆三路）"
        case .directStereo: return "左右声道直接作为 ±方位角两个点声源（离线拆两路）"
        case .ambienceBed: return "原立体声整体作为环境床渲染并随头旋转（不拆分）"
        }
    }

    public var sourceCount: Int {
        switch self {
        case .msThree: return 3
        case .directStereo: return 2
        case .ambienceBed: return 0
        }
    }
}

public enum SpatialTrackerSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case visionCamera
    case airPodsMotion

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .visionCamera: return "摄像头（Vision 人脸）"
        case .airPodsMotion: return "AirPods（CMHeadphoneMotion）"
        }
    }
}

public enum SpatialReverbPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case smallRoom, mediumRoom, largeRoom, mediumHall, largeHall, plate
    case mediumChamber, largeChamber, cathedral, largeRoom2, mediumHall2, mediumHall3, largeHall2

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smallRoom: return "小房间"
        case .mediumRoom: return "中房间"
        case .largeRoom: return "大房间"
        case .mediumHall: return "中厅"
        case .largeHall: return "大厅"
        case .plate: return "板式混响"
        case .mediumChamber: return "中混响室"
        case .largeChamber: return "大混响室"
        case .cathedral: return "教堂"
        case .largeRoom2: return "大房间 2"
        case .mediumHall2: return "中厅 2"
        case .mediumHall3: return "中厅 3"
        case .largeHall2: return "大厅 2"
        }
    }

    public var avPreset: AVAudioUnitReverbPreset {
        switch self {
        case .smallRoom: return .smallRoom
        case .mediumRoom: return .mediumRoom
        case .largeRoom: return .largeRoom
        case .mediumHall: return .mediumHall
        case .largeHall: return .largeHall
        case .plate: return .plate
        case .mediumChamber: return .mediumChamber
        case .largeChamber: return .largeChamber
        case .cathedral: return .cathedral
        case .largeRoom2: return .largeRoom2
        case .mediumHall2: return .mediumHall2
        case .mediumHall3: return .mediumHall3
        case .largeHall2: return .largeHall2
        }
    }
}

// MARK: - 用户参数

/// 全部可在「设置 → 高级」里编辑的参数；Codable 持久化到 UserDefaults。
public struct SpatialSettings: Codable, Equatable, Sendable {

    // 总开关与布局
    public var enabled: Bool
    public var layout: SpatialLayout

    // 声场几何（实时生效）
    public var sideAzimuthDeg: Double
    public var centerElevationMeters: Double
    public var sideElevationMeters: Double
    public var speakerRadiusMeters: Double
    public var centerDistanceFactor: Double
    public var sideDistanceFactor: Double

    // 离线增益与高频处理（需重新准备缓冲）
    public var centerGain: Double
    public var sideGain: Double
    public var hfSoftenEnabled: Bool
    public var hfSoftenFcHz: Double
    public var hfSoftenDb: Double

    // 环境混响 ER（实时生效）
    public var erEnabled: Bool
    public var erPreset: SpatialReverbPreset
    public var erLevelDb: Double
    public var erToneEnabled: Bool
    public var erToneFrequencyHz: Double
    public var erToneGainDb: Double
    public var centerReverbBlend: Double
    public var sideReverbBlend: Double

    // 距离衰减（实时生效）
    public var distanceReferenceMeters: Double
    public var distanceRolloffFactor: Double

    // 头追（实时生效）
    public var trackerSource: SpatialTrackerSource
    public var trackingEnabled: Bool
    public var sensitivity: Double
    public var maxYawDeg: Double
    public var smoothing: Double
    public var yawSign: Double
    public var pitchSign: Double
    public var rollSign: Double
    public var oneEuroMinCutoff: Double
    public var oneEuroBeta: Double
    public var oneEuroDerivativeCutoff: Double
    public var manualYawEnabled: Bool
    public var manualYawDeg: Double

    public init() {
        enabled = false
        layout = .msThree

        sideAzimuthDeg = 55
        centerElevationMeters = 0
        sideElevationMeters = 0
        speakerRadiusMeters = 1.5
        centerDistanceFactor = 1.0
        sideDistanceFactor = 1.0

        centerGain = 0.95
        sideGain = 1.35
        hfSoftenEnabled = true
        hfSoftenFcHz = 5500
        hfSoftenDb = -5.0

        erEnabled = true
        erPreset = .mediumRoom
        erLevelDb = -12
        erToneEnabled = true
        erToneFrequencyHz = 6000
        erToneGainDb = -4
        centerReverbBlend = 0.08
        sideReverbBlend = 0.30

        distanceReferenceMeters = 1.5
        distanceRolloffFactor = 1.0

        trackerSource = .visionCamera
        trackingEnabled = true
        sensitivity = 1.0
        maxYawDeg = 60
        smoothing = 0.20
        yawSign = -1
        pitchSign = 1
        rollSign = -1
        oneEuroMinCutoff = 1.2
        oneEuroBeta = 0.02
        oneEuroDerivativeCutoff = 1.0
        manualYawEnabled = false
        manualYawDeg = 0
    }

    /// 把每一个字段钳到合理范围（文本框乱填也不会让引擎异常）。
    public mutating func normalize() {
        sideAzimuthDeg = clamp(sideAzimuthDeg, 0, 90)
        centerElevationMeters = clamp(centerElevationMeters, -1, 1)
        sideElevationMeters = clamp(sideElevationMeters, -1, 1)
        speakerRadiusMeters = clamp(speakerRadiusMeters, 0.3, 5)
        centerDistanceFactor = clamp(centerDistanceFactor, 0.3, 3)
        sideDistanceFactor = clamp(sideDistanceFactor, 0.3, 3)

        centerGain = clamp(centerGain, 0, 2.5)
        sideGain = clamp(sideGain, 0, 3.0)
        hfSoftenFcHz = clamp(hfSoftenFcHz, 500, 18000)
        hfSoftenDb = clamp(hfSoftenDb, -18, 0)

        erLevelDb = clamp(erLevelDb, -40, 40)
        erToneFrequencyHz = clamp(erToneFrequencyHz, 200, 16000)
        erToneGainDb = clamp(erToneGainDb, -18, 12)
        centerReverbBlend = clamp(centerReverbBlend, 0, 1)
        sideReverbBlend = clamp(sideReverbBlend, 0, 1)

        distanceReferenceMeters = clamp(distanceReferenceMeters, 0.2, 10)
        distanceRolloffFactor = clamp(distanceRolloffFactor, 0, 4)

        sensitivity = clamp(sensitivity, 0.2, 3)
        maxYawDeg = clamp(maxYawDeg, 5, 120)
        smoothing = clamp(smoothing, 0, 1)
        yawSign = yawSign < 0 ? -1 : 1
        pitchSign = pitchSign < 0 ? -1 : 1
        rollSign = rollSign < 0 ? -1 : 1
        oneEuroMinCutoff = clamp(oneEuroMinCutoff, 0.05, 10)
        oneEuroBeta = clamp(oneEuroBeta, 0, 2)
        oneEuroDerivativeCutoff = clamp(oneEuroDerivativeCutoff, 0.05, 10)
        manualYawDeg = clamp(manualYawDeg, -180, 180)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard v.isFinite else { return lo }
        return min(max(v, lo), hi)
    }
}

// MARK: - 离线准备配置 / 产物

/// 会影响离线准备结果（拆分出的缓冲）的那部分参数。
public struct SpatialPrepConfig: Equatable, Sendable {
    public var layout: SpatialLayout
    public var centerGain: Double
    public var sideGain: Double
    public var hfSoftenEnabled: Bool
    public var hfSoftenFcHz: Double
    public var hfSoftenDb: Double

    public init(
        layout: SpatialLayout = .msThree,
        centerGain: Double = 0.95,
        sideGain: Double = 1.35,
        hfSoftenEnabled: Bool = true,
        hfSoftenFcHz: Double = 5500,
        hfSoftenDb: Double = -5.0
    ) {
        self.layout = layout
        self.centerGain = centerGain
        self.sideGain = sideGain
        self.hfSoftenEnabled = hfSoftenEnabled
        self.hfSoftenFcHz = hfSoftenFcHz
        self.hfSoftenDb = hfSoftenDb
    }

    public init(settings: SpatialSettings) {
        self.init(
            layout: settings.layout,
            centerGain: settings.centerGain,
            sideGain: settings.sideGain,
            hfSoftenEnabled: settings.hfSoftenEnabled,
            hfSoftenFcHz: settings.hfSoftenFcHz,
            hfSoftenDb: settings.hfSoftenDb
        )
    }
}

/// 离线准备出的空间化声道：`msThree` 为 [M, S, −S]，`directStereo` 为 [L, R]，
/// `ambienceBed` 为空（直接复用 stereo buffer）。全部为 mono Float32。
public final class SpatialChannels: @unchecked Sendable {
    public let layout: SpatialLayout
    public let buffers: [AVAudioPCMBuffer]
    public let monoFormat: AVAudioFormat?

    public init(layout: SpatialLayout, buffers: [AVAudioPCMBuffer], monoFormat: AVAudioFormat?) {
        self.layout = layout
        self.buffers = buffers
        self.monoFormat = monoFormat
    }

    public var memoryBytes: Int {
        buffers.reduce(0) { sum, buffer in
            sum + Int(buffer.frameLength) * Int(buffer.format.channelCount) * MemoryLayout<Float>.size
        }
    }
}
