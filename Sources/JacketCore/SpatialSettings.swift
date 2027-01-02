import AVFAudio
import Foundation

// MARK: - 枚举

public enum SpatialLayout: String, CaseIterable, Codable, Identifiable, Sendable {
    case msThree
    case directStereo
    case crossfeed
    case adaptive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .msThree: return "M/S 三路"
        case .directStereo: return "虚拟双音箱"
        case .crossfeed: return "独立 Crossfeed"
        case .adaptive: return "自适应空间增强（实验）"
        }
    }

    public var detail: String {
        switch self {
        case .msThree: return "M/S 强宽度三路：中置 M 在正前、侧声道 S 在 ±方位角并分频调节；宽度主要来自侧向能量增强，会增加耳谱染色与单声道折叠代价"
        case .directStereo: return "左右 HRTF 点声源；关闭房间为 Monitor，打开房间为 Room"
        case .crossfeed: return "电信号串音柔化（低通延迟交叉混入与中央补偿，不经 HRTF 外化）；−12 dB 左右较自然"
        case .adaptive: return "P/A 将主声分配至前方双音箱或纯 DSP 独立中置，环境声分配至四声道环境床或侧后方点位"
        }
    }

    public static let selectableModes: [SpatialLayout] = [.crossfeed, .directStereo, .msThree, .adaptive]
    public var usesHeadTracking: Bool { self != .crossfeed }
    public var hasPointSources: Bool { sourceCount > 0 }
    public var supportsRoom: Bool {
        self == .directStereo || self == .msThree || self == .adaptive
    }
    public var usesCrossfeed: Bool { self == .crossfeed }

    public var sourceCount: Int {
        switch self {
        case .msThree: return 3
        case .directStereo, .adaptive: return 2
        case .crossfeed: return 0
        }
    }
}

public enum PrimaryAmbientAlgorithm: String, CaseIterable, Codable, Identifiable, Sendable {
    case covarianceModel, enhanced, classic
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .covarianceModel: return "协方差模型"
        case .enhanced: return "稳健 Wiener"
        case .classic: return "经典 PCA"
        }
    }
}

/// Audition only: never serialized, and changing it does not re-render DSP.
public enum PrimaryAmbientAudition: String, CaseIterable, Identifiable, Codable, Sendable {
    case combined, primary, ambient
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .combined: return "完整"
        case .primary: return "前方声源"
        case .ambient: return "环境发送"
        }
    }
}

public enum SpatialTrackerSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case visionCamera
    case airPodsMotion, system

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .visionCamera: return "摄像头（Vision 人脸）"
        case .system: return "Apple 自动头追（兼容 AirPods）"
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
    public var next = AppleSpatialOptions()
    public var modelVersion: String
    public var experiments = SpatialExperimentOptions()
    public var usesNextScene: Bool { layout == .msThree && experiments.nextScene }
    public var usesObjectScene: Bool { usesNextScene && experiments.objectScene }
    public var sceneTitle: String { usesObjectScene ? "Next · R9 动态对象" : usesNextScene ? "Next R10 · L/C/R" : layout.title }

    public mutating func activateObjectScene() {
        activateNextScene()
        experiments.objectScene = true
        trackingEnabled = false
        manualYawEnabled = false
        outputLimiter = false
        normalize()
    }
    public mutating func activateNextScene() {
        experiments.objectScene = false
        selectLayout(.msThree)
        enabled = true
        experiments.nextScene = true
        sideAzimuthDeg = 45
        centerElevationMeters = 0
        sideElevationMeters = 0
        centerDistanceFactor = 1
        sideDistanceFactor = 1
        roomEnabledAcrossLayouts = false
        next.backend = .hrtfHQ
        progressiveStart = false
        streamingAnalysis = false
        normalize()
    }
    public var layoutAzimuths = LayoutAzimuthMemory()
    public var progressiveStart = true
    public var streamingAnalysis = false
    public var outputLimiter = false
    public var enabled: Bool
    public var layout: SpatialLayout
    public var adaptiveAmbientBlend: Double
    public var primaryAmbientAlgorithm: PrimaryAmbientAlgorithm
    public var primaryImbalanceConstraint: Double
    public var primaryAmbientLearning: Double
    public var primaryImagePreservation: Double
    public var primaryStatisticalShrinkage: Double

    public var sideAzimuthDeg: Double
    public var centerElevationMeters: Double
    public var sideElevationMeters: Double
    public var speakerRadiusMeters: Double
    public var centerDistanceFactor: Double
    public var sideDistanceFactor: Double

    public var centerGain: Double
    public var sideGain: Double
    public var hfSoftenFcHz: Double

    // 分频段侧声道（离线）
    public var bassMonoEnabled: Bool
    public var bassMonoHz: Double
    public var sideMidCrossoverHz: Double
    public var sideLowGainDb: Double
    public var sideMidGainDb: Double
    public var sideUpperMidGainDb: Double
    public var sideHighGainDb: Double

    public var activeCrossfeedGain: Double {
        get { naturalCrossfeedDb }
        set { naturalCrossfeedDb = newValue }
    }
    public var activeCrossfeedDelay: Double {
        get { naturalDelayMs }
        set { naturalDelayMs = newValue }
    }
    public var activeCrossfeedCutoff: Double {
        get { naturalCutoffHz }
        set { naturalCutoffHz = newValue }
    }
    public var naturalCrossfeedDb: Double
    public var naturalDelayMs: Double
    public var naturalCutoffHz: Double

    // 自定义早期反射与晚混响（离线）。旧 erLevel / erTone 字段仅为迁移保留。
    public var erEnabled: Bool
    public var erPreset: SpatialReverbPreset
    public var centerReverbBlend: Double
    public var sideReverbBlend: Double
    public var earlyLevelDb: Double
    public var lateRt60Seconds: Double
    public var lateLevelDb: Double
    public var lateDampingHz: Double

    public var distanceReferenceMeters: Double
    public var distanceRolloffFactor: Double

    public var trackerSource: SpatialTrackerSource
    public var trackingEnabled: Bool
    public var sensitivity: Double
    public var maxYawDeg: Double
    public var smoothing: Double
    public var pitchSign: Double
    public var rollSign: Double
    public var oneEuroMinCutoff: Double
    public var oneEuroBeta: Double
    public var oneEuroDerivativeCutoff: Double
    public var manualYawEnabled: Bool
    public var manualYawDeg: Double

    public init() {
        enabled = false
        modelVersion = SpatialModelVersion.legacy
        layoutAzimuths = LayoutAzimuthMemory(all: 55)
        layout = .msThree
        adaptiveAmbientBlend = 0.5
        primaryAmbientAlgorithm = .covarianceModel
        primaryImbalanceConstraint = 0.85
        primaryAmbientLearning = 0.9
        primaryImagePreservation = 0.35
        primaryStatisticalShrinkage = 0.65
        sideAzimuthDeg = 55
        centerElevationMeters = 0
        sideElevationMeters = 0
        speakerRadiusMeters = 1.5
        centerDistanceFactor = 1.0
        sideDistanceFactor = 1.0
        centerGain = 0.95
        sideGain = 1.35
        hfSoftenFcHz = 5500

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
        centerReverbBlend = 0.08
        sideReverbBlend = 0.30
        earlyLevelDb = -18
        lateRt60Seconds = 0.8
        lateLevelDb = -22
        lateDampingHz = 6000

        distanceReferenceMeters = 1.5
        distanceRolloffFactor = 1.0
        trackerSource = .visionCamera
        trackingEnabled = false
        sensitivity = 1.0
        maxYawDeg = 60
        smoothing = 0.20
        pitchSign = 1
        rollSign = -1
        oneEuroMinCutoff = 1.2
        oneEuroBeta = 0.02
        oneEuroDerivativeCutoff = 1.0
        manualYawEnabled = false
        manualYawDeg = 0
    }

    private enum CodingKeys: String, CodingKey {
        case next, progressiveStart, streamingAnalysis, outputLimiter, enabled, layout, adaptiveAmbientBlend, sideAzimuthDeg, centerElevationMeters, sideElevationMeters
        case primaryAmbientAlgorithm, primaryImbalanceConstraint
        case primaryAmbientLearning, primaryImagePreservation, primaryStatisticalShrinkage
        case speakerRadiusMeters, centerDistanceFactor, sideDistanceFactor
        case centerGain, sideGain, hfSoftenFcHz
        case bassMonoEnabled, bassMonoHz, sideMidCrossoverHz, sideLowGainDb
        case sideMidGainDb, sideUpperMidGainDb, sideHighGainDb
        case naturalCrossfeedDb, naturalDelayMs, naturalCutoffHz
        case erEnabled, erPreset
        case centerReverbBlend, sideReverbBlend, earlyLevelDb
        case lateRt60Seconds, lateLevelDb, lateDampingHz
        case distanceReferenceMeters, distanceRolloffFactor, trackerSource, trackingEnabled
        case sensitivity, maxYawDeg, smoothing, pitchSign, rollSign
        case oneEuroMinCutoff, oneEuroBeta, oneEuroDerivativeCutoff, manualYawEnabled, manualYawDeg
        case modelVersion, experiments, layoutAzimuths
    }

    /// 逐字段缺省解码，旧版本 JSON 不会因为新增参数而整份回退到默认设置。
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        next = try c.decodeIfPresent(AppleSpatialOptions.self, forKey: .next) ?? next
        streamingAnalysis = try c.decodeIfPresent(Bool.self, forKey:.streamingAnalysis) ?? false
        progressiveStart = try c.decodeIfPresent(Bool.self, forKey:.progressiveStart) ?? true
        outputLimiter = try c.decodeIfPresent(Bool.self, forKey:.outputLimiter) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        layout = (try? c.decodeIfPresent(SpatialLayout.self, forKey: .layout)) ?? layout
        adaptiveAmbientBlend = try c.decodeIfPresent(Double.self, forKey: .adaptiveAmbientBlend) ?? adaptiveAmbientBlend
        primaryAmbientAlgorithm = try c.decodeIfPresent(PrimaryAmbientAlgorithm.self, forKey: .primaryAmbientAlgorithm) ?? primaryAmbientAlgorithm
        primaryImbalanceConstraint = try c.decodeIfPresent(Double.self, forKey: .primaryImbalanceConstraint) ?? primaryImbalanceConstraint
        primaryAmbientLearning = try c.decodeIfPresent(Double.self, forKey: .primaryAmbientLearning) ?? primaryAmbientLearning
        primaryImagePreservation = try c.decodeIfPresent(Double.self, forKey: .primaryImagePreservation) ?? primaryImagePreservation
        primaryStatisticalShrinkage = try c.decodeIfPresent(Double.self, forKey: .primaryStatisticalShrinkage) ?? primaryStatisticalShrinkage
        sideAzimuthDeg = try c.decodeIfPresent(Double.self, forKey: .sideAzimuthDeg) ?? sideAzimuthDeg
        modelVersion = try c.decodeIfPresent(String.self, forKey: .modelVersion) ?? SpatialModelVersion.legacy
        experiments = try c.decodeIfPresent(SpatialExperimentOptions.self, forKey: .experiments) ?? SpatialExperimentOptions()
        layoutAzimuths = try c.decodeIfPresent(LayoutAzimuthMemory.self, forKey: .layoutAzimuths) ?? LayoutAzimuthMemory(all: sideAzimuthDeg)
        centerElevationMeters = try c.decodeIfPresent(Double.self, forKey: .centerElevationMeters) ?? centerElevationMeters
        sideElevationMeters = try c.decodeIfPresent(Double.self, forKey: .sideElevationMeters) ?? sideElevationMeters
        speakerRadiusMeters = try c.decodeIfPresent(Double.self, forKey: .speakerRadiusMeters) ?? speakerRadiusMeters
        centerDistanceFactor = try c.decodeIfPresent(Double.self, forKey: .centerDistanceFactor) ?? centerDistanceFactor
        sideDistanceFactor = try c.decodeIfPresent(Double.self, forKey: .sideDistanceFactor) ?? sideDistanceFactor
        centerGain = try c.decodeIfPresent(Double.self, forKey: .centerGain) ?? centerGain
        sideGain = try c.decodeIfPresent(Double.self, forKey: .sideGain) ?? sideGain
        hfSoftenFcHz = try c.decodeIfPresent(Double.self, forKey: .hfSoftenFcHz) ?? hfSoftenFcHz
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
        erPreset = (try? c.decodeIfPresent(SpatialReverbPreset.self, forKey: .erPreset)) ?? erPreset
        centerReverbBlend = try c.decodeIfPresent(Double.self, forKey: .centerReverbBlend) ?? centerReverbBlend
        sideReverbBlend = try c.decodeIfPresent(Double.self, forKey: .sideReverbBlend) ?? sideReverbBlend
        earlyLevelDb = try c.decodeIfPresent(Double.self, forKey: .earlyLevelDb) ?? earlyLevelDb
        lateRt60Seconds = try c.decodeIfPresent(Double.self, forKey: .lateRt60Seconds) ?? lateRt60Seconds
        lateLevelDb = try c.decodeIfPresent(Double.self, forKey: .lateLevelDb) ?? lateLevelDb
        lateDampingHz = try c.decodeIfPresent(Double.self, forKey: .lateDampingHz) ?? lateDampingHz
        distanceReferenceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceReferenceMeters) ?? distanceReferenceMeters
        distanceRolloffFactor = try c.decodeIfPresent(Double.self, forKey: .distanceRolloffFactor) ?? distanceRolloffFactor
        trackerSource = try c.decodeIfPresent(SpatialTrackerSource.self, forKey: .trackerSource) ?? trackerSource
        trackingEnabled = try c.decodeIfPresent(Bool.self, forKey: .trackingEnabled) ?? trackingEnabled
        sensitivity = try c.decodeIfPresent(Double.self, forKey: .sensitivity) ?? sensitivity
        maxYawDeg = try c.decodeIfPresent(Double.self, forKey: .maxYawDeg) ?? maxYawDeg
        smoothing = try c.decodeIfPresent(Double.self, forKey: .smoothing) ?? smoothing
        pitchSign = try c.decodeIfPresent(Double.self, forKey: .pitchSign) ?? pitchSign
        rollSign = try c.decodeIfPresent(Double.self, forKey: .rollSign) ?? rollSign
        oneEuroMinCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroMinCutoff) ?? oneEuroMinCutoff
        oneEuroBeta = try c.decodeIfPresent(Double.self, forKey: .oneEuroBeta) ?? oneEuroBeta
        oneEuroDerivativeCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroDerivativeCutoff) ?? oneEuroDerivativeCutoff
        manualYawEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualYawEnabled) ?? manualYawEnabled
        manualYawDeg = try c.decodeIfPresent(Double.self, forKey: .manualYawDeg) ?? manualYawDeg
        // A legacy early-reflection EQ frequency is not a late-tail damping setting.
    }

    public var roomEnabledAcrossLayouts: Bool {
        get { layout == .adaptive ? next.adaptiveRoom : erEnabled }
        set {
            erEnabled = newValue
            next.adaptiveRoom = newValue
        }
    }
    public mutating func selectLayout(_ value: SpatialLayout) {
        let previousRoom = roomEnabledAcrossLayouts
        if value != .msThree { experiments.nextScene = false }
        if value != layout {
            layoutAzimuths.set(sideAzimuthDeg, for: layout)
            let remembered = layoutAzimuths.angle(for: value) ?? sideAzimuthDeg
            layout = value
            sideAzimuthDeg = remembered
            roomEnabledAcrossLayouts = previousRoom
        }
    }

    /// Effective decomposition model actually run by offline preparation.
    /// Unknown versions or unsupported layouts fall back to the legacy stack
    /// so the saved preference never silently changes DSP math elsewhere.
    public var canUseParametricScene: Bool {
        hasPA && effectiveAmbient == .diffuse
    }

    public var effectiveModelVersion: String {
        guard SpatialModelVersion.isKnown(modelVersion) else { return SpatialModelVersion.legacy }
        guard enabled, layout == .adaptive, adaptiveAmbientBlend > 0,
              primaryAmbientAlgorithm == .covarianceModel else {
            return SpatialModelVersion.legacy
        }
        return modelVersion
    }
    /// Portable presets describe the selected mode.
    mutating func canonicalizePortablePreferences() {}

    /// Apple factory reverb exposes a single wet stage, even with mirror ER.
    public var usesAppleRoomControls: Bool {
        !usesPhase && effectiveRoomEngine == .apple
    }
    public var hasConfiguredRoomSend: Bool {
        effectiveRoomEnabled && (sideReverbBlend > 0 || (layout == .msThree && centerReverbBlend > 0))
    }
    public var effectiveRoomEnabled: Bool { !usesObjectScene && layout.supportsRoom && roomEnabledAcrossLayouts }
    public var usesEarlyRoomStage: Bool {
        hasRoomSend && effectiveRoomEngine == .calibrated
    }
    public var usesLateRoomStage: Bool {
        effectiveRoomEnabled && next.lateEnabled && (usesCalibratedRoom || hasRoomSend)
    }

    /// The switch is a saved preference; a zero send can still make the room dry.
    public var hasRoomSend: Bool {
        hasConfiguredRoomSend && (effectiveRoomEngine != .apple || next.lateEnabled)
    }

    /// Calibrated late reflections have their own send, independent of the early channel.
    public var hasArtificialRoomWetSignal: Bool {
        usesEarlyRoomStage || usesLateRoomStage
    }

    /// Preserve requested crossover values; constrain ordering only at the DSP boundary.
    public var effectiveSideHighCrossoverHz: Double {
        clamp(hfSoftenFcHz, max(1000, sideMidCrossoverHz + 500), 18000)
    }

    public var customBinauralBlockers: [String] {
        var blockers: [String] = []
        if !enabled || layout != .directStereo { blockers.append("需要开启虚拟双音箱") }
        if effectiveRoomEnabled { blockers.append("房间已开启") }
        if trackingEnabled || manualYawEnabled { blockers.append("需要固定正前方头位") }
        return blockers
    }



    /// Monitor and Room are the same L/R topology; preserve the exact dry
    /// path for old Monitor settings. Legacy Natural remains audible as-is.
    public mutating func normalize() {
        next.ambientAngle = clamp(next.ambientAngle, 90, 165)
        next.midSend = clamp(next.midSend, 0, 1)
        next.sideSend = clamp(next.sideSend, 0, 1)
        erPreset = erPreset.canonical
        adaptiveAmbientBlend = clamp(adaptiveAmbientBlend, 0, 1)
        primaryImbalanceConstraint = clamp(primaryImbalanceConstraint, 0, 1)
        primaryAmbientLearning = clamp(primaryAmbientLearning, 0, 1)
        primaryImagePreservation = clamp(primaryImagePreservation, 0, 1)
        primaryStatisticalShrinkage = clamp(primaryStatisticalShrinkage, 0, 1)
        sideAzimuthDeg = clamp(sideAzimuthDeg, 0, 90)
        centerElevationMeters = clamp(centerElevationMeters, -1, 1)
        sideElevationMeters = clamp(sideElevationMeters, -1, 1)
        speakerRadiusMeters = clamp(speakerRadiusMeters, 0.3, 5)
        centerDistanceFactor = clamp(centerDistanceFactor, 0.3, 3)
        sideDistanceFactor = clamp(sideDistanceFactor, 0.3, 3)
        centerGain = clamp(centerGain, 0, 2.5)
        sideGain = clamp(sideGain, 0, 3.0)
        bassMonoHz = clamp(bassMonoHz, 40, 300)
        // Clamp each crossover independently so editing one slider never
        // rewrites neighbouring sliders' stored values (one-way ratchet).
        sideMidCrossoverHz = clamp(sideMidCrossoverHz, 500, 8000)
        hfSoftenFcHz = clamp(hfSoftenFcHz, 1000, 18000)
        sideLowGainDb = clamp(sideLowGainDb, -18, 6)
        sideMidGainDb = clamp(sideMidGainDb, -18, 6)
        sideUpperMidGainDb = clamp(sideUpperMidGainDb, -18, 6)
        sideHighGainDb = clamp(sideHighGainDb, -18, 6)
        naturalCrossfeedDb = clamp(naturalCrossfeedDb, -30, 0)
        naturalDelayMs = clamp(naturalDelayMs, 0, 1.2)
        naturalCutoffHz = clamp(naturalCutoffHz, 500, 8000)
        centerReverbBlend = clamp(centerReverbBlend, 0, 1)
        sideReverbBlend = clamp(sideReverbBlend, 0, 1)
        earlyLevelDb = clamp(earlyLevelDb, -60, 0)
        lateRt60Seconds = clamp(lateRt60Seconds, 0.1, 4)
        lateLevelDb = clamp(lateLevelDb, -60, 0)
        lateDampingHz = clamp(lateDampingHz, 800, 16000)
        distanceReferenceMeters = clamp(distanceReferenceMeters, 0.2, 10)
        distanceRolloffFactor = clamp(distanceRolloffFactor, 0, 4)
        sensitivity = clamp(sensitivity, 0.2, 3)
        maxYawDeg = clamp(maxYawDeg, 5, 120)
        smoothing = clamp(smoothing, 0, 1)
        pitchSign = pitchSign < 0 ? -1 : 1
        rollSign = rollSign < 0 ? -1 : 1
        oneEuroMinCutoff = clamp(oneEuroMinCutoff, 0.05, 10)
        oneEuroBeta = clamp(oneEuroBeta, 0, 2)
        oneEuroDerivativeCutoff = clamp(oneEuroDerivativeCutoff, 0.05, 10)
        manualYawDeg = clamp(manualYawDeg, -180, 180)
        if !SpatialModelVersion.isKnown(modelVersion) { modelVersion = SpatialModelVersion.legacy }
        if usesObjectScene {
            next.backend = .hrtfHQ
            trackingEnabled = false
            progressiveStart = false
            streamingAnalysis = false
            sideAzimuthDeg = max(1,sideAzimuthDeg)
            outputLimiter = false
        }
        experiments.normalize()
        layoutAzimuths.normalize()
    }

    public func requiresPreparation(comparedTo old: SpatialSettings) -> Bool {
        if !enabled && !old.enabled { return false }
        if layout.usesHeadTracking && (outputLimiter != old.outputLimiter ||
            effectiveBackend != old.effectiveBackend ||
            (layout == .adaptive && effectiveAmbient != old.effectiveAmbient) ||
            (effectiveRoomEnabled && effectiveRoomEngine != old.effectiveRoomEngine) ||
            effectiveRoomEnabled != old.effectiveRoomEnabled ||
            (usesCalibratedRoom && (speakerRadiusMeters != old.speakerRadiusMeters ||
              sideDistanceFactor != old.sideDistanceFactor || sideElevationMeters != old.sideElevationMeters ||
              sideAzimuthDeg != old.sideAzimuthDeg || erPreset != old.erPreset))) { return true }
        return enabled != old.enabled || SpatialPrepConfig(settings: self) != SpatialPrepConfig(settings: old)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard v.isFinite else { return lo }
        return min(max(v, lo), hi)
    }
}

// MARK: - 离线准备配置 / 产物







public struct SpatialPrepConfig: Equatable, Sendable {
    var objectOptions: R9.Options? = nil
    public var nextMix: Double? = nil
    public var midSend = 1.0
    public var sideSend = 1.0
    public var streaming = false
    public var separateTail = false
    public var confidenceProtection = false
    public var fdnEnabled = false
    public var centerAllocation = 0.0
    public var modelVersion = SpatialModelVersion.legacy
    public var parametricScene = false
    public var ambient: AmbientRoute = .quad
    public var diffusionAmount = 0.8
    public var layout: SpatialLayout
    public var stabilizeCenter: Bool = true
    public var adaptiveAmbientBlend: Double
    public var primaryAmbientAlgorithm: PrimaryAmbientAlgorithm
    public var primaryTransientProtection: Double
    public var primaryBassProtection: Double
    public var primaryImbalanceConstraint: Double
    public var primaryAmbientLearning: Double
    public var primaryImagePreservation: Double
    public var primaryStatisticalShrinkage: Double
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
    public var roomPreset: SpatialReverbPreset
    public var lateRt60Seconds: Double
    public var lateLevelDb: Double
    public var lateDampingHz: Double

    public init(
        layout: SpatialLayout = .msThree,
        adaptiveAmbientBlend: Double = 0.5,
        primaryAmbientAlgorithm: PrimaryAmbientAlgorithm = .covarianceModel,
        primaryTransientProtection: Double = 0.65,
        primaryBassProtection: Double = 0.6,
        primaryImbalanceConstraint: Double = 0.85,
        primaryAmbientLearning: Double = 0.9,
        primaryImagePreservation: Double = 0.35,
        primaryStatisticalShrinkage: Double = 0.65,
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
        roomPreset: SpatialReverbPreset = .mediumRoom,
        lateRt60Seconds: Double = 0.8,
        lateLevelDb: Double = -22,
        lateDampingHz: Double = 6000
    ) {
        self.layout = layout
        self.adaptiveAmbientBlend = adaptiveAmbientBlend
        self.primaryAmbientAlgorithm = primaryAmbientAlgorithm
        self.primaryTransientProtection = primaryTransientProtection
        self.primaryBassProtection = primaryBassProtection
        self.primaryImbalanceConstraint = primaryImbalanceConstraint
        self.primaryAmbientLearning = primaryAmbientLearning
        self.primaryImagePreservation = primaryImagePreservation
        self.primaryStatisticalShrinkage = primaryStatisticalShrinkage
        self.centerGain = centerGain
        self.sideGain = sideGain
        self.hfSoftenEnabled = hfSoftenEnabled
        self.hfSoftenFcHz = hfSoftenFcHz
        self.hfSoftenDb = hfSoftenDb
        self.bassMonoEnabled = bassMonoEnabled
        let bassCrossover = min(300, max(40, bassMonoHz))
        let midCrossover = min(8000, max(500, max(bassCrossover + 100, sideMidCrossoverHz)))
        self.bassMonoHz = bassCrossover
        self.sideMidCrossoverHz = midCrossover
        self.hfSoftenFcHz = min(18000, max(1000, max(midCrossover + 500, hfSoftenFcHz)))
        self.hfSoftenDb = hfSoftenDb
        self.sideLowGainDb = sideLowGainDb
        self.sideMidGainDb = sideMidGainDb
        self.sideUpperMidGainDb = sideUpperMidGainDb
        self.sideHighGainDb = sideHighGainDb
        self.naturalCrossfeedDb = naturalCrossfeedDb
        self.naturalDelayMs = naturalDelayMs
        self.naturalCutoffHz = naturalCutoffHz
        self.roomPreset = roomPreset
        self.lateRt60Seconds = lateRt60Seconds
        self.lateLevelDb = lateLevelDb
        self.lateDampingHz = lateDampingHz
    }

    /// Canonicalize inactive parameters so GUI edits to irrelevant controls
    /// do not unnecessarily decode/render the current track again.
    public init(settings: SpatialSettings) {
        let defaults = SpatialSettings()
        let ms = settings.layout == .msThree && !settings.usesNextScene
        let cf = settings.layout.usesCrossfeed
        let tail = settings.usesCalibratedRoom && settings.next.lateEnabled
        let adaptive = settings.layout == .adaptive
        let decomposing = adaptive && settings.adaptiveAmbientBlend > 0
        let enhanced = decomposing && settings.primaryAmbientAlgorithm == .enhanced
        let model = decomposing && settings.primaryAmbientAlgorithm == .covarianceModel
        self.init(
            layout: settings.layout,
            adaptiveAmbientBlend: adaptive ? settings.adaptiveAmbientBlend : defaults.adaptiveAmbientBlend,
            primaryAmbientAlgorithm: decomposing ? settings.primaryAmbientAlgorithm : defaults.primaryAmbientAlgorithm,
            primaryTransientProtection: 0.65,
            primaryBassProtection: 0.6,
            primaryImbalanceConstraint: enhanced ? settings.primaryImbalanceConstraint : defaults.primaryImbalanceConstraint,
            primaryAmbientLearning: model ? settings.primaryAmbientLearning : defaults.primaryAmbientLearning,
            primaryImagePreservation: model ? settings.primaryImagePreservation : defaults.primaryImagePreservation,
            primaryStatisticalShrinkage: model ? settings.primaryStatisticalShrinkage : defaults.primaryStatisticalShrinkage,
            centerGain: ms ? settings.centerGain : defaults.centerGain,
            sideGain: ms ? settings.sideGain : defaults.sideGain,
            hfSoftenEnabled: true,
            hfSoftenFcHz: ms ? settings.effectiveSideHighCrossoverHz : defaults.hfSoftenFcHz,
            hfSoftenDb: -5,
            bassMonoEnabled: ms ? settings.bassMonoEnabled : defaults.bassMonoEnabled,
            bassMonoHz: ms ? settings.bassMonoHz : defaults.bassMonoHz,
            sideMidCrossoverHz: ms ? settings.sideMidCrossoverHz : defaults.sideMidCrossoverHz,
            sideLowGainDb: ms && !settings.bassMonoEnabled ? settings.sideLowGainDb : defaults.sideLowGainDb,
            sideMidGainDb: ms ? settings.sideMidGainDb : defaults.sideMidGainDb,
            sideUpperMidGainDb: ms ? settings.sideUpperMidGainDb : defaults.sideUpperMidGainDb,
            sideHighGainDb: ms ? settings.sideHighGainDb : defaults.sideHighGainDb,
            naturalCrossfeedDb: cf ? settings.activeCrossfeedGain : defaults.naturalCrossfeedDb,
            naturalDelayMs: cf ? settings.activeCrossfeedDelay : defaults.naturalDelayMs,
            naturalCutoffHz: cf ? settings.activeCrossfeedCutoff : defaults.naturalCutoffHz,
            roomPreset: tail ? settings.erPreset.canonical : defaults.erPreset,
            lateRt60Seconds: tail ? settings.lateRt60Seconds : defaults.lateRt60Seconds,
            lateLevelDb: tail ? settings.lateLevelDb : defaults.lateLevelDb,
            lateDampingHz: tail ? settings.lateDampingHz : defaults.lateDampingHz
        )
        if settings.usesObjectScene {
            objectOptions = R9.Options(send:settings.experiments.objectSend,spread:settings.experiments.objectSpread,
                width:settings.sideAzimuthDeg,yaw:settings.manualYawEnabled ? settings.manualYawDeg : 0,
                online:settings.experiments.objectOnline,anonymous:settings.experiments.anonymousPair,
                followMotion:settings.experiments.anonymousPair && settings.experiments.followPairMotion,
                handoff:settings.experiments.continueObjects)
        } else { nextMix = settings.usesNextScene ? settings.experiments.nextMix : nil }
        separateTail = tail
        modelVersion = model ? settings.effectiveModelVersion : SpatialModelVersion.legacy
        fdnEnabled = tail && settings.next.fdnEnabled
        let classicModel = model && settings.effectiveModelVersion == SpatialModelVersion.legacy
        confidenceProtection = classicModel && settings.next.confidenceProtectionEnabled
        stabilizeCenter = true
        midSend = decomposing ? settings.next.midSend : 1
        sideSend = decomposing ? settings.next.sideSend : 1
        streaming = model && settings.streamingAnalysis && !settings.usesPhase
        centerAllocation = settings.usesIndependentCenter ? settings.next.centerAllocation : 0
        parametricScene = settings.canUseParametricScene && settings.experiments.parametricScene
        ambient = adaptive ? settings.effectiveAmbient : .quad
        if parametricScene && ambient == .diffuse { diffusionAmount = settings.next.diffusionAmount }
    }
}

public final class SpatialChannels: @unchecked Sendable {
    public let layout: SpatialLayout
    public let buffers: [AVAudioPCMBuffer]
    public let monoFormat: AVAudioFormat?
    public let stereoBuffer: AVAudioPCMBuffer?
    public let routed: [AVAudioPCMBuffer]
    public let lateBed: AVAudioPCMBuffer?

    public init(
        layout: SpatialLayout,
        buffers: [AVAudioPCMBuffer],
        monoFormat: AVAudioFormat?,
        stereoBuffer: AVAudioPCMBuffer? = nil,
        routed: [AVAudioPCMBuffer] = [], lateBed: AVAudioPCMBuffer? = nil
    ) {
        self.layout = layout
        self.buffers = buffers
        self.monoFormat = monoFormat
        self.stereoBuffer = stereoBuffer
        self.routed = routed
        self.lateBed = lateBed
    }

    public var memoryBytes: Int {
        let mono = buffers.reduce(0) { sum, buffer in
            sum + Int(buffer.frameLength) * Int(buffer.format.channelCount) * MemoryLayout<Float>.size
        }
        let stereo = stereoBuffer.map { Int($0.frameLength) * Int($0.format.channelCount) * MemoryLayout<Float>.size } ?? 0
        let tail = Int(lateBed?.frameLength ?? 0) * Int(lateBed?.format.channelCount ?? 0) * 4
        return tail + mono + stereo + (routed.count == 2 ? [] : routed).reduce(0) { $0 + Int($1.frameLength)*Int($1.format.channelCount)*4 }
    }
}
