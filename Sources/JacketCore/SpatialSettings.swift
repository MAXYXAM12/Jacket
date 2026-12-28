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
        case .adaptive: return "P/A 将主声分配至前方双音箱、独立中置或五方向声源，环境声可分配至侧后方或环境床"
        case .speakerNatural: return "±32° 虚拟音箱，加入延迟、低通 Crossfeed，空间化更温和"
        case .ambienceBed: return "立体声环境床固定在世界坐标中，转头时双耳方向随之变化"
        }
    }

    /// Five distinct user-facing algorithms. Keep old enum values for saved
    /// preferences and compatibility with the original DSP paths.
    public static let selectableModes: [SpatialLayout] = [.crossfeed, .directStereo, .msThree, .ambienceBed, .adaptive]
    public var isLegacy: Bool { self == .speakerNatural || self == .stereoMonitor }
    public var usesHeadTracking: Bool { self != .crossfeed }
    public var hasPointSources: Bool { sourceCount > 0 }
    public var supportsRoom: Bool {
        self == .directStereo || self == .msThree || self == .ambienceBed || self == .speakerNatural || self == .adaptive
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
    public var layoutAzimuths = LayoutAzimuthMemory()
    public var progressiveStart = true
    public var streamingAnalysis = false
    public var outputLimiter = false
    public var enabled: Bool
    public var layout: SpatialLayout
    public var stabilizeCenter: Bool = true
    public var directionalFocus: Double = 0
    public var adaptiveAmbientBlend: Double
    public var primaryAmbientAlgorithm: PrimaryAmbientAlgorithm
    public var primaryTransientProtection: Double
    public var primaryBassProtection: Double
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

    // 自然音箱 Crossfeed（离线）
    private struct CrossfeedParameters: Codable, Equatable, Sendable {
        var gain: Double
        var delay: Double
        var cutoff: Double
    }
    private var legacyNaturalCrossfeed: CrossfeedParameters?
    private var currentCrossfeedParameters: CrossfeedParameters {
        if layout == .speakerNatural, let legacyNaturalCrossfeed { return legacyNaturalCrossfeed }
        return .init(gain: naturalCrossfeedDb, delay: naturalDelayMs, cutoff: naturalCutoffHz)
    }
    private mutating func changeCrossfeed(_ mutation: (inout CrossfeedParameters) -> Void) {
        if legacyNaturalCrossfeed == nil {
            legacyNaturalCrossfeed = .init(gain: naturalCrossfeedDb, delay: naturalDelayMs, cutoff: naturalCutoffHz)
        }
        var values = currentCrossfeedParameters
        mutation(&values)
        if layout == .speakerNatural { legacyNaturalCrossfeed = values }
        else {
            naturalCrossfeedDb = values.gain
            naturalDelayMs = values.delay
            naturalCutoffHz = values.cutoff
        }
    }
    public var activeCrossfeedGain: Double {
        get { currentCrossfeedParameters.gain }
        set { changeCrossfeed { $0.gain = newValue } }
    }
    public var activeCrossfeedDelay: Double {
        get { currentCrossfeedParameters.delay }
        set { changeCrossfeed { $0.delay = newValue } }
    }
    public var activeCrossfeedCutoff: Double {
        get { currentCrossfeedParameters.cutoff }
        set { changeCrossfeed { $0.cutoff = newValue } }
    }
    public var naturalCrossfeedDb: Double
    public var naturalDelayMs: Double
    public var naturalCutoffHz: Double

    // 自定义早期反射与晚混响（离线）。旧 erLevel / erTone 字段仅为迁移保留。
    private var roomPreference: Bool? = nil
    public var erEnabled: Bool
    public var erPreset: SpatialReverbPreset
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
        primaryTransientProtection = 0.65
        primaryBassProtection = 0.6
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
        pitchSign = 1
        rollSign = -1
        oneEuroMinCutoff = 1.2
        oneEuroBeta = 0.02
        oneEuroDerivativeCutoff = 1.0
        manualYawEnabled = false
        manualYawDeg = 0
    }

    private enum CodingKeys: String, CodingKey {
        case next, directionalFocus, stabilizeCenter, progressiveStart, streamingAnalysis, outputLimiter, enabled, layout, adaptiveAmbientBlend, sideAzimuthDeg, centerElevationMeters, sideElevationMeters
        case primaryAmbientAlgorithm, primaryTransientProtection, primaryBassProtection, primaryImbalanceConstraint
        case primaryAmbientLearning, primaryImagePreservation, primaryStatisticalShrinkage
        case speakerRadiusMeters, centerDistanceFactor, sideDistanceFactor
        case centerGain, sideGain, hfSoftenFcHz
        case bassMonoEnabled, bassMonoHz, sideMidCrossoverHz, sideLowGainDb
        case sideMidGainDb, sideUpperMidGainDb, sideHighGainDb
        case naturalCrossfeedDb, naturalDelayMs, naturalCutoffHz, legacyNaturalCrossfeed
        case roomPreference, erEnabled, erPreset
        case centerReverbBlend, sideReverbBlend, earlyDelayMs, earlyLevelDb
        case lateRt60Seconds, lateLevelDb, lateDampingHz, transientProtection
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
        layout = try c.decodeIfPresent(SpatialLayout.self, forKey: .layout) ?? layout
        directionalFocus = try c.decodeIfPresent(Double.self, forKey: .directionalFocus) ?? 0
        stabilizeCenter = try c.decodeIfPresent(Bool.self, forKey: .stabilizeCenter) ?? true
        adaptiveAmbientBlend = try c.decodeIfPresent(Double.self, forKey: .adaptiveAmbientBlend) ?? adaptiveAmbientBlend
        primaryAmbientAlgorithm = try c.decodeIfPresent(PrimaryAmbientAlgorithm.self, forKey: .primaryAmbientAlgorithm) ?? primaryAmbientAlgorithm
        primaryTransientProtection = try c.decodeIfPresent(Double.self, forKey: .primaryTransientProtection) ?? primaryTransientProtection
        primaryBassProtection = try c.decodeIfPresent(Double.self, forKey: .primaryBassProtection) ?? primaryBassProtection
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
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyHFEnabled = try legacy.decodeIfPresent(Bool.self, forKey: .hfSoftenEnabled) ?? true
        let legacyHFGain = try legacy.decodeIfPresent(Double.self, forKey: .hfSoftenDb) ?? -5.0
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
        roomPreference = try c.decodeIfPresent(Bool.self, forKey: .roomPreference)
        legacyNaturalCrossfeed = try c.decodeIfPresent(CrossfeedParameters.self, forKey: .legacyNaturalCrossfeed)
        erEnabled = try c.decodeIfPresent(Bool.self, forKey: .erEnabled) ?? erEnabled
        erPreset = try c.decodeIfPresent(SpatialReverbPreset.self, forKey: .erPreset) ?? erPreset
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
        pitchSign = try c.decodeIfPresent(Double.self, forKey: .pitchSign) ?? pitchSign
        rollSign = try c.decodeIfPresent(Double.self, forKey: .rollSign) ?? rollSign
        oneEuroMinCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroMinCutoff) ?? oneEuroMinCutoff
        oneEuroBeta = try c.decodeIfPresent(Double.self, forKey: .oneEuroBeta) ?? oneEuroBeta
        oneEuroDerivativeCutoff = try c.decodeIfPresent(Double.self, forKey: .oneEuroDerivativeCutoff) ?? oneEuroDerivativeCutoff
        manualYawEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualYawEnabled) ?? manualYawEnabled
        manualYawDeg = try c.decodeIfPresent(Double.self, forKey: .manualYawDeg) ?? manualYawDeg
        // 旧版高频柔化仅用于迁移到 sideHighGainDb，合并一次后不再持久化旧字段。
        // The new explicit gain is authoritative, including partial JSON.
        if !c.contains(.sideHighGainDb) {
            sideHighGainDb = legacyHFEnabled ? legacyHFGain : 0
        }
        // A legacy early-reflection EQ frequency is not a late-tail damping setting.
    }

    // Old presets retain the sound of their stored layout. The first UI edit
    // or mode change promotes that preference to a single persisted setting.
    public var roomEnabledAcrossLayouts: Bool {
        get { roomPreference ?? (layout == .adaptive ? next.adaptiveRoom : layout != .stereoMonitor && erEnabled) }
        set {
            roomPreference = newValue
            erEnabled = newValue
            next.adaptiveRoom = newValue
        }
    }
    public mutating func selectLayout(_ value: SpatialLayout) {
        let previousRoom = roomEnabledAcrossLayouts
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
        hasPA && !usesPhase && (usesFiveDirections || effectiveAmbient == .diffuse)
    }

    public var effectiveModelVersion: String {
        guard SpatialModelVersion.isKnown(modelVersion) else { return SpatialModelVersion.legacy }
        guard enabled, layout == .adaptive, adaptiveAmbientBlend > 0,
              primaryAmbientAlgorithm == .covarianceModel, !usesPhase else {
            return SpatialModelVersion.legacy
        }
        return modelVersion
    }
    /// Portable presets describe the selected mode, not hidden local history.
    /// Preserve its audible Crossfeed values and the global room preference.
    mutating func canonicalizePortablePreferences() {
        if let legacy = legacyNaturalCrossfeed {
            if layout == .speakerNatural {
                naturalCrossfeedDb = legacy.gain
                naturalDelayMs = legacy.delay
                naturalCutoffHz = legacy.cutoff
            }
            legacyNaturalCrossfeed = nil
        }
        if let room = roomPreference {
            erEnabled = room
            next.adaptiveRoom = room
            roomPreference = nil
        }
    }

    /// Apple factory reverb exposes a single wet stage, even with mirror ER.
    public var usesAppleRoomControls: Bool {
        !usesPhase && (effectiveRoomEngine == .apple || effectiveRoomEngine == .rays)
    }
    public var hasConfiguredRoomSend: Bool {
        effectiveRoomEnabled && (sideReverbBlend > 0 || (layout == .msThree && centerReverbBlend > 0))
    }
    public var effectiveRoomEnabled: Bool { layout.supportsRoom && roomEnabledAcrossLayouts }
    public var usesEarlyRoomStage: Bool {
        hasRoomSend && (usesPhase || effectiveRoomEngine != .apple)
    }
    public var usesLateRoomStage: Bool {
        effectiveRoomEnabled && next.lateEnabled && (usesCalibratedRoom || hasRoomSend)
    }

    /// The switch is a saved preference; a zero send can still make the room dry.
    public var hasRoomSend: Bool {
        hasConfiguredRoomSend && (usesPhase || effectiveRoomEngine != .apple || next.lateEnabled)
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
        if usesPhase { blockers.append("PHASE 已选择") }
        return blockers
    }

    /// Decode-only keys for legacy preset migration. Never written back to JSON.
    private enum LegacyCodingKeys: String, CodingKey {
        case hfSoftenEnabled, hfSoftenDb
    }


    /// Monitor and Room are the same L/R topology; preserve the exact dry
    /// path for old Monitor settings. Legacy Natural remains audible as-is.
    public mutating func normalize() {
        if layout == .stereoMonitor {
            layout = .directStereo
            roomEnabledAcrossLayouts = false
        }
        next.ambientAngle = clamp(next.ambientAngle, 90, 165)
        next.midSend = clamp(next.midSend, 0, 1)
        next.sideSend = clamp(next.sideSend, 0, 1)
        erPreset = erPreset.canonical
        adaptiveAmbientBlend = clamp(adaptiveAmbientBlend, 0, 1)
        primaryTransientProtection = clamp(primaryTransientProtection, 0, 1)
        primaryBassProtection = clamp(primaryBassProtection, 0, 1)
        primaryImbalanceConstraint = clamp(primaryImbalanceConstraint, 0, 1)
        primaryAmbientLearning = clamp(primaryAmbientLearning, 0, 1)
        directionalFocus = clamp(directionalFocus, 0, 1)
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
        if let legacy = legacyNaturalCrossfeed {
            legacyNaturalCrossfeed = .init(gain: clamp(legacy.gain, -30, 0),
                                         delay: clamp(legacy.delay, 0, 1.2),
                                         cutoff: clamp(legacy.cutoff, 500, 8000))
        }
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
        pitchSign = pitchSign < 0 ? -1 : 1
        rollSign = rollSign < 0 ? -1 : 1
        oneEuroMinCutoff = clamp(oneEuroMinCutoff, 0.05, 10)
        oneEuroBeta = clamp(oneEuroBeta, 0, 2)
        oneEuroDerivativeCutoff = clamp(oneEuroDerivativeCutoff, 0.05, 10)
        manualYawDeg = clamp(manualYawDeg, -180, 180)
        if !SpatialModelVersion.isKnown(modelVersion) { modelVersion = SpatialModelVersion.legacy }
        experiments.normalize()
        layoutAzimuths.normalize()
    }

    public func requiresPreparation(comparedTo old: SpatialSettings) -> Bool {
        if !enabled && !old.enabled { return false }
        if usesPhase && effectiveRoomEnabled && (erPreset != old.erPreset || earlyLevelDb != old.earlyLevelDb ||
            next.lateEnabled != old.next.lateEnabled || lateLevelDb != old.lateLevelDb || sideReverbBlend != old.sideReverbBlend) { return true }
        if layout.usesHeadTracking && (effectiveBackend != old.effectiveBackend || (!usesPhase && outputLimiter != old.outputLimiter) ||
            (layout == .adaptive && effectiveAmbient != old.effectiveAmbient) ||
            (effectiveRoomEnabled && effectiveRoomEngine != old.effectiveRoomEngine) ||
            effectiveRoomEnabled != old.effectiveRoomEnabled ||
            (usesCalibratedRoom && (next.extraReflections != old.next.extraReflections ||
              next.staggeredReflections != old.next.staggeredReflections)) ||
            (usesRays && (speakerRadiusMeters != old.speakerRadiusMeters ||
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
    public var midSend = 1.0
    public var sideSend = 1.0
    public var streaming = false
    public var separateTail = false
    public var roomLateEnabled = true
    public var lateSendBudgetEnabled = false
    public var multiResolution = false
    public var confidenceProtection = false
    public var covarianceStrength = 0.0
    public var directionalSendCovariance = 0.0
    public var fdnEnabled = false
    public var fiveDirections = false
    public var centerAllocation = 0.0
    public var protectSustains = false
    public var refinement = RefinementMode.off
    public var refine: Bool {
        get { refinement != .off }
        set { refinement = newValue ? .combined : .off }
    }
    public var understand = false
    public var modelVersion = SpatialModelVersion.legacy
    public var refineContinuity = false
    public var crossWindowPriorBlend = 0.0
    public var nonBlockingMusicPrior = false
    public var parametricScene = false
    public var stateSpacePrior = false
    public var ambient: AmbientRoute = .bed
    public var diffusionAmount = 0.8
    public var diffusionLowMid = 0.85
    public var diffusionAdaptive = true
    public var diffusionTransient = 0.9
    func makeDiffusion(rate:Double) -> AdaptiveDiffusion {
        AdaptiveDiffusion(rate:rate,amount:diffusionAmount,lowMid:diffusionLowMid,
                         adaptive:diffusionAdaptive,transientProtection:diffusionTransient,sendCovariance:directionalSendCovariance)
    }
    public var layout: SpatialLayout
    public var stabilizeCenter: Bool = true
    public var directionalFocus: Double = 0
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

    /// At full image preservation no directional processing is allowed.
    public var effectiveFocus: Double {
        directionalFocus * (1 - primaryImagePreservation * primaryImagePreservation)
    }

    /// Canonicalize inactive parameters so GUI edits to irrelevant controls
    /// do not unnecessarily decode/render the current track again.
    public init(settings: SpatialSettings) {
        let defaults = SpatialSettings()
        let ms = settings.layout == .msThree
        let cf = settings.layout.usesCrossfeed
        let tail = settings.usesCalibratedRoom && settings.next.lateEnabled
        let room = settings.effectiveRoomEnabled && !settings.usesPhase && settings.effectiveRoomEngine == .jacket
        let adaptive = settings.layout == .adaptive
        let decomposing = adaptive && settings.adaptiveAmbientBlend > 0
        let enhanced = decomposing && settings.primaryAmbientAlgorithm == .enhanced
        let model = decomposing && settings.primaryAmbientAlgorithm == .covarianceModel
        let protection = enhanced || model
        self.init(
            layout: settings.layout,
            adaptiveAmbientBlend: adaptive ? settings.adaptiveAmbientBlend : defaults.adaptiveAmbientBlend,
            primaryAmbientAlgorithm: decomposing ? settings.primaryAmbientAlgorithm : defaults.primaryAmbientAlgorithm,
            primaryTransientProtection: protection ? settings.primaryTransientProtection : defaults.primaryTransientProtection,
            primaryBassProtection: protection ? settings.primaryBassProtection : defaults.primaryBassProtection,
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
            roomEnabled: room,
            roomPreset: (room || tail) ? settings.erPreset.canonical : defaults.erPreset,
            earlyDelayMs: room ? settings.earlyDelayMs : defaults.earlyDelayMs,
            earlyLevelDb: room ? settings.earlyLevelDb : defaults.earlyLevelDb,
            lateRt60Seconds: (room || tail) ? settings.lateRt60Seconds : defaults.lateRt60Seconds,
            lateLevelDb: (room || tail) ? settings.lateLevelDb + DirectionalRoom.wetTrimDB(settings) : defaults.lateLevelDb,
            lateDampingHz: (room || tail) ? settings.lateDampingHz : defaults.lateDampingHz,
            transientProtection: room ? settings.transientProtection : defaults.transientProtection,
            centerReverbBlend: room && ms ? settings.centerReverbBlend : defaults.centerReverbBlend,
            sideReverbBlend: room ? settings.sideReverbBlend : defaults.sideReverbBlend
        )
        separateTail = tail
        roomLateEnabled = !room || settings.next.lateEnabled
        lateSendBudgetEnabled = tail && settings.next.lateSendBudgetEnabled
        fdnEnabled = tail && settings.next.fdnEnabled
        let classicModel = model && settings.effectiveModelVersion == SpatialModelVersion.legacy
        multiResolution = classicModel && settings.next.multiResolution
        confidenceProtection = classicModel && settings.next.confidenceProtectionEnabled
        covarianceStrength = model ? settings.next.covarianceStrength*(1-settings.primaryImagePreservation) : 0
        directionalFocus = classicModel || (model && settings.next.refinement != .off) ? settings.directionalFocus : 0
        stabilizeCenter = !decomposing || settings.stabilizeCenter
        midSend = decomposing ? settings.next.midSend : 1
        sideSend = decomposing ? settings.next.sideSend : 1
        streaming = model && settings.streamingAnalysis && !settings.usesPhase
        fiveDirections = settings.usesFiveDirections
        centerAllocation = settings.usesIndependentCenter ? settings.next.centerAllocation : 0
        refinement = model ? settings.next.refinement : .off
        protectSustains = model && settings.next.wpeEnabled && settings.next.sustainProtectionEnabled
        understand = decomposing && settings.next.understand
        modelVersion = decomposing ? settings.effectiveModelVersion : SpatialModelVersion.legacy
        refineContinuity = model && settings.experiments.refineContinuity
        crossWindowPriorBlend = (model && settings.experiments.refineContinuity) ? settings.experiments.crossWindowPriorBlend : 0
        nonBlockingMusicPrior = understand && settings.experiments.nonBlockingMusicPrior
        parametricScene = settings.canUseParametricScene && settings.experiments.parametricScene
        stateSpacePrior = model && settings.experiments.stateSpacePrior
        ambient = adaptive ? settings.effectiveAmbient : .bed
        if !classicModel && !settings.usesDirectionalSendCovariance { covarianceStrength = 0 }
        if parametricScene && ambient == .diffuse { diffusionAmount = settings.next.diffusionAmount }
        if ambient == .multiband {
            if settings.usesDirectionalSendCovariance {
                directionalSendCovariance = covarianceStrength
                covarianceStrength = 0 // Do not decorrelate twice in this experiment.
            }
            diffusionAmount=settings.next.diffusionAmount
            diffusionLowMid=diffusionAmount > 0 ? settings.next.diffusionLowMid : 0.85
            diffusionAdaptive=diffusionAmount > 0 && settings.next.diffusionAdaptive
            diffusionTransient=diffusionAdaptive ? settings.next.diffusionTransient : 0.9
        }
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
