import AVFAudio
import Foundation

// MARK: - 枚举

public enum SpatialLayout: String, CaseIterable, Codable, Identifiable, Sendable {
    case msThree
    case directStereo
    case speakerNatural
    case ambienceBed
    case stereoMonitor
    case crossfeed
    case adaptive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .msThree: return "M/S 三路"
        case .directStereo: return "虚拟双音箱"
        case .stereoMonitor: return "虚拟音箱 Monitor（旧版）"
        case .crossfeed: return "独立 Crossfeed"
        case .adaptive: return "自适应空间增强（实验）"
        case .speakerNatural: return "自然音箱（旧版）"
        case .ambienceBed: return "立体声环境床"
        }
    }

    public var detail: String {
        switch self {
        case .msThree: return "中置 M 在正前，侧声道 S 在 ±方位角；支持分频段侧声道控制"
        case .directStereo: return "左右 HRTF 点声源；关闭房间为 Monitor，打开房间为 Room"
        case .stereoMonitor: return "双点声源 HRTF，不添加房间混响或额外 Crossfeed"
        case .crossfeed: return "仅低通延迟交叉混入与中央声像增益补偿，不经过 HRTF"
        case .adaptive: return "时频域 Primary–Ambient 估计；主要成分经左右点源渲染，残余经世界坐标环境床渲染"
        case .speakerNatural: return "±32° 虚拟音箱，加入延迟、低通 Crossfeed，空间化更温和"
        case .ambienceBed: return "原立体声整体作为环境床渲染并随头旋转"
        }
    }

    /// Five distinct user-facing algorithms. Keep old enum values for saved
    /// preferences and compatibility with the original DSP paths.
    public static let selectableModes: [SpatialLayout] = [.crossfeed, .directStereo, .msThree, .ambienceBed, .adaptive]
    public var isLegacy: Bool { self == .speakerNatural || self == .stereoMonitor }
    public var usesHeadTracking: Bool { self != .crossfeed }
    public var hasPointSources: Bool { sourceCount > 0 }
    public var supportsRoom: Bool {
        self == .directStereo || self == .msThree || self == .ambienceBed || self == .speakerNatural
    }
    public var usesCrossfeed: Bool { self == .crossfeed || self == .speakerNatural }

    public var sourceCount: Int {
        switch self {
        case .msThree: return 3
        case .directStereo, .speakerNatural, .stereoMonitor, .adaptive: return 2
        case .ambienceBed, .crossfeed: return 0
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
        case .plate: return "板式"
        case .mediumChamber: return "中混响室"
        case .largeChamber: return "大混响室"
        case .cathedral: return "教堂"
        case .largeRoom2: return "大房间 2"
        case .mediumHall2: return "中厅 2"
        case .mediumHall3: return "中厅 3"
        case .largeHall2: return "大厅 2"
        }
    }

    /// The room DSP uses scale only: aliases of equal scale are identical.
    public static let selectableScales: [SpatialReverbPreset] = [.smallRoom, .mediumRoom, .largeRoom, .mediumHall, .largeHall, .cathedral]
    public var canonical: SpatialReverbPreset {
        Self.selectableScales.first { $0.roomScale == roomScale } ?? self
    }

    /// 自定义房间处理器的尺度：同时调整反射间距、 comb 延迟与 RT60。
    public var roomScale: Double {
        switch self {
        case .smallRoom: return 0.70
        case .mediumRoom, .plate: return 1.0
        case .largeRoom, .largeRoom2, .mediumChamber: return 1.30
        case .mediumHall, .mediumHall2, .mediumHall3, .largeChamber: return 1.75
        case .largeHall, .largeHall2: return 2.20
        case .cathedral: return 2.80
        }
    }
}

// MARK: - 用户参数

public struct SpatialSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var layout: SpatialLayout
    public var adaptiveAmbientBlend: Double

    public var sideAzimuthDeg: Double
    public var centerElevationMeters: Double
    public var sideElevationMeters: Double
    public var speakerRadiusMeters: Double
    public var centerDistanceFactor: Double
    public var sideDistanceFactor: Double

    public var centerGain: Double
    public var sideGain: Double
    public var hfSoftenEnabled: Bool
    public var hfSoftenFcHz: Double
    public var hfSoftenDb: Double

    // 分频段侧声道（离线）
    public var bassMonoEnabled: Bool
    public var bassMonoHz: Double
    public var sideMidCrossoverHz: Double
    public var sideLowGainDb: Double
    public var sideMidGainDb: Double
    public var sideUpperMidGainDb: Double
    public var sideHighGainDb: Double

    // 自然音箱 Crossfeed（离线）
    public var naturalCrossfeedDb: Double
    public var naturalDelayMs: Double
    public var naturalCutoffHz: Double

    // 自定义早期反射与晚混响（离线）。旧 erLevel / erTone 字段仅为迁移保留。
    public var erEnabled: Bool
    public var erPreset: SpatialReverbPreset
    public var erLevelDb: Double
    public var erToneEnabled: Bool
    public var erToneFrequencyHz: Double
    public var erToneGainDb: Double
    public var centerReverbBlend: Double
    public var sideReverbBlend: Double
    public var earlyDelayMs: Double
    public var earlyLevelDb: Double
    public var lateRt60Seconds: Double
    public var lateLevelDb: Double
    public var lateDampingHz: Double
    public var transientProtection: Double

    public var distanceReferenceMeters: Double
    public var distanceRolloffFactor: Double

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
        adaptiveAmbientBlend = 0.5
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

        bassMonoEnabled = true
        bassMonoHz = 140
        sideMidCrossoverHz = 1800
        sideLowGainDb = 0
        sideMidGainDb = 0
        sideUpperMidGainDb = 0
        sideHighGainDb = -8
        naturalCrossfeedDb = -12
        naturalDelayMs = 0.28
        naturalCutoffHz = 1800

        erEnabled = true
        erPreset = .mediumRoom
        erLevelDb = -12
        erToneEnabled = true
        erToneFrequencyHz = 6000
        erToneGainDb = -4
        centerReverbBlend = 0.08
        sideReverbBlend = 0.30
        earlyDelayMs = 16
        earlyLevelDb = -18
        lateRt60Seconds = 0.8
        lateLevelDb = -22
        lateDampingHz = 6000
        transientProtection = 0.5

        distanceReferenceMeters = 1.5
        distanceRolloffFactor = 1.0
        trackerSource = .visionCamera
        trackingEnabled = false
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

    private enum CodingKeys: String, CodingKey {
        case enabled, layout, adaptiveAmbientBlend, sideAzimuthDeg, centerElevationMeters, sideElevationMeters
        case speakerRadiusMeters, centerDistanceFactor, sideDistanceFactor
        case centerGain, sideGain, hfSoftenEnabled, hfSoftenFcHz, hfSoftenDb
        case bassMonoEnabled, bassMonoHz, sideMidCrossoverHz, sideLowGainDb
        case sideMidGainDb, sideUpperMidGainDb, sideHighGainDb
        case naturalCrossfeedDb, naturalDelayMs, naturalCutoffHz
        case erEnabled, erPreset, erLevelDb, erToneEnabled, erToneFrequencyHz, erToneGainDb
        case centerReverbBlend, sideReverbBlend, earlyDelayMs, earlyLevelDb
        case lateRt60Seconds, lateLevelDb, lateDampingHz, transientProtection
        case distanceReferenceMeters, distanceRolloffFactor, trackerSource, trackingEnabled
        case sensitivity, maxYawDeg, smoothing, yawSign, pitchSign, rollSign
        case oneEuroMinCutoff, oneEuroBeta, oneEuroDerivativeCutoff, manualYawEnabled, manualYawDeg
    }

    /// 逐字段缺省解码，旧版本 JSON 不会因为新增参数而整份回退到默认设置。
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        layout = try c.decodeIfPresent(SpatialLayout.self, forKey: .layout) ?? layout
        adaptiveAmbientBlend = try c.decodeIfPresent(Double.self, forKey: .adaptiveAmbientBlend) ?? adaptiveAmbientBlend
        sideAzimuthDeg = try c.decodeIfPresent(Double.self, forKey: .sideAzimuthDeg) ?? sideAzimuthDeg
        centerElevationMeters = try c.decodeIfPresent(Double.self, forKey: .centerElevationMeters) ?? centerElevationMeters
        sideElevationMeters = try c.decodeIfPresent(Double.self, forKey: .sideElevationMeters) ?? sideElevationMeters
        speakerRadiusMeters = try c.decodeIfPresent(Double.self, forKey: .speakerRadiusMeters) ?? speakerRadiusMeters
        centerDistanceFactor = try c.decodeIfPresent(Double.self, forKey: .centerDistanceFactor) ?? centerDistanceFactor
        sideDistanceFactor = try c.decodeIfPresent(Double.self, forKey: .sideDistanceFactor) ?? sideDistanceFactor
        centerGain = try c.decodeIfPresent(Double.self, forKey: .centerGain) ?? centerGain
        sideGain = try c.decodeIfPresent(Double.self, forKey: .sideGain) ?? sideGain
        hfSoftenEnabled = try c.decodeIfPresent(Bool.self, forKey: .hfSoftenEnabled) ?? hfSoftenEnabled
        hfSoftenFcHz = try c.decodeIfPresent(Double.self, forKey: .hfSoftenFcHz) ?? hfSoftenFcHz
        hfSoftenDb = try c.decodeIfPresent(Double.self, forKey: .hfSoftenDb) ?? hfSoftenDb
        bassMonoEnabled = try c.decodeIfPresent(Bool.self, forKey: .bassMonoEnabled) ?? bassMonoEnabled
        bassMonoHz = try c.decodeIfPresent(Double.self, forKey: .bassMonoHz) ?? bassMonoHz
        sideMidCrossoverHz = try c.decodeIfPresent(Double.self, forKey: .sideMidCrossoverHz) ?? sideMidCrossoverHz
        sideLowGainDb = try c.decodeIfPresent(Double.self, forKey: .sideLowGainDb) ?? sideLowGainDb
        sideMidGainDb = try c.decodeIfPresent(Double.self, forKey: .sideMidGainDb) ?? sideMidGainDb
        sideUpperMidGainDb = try c.decodeIfPresent(Double.self, forKey: .sideUpperMidGainDb) ?? sideUpperMidGainDb
        sideHighGainDb = try c.decodeIfPresent(Double.self, forKey: .sideHighGainDb) ?? sideHighGainDb
        naturalCrossfeedDb = try c.decodeIfPresent(Double.self, forKey: .naturalCrossfeedDb) ?? naturalCrossfeedDb
        naturalDelayMs = try c.decodeIfPresent(Double.self, forKey: .naturalDelayMs) ?? naturalDelayMs
        naturalCutoffHz = try c.decodeIfPresent(Double.self, forKey: .naturalCutoffHz) ?? naturalCutoffHz
        erEnabled = try c.decodeIfPresent(Bool.self, forKey: .erEnabled) ?? erEnabled
        erPreset = try c.decodeIfPresent(SpatialReverbPreset.self, forKey: .erPreset) ?? erPreset
        erLevelDb = try c.decodeIfPresent(Double.self, forKey: .erLevelDb) ?? erLevelDb
        erToneEnabled = try c.decodeIfPresent(Bool.self, forKey: .erToneEnabled) ?? erToneEnabled
        erToneFrequencyHz = try c.decodeIfPresent(Double.self, forKey: .erToneFrequencyHz) ?? erToneFrequencyHz
        erToneGainDb = try c.decodeIfPresent(Double.self, forKey: .erToneGainDb) ?? erToneGainDb
        centerReverbBlend = try c.decodeIfPresent(Double.self, forKey: .centerReverbBlend) ?? centerReverbBlend
        sideReverbBlend = try c.decodeIfPresent(Double.self, forKey: .sideReverbBlend) ?? sideReverbBlend
        earlyDelayMs = try c.decodeIfPresent(Double.self, forKey: .earlyDelayMs) ?? earlyDelayMs
        earlyLevelDb = try c.decodeIfPresent(Double.self, forKey: .earlyLevelDb) ?? earlyLevelDb
        lateRt60Seconds = try c.decodeIfPresent(Double.self, forKey: .lateRt60Seconds) ?? lateRt60Seconds
        lateLevelDb = try c.decodeIfPresent(Double.self, forKey: .lateLevelDb) ?? lateLevelDb
        lateDampingHz = try c.decodeIfPresent(Double.self, forKey: .lateDampingHz) ?? lateDampingHz
        transientProtection = try c.decodeIfPresent(Double.self, forKey: .transientProtection) ?? transientProtection
        distanceReferenceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceReferenceMeters) ?? distanceReferenceMeters
        distanceRolloffFactor = try c.decodeIfPresent(Double.self, forKey: .distanceRolloffFactor) ?? distanceRolloffFactor
        trackerSource = try c.decodeIfPresent(SpatialTrackerSource.self, forKey: .trackerSource) ?? trackerSource
        trackingEnabled = try c.decodeIfPresent(Bool.self, forKey: .trackingEnabled) ?? trackingEnabled
        sensitivity = try c.decodeIfPresent(Double.self, forKey: .sensitivity) ?? sensitivity
        maxYawDeg = try c.decodeIfPresent(Double.self, forKey: .maxYawDeg) ?? maxYawDeg
        smoothing = try c.decodeIfPresent(Double.self, forKey: .smoothing) ?? smoothing
        yawSign = try c.decodeIfPresent(Double.self, forKey: .yawSign) ?? yawSign
        pitchSign = try c.decodeIfPresent(Double.self, forKey: .pitchSign) ?? pitchSign
        rollSign = try c.decodeIfPresent(Double.self, forKey: .rollSign) ?? rollSign
        oneEuroMinCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroMinCutoff) ?? oneEuroMinCutoff
        oneEuroBeta = try c.decodeIfPresent(Double.self, forKey: .oneEuroBeta) ?? oneEuroBeta
        oneEuroDerivativeCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroDerivativeCutoff) ?? oneEuroDerivativeCutoff
        manualYawEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualYawEnabled) ?? manualYawEnabled
        manualYawDeg = try c.decodeIfPresent(Double.self, forKey: .manualYawDeg) ?? manualYawDeg
        // 旧版高频柔化与高频侧增益合并一次，保持响度且避免重复衰减。
        if !c.contains(.sideHighGainDb) {
            sideHighGainDb = hfSoftenDb
        } else if !c.contains(.sideUpperMidGainDb) {
            sideHighGainDb += hfSoftenDb
        }
        if !c.contains(.lateDampingHz), c.contains(.erToneFrequencyHz) {
            lateDampingHz = erToneFrequencyHz
        }
    }

    public var effectiveRoomEnabled: Bool { layout.supportsRoom && erEnabled }

    /// Monitor and Room are the same L/R topology; preserve the exact dry
    /// path for old Monitor settings. Legacy Natural remains audible as-is.
    public mutating func normalize() {
        if layout == .stereoMonitor {
            layout = .directStereo
            erEnabled = false
        }
        erPreset = erPreset.canonical
        adaptiveAmbientBlend = clamp(adaptiveAmbientBlend, 0, 1)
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
        bassMonoHz = clamp(bassMonoHz, 40, 300)
        sideMidCrossoverHz = clamp(sideMidCrossoverHz, max(500, bassMonoHz + 100), 8000)
        hfSoftenFcHz = clamp(hfSoftenFcHz, max(1000, sideMidCrossoverHz + 500), 18000)
        sideLowGainDb = clamp(sideLowGainDb, -18, 6)
        sideMidGainDb = clamp(sideMidGainDb, -18, 6)
        sideUpperMidGainDb = clamp(sideUpperMidGainDb, -18, 6)
        sideHighGainDb = clamp(sideHighGainDb, -18, 6)
        naturalCrossfeedDb = clamp(naturalCrossfeedDb, -30, 0)
        naturalDelayMs = clamp(naturalDelayMs, 0, 1.2)
        naturalCutoffHz = clamp(naturalCutoffHz, 500, 8000)
        erLevelDb = clamp(erLevelDb, -40, 40)
        erToneFrequencyHz = clamp(erToneFrequencyHz, 200, 16000)
        erToneGainDb = clamp(erToneGainDb, -18, 12)
        centerReverbBlend = clamp(centerReverbBlend, 0, 1)
        sideReverbBlend = clamp(sideReverbBlend, 0, 1)
        earlyDelayMs = clamp(earlyDelayMs, 5, 60)
        earlyLevelDb = clamp(earlyLevelDb, -60, 0)
        lateRt60Seconds = clamp(lateRt60Seconds, 0.1, 4)
        lateLevelDb = clamp(lateLevelDb, -60, 0)
        lateDampingHz = clamp(lateDampingHz, 800, 16000)
        transientProtection = clamp(transientProtection, 0, 1)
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

    public func requiresPreparation(comparedTo old: SpatialSettings) -> Bool {
        if !enabled && !old.enabled { return false }
        return enabled != old.enabled || SpatialPrepConfig(settings: self) != SpatialPrepConfig(settings: old)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard v.isFinite else { return lo }
        return min(max(v, lo), hi)
    }
}

// MARK: - 离线准备配置 / 产物

public struct SpatialPrepConfig: Equatable, Sendable {
    public var layout: SpatialLayout
    public var adaptiveAmbientBlend: Double
    public var centerGain: Double
    public var sideGain: Double
    public var hfSoftenEnabled: Bool
    public var hfSoftenFcHz: Double
    public var hfSoftenDb: Double
    public var bassMonoEnabled: Bool
    public var bassMonoHz: Double
    public var sideMidCrossoverHz: Double
    public var sideLowGainDb: Double
    public var sideMidGainDb: Double
    public var sideUpperMidGainDb: Double
    public var sideHighGainDb: Double
    public var naturalCrossfeedDb: Double
    public var naturalDelayMs: Double
    public var naturalCutoffHz: Double
    public var roomEnabled: Bool
    public var roomPreset: SpatialReverbPreset
    public var earlyDelayMs: Double
    public var earlyLevelDb: Double
    public var lateRt60Seconds: Double
    public var lateLevelDb: Double
    public var lateDampingHz: Double
    public var transientProtection: Double
    public var centerReverbBlend: Double
    public var sideReverbBlend: Double

    public init(
        layout: SpatialLayout = .msThree,
        adaptiveAmbientBlend: Double = 0.5,
        centerGain: Double = 0.95,
        sideGain: Double = 1.35,
        hfSoftenEnabled: Bool = true,
        hfSoftenFcHz: Double = 5500,
        hfSoftenDb: Double = -5.0,
        bassMonoEnabled: Bool = true,
        bassMonoHz: Double = 140,
        sideMidCrossoverHz: Double = 1800,
        sideLowGainDb: Double = 0,
        sideMidGainDb: Double = 0,
        sideUpperMidGainDb: Double = 0,
        sideHighGainDb: Double = -8,
        naturalCrossfeedDb: Double = -12,
        naturalDelayMs: Double = 0.28,
        naturalCutoffHz: Double = 1800,
        roomEnabled: Bool = true,
        roomPreset: SpatialReverbPreset = .mediumRoom,
        earlyDelayMs: Double = 16,
        earlyLevelDb: Double = -18,
        lateRt60Seconds: Double = 0.8,
        lateLevelDb: Double = -22,
        lateDampingHz: Double = 6000,
        transientProtection: Double = 0.5,
        centerReverbBlend: Double = 0.08,
        sideReverbBlend: Double = 0.30
    ) {
        self.layout = layout
        self.adaptiveAmbientBlend = adaptiveAmbientBlend
        self.centerGain = centerGain
        self.sideGain = sideGain
        self.hfSoftenEnabled = hfSoftenEnabled
        self.hfSoftenFcHz = hfSoftenFcHz
        self.hfSoftenDb = hfSoftenDb
        self.bassMonoEnabled = bassMonoEnabled
        self.bassMonoHz = bassMonoHz
        self.sideMidCrossoverHz = sideMidCrossoverHz
        self.sideLowGainDb = sideLowGainDb
        self.sideMidGainDb = sideMidGainDb
        self.sideUpperMidGainDb = sideUpperMidGainDb
        self.sideHighGainDb = sideHighGainDb
        self.naturalCrossfeedDb = naturalCrossfeedDb
        self.naturalDelayMs = naturalDelayMs
        self.naturalCutoffHz = naturalCutoffHz
        self.roomEnabled = roomEnabled
        self.roomPreset = roomPreset
        self.earlyDelayMs = earlyDelayMs
        self.earlyLevelDb = earlyLevelDb
        self.lateRt60Seconds = lateRt60Seconds
        self.lateLevelDb = lateLevelDb
        self.lateDampingHz = lateDampingHz
        self.transientProtection = transientProtection
        self.centerReverbBlend = centerReverbBlend
        self.sideReverbBlend = sideReverbBlend
    }

    /// Canonicalize inactive parameters so GUI edits to irrelevant controls
    /// do not unnecessarily decode/render the current track again.
    public init(settings: SpatialSettings) {
        let defaults = SpatialSettings()
        let ms = settings.layout == .msThree
        let cf = settings.layout.usesCrossfeed
        let room = settings.effectiveRoomEnabled
        let adaptive = settings.layout == .adaptive
        self.init(
            layout: settings.layout,
            adaptiveAmbientBlend: adaptive ? settings.adaptiveAmbientBlend : defaults.adaptiveAmbientBlend,
            centerGain: ms ? settings.centerGain : defaults.centerGain,
            sideGain: ms ? settings.sideGain : defaults.sideGain,
            hfSoftenEnabled: defaults.hfSoftenEnabled,
            hfSoftenFcHz: ms ? settings.hfSoftenFcHz : defaults.hfSoftenFcHz,
            hfSoftenDb: defaults.hfSoftenDb,
            bassMonoEnabled: ms ? settings.bassMonoEnabled : defaults.bassMonoEnabled,
            bassMonoHz: ms ? settings.bassMonoHz : defaults.bassMonoHz,
            sideMidCrossoverHz: ms ? settings.sideMidCrossoverHz : defaults.sideMidCrossoverHz,
            sideLowGainDb: ms && !settings.bassMonoEnabled ? settings.sideLowGainDb : defaults.sideLowGainDb,
            sideMidGainDb: ms ? settings.sideMidGainDb : defaults.sideMidGainDb,
            sideUpperMidGainDb: ms ? settings.sideUpperMidGainDb : defaults.sideUpperMidGainDb,
            sideHighGainDb: ms ? settings.sideHighGainDb : defaults.sideHighGainDb,
            naturalCrossfeedDb: cf ? settings.naturalCrossfeedDb : defaults.naturalCrossfeedDb,
            naturalDelayMs: cf ? settings.naturalDelayMs : defaults.naturalDelayMs,
            naturalCutoffHz: cf ? settings.naturalCutoffHz : defaults.naturalCutoffHz,
            roomEnabled: room,
            roomPreset: room ? settings.erPreset.canonical : defaults.erPreset,
            earlyDelayMs: room ? settings.earlyDelayMs : defaults.earlyDelayMs,
            earlyLevelDb: room ? settings.earlyLevelDb : defaults.earlyLevelDb,
            lateRt60Seconds: room ? settings.lateRt60Seconds : defaults.lateRt60Seconds,
            lateLevelDb: room ? settings.lateLevelDb : defaults.lateLevelDb,
            lateDampingHz: room ? settings.lateDampingHz : defaults.lateDampingHz,
            transientProtection: room ? settings.transientProtection : defaults.transientProtection,
            centerReverbBlend: room && ms ? settings.centerReverbBlend : defaults.centerReverbBlend,
            sideReverbBlend: room ? settings.sideReverbBlend : defaults.sideReverbBlend
        )
    }
}

public final class SpatialChannels: @unchecked Sendable {
    public let layout: SpatialLayout
    public let buffers: [AVAudioPCMBuffer]
    public let monoFormat: AVAudioFormat?
    public let stereoBuffer: AVAudioPCMBuffer?

    public init(
        layout: SpatialLayout,
        buffers: [AVAudioPCMBuffer],
        monoFormat: AVAudioFormat?,
        stereoBuffer: AVAudioPCMBuffer? = nil
    ) {
        self.layout = layout
        self.buffers = buffers
        self.monoFormat = monoFormat
        self.stereoBuffer = stereoBuffer
    }

    public var memoryBytes: Int {
        let mono = buffers.reduce(0) { sum, buffer in
            sum + Int(buffer.frameLength) * Int(buffer.format.channelCount) * MemoryLayout<Float>.size
        }
        let stereo = stereoBuffer.map { Int($0.frameLength) * Int($0.format.channelCount) * MemoryLayout<Float>.size } ?? 0
        return mono + stereo
    }
}
