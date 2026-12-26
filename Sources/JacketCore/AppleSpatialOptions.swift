import AVFoundation
import Security

public enum SpatialBackend: String, CaseIterable, Codable, Sendable {
    case hrtfHQ = "HRTF HQ", automatic = "Apple Auto", phase = "PHASE"
}

public enum AmbientRoute: String, CaseIterable, Codable, Sendable {
    case bed = "双声道环境床", points = "独立侧后方声源", quad = "四声道环境床", diffuse = "四向扩散"
}

public enum RoomEngine: String, CaseIterable, Codable, Sendable {
    case jacket = "Jacket", apple = "Apple Reverb", rays = "镜像反射 + Apple Reverb"
}

public struct AppleSpatialOptions: Codable, Equatable, Sendable {
    public var backend: SpatialBackend = .hrtfHQ
    public var ambient: AmbientRoute = .bed
    public var ambientAngle = 110.0
    public var midSend = 1.0
    public var sideSend = 1.0
    public var refine = false
    public var understand = false
    /// Read only for migrating 0.10.0 preferences to dsp.srcMode.
    public var mastering = false
    public var room: RoomEngine = .jacket
    public var adaptiveRoom = false
    public var translation = false
    public init() {}
}

public extension SpatialSettings {
    var canUsePhase: Bool { layout == .directStereo || layout == .adaptive }
    var usesPhase: Bool { canUsePhase && next.backend == .phase }
    var usesRays: Bool { canUsePhase && !usesPhase && next.room == .rays && effectiveRoomEnabled }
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
