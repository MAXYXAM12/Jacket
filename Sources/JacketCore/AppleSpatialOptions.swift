import AVFoundation
import Security

public enum SpatialBackend: String, CaseIterable, Codable, Sendable {
    case hrtfHQ = "HRTF HQ"
    case phase = "PHASE"
}

public enum AmbientRoute: String, CaseIterable, Codable, Sendable {
    case quad = "四声道环境床", points = "独立侧后方声源", diffuse = "四向扩散"

    public static let selectableRoutes: [AmbientRoute] = [.quad, .points, .diffuse]
}

public enum RoomEngine: String, CaseIterable, Codable, Sendable {
    case calibrated = "分频镜像 + Jacket 晚混响"
    case apple = "Apple Reverb"
}

public struct AppleSpatialOptions: Codable, Equatable, Sendable {
    public var backend: SpatialBackend = .hrtfHQ
    public var ambient: AmbientRoute = .quad
    public var ambientAngle = 110.0
    public var midSend = 1.0
    public var sideSend = 1.0
    private var protectConfidence: Bool?
    public var confidenceProtectionEnabled: Bool {
        get { protectConfidence ?? false }
        set { protectConfidence = newValue ? true : nil }
    }
    private var lcrEnabled: Bool?
    private var lcrAmount: Double?
    public var independentCenter: Bool {
        get { lcrEnabled ?? false }
        set { lcrEnabled = newValue ? true : nil }
    }
    public var centerAllocation: Double {
        get { guard let a = lcrAmount, a.isFinite else { return 0.35 }; return min(1, max(0, a)) }
        set { lcrAmount = newValue.isFinite ? min(1, max(0, newValue)) : nil }
    }
    private var noTail: Bool?
    public var lateEnabled: Bool {
        get { noTail != true }
        set { noTail = newValue ? nil : true }
    }
    private var spreadAmount: Double?
    public var diffusionAmount: Double {
        get {
            guard let v = spreadAmount, v.isFinite else { return 0.8 }
            return min(1, max(0, v))
        }
        set {
            let v = newValue.isFinite ? newValue : 0.8
            spreadAmount = min(1, max(0, v))
        }
    }
    mutating func restoreDiffusionAmount(from old: Self) { spreadAmount = old.spreadAmount }
    private var predictionLimit: Double?
    private var directionalTail: Bool?
    public var predictionMS: Double {
        get { guard let n = predictionLimit, n.isFinite else { return 0 }; return max(0, min(45, n)) }
        set { predictionLimit = newValue.isFinite && newValue > 0 ? min(45, newValue) : nil }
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
    public var room: RoomEngine = .apple
    public var adaptiveRoom = false
    public var translation = false
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case backend, ambient, ambientAngle, midSend, sideSend
        case protectConfidence, lcrEnabled, lcrAmount
        case noTail
        case spreadAmount, predictionLimit, directionalTail
        case cameraYawOverride, motionYawOverride
        case room, adaptiveRoom, translation
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backend = (try? c.decodeIfPresent(SpatialBackend.self, forKey: .backend)) ?? backend
        ambient = (try? c.decodeIfPresent(AmbientRoute.self, forKey: .ambient)) ?? ambient
        ambientAngle = try c.decodeIfPresent(Double.self, forKey: .ambientAngle) ?? ambientAngle
        midSend = try c.decodeIfPresent(Double.self, forKey: .midSend) ?? midSend
        sideSend = try c.decodeIfPresent(Double.self, forKey: .sideSend) ?? sideSend
        protectConfidence = try c.decodeIfPresent(Bool.self, forKey: .protectConfidence)
        lcrEnabled = try c.decodeIfPresent(Bool.self, forKey: .lcrEnabled)
        lcrAmount = try c.decodeIfPresent(Double.self, forKey: .lcrAmount)
        noTail = try c.decodeIfPresent(Bool.self, forKey: .noTail)
        spreadAmount = try c.decodeIfPresent(Double.self, forKey: .spreadAmount)
        predictionLimit = try c.decodeIfPresent(Double.self, forKey: .predictionLimit)
        directionalTail = try c.decodeIfPresent(Bool.self, forKey: .directionalTail)
        cameraYawOverride = try c.decodeIfPresent(Double.self, forKey: .cameraYawOverride)
        motionYawOverride = try c.decodeIfPresent(Double.self, forKey: .motionYawOverride)
        room = (try? c.decodeIfPresent(RoomEngine.self, forKey: .room)) ?? room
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
        try c.encodeIfPresent(protectConfidence, forKey: .protectConfidence)
        try c.encodeIfPresent(lcrEnabled, forKey: .lcrEnabled)
        try c.encodeIfPresent(lcrAmount, forKey: .lcrAmount)
        try c.encodeIfPresent(noTail, forKey: .noTail)
        try c.encodeIfPresent(spreadAmount, forKey: .spreadAmount)
        try c.encodeIfPresent(predictionLimit, forKey: .predictionLimit)
        try c.encodeIfPresent(directionalTail, forKey: .directionalTail)
        try c.encodeIfPresent(cameraYawOverride, forKey: .cameraYawOverride)
        try c.encodeIfPresent(motionYawOverride, forKey: .motionYawOverride)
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
    var usesIndependentCenter: Bool {
        enabled && layout == .adaptive && adaptiveAmbientBlend > 0 && primaryAmbientAlgorithm == .covarianceModel &&
        next.independentCenter && next.centerAllocation > 0
    }
    var canUsePhase: Bool { layout == .directStereo || layout == .adaptive }
    var effectiveBackend: SpatialBackend { canUsePhase ? next.backend : .hrtfHQ }
    var usesPhase: Bool { effectiveBackend == .phase }
    var effectiveRoomEngine: RoomEngine {
        next.room == .calibrated && layout != .directStereo && layout != .adaptive ? .apple : next.room
    }
    var usesCalibratedRoom: Bool { effectiveRoomEngine == .calibrated && effectiveRoomEnabled && !usesPhase }
    var effectiveAmbient: AmbientRoute { next.ambient }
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
        s.next.backend = .hrtfHQ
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
