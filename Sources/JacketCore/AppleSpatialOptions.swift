import AVFoundation
import Security

public enum SpatialBackend: String, CaseIterable, Codable, Sendable {
    case hrtfHQ = "HRTF HQ", automatic = "Apple Auto", phase = "PHASE"
}

public enum AmbientRoute: String, CaseIterable, Codable, Sendable {
    case bed = "双声道环境床", points = "独立侧后方声源", quad = "四声道环境床", diffuse = "四向扩散"
}

public enum RoomEngine: String, CaseIterable, Codable, Sendable {
    case calibrated = "分频镜像 + Jacket 晚混响"
    case jacket = "Jacket", apple = "Apple Reverb", rays = "镜像反射 + Apple Reverb"
}

/// NMF includes the spatial EM update. WPE is an independent prediction stage.
public enum RefinementMode: String, Codable, CaseIterable, Sendable {
    case off, nmf, wpe, combined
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
    private var protectSustains: Bool?
    public var sustainProtectionEnabled: Bool {
        get { protectSustains ?? false }
        set { protectSustains = newValue ? true : nil }
    }
    // Absent fields keep legacy presets bit-for-bit on the original LR path.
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
    public var understand = false
    /// Read only for migrating 0.10.0 preferences to dsp.srcMode.
    public var mastering = false
    public var room: RoomEngine = .jacket
    public var adaptiveRoom = false
    public var translation = false
    public init() {}
}

public extension SpatialSettings {
    var usesIndependentCenter: Bool {
        layout == .adaptive && adaptiveAmbientBlend > 0 && primaryAmbientAlgorithm == .covarianceModel &&
        next.nmfEnabled && next.independentCenter && next.centerAllocation > 0 && !usesPhase
    }
    var canUsePhase: Bool { layout == .directStereo || layout == .adaptive }
    var usesPhase: Bool { canUsePhase && next.backend == .phase }
    var usesCalibratedRoom: Bool { canUsePhase && !usesPhase && next.room == .calibrated && effectiveRoomEnabled }
    var usesRays: Bool { usesCalibratedRoom || (canUsePhase && !usesPhase && next.room == .rays && effectiveRoomEnabled) }
    var effectiveAmbient: AmbientRoute { usesPhase ? .points : next.ambient }
    var nativeTracking: Bool {
        enabled && layout.usesHeadTracking && trackingEnabled && !manualYawEnabled &&
            trackerSource == .system && AppleCapabilities.headTracking
    }
    /// Factory reset follows the selected mode, while retaining on/off and pose source.
    func restoringModeDefaults() -> SpatialSettings {
        var settings = layout == .adaptive ? Self.adaptiveReference : SpatialSettings()
        settings.enabled = enabled
        settings.layout = layout
        settings.trackingEnabled = trackingEnabled
        settings.manualYawEnabled = manualYawEnabled
        settings.trackerSource = trackerSource
        settings.normalize()
        return settings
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
    public static var music: Bool {
        #if canImport(MusicUnderstanding)
        if #available(macOS 27, *) { return true }
        #endif
        return false
    }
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
