import AVFoundation
import Security

public enum SpatialBackend: String, CaseIterable, Codable, Sendable {
    case hrtfHQ = "HRTF HQ", automatic = "Apple Auto", phase = "PHASE"
}

public enum AmbientRoute: String, CaseIterable, Codable, Sendable {
    case bed = "双声道环境床", points = "独立侧后方声源", quad = "四声道环境床", diffuse = "四向扩散", multiband = "分频扩散"

    // 常规选择只保留三条物理结构不同、都把环境真实送出正前的路由：
    // - `.quad`（四声道环绕环境床）：真实 4ch Quad 环绕床格式（front 48%/rear 41%/side 12%），相比侧后两点梳状更低
    //   （0.85 vs 1.12）、耳谱误差更小（1.28 vs 1.48）、IACC 更低（0.661 vs 0.687），开发/留出集一致。
    // - `.points`（独立侧后方声源）：离散侧后点位感，虽然参考保真指标低于环绕床，但方向后送真实（rear 53–54%），保留作口味选择。
    // - `.diffuse`（四向扩散）：四向全通扩散，与参数声源映射（parametricScene）配合在四向扩散上有稳定正收益。
    // 移出常规选择、仅保留解码兼容的路由：
    // - `.bed`（双声道环境床）：固定正前 ±30° 立体声床；当前方主声对角度 sideAzimuthDeg 同为 30° 时与 l = x − y_sent 在耳中
    //   同位相加，l + y_sent = x 把 P/A 完全抵消为纯直通（实测 PCM 与干净直通 SNR 140.6 dB）。
    // - `.multiband`（分频扩散）：普通发送下被 `.diffuse` + `parametricScene` 支配（保真更低、外部化持平、参数更重）。
    public static let selectableRoutes: [AmbientRoute] = [.quad, .points, .diffuse]
}

public enum RoomEngine: String, CaseIterable, Codable, Sendable {
    case calibrated = "分频镜像 + Jacket 晚混响"
    case jacket = "Jacket", apple = "Apple Reverb", rays = "镜像反射 + Apple Reverb"
}

/// NMF includes the spatial EM update. WPE is an independent prediction stage.
public enum RefinementMode: String, Codable, CaseIterable, Sendable {
    case off, nmf, wpe, combined
    // WPE 与 NMF+WPE 在开发集和留出集真实歌曲全链路测试中，在三个模型上都同时拉低 F 与 X；
    // 保留解码与手动兼容，新选择列表默认只给 `off` 与 `nmf`。
    public static let selectableRefinements: [RefinementMode] = [.off, .nmf]
    public var usesNMF: Bool { self == .nmf || self == .combined }
    public var usesWPE: Bool { self == .wpe || self == .combined }
    public var label: String {
        switch self {
        case .off: return "基础分解"
        case .nmf: return "NMF/EM"
        case .wpe: return "WPE"
        case .combined: return "NMF/EM + WPE"
        }
    }
}

public struct AppleSpatialOptions: Codable, Equatable, Sendable {
    public var backend: SpatialBackend = .hrtfHQ
    public var ambient: AmbientRoute = .bed
    public var ambientAngle = 110.0
    public var midSend = 1.0
    public var sideSend = 1.0
    // Preserve the original Codable key. Missing selection means the original pair.
    public var refine = false {
        didSet { if !refine { singleStage = nil } }
    }
    private enum SingleStage: String, Codable, Sendable { case nmf, wpe }
    private var singleStage: SingleStage?
    public var refinement: RefinementMode {
        get {
            guard refine else { return .off }
            switch singleStage {
            case .nmf?: return .nmf
            case .wpe?: return .wpe
            case nil: return .combined
            }
        }
        set {
            refine = newValue != .off
            singleStage = newValue == .nmf ? .nmf : (newValue == .wpe ? .wpe : nil)
        }
    }
    public var nmfEnabled: Bool {
        get { refinement.usesNMF }
        set { refinement = wpeEnabled ? (newValue ? .combined : .wpe) : (newValue ? .nmf : .off) }
    }
    public var wpeEnabled: Bool {
        get { refinement.usesWPE }
        set { refinement = nmfEnabled ? (newValue ? .combined : .nmf) : (newValue ? .wpe : .off) }
    }
    private var protectConfidence: Bool?
    public var confidenceProtectionEnabled: Bool {
        get { protectConfidence ?? false }
        set { protectConfidence = newValue ? true : nil }
    }
    private var protectSustains: Bool?
    public var sustainProtectionEnabled: Bool {
        get { protectSustains ?? false }
        set { protectSustains = newValue ? true : nil }
    }
    // Absent fields keep legacy presets bit-for-bit on the original LR path.
    private var fiveFront: Bool?
    public var fiveDirections: Bool {
        get { fiveFront ?? false }
        set { fiveFront = newValue ? true : nil }
    }
    private var lcrEnabled: Bool?
    private var lcrAmount: Double?
    public var independentCenter: Bool {
        get { lcrEnabled ?? false }
        set { lcrEnabled = newValue ? true : nil }
    }
    public var centerAllocation: Double {
        get { guard let a = lcrAmount, a.isFinite else { return 0.5 }; return min(1,max(0,a)) }
        set { lcrAmount = newValue.isFinite ? min(1,max(0,newValue)) : nil }
    }
    // Nil preserves the behaviour and encoded shape of earlier presets.
    private var secondOrder: Bool?
    private var timingOffset: Bool?
    private var noTail: Bool?
    private var linkedWet: Bool?
    public var jointRoomBudget: Bool {
        get { linkedWet ?? false }
        set { linkedWet = newValue ? true : nil }
    }
    private var lateSendBudget: Bool?
    public var lateSendBudgetEnabled: Bool {
        get { lateSendBudget ?? false }
        set { lateSendBudget = newValue ? true : nil }
    }
    public var extraReflections: Bool {
        get { secondOrder ?? false }
        set { secondOrder = newValue ? true : nil }
    }
    public var staggeredReflections: Bool {
        get { timingOffset ?? false }
        set { timingOffset = newValue ? true : nil }
    }
    public var lateEnabled: Bool {
        get { noTail != true }
        set { noTail = newValue ? nil : true }
    }
    // Optional persistence fields keep old listening presets unchanged.
    private var spreadAmount: Double?
    private var spreadLowMid: Double?
    private var spreadFixed: Bool?
    private var spreadTransient: Double?
    private func unit(_ v: Double?, _ fallback: Double) -> Double {
        guard let v, v.isFinite else { return fallback }
        return min(1,max(0,v))
    }
    public var diffusionAmount: Double {
        get { unit(spreadAmount,0.8) }
        set { spreadAmount=unit(newValue,0.8) }
    }
    // Preserve an absent (legacy/default) field when undoing a shortcut.
    mutating func restoreDiffusionAmount(from old: Self) { spreadAmount = old.spreadAmount }
    public var diffusionLowMid: Double {
        get { unit(spreadLowMid,0.85) }
        set { spreadLowMid=unit(newValue,0.85) }
    }
    public var diffusionAdaptive: Bool {
        get { spreadFixed != true }
        set { spreadFixed=newValue ? nil : true }
    }
    public var diffusionTransient: Double {
        get { unit(spreadTransient,0.9) }
        set { spreadTransient=unit(newValue,0.9) }
    }
    private var multiscale: Bool?
    private var spatialTarget: Double?
    private var directionalSendTarget: Bool?
    public var directionalSendCovarianceEnabled: Bool {
        get { directionalSendTarget == true }
        set { directionalSendTarget = newValue ? true : nil }
    }
    private var predictionLimit: Double?
    private var directionalTail: Bool?
    public var multiResolution: Bool {
        get { multiscale == true }
        set { multiscale = newValue ? true : nil }
    }
    public var covarianceStrength: Double {
        get { unit(spatialTarget,0) }
        set { spatialTarget = unit(newValue,0)>0 ? unit(newValue,0) : nil }
    }
    public var predictionMS: Double {
        get { guard let n=predictionLimit,n.isFinite else { return 0 }; return max(0,min(45,n)) }
        set { predictionLimit = newValue.isFinite && newValue>0 ? min(45,newValue) : nil }
    }
    public var fdnEnabled: Bool {
        get { directionalTail == true }
        set { directionalTail = newValue ? true : nil }
    }
    // Device/source calibration is local. Missing fields use the automatic
    // sensor convention, even when an old listening preset contains yawSign.
    private var cameraYawOverride: Double?
    private var motionYawOverride: Double?
    public func yawOverride(for source: SpatialTrackerSource) -> Double? {
        let v:Double?
        switch source {
        case .visionCamera: v=cameraYawOverride
        case .airPodsMotion: v=motionYawOverride
        case .system: v=nil
        }
        guard let v, v.isFinite, v != 0 else { return nil }
        return v<0 ? -1:1
    }
    public mutating func setYawOverride(_ sign:Double?, for source: SpatialTrackerSource) {
        let v=sign.flatMap { $0.isFinite && $0 != 0 ? ($0<0 ? -1.0:1.0) : nil }
        switch source {
        case .visionCamera: cameraYawOverride=v
        case .airPodsMotion: motionYawOverride=v
        case .system: break
        }
    }
    public mutating func copyYawCalibration(from old: AppleSpatialOptions) {
        cameraYawOverride=old.yawOverride(for:.visionCamera)
        motionYawOverride=old.yawOverride(for:.airPodsMotion)
    }
    public var understand = false
    /// Read only for migrating 0.10.0 preferences to dsp.srcMode.
    public var mastering: Bool?
    public var room: RoomEngine = .jacket
    public var adaptiveRoom = false
    public var translation = false
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case backend, ambient, ambientAngle, midSend, sideSend, refine, singleStage
        case protectConfidence, protectSustains, fiveFront, lcrEnabled, lcrAmount
        case secondOrder, timingOffset, noTail, linkedWet, lateSendBudget
        case spreadAmount, spreadLowMid, spreadFixed, spreadTransient
        case multiscale, spatialTarget, directionalSendTarget, predictionLimit, directionalTail
        case cameraYawOverride, motionYawOverride, understand, mastering
        case room, adaptiveRoom, translation
    }

    /// Per-field optional decoding keeps partial `next` objects from failing
    /// with keyNotFound when older presets omit newer flags.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backend = try c.decodeIfPresent(SpatialBackend.self, forKey: .backend) ?? backend
        ambient = try c.decodeIfPresent(AmbientRoute.self, forKey: .ambient) ?? ambient
        ambientAngle = try c.decodeIfPresent(Double.self, forKey: .ambientAngle) ?? ambientAngle
        midSend = try c.decodeIfPresent(Double.self, forKey: .midSend) ?? midSend
        sideSend = try c.decodeIfPresent(Double.self, forKey: .sideSend) ?? sideSend
        let decodedRefine = try c.decodeIfPresent(Bool.self, forKey: .refine) ?? false
        refine = decodedRefine
        singleStage = decodedRefine ? try c.decodeIfPresent(SingleStage.self, forKey: .singleStage) : nil
        protectConfidence = try c.decodeIfPresent(Bool.self, forKey: .protectConfidence)
        protectSustains = try c.decodeIfPresent(Bool.self, forKey: .protectSustains)
        fiveFront = try c.decodeIfPresent(Bool.self, forKey: .fiveFront)
        lcrEnabled = try c.decodeIfPresent(Bool.self, forKey: .lcrEnabled)
        lcrAmount = try c.decodeIfPresent(Double.self, forKey: .lcrAmount)
        secondOrder = try c.decodeIfPresent(Bool.self, forKey: .secondOrder)
        timingOffset = try c.decodeIfPresent(Bool.self, forKey: .timingOffset)
        noTail = try c.decodeIfPresent(Bool.self, forKey: .noTail)
        linkedWet = try c.decodeIfPresent(Bool.self, forKey: .linkedWet)
        lateSendBudget = try c.decodeIfPresent(Bool.self, forKey: .lateSendBudget)
        spreadAmount = try c.decodeIfPresent(Double.self, forKey: .spreadAmount)
        spreadLowMid = try c.decodeIfPresent(Double.self, forKey: .spreadLowMid)
        spreadFixed = try c.decodeIfPresent(Bool.self, forKey: .spreadFixed)
        spreadTransient = try c.decodeIfPresent(Double.self, forKey: .spreadTransient)
        multiscale = try c.decodeIfPresent(Bool.self, forKey: .multiscale)
        spatialTarget = try c.decodeIfPresent(Double.self, forKey: .spatialTarget)
        directionalSendTarget = try c.decodeIfPresent(Bool.self, forKey: .directionalSendTarget)
        predictionLimit = try c.decodeIfPresent(Double.self, forKey: .predictionLimit)
        directionalTail = try c.decodeIfPresent(Bool.self, forKey: .directionalTail)
        cameraYawOverride = try c.decodeIfPresent(Double.self, forKey: .cameraYawOverride)
        motionYawOverride = try c.decodeIfPresent(Double.self, forKey: .motionYawOverride)
        understand = try c.decodeIfPresent(Bool.self, forKey: .understand) ?? false
        mastering = try c.decodeIfPresent(Bool.self, forKey: .mastering)
        room = try c.decodeIfPresent(RoomEngine.self, forKey: .room) ?? room
        adaptiveRoom = try c.decodeIfPresent(Bool.self, forKey: .adaptiveRoom) ?? false
        translation = try c.decodeIfPresent(Bool.self, forKey: .translation) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(backend, forKey: .backend)
        try c.encode(ambient, forKey: .ambient)
        try c.encode(ambientAngle, forKey: .ambientAngle)
        try c.encode(midSend, forKey: .midSend)
        try c.encode(sideSend, forKey: .sideSend)
        try c.encode(refine, forKey: .refine)
        try c.encodeIfPresent(singleStage, forKey: .singleStage)
        try c.encodeIfPresent(protectConfidence, forKey: .protectConfidence)
        try c.encodeIfPresent(protectSustains, forKey: .protectSustains)
        try c.encodeIfPresent(fiveFront, forKey: .fiveFront)
        try c.encodeIfPresent(lcrEnabled, forKey: .lcrEnabled)
        try c.encodeIfPresent(lcrAmount, forKey: .lcrAmount)
        try c.encodeIfPresent(secondOrder, forKey: .secondOrder)
        try c.encodeIfPresent(timingOffset, forKey: .timingOffset)
        try c.encodeIfPresent(noTail, forKey: .noTail)
        try c.encodeIfPresent(linkedWet, forKey: .linkedWet)
        try c.encodeIfPresent(lateSendBudget, forKey: .lateSendBudget)
        try c.encodeIfPresent(spreadAmount, forKey: .spreadAmount)
        try c.encodeIfPresent(spreadLowMid, forKey: .spreadLowMid)
        try c.encodeIfPresent(spreadFixed, forKey: .spreadFixed)
        try c.encodeIfPresent(spreadTransient, forKey: .spreadTransient)
        try c.encodeIfPresent(multiscale, forKey: .multiscale)
        try c.encodeIfPresent(spatialTarget, forKey: .spatialTarget)
        try c.encodeIfPresent(directionalSendTarget, forKey: .directionalSendTarget)
        try c.encodeIfPresent(predictionLimit, forKey: .predictionLimit)
        try c.encodeIfPresent(directionalTail, forKey: .directionalTail)
        try c.encodeIfPresent(cameraYawOverride, forKey: .cameraYawOverride)
        try c.encodeIfPresent(motionYawOverride, forKey: .motionYawOverride)
        try c.encode(understand, forKey: .understand)
        // mastering is intentionally omitted: migrated once into dsp.srcMode.
        try c.encode(room, forKey: .room)
        try c.encode(adaptiveRoom, forKey: .adaptiveRoom)
        try c.encode(translation, forKey: .translation)
    }
}

public extension SpatialSettings {
    var effectiveYawSign: Double {
        next.yawOverride(for:trackerSource) ?? HeadYawCalibration.defaultSign
    }
    func preservingYawCalibration(from old:SpatialSettings) -> SpatialSettings {
        var result=self
        result.next.copyYawCalibration(from:old.next)
        return result
    }
    func withoutYawCalibration() -> SpatialSettings {
        var result=self
        result.next.setYawOverride(nil,for:.visionCamera)
        result.next.setYawOverride(nil,for:.airPodsMotion)
        return result
    }
    var usesFiveDirections: Bool {
        enabled && layout == .adaptive && adaptiveAmbientBlend > 0 &&
        primaryAmbientAlgorithm == .covarianceModel && next.fiveDirections && !usesPhase
    }
    var usesIndependentCenter: Bool {
        layout == .adaptive && adaptiveAmbientBlend > 0 && primaryAmbientAlgorithm == .covarianceModel &&
        !usesFiveDirections && next.nmfEnabled && next.independentCenter && next.centerAllocation > 0 && !usesPhase
    }
    var canUsePhase: Bool { layout == .directStereo || layout == .adaptive }
    var effectiveBackend: SpatialBackend { !canUsePhase && next.backend == .phase ? .hrtfHQ : next.backend }
    var effectiveRoomEngine: RoomEngine {
        !canUsePhase && (next.room == .rays || next.room == .calibrated) ? .apple : next.room
    }
    var usesPhase: Bool { effectiveBackend == .phase }
    var usesCalibratedRoom: Bool { canUsePhase && !usesPhase && effectiveRoomEngine == .calibrated && effectiveRoomEnabled }
    var usesRays: Bool { usesCalibratedRoom || (canUsePhase && !usesPhase && effectiveRoomEngine == .rays && effectiveRoomEnabled) }
    var effectiveAmbient: AmbientRoute { usesPhase ? .points : next.ambient }
    var nativeTracking: Bool {
        enabled && layout.usesHeadTracking && trackingEnabled && !manualYawEnabled &&
            trackerSource == .system && AppleCapabilities.headTracking
    }
    /// Factory reset follows the selected mode, while retaining on/off and pose source.
    func restoringModeDefaults() -> SpatialSettings {
        var settings = Self.modeDefaults(layout)
        settings.enabled = enabled
        settings.trackingEnabled = trackingEnabled
        settings.manualYawEnabled = manualYawEnabled
        settings.trackerSource = trackerSource
        settings.next.copyYawCalibration(from:next)
        settings.normalize()
        return settings
    }
    /// Recommended product defaults, separate from the historical decode defaults.
    static var firstLaunchDefaults: SpatialSettings { modeDefaults(.adaptive) }
    static func modeDefaults(_ layout: SpatialLayout) -> SpatialSettings {
        if layout == .adaptive { return .adaptiveReference }
        var s = SpatialSettings()
        s.layout = layout
        s.roomEnabledAcrossLayouts = false
        s.normalize()
        return s
    }
    static var adaptiveReference: SpatialSettings {
        var s = SpatialSettings()
        s.enabled = true
        s.layout = .adaptive
        s.sideAzimuthDeg = 30
        s.next.ambient = .points
        s.next.ambientAngle = 110
        s.next.midSend = 0.7
        s.next.sideSend = 0.9
        s.next.backend = .automatic
        s.erEnabled = false
        return s
    }
}

public enum AppleCapabilities {
    private static func has(_ key: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool == true
    }
    public static let profile: Bool = {
        if #available(macOS 15, *) { return has("com.apple.developer.spatial-audio.profile-access") }
        return false
    }()
    public static let headTracking: Bool = {
        if #available(macOS 15, *) { return has("com.apple.developer.coremotion.head-pose") }
        return false
    }()
    /// Capability to request analysis. A successful per-file timeline is
    /// reported separately by the isolated worker.
    public static let musicUnavailableReason: String? = {
        guard #available(macOS 27, *) else { return "需要 macOS 27 或更高版本" }
        #if canImport(MusicUnderstanding)
        guard let helper = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("JacketAnalyzer"),
              FileManager.default.isExecutableFile(atPath: helper.path) else {
            return "未找到可执行的 JacketAnalyzer"
        }
        return nil
        #else
        return "此版本未编入 Music Understanding，请使用 macOS 27 SDK 或更新版本构建"
        #endif
    }()
    public static var music: Bool { musicUnavailableReason == nil }
    static var limiterComponent: AudioComponentDescription {
        AudioComponentDescription(componentType:kAudioUnitType_Effect,componentSubType:kAudioUnitSubType_PeakLimiter,
            componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0)
    }
    public static let limiter: Bool = {
        var d = limiterComponent
        return AudioComponentFindNext(nil,&d) != nil
    }()
    public static var spatialMixer: Bool {
        var d = AudioComponentDescription(componentType: kAudioUnitType_Mixer,
            componentSubType: kAudioUnitSubType_SpatialMixer, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        return AudioComponentFindNext(nil, &d) != nil
    }
}

extension SpatialReverbPreset {
    var nativePreset: AVAudioUnitReverbPreset {
        switch canonical {
        case .smallRoom: return .smallRoom
        case .largeRoom: return .largeRoom
        case .mediumHall: return .mediumHall
        case .largeHall: return .largeHall
        case .cathedral: return .cathedral
        default: return .mediumRoom
        }
    }
}
