import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

public struct OutputDeviceInfo: Sendable {
    public var deviceID: UInt32
    public var name: String
    public var sampleRate: Double
    public var physicalFormatName: String
    public var isFloat32: Bool
    public var supportsFloat32: Bool
    public var hogOwnerPID: Int32

    public init(
        deviceID: UInt32 = 0,
        name: String = "默认输出",
        sampleRate: Double = 0,
        physicalFormatName: String = "未知",
        isFloat32: Bool = false,
        supportsFloat32: Bool = false,
        hogOwnerPID: Int32 = -1
    ) {
        self.deviceID = deviceID
        self.name = name
        self.sampleRate = sampleRate
        self.physicalFormatName = physicalFormatName
        self.isFloat32 = isFloat32
        self.supportsFloat32 = supportsFloat32
        self.hogOwnerPID = hogOwnerPID
    }

    public var isHogOwnedByThisProcess: Bool {
        hogOwnerPID == getpid()
    }
}

/// Cancels a superseded track preparation. Rapidly clicking through tracks
/// used to leave every in-flight prepare holding its own whole-track Float32
/// buffer, so peak memory scaled with the number of clicks.
final class PrepareCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

@MainActor
public final class AudioPlayer: ObservableObject {
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var isPlaying = false {
        didSet {
            guard oldValue != isPlaying else { return }
            if isPlaying { beginListening() } else { flushListening(pausing: true) }
        }
    }
    public var onListeningSession: ((PlayEvent) -> Void)?
    private var listeningEvent: PlayEvent?
    private var listeningBegan: Double?
    private var lastListeningFlush: Double = 0

    private func beginListening() {
        guard let track = currentTrack else { return }
        if listeningEvent?.trackID != track.id || listeningEvent == nil {
            listeningEvent = PlayEvent(trackID: track.id)
            if let event = listeningEvent { onListeningSession?(event) }
        }
        listeningBegan = ProcessInfo.processInfo.systemUptime
        lastListeningFlush = listeningBegan ?? 0
    }

    private func flushListening(pausing: Bool) {
        guard var event = listeningEvent, let began = listeningBegan else { return }
        let now = ProcessInfo.processInfo.systemUptime
        event.seconds += max(0, now - began)
        listeningEvent = event
        listeningBegan = pausing ? nil : now
        lastListeningFlush = now
        onListeningSession?(event)
    }
    @Published public private(set) var isLoading = false
    @Published public private(set) var currentTime: Double = 0
    @Published public private(set) var duration: Double = 0
    @Published public private(set) var analysis: AudioAnalysis?
    @Published public private(set) var activeFilterInfo: FilterKernelInfo?
    @Published public private(set) var sourceSampleRate: Double = 0
    @Published public private(set) var playlist: [Track] = []
    @Published public private(set) var playlistIndex = 0
    @Published public private(set) var lastDSPStats: DSPProcessingStats?
    @Published public private(set) var cumulativeDSPMs: Double = 0
    @Published public private(set) var cumulativeDSPBlocks = 0
    /// Wall-clock time of the most recent "click play → decoded → FP64
    /// processed → Float32 output" preparation.
    @Published public private(set) var lastPreparationMs: Double?
    @Published public private(set) var firstReadyMs: Double?
    @Published public private(set) var preparationStage = ""
    @Published public private(set) var preparedFraction = 0.0
    @Published public private(set) var pipelineEvents: [PipelineEvent] = []
    private func recordPipeline(_ message: String) {
        guard pipelineEvents.last?.message != message else { return }
        // Keep the leading events and latest 64 transitions; do not log audio callbacks.
        if pipelineEvents.count >= 96 { pipelineEvents.remove(at: 32) }
        pipelineEvents.append(.init(elapsedMS:max(0,elapsedPreparation),message:message))
    }
    private var prepareStart = 0.0
    private var prefixEnd: Int?
    private var pendingPCM: BoundedPrefetchQueue<Int>?
    private var nextPreparation: PrepareCancellation?
    private var queuedDirect: (index:Int, id:UUID, audio:PreparedAudio)?
    private var attemptedNext: Int?
    private var rollingTransport = false
    private var waitFrame: Int?
    private var elapsedPreparation: Double { (ProcessInfo.processInfo.systemUptime-prepareStart)*1000 }
    @Published public private(set) var outputDevice = OutputDeviceInfo()
    @Published public private(set) var availableOutputDevices: [AudioOutputDevice] = []
    @Published public private(set) var selectedOutputDevice: AudioOutputDevice?
    @Published public private(set) var selectedOutputUID: String?
    @Published public private(set) var outputVerification: OutputVerificationReport?
    @Published public var outputConfigurationMessage: String?
    @Published public var errorMessage: String?

    /// 头追空间音频全部参数（JSON 持久化在 UserDefaults["spatial.settings.v1"]）。
    /// Kept separate from library playback and its device/Hog settings.
    public lazy var liveInput = LiveInputSession()

    @Published public var spatialSettings: SpatialSettings {
        didSet {
            guard spatialSettings != oldValue else { return }
            var normalized = spatialSettings
            normalized.normalize()
            if normalized != spatialSettings {
                spatialSettings = normalized
            }
            guard spatialSettings != oldValue else { return }
            if let data = try? JSONEncoder().encode(spatialSettings) {
                UserDefaults.standard.set(data, forKey: "spatial.settings.v1")
            }
            applySpatialSettingsChange(from: oldValue)
        }
    }
    /// Session-only component audition, no preference write or DSP reload.
    @Published public var primaryAmbientAudition: PrimaryAmbientAudition = .combined {
        didSet { spatialRenderer.setAdaptiveAudition(primaryAmbientAudition) }
    }
    /// 高级设置页显示的实时状态（摄像头/姿态/耳机运动）。
    @Published public private(set) var spatialStatusText: String = "空间音频未启用"
    /// 摄像头权限状态（尚未授权 / 已授权 / 权限被拒绝），供高级设置页显示。
    @Published public private(set) var spatialCameraAuthorizationText: String = FacePoseTracker.cameraAuthorizationText

    @Published public var hogModeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hogModeEnabled, forKey: "output.hogMode")
            if !hogModeEnabled { hogReleasedOnPause = false }
            configureOutputDevice(requestedSampleRate: playbackSampleRate)
        }
    }

    @Published public var hogPauseAutoReleaseEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hogPauseAutoReleaseEnabled, forKey: "output.hogPauseAutoRelease")
            if !hogPauseAutoReleaseEnabled {
                hogPausedSinceUptime = nil
                if hogReleasedOnPause, !isPlaying { configureOutputDevice(requestedSampleRate: playbackSampleRate, changeSampleRate: true) }
            }
        }
    }

    @Published public private(set) var hogReleasedOnPause: Bool = false
    private var hogPausedSinceUptime: Double?
    private var phaseBackendTransitionToken = 0
    /// Internal test hook only; nil in normal use.
    var hogPauseReleaseDelayOverride: Double? = nil

    /// PHASE renders through its own default-device output engine, so Hog on
    /// the selected endpoint must never be held (macOS moves system default
    /// away from a Hogged device). User's Hog preference stays stored.
    public var isHogBypassedForPhase: Bool {
        spatialSettings.enabled && !previewingExport && spatialSettings.usesPhase
    }

    public var hogStatusSummary: String {
        if isHogBypassedForPhase { return "PHASE 已自动旁路独占（偏好已保留）" }
        if hogReleasedOnPause { return "暂停已临时释放独占" }
        if hogModeEnabled && outputDevice.isHogOwnedByThisProcess { return "Hog 独占中（owner 为 Jacket）" }
        if hogModeEnabled { return "Hog 偏好开启（当前未持有独占）" }
        return "非独占（播放时自动同步设备采样率）"
    }

    @Published private var fixed96ByDevice = UserDefaults.standard.dictionary(forKey: "dsp.fixed96ByDevice") as? [String: Bool] ?? [:]

    public var prefersFixed96: Bool {
        get { selectedOutputDevice.map { fixed96ByDevice[$0.uid] == true } ?? false }
        set {
            guard let uid = selectedOutputDevice?.uid, !uid.isEmpty else { return }
            fixed96ByDevice[uid] = newValue
            UserDefaults.standard.set(fixed96ByDevice, forKey: "dsp.fixed96ByDevice")
        }
    }

    public var fixed96Available: Bool {
        guard let device = selectedOutputDevice else { return false }
        return OutputDeviceManager.supports(nominalSampleRate: 96_000, deviceID: device.id)
    }

    public var fixed96Active: Bool { upsamplingEnabled && prefersFixed96 && fixed96Available }

    public static var defaultFamilyFilterSpec44: FilterDesignSpec {
        FilterDesignSpec(passbandEdgeHz: 19_000, stopbandAttenuationDb: 120, passbandRippleDb: 0.01,
                         designMethod: .halfband, phaseResponse: .linear)
    }
    public static var defaultFamilyFilterSpec48: FilterDesignSpec {
        FilterDesignSpec(passbandEdgeHz: 19_000, stopbandAttenuationDb: 140, passbandRippleDb: 0.01,
                         designMethod: .halfband, phaseResponse: .linear)
    }

    private static func loadPersistedFilterSpec(key: String, fallback: FilterDesignSpec) -> FilterDesignSpec {
        guard let data = UserDefaults.standard.data(forKey: key),
              let spec = try? JSONDecoder().decode(FilterDesignSpec.self, from: data) else { return fallback }
        return spec.normalized()
    }

    @Published public var perFamilyFilterEnabled: Bool = UserDefaults.standard.object(forKey: "dsp.perFamilyFilter") as? Bool ?? true {
        didSet { UserDefaults.standard.set(perFamilyFilterEnabled, forKey: "dsp.perFamilyFilter") }
    }

    @Published public var deviceMaxRateMemoryGuardEnabled: Bool = UserDefaults.standard.object(forKey: "dsp.deviceMaxRateMemGuard") as? Bool ?? true {
        didSet { UserDefaults.standard.set(deviceMaxRateMemoryGuardEnabled, forKey: "dsp.deviceMaxRateMemGuard") }
    }

    @Published public var designSpec44: FilterDesignSpec = AudioPlayer.loadPersistedFilterSpec(key: "dsp.designSpec44.v1", fallback: AudioPlayer.defaultFamilyFilterSpec44) {
        didSet {
            if let data = try? JSONEncoder().encode(designSpec44) {
                UserDefaults.standard.set(data, forKey: "dsp.designSpec44.v1")
            }
        }
    }

    @Published public var designSpec48: FilterDesignSpec = AudioPlayer.loadPersistedFilterSpec(key: "dsp.designSpec48.v1", fallback: AudioPlayer.defaultFamilyFilterSpec48) {
        didSet {
            if let data = try? JSONEncoder().encode(designSpec48) {
                UserDefaults.standard.set(data, forKey: "dsp.designSpec48.v1")
            }
        }
    }

    @Published private var upsamplingRateModeByDevice: [String: String] =
        UserDefaults.standard.dictionary(forKey: "dsp.upsamplingRateModeByDevice") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(upsamplingRateModeByDevice, forKey: "dsp.upsamplingRateModeByDevice") }
    }

    public var upsamplingRateMode: UpsamplingDevicePolicy.RateMode {
        get {
            if let raw = selectedOutputDevice.flatMap({ upsamplingRateModeByDevice[$0.uid] }),
               let mode = UpsamplingDevicePolicy.RateMode(rawValue: raw) {
                return mode
            }
            return outputIsBuiltInLike ? .familyFactor : .deviceMaxRate
        }
        set {
            guard let uid = selectedOutputDevice?.uid else { return }
            upsamplingRateModeByDevice[uid] = newValue.rawValue
        }
    }

    public var maxDeviceSupportedRateEstimate: Double {
        guard let deviceID = selectedOutputDevice?.id, deviceID != 0 else {
            return outputDevice.sampleRate > 0 ? outputDevice.sampleRate : 96_000
        }
        return UpsamplingDevicePolicy.maxSupportedNominalRate(deviceID: AudioDeviceID(deviceID))
    }

    public var outputIsBuiltInLike: Bool {
        guard let device = selectedOutputDevice else { return true }
        return device.isBuiltInEndpoint || UpsamplingDevicePolicy.isBuiltInLikeDevice(name: device.name, uid: device.uid)
    }

    public var spatialRateCapAppliesToDevice: Bool {
        spatialSettings.enabled && !outputIsBuiltInLike
    }

    public func filterSpecForEditing(sourceRate: Double) -> FilterDesignSpec {
        familyBaseSpec(forSourceRate: sourceRate)
    }

    public func updateFilterSpec(sourceRate: Double, _ mutate: (inout FilterDesignSpec) -> Void) {
        switch perFamilyFilterEnabled ? SampleRateFamilyPolicy.family(of: sourceRate) : .other {
        case .family44:
            var spec = designSpec44
            mutate(&spec)
            designSpec44 = spec.normalized()
        case .family48:
            var spec = designSpec48
            mutate(&spec)
            designSpec48 = spec.normalized()
        case .other:
            updateDesignSpec(mutate)
        }
    }

    public func resetFamilyFilterDefaults() {
        designSpec44 = Self.defaultFamilyFilterSpec44
        designSpec48 = Self.defaultFamilyFilterSpec48
    }

    private func familyBaseSpec(forSourceRate sourceRate: Double) -> FilterDesignSpec {
        guard perFamilyFilterEnabled else { return designSpec }
        switch SampleRateFamilyPolicy.family(of: sourceRate) {
        case .family44: return designSpec44
        case .family48: return designSpec48
        case .other: return designSpec
        }
    }

    public func jacketFilterSpec(forSourceRate sourceRate: Double, targetRate: Double) -> FilterDesignSpec {
        UpsamplingDevicePolicy.jacketKernelSpec(
            base: familyBaseSpec(forSourceRate: sourceRate),
            sourceRate: sourceRate,
            targetRate: targetRate
        )
    }

    @Published public var upsamplingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(upsamplingEnabled, forKey: "dsp.upsampling")
        }
    }

    @Published public var srcMode: SRCMode {
        didSet { UserDefaults.standard.set(srcMode.rawValue, forKey: "dsp.srcMode") }
    }

    /// Integer upsampling multiplier: 2× or 4× of the source clock family.
    /// Non-integer conversions are never generated.
    @Published public var upsamplingFactor: Int {
        didSet {
            UserDefaults.standard.set(upsamplingFactor, forKey: "dsp.upsamplingFactor")
        }
    }

    /// Loudness normalisation (ITU-R BS.1770-4 integrated LUFS). The gain is
    /// computed from the whole track in Float64 before the single Float32
    /// conversion, and is bounded by the output ceiling.
    @Published public var normalizationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(normalizationEnabled, forKey: "dsp.loudness.enabled")
        }
    }

    @Published public var normalizationTargetLufs: Double {
        didSet {
            UserDefaults.standard.set(normalizationTargetLufs, forKey: "dsp.loudness.target")
        }
    }

    /// The built-in jack exposes a Float32 endpoint; that does not guarantee
    /// that a later physical output stage can reproduce samples above full scale.
    public var usesNativeFloatOutput: Bool {
        guard let device = selectedOutputDevice else { return false }
        return device.isBuiltInEndpoint
    }

    public var canUsePeakHeadroom: Bool { true }

    /// True when the short Float32-only path can be used: built-in endpoint,
    /// no FIR, no analysis-dependent gain stage.

    public var usesDirectFloatPath: Bool {
        usesNativeFloatOutput && !upsamplingEnabled && !normalizationEnabled && !peakProtection && !spatialSettings.enabled
    }

    /// The kernel family is no longer a separate choice: it follows from the
    /// design method the user picked, so the two can never disagree.
    public var upsamplingFilter: UpsamplingFilter { designSpec.resolvedFilter }
    public var effectiveUpsamplingFactor: Int { srcMode != .jacket ? (upsamplingFactor == 4 ? 4 : 2) : familyBaseSpec(forSourceRate: currentTrack?.sampleRate ?? 48_000).effectiveUpsamplingFactor(upsamplingFactor) }

    @Published public var playbackMode: PlaybackMode {
        didSet {
            UserDefaults.standard.set(playbackMode.rawValue, forKey: "playback.mode")
            if oldValue != playbackMode { invalidateDirectQueue() }
        }
    }

    /// The endpoint's own volume scalar (0…1) — the same control Control
    /// Center, the keyboard keys and Audio MIDI Setup move. Jacket keeps one
    /// single gain stage: when the device exposes a volume control the player
    /// node runs at unity and the hardware attenuates; devices without one
    /// fall back to the node gain.
    @Published public var volume: Float {
        didSet {
            if !isPreviewingControlVolume {
                UserDefaults.standard.set(volume, forKey: "player.volume")
            }
            guard !isApplyingDeviceVolume else { return }
            applyVolumeToDevice()
        }
    }

    /// Live device state backing the dB readout next to the volume slider.
    @Published public private(set) var volumeState = HardwareVolumeState()

    /// Optional, off by default. Peak monitoring always runs; this only
    /// enables a static whole-track attenuation when headroom is exceeded.
    /// No limiter / dynamic processing is inserted into the playback chain.
    @Published public var peakProtection: Bool {
        didSet {
            UserDefaults.standard.set(peakProtection, forKey: "dsp.peakProtection")
        }
    }

    @Published public var ceilingDb: Double {
        didSet {
            UserDefaults.standard.set(ceilingDb, forKey: "dsp.ceilingDb")
        }
    }

    /// User parameters for the parametric Kaiser design (auto-solved β/taps).
    @Published public var designSpec: FilterDesignSpec {
        didSet {
            UserDefaults.standard.set(designSpec.passbandEdgeHz, forKey: "dsp.design.passbandEdge")
            UserDefaults.standard.set(designSpec.stopbandAttenuationDb, forKey: "dsp.design.stopbandAttenuation")
            UserDefaults.standard.set(designSpec.passbandRippleDb, forKey: "dsp.design.passbandRipple")
            UserDefaults.standard.set(designSpec.designMethod.rawValue, forKey: "dsp.design.method")
            UserDefaults.standard.set(designSpec.phaseResponse.rawValue, forKey: "dsp.design.phase")
            UserDefaults.standard.set(designSpec.interpolation.rawValue, forKey: "dsp.design.interpolation")
        }
    }

    /// Single entry point for UI edits. Re-applies the constraints the chosen
    /// method imposes (halfband is linear-phase only) so the stored spec can
    /// never describe a filter the design cannot build.
    public func updateDesignSpec(_ mutate: (inout FilterDesignSpec) -> Void) {
        var spec = designSpec
        mutate(&spec)
        spec.normalize()
        guard spec != designSpec else { return }
        designSpec = spec
    }

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let spatialRenderer: SpatialRenderer
    private let faceTracker = FacePoseTracker()
    private let headphoneTracker = HeadphoneMotionTracker()
    private var connectedSpatial = false
    private var pendingStartOffset: Double = 0
    @Published public private(set) var pendingAutoplay = false
    private var lastPoseYaw: Double = 0
    private var lastTrackedPoseTime: Double?
    private var lastTrackedPosition = SIMD3<Float>.zero
    private var lastPosePitch: Double = 0
    private var lastPoseRoll: Double = 0
    private var trackerRequestToken = 0
    private struct TrackerRequest: Equatable {
        let configuration: HeadTrackingConfiguration
        let trackReady: Bool
        let cameraAuthorization: AVAuthorizationStatus?
    }
    private var lastTrackerRequest: TrackerRequest?
    private var cameraPermissionRequestInFlight = false
    private let volumeMonitor = HardwareVolumeMonitor()
    /// True while `volume` is being driven by the device itself (or by a
    /// restore), so writes are not echoed straight back to the hardware.
    private var isApplyingDeviceVolume = false
    private var isPreviewingControlVolume = false
    @Published public private(set) var referenceHRIRName: String?
    private var referenceHRIR: ReferenceBinauralDataset?
    /// Session HRIR rate for settings diagnostics; not persisted.
    public var referenceHRIRSampleRate: Double? { referenceHRIR?.sampleRate }
    /// Effective output rate custom HRIR would be convolved at for the current track.
    public var expectedCustomHRIROutputSampleRate: Double? {
        guard let currentTrack else { return nil }
        return targetOutputSampleRate(for: currentTrack)
    }
    @Published public private(set) var referenceHeadphoneName: String?
    private var referenceHeadphone: ReferenceBinauralDataset.HeadphoneProfile?
    private var referenceHeadphoneLoadID = UUID()
    private var referenceHRIRLoadID = UUID()

    /// Session-only opt-in; not serialized into presets or device preferences.
    public func loadReferenceHRIR(from url: URL) async throws {
        let request = UUID()
        referenceHRIRLoadID = request
        let data = try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try ReferenceBinauralDataset.read(Data(contentsOf: url, options: [.mappedIfSafe]))
        }.value
        guard request == referenceHRIRLoadID else { return }
        referenceHRIR = data
        referenceHRIRName = url.lastPathComponent
        if !liveInput.busy { reloadPreservingTransport() }
    }

    public func clearReferenceHRIR() {
        referenceHRIRLoadID = UUID()
        referenceHRIR = nil
        referenceHRIRName = nil
        if !liveInput.busy { reloadPreservingTransport() }
    }

    public func loadReferenceHeadphone(from url: URL) async throws {
        let request = UUID()
        referenceHeadphoneLoadID = request
        let profile = try await Task.detached(priority:.userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try ReferenceBinauralDataset.HeadphoneProfile.read(Data(contentsOf:url,options:[.mappedIfSafe]))
        }.value
        guard request == referenceHeadphoneLoadID else { return }
        referenceHeadphone = profile
        referenceHeadphoneName = url.lastPathComponent
        if referenceHRIR != nil && !liveInput.busy { reloadPreservingTransport() }
    }

    public func clearReferenceHeadphone() {
        referenceHeadphoneLoadID = UUID()
        referenceHeadphone = nil
        referenceHeadphoneName = nil
        if referenceHRIR != nil && !liveInput.busy { reloadPreservingTransport() }
    }

    private var prepared: PreparedAudio?
    private var shuffleHistory: [UUID] = []
    private var playbackOffset: Double = 0
    /// The rate the engine is actually rendering at right now (88.2k/96k
    /// after upsampling, or the native source rate when bypassed).
    @Published public private(set) var playbackSampleRate: Double = AudioPipeline.targetSampleRate
    private var loadToken = 0
    private var scheduleToken = 0
    /// The AVAudioEngine node graph is expensive to tear down and rebuild.
    /// Seeks and resumes that keep the same PCM format can reuse it.
    private var connectedFormat: AVAudioFormat?
    private var streamingGate: StreamingDecodeGate?
    private var activePrepare: PrepareCancellation?
    @Published public private(set) var guidanceStatus = ""
    @Published public private(set) var rendererNote = ""
    private var timer: DispatchSourceTimer?
    private var memoryTimer: DispatchSourceTimer?
    private var tickCount = 0

    public init() {
        let saved = UserDefaults.standard.data(forKey: "spatial.settings.v1")
            .flatMap { try? JSONDecoder().decode(SpatialSettings.self, from: $0) }
        let mode = SRCMode.restored(UserDefaults.standard.string(forKey: "dsp.srcMode"),
                                    legacyMastering: false)
        srcMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "dsp.srcMode")
        let storedVolume = UserDefaults.standard.object(forKey: "player.volume") as? Float
        volume = min(1, max(0, storedVolume ?? 0.6))
        if var savedSpatial = saved {
            savedSpatial.normalize()
            spatialSettings = savedSpatial
        } else {
            var initial = SpatialSettings.firstLaunchDefaults
            if JacketAppVariant.isNext { initial.activateObjectScene() }
            spatialSettings = initial
        }
        spatialRenderer = SpatialRenderer(engine: engine)
        if UserDefaults.standard.object(forKey: "dsp.peakProtection") == nil {
            peakProtection = true
        } else {
            peakProtection = UserDefaults.standard.bool(forKey: "dsp.peakProtection")
        }
        var initialSpec = FilterDesignSpec(
            passbandEdgeHz: UserDefaults.standard.object(forKey: "dsp.design.passbandEdge") as? Double
                ?? FilterDesignSpec.standard.passbandEdgeHz,
            stopbandAttenuationDb: UserDefaults.standard.object(forKey: "dsp.design.stopbandAttenuation") as? Double
                ?? FilterDesignSpec.standard.stopbandAttenuationDb,
            passbandRippleDb: UserDefaults.standard.object(forKey: "dsp.design.passbandRipple") as? Double
                ?? FilterDesignSpec.standard.passbandRippleDb,
            designMethod: UserDefaults.standard.string(forKey: "dsp.design.method")
                .flatMap(DesignMethod.init(rawValue:)) ?? .kaiser,
            phaseResponse: UserDefaults.standard.string(forKey: "dsp.design.phase")
                .flatMap(PhaseResponse.init(rawValue:)) ?? .linear,
            interpolation: UserDefaults.standard.string(forKey: "dsp.design.interpolation")
                .flatMap(InterpolationAlgorithm.init(rawValue:)) ?? .polyphaseSinc
        )
        let savedCeiling = UserDefaults.standard.object(forKey: "dsp.ceilingDb") as? Double ?? -1.0
        ceilingDb = min(-0.1, max(-6, savedCeiling))
        upsamplingFactor = {
            let raw = UserDefaults.standard.integer(forKey: "dsp.upsamplingFactor")
            return raw == 4 ? 4 : 2
        }()
        normalizationEnabled = UserDefaults.standard.bool(forKey: "dsp.loudness.enabled")
        normalizationTargetLufs = {
            let raw = UserDefaults.standard.object(forKey: "dsp.loudness.target") as? Double ?? -14
            return min(-6, max(-30, raw))
        }()
        hogModeEnabled = UserDefaults.standard.object(forKey: "output.hogMode") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "output.hogMode")
        hogPauseAutoReleaseEnabled = UserDefaults.standard.object(forKey: "output.hogPauseAutoRelease") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "output.hogPauseAutoRelease")
        upsamplingEnabled = {
            if let saved = UserDefaults.standard.object(forKey: "dsp.upsampling") as? Bool {
                return saved
            }
            // Migrate from the pre-2x key.
            if UserDefaults.standard.object(forKey: "dsp.resampleTo96k") != nil {
                return UserDefaults.standard.bool(forKey: "dsp.resampleTo96k")
            }
            return true
        }()
        // The preset list was folded into the design method. Map a stored
        // preset onto the equivalent parameter set exactly once, so the UI
        // never shows a filter name that no longer exists.
        if !UserDefaults.standard.bool(forKey: "dsp.design.unified") {
            if let raw = UserDefaults.standard.string(forKey: "dsp.upsamplingFilter"),
               let preset = UpsamplingFilter(storedRawValue: raw) {
                var migrated = initialSpec
                switch preset {
                case .polySincGauss, .polySincGaussApod:
                    migrated.designMethod = .gaussian
                    migrated.stopbandAttenuationDb = 160
                case .polySincExt2, .polySincExt2Apod:
                    migrated.designMethod = .kaiser
                    migrated.stopbandAttenuationDb = 160
                case .closedForm, .closedFormFast:
                    migrated.designMethod = .kaiser
                    migrated.stopbandAttenuationDb = preset.attenuationDb
                case .halfband:
                    migrated.designMethod = .halfband
                case .parametricKaiser:
                    break
                }
                migrated.normalize()
                initialSpec = migrated
            }
            UserDefaults.standard.set(true, forKey: "dsp.design.unified")
        }
        designSpec = initialSpec.normalized()
        playbackMode = UserDefaults.standard.string(forKey: "playback.mode")
            .flatMap(PlaybackMode.init(rawValue:)) ?? .sequential

        availableOutputDevices = OutputDeviceManager.availableOutputDevices()
        configureInitialOutputSelection()
        engine.attach(playerNode)
        engine.connect(
            playerNode,
            to: engine.mainMixerNode,
            format: AudioPipeline.makeOutputFormat(targetSampleRate: targetOutputSampleRate(for: nil))
        )
        engine.mainMixerNode.volume = 1
        playerNode.volume = volume
        spatialRenderer.apply(spatialSettings)
        spatialRenderer.setVolume(volume)
        spatialRenderer.onNote = { [weak self] in self?.rendererNote = $0 }
        faceTracker.onFrame = { [weak self] yaw, pitch, roll, position, timing in
            guard let self, self.spatialSettings.trackerSource == .visionCamera else { return }
            self.handleTrackedPose(yaw: yaw, pitch: pitch, roll: roll,
                                   position: self.spatialSettings.next.translation ? position : .zero,timing:timing)
        }
        headphoneTracker.onPose = { [weak self] yaw, pitch, roll, timing in
            Task { @MainActor [weak self] in
                guard self?.spatialSettings.trackerSource == .airPodsMotion else { return }
                self?.handleTrackedPose(yaw: yaw, pitch: pitch, roll: roll,timing:timing)
            }
        }
        // Enumerating the library must not switch the system output. Bind
        // AUHAL when the user starts playback or selects an endpoint.
        outputDevice = selectedDeviceInfo()
        attachVolumeMonitor()
        adoptDeviceVolume()
        startTimer()
        if MemoryDiagnostics.isEnabled {
            startMemoryLogTimer()
        }
    }

    private var previewID: UUID?
    public var previewingExport: Bool { previewID != nil && currentTrack?.id == previewID }

    /// Use the same hardware volume and device as normal playback. A transient
    /// row owns the bypass, never a filename heuristic or a saved preference.
    public func auditionExport(_ url: URL) {
        do {
            let file = try AVAudioFile(forReading:url)
            let rate = file.processingFormat.sampleRate
            guard file.processingFormat.channelCount == 2, file.length > 0, rate > 0 else {
                throw AudioPipelineError.invalidSource
            }
            let track = Track(path:url.path,title:url.deletingPathExtension().lastPathComponent,
                artist:"双耳 WAV · 直通试听",format:"WAV",duration:Double(file.length)/rate,sampleRate:rate,bitDepth:32)
            previewID = track.id
            play(track,queue:[track])
        } catch { errorMessage = error.localizedDescription }
    }

    public func play(_ track: Track, queue newQueue: [Track]) {
        if liveInput.busy { liveInput.stop() }
        let resolvedQueue = newQueue.isEmpty ? [track] : newQueue
        let resolvedIndex = resolvedQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        if currentTrack?.id == track.id, prepared != nil || isLoading {
            playlist = resolvedQueue
            playlistIndex = resolvedIndex
            invalidateDirectQueue()
            togglePlay()
            return
        }
        playlist = resolvedQueue
        playlistIndex = resolvedIndex
        shuffleHistory.removeAll()
        loadCurrent(autoplay: true)
    }

    public func togglePlay() {
        if liveInput.busy { liveInput.stop(); return }
        if isLoading { pendingAutoplay.toggle(); return }
        guard currentTrack != nil, prepared != nil else { return }
        if isPlaying {
            updateTime()
            pauseTransport()
            isPlaying = false
        } else {
            resetPausedEngineForHogReacquireIfNeeded()
            guard prepareOutputForPlayback(requestedSampleRate: playbackSampleRate) else { return }
            do {
                if let audio = prepared, !engine.isRunning || currentTime >= duration - 0.05 {
                    let offset = currentTime >= duration - 0.05 ? 0 : currentTime
                    if offset == 0 && currentTime >= duration - 0.05 { listeningEvent = nil }
                    try schedule(audio, offset: offset, autoplay: true)
                } else {
                    if !engine.isRunning {
                        try engine.start()
                    }
                    resumeTransport()
                    isPlaying = true
                }
            } catch {
                errorMessage = "无法启动音频设备：\(error.localizedDescription)"
            }
        }
    }

    public func next() {
        if liveInput.busy { liveInput.stop() }
        advanceTrack(direction: 1, automatic: false)
    }

    public func previous() {
        if liveInput.busy { liveInput.stop() }
        guard !playlist.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        advanceTrack(direction: -1, automatic: false)
    }

    private func advanceTrack(direction: Int, automatic: Bool) {
        guard !playlist.isEmpty, playlist.indices.contains(playlistIndex) else { return }

        if automatic && previewingExport { stop(); return }
        if automatic && playbackMode == .repeatOne {
            loadCurrent(autoplay: true)
            return
        }

        if direction > 0 {
            if playbackMode == .shuffle {
                shuffleHistory.append(playlist[playlistIndex].id)
                playlistIndex = shuffledNextIndex()
            } else {
                let nextIndex = playlistIndex + 1
                if nextIndex < playlist.count {
                    playlistIndex = nextIndex
                } else if automatic && playbackMode == .sequential {
                    stop()
                    return
                } else {
                    playlistIndex = 0
                }
            }
        } else if playbackMode == .shuffle {
            if let lastID = shuffleHistory.popLast(),
               let lastIndex = playlist.firstIndex(where: { $0.id == lastID }) {
                playlistIndex = lastIndex
            } else {
                playlistIndex = shuffledPreviousIndex()
            }
        } else {
            playlistIndex = (playlistIndex - 1 + playlist.count) % playlist.count
        }

        loadCurrent(autoplay: true)
    }

    private func shuffledNextIndex() -> Int {
        guard playlist.count > 1 else { return playlistIndex }
        let candidates = playlist.indices.filter { $0 != playlistIndex }
        guard let candidate = candidates.randomElement() else { return playlistIndex }
        return candidate
    }

    private func shuffledPreviousIndex() -> Int {
        guard playlist.count > 1 else { return playlistIndex }
        let candidates = playlist.indices.filter { $0 != playlistIndex }
        guard let candidate = candidates.randomElement() else { return playlistIndex }
        return candidate
    }

    public func seek(to requestedTime: Double) {
        guard !liveInput.busy else { return }
        guard requestedTime.isFinite, duration > 0 else { return }
        streamingGate?.orient(to:min(duration,max(0,requestedTime)))
        guard let prepared else {
            if isLoading {
                pendingStartOffset = min(duration,max(0,requestedTime))
                currentTime = pendingStartOffset
            }
            return
        }
        let target = min(duration, max(0, requestedTime))
        let shouldPlay = isLoading ? pendingAutoplay : isPlaying
        stopTransport()
        isPlaying = false
        do {
            try schedule(prepared, offset: target, autoplay: shouldPlay)
        } catch {
            errorMessage = "跳转播放失败：\(error.localizedDescription)"
        }
    }

    public func stop() {
        phaseBackendTransitionToken += 1
        if liveInput.busy { liveInput.stop() }
        hogPausedSinceUptime = nil
        hogReleasedOnPause = false
        activePrepare?.cancel()
        activePrepare = nil
        streamingGate = nil
        if prefixEnd != nil { prepared = nil }
        prefixEnd = nil
        waitFrame = nil
        preparedFraction = 0
        preparationStage = ""
        isLoading = false
        guidanceStatus = ""
        rendererNote = ""
        loadToken += 1
        scheduleToken += 1
        connectedFormat = nil
        connectedSpatial = false
        stopTransport()
        stopTrackers()
        spatialRenderer.resetListener()
        lastTrackedPoseTime=nil
        lastPoseYaw=0; lastPosePitch=0; lastPoseRoll=0; lastTrackedPosition = .zero
        updateSpatialStatusText()
        isPlaying = false
        listeningEvent = nil; listeningBegan = nil
        if engine.isRunning {
            engine.stop()
        }
        if let error = OutputDeviceManager.releaseIfOwned(deviceID: selectedOutputDevice?.id) {
            errorMessage = error
        }
    }

    /// Checks the live output chain without moving the device clock or
    /// starting transport. Starting the engine after a plain pause used to
    /// resume the scheduled node, which made Verify appear to auto-play.
    public func verifyOutputPath() {
        guard let device = selectedOutputDevice else {
            errorMessage = "请先选择一个输出设备。"
            return
        }
        if isPlaying { updateTime() }
        let wasPlaying = isPlaying
        // A progressive seek can be waiting with transport stopped but autoplay armed.
        let resumeAutoplay = isLoading && waitFrame != nil ? pendingAutoplay : wasPlaying
        let resumeTime = currentTime
        let resumeAudio = prepared
        // Stop the node before touching the engine so no pending buffer can
        // resume as a side effect of restarting AUHAL.
        playerNode.stop()
        spatialRenderer.stop()
        isPlaying = false

        // Refresh Hog / physical format only. `changeSampleRate: false` is
        // important: idle verification must leave the endpoint's clock where
        // it is instead of parking it at the idle 96 kHz default.
        _ = lockEngineToSelectedDevice(reportError: true)
        configureOutputDevice(requestedSampleRate: device.sampleRate, changeSampleRate: false)
        // Built-in headphone/speaker share one hardware device: point the
        // system default at the chosen endpoint *before* AUHAL starts, then
        // re-assert the binding afterwards just like the playback path does.
        OutputDeviceManager.setDefaultOutputDeviceIfNeeded(device.id)
        guard lockEngineToSelectedDevice(reportError:true) else { return }

        // Verify at the rate that is actually in use: with a loaded track
        // that is the prepared buffer rate; idle it is the device's current
        // clock, never a hard-coded 96 kHz.
        let currentDeviceRate = OutputDeviceManager.deviceInfo(device.id).sampleRate
        let verifyRate: Double = {
            if currentTrack != nil, playbackSampleRate > 0 { return playbackSampleRate }
            return currentDeviceRate > 1_000 ? currentDeviceRate : 44_100
        }()

        var items: [OutputVerificationItem] = []
        do {
            if engine.isRunning {
                engine.stop()
            }
            // Rebuild the graph exactly like the playback path does. An AUHAL
            // whose device/rate changed while a node connection was alive can
            // refuse to start even though no error is reported.
            spatialRenderer.disconnect()
            engine.disconnectNodeOutput(playerNode)
            engine.connect(
                playerNode,
                to: engine.mainMixerNode,
                format: AudioPipeline.makeOutputFormat(targetSampleRate: verifyRate)
            )
            connectedFormat = nil
            connectedSpatial = false
            engine.prepare()
            try engine.start()
            // AUHAL can report "not running" for a few milliseconds while the
            // device route settles; the playback path starts the same engine
            // successfully, so give it a short, bounded confirmation window
            // and one clean retry before reporting a failure.
            var waited = 0
            while !engine.isRunning && waited < 20 {
                Thread.sleep(forTimeInterval: 0.025)
                waited += 1
            }
            if !engine.isRunning {
                engine.stop()
                Thread.sleep(forTimeInterval: 0.15)
                guard lockEngineToSelectedDevice(reportError:true) else {
                    throw AudioPipelineError.conversionFailed("输出设备绑定失败，已停止播放。")
                }
                try engine.start()
                waited = 0
                while !engine.isRunning && waited < 20 {
                    Thread.sleep(forTimeInterval: 0.025)
                    waited += 1
                }
            }
            guard lockEngineToSelectedDevice(reportError:true) else {
                throw AudioPipelineError.conversionFailed("输出设备绑定失败，已停止播放。")
            }
            items.append(OutputVerificationItem(
                id: "engine",
                label: "音频引擎",
                detail: "AUHAL 已启动",
                passed: engine.isRunning
            ))
        } catch {
            items.append(OutputVerificationItem(
                id: "engine",
                label: "音频引擎",
                detail: error.localizedDescription,
                passed: false
            ))
        }

        var routedDeviceID = AudioDeviceID(0)
        if let audioUnit = engine.outputNode.audioUnit {
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            let status = AudioUnitGetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &routedDeviceID,
                &size
            )
            items.append(OutputVerificationItem(
                id: "routing",
                label: "设备锁定",
                detail: status == noErr
                    ? "AUHAL \(routedDeviceID) = \(device.name) (\(device.id))"
                    : "无法读取 AUHAL 当前设备，OSStatus \(status)",
                passed: status == noErr && routedDeviceID == device.id
            ))
        } else {
            items.append(OutputVerificationItem(
                id: "routing",
                label: "设备锁定",
                detail: "AUHAL 输出单元不可用",
                passed: false
            ))
        }

        let inputFormat = engine.outputNode.inputFormat(forBus: 0)
        let hardwareFormat = engine.outputNode.outputFormat(forBus: 0)
        let engineIsFloat32 = hardwareFormat.commonFormat == .pcmFormatFloat32
        let expectedRates = [verifyRate]
        let expectedLabel = String(format: "%.1f", verifyRate / 1000)
        let rateMatches = abs(hardwareFormat.sampleRate - verifyRate) < 1
        items.append(OutputVerificationItem(
            id: "engine-format",
            label: "引擎输出流",
            detail: "\(Int(hardwareFormat.sampleRate.rounded())) Hz · \(hardwareFormat.channelCount) ch · \(engineFormatName(hardwareFormat))（输入 \(engineFormatName(inputFormat))，期望 \(expectedLabel) kHz）",
            passed: engineIsFloat32 && rateMatches && hardwareFormat.channelCount == 2
        ))

        let info = OutputDeviceManager.deviceInfo(device.id)
        let audit = OutputDeviceManager.clockAudit(device.id, expected: verifyRate)
        items.append(OutputVerificationItem(id: "stream-rates", label: "HAL 采样率核对",
            detail: audit.detail, passed: audit.matches))
        items.append(OutputVerificationItem(
            id: "physical-format",
            label: "设备物理流",
            detail: "\(info.physicalFormatName) · \(Int(info.sampleRate.rounded())) Hz（期望 \(expectedLabel) kHz）",
            passed: info.isFloat32 && expectedRates.contains { abs(info.sampleRate - $0) < 1 }
        ))

        items.append(OutputVerificationItem(
            id: "float32-capability",
            label: "32-bit Float 能力",
            detail: info.supportsFloat32 ? "设备报告支持 32-bit Float" : "设备未报告 32-bit Float",
            passed: info.isFloat32 && info.supportsFloat32
        ))

        items.append(OutputVerificationItem(
            id: "hog",
            label: "Hog Mode 独占",
            detail: isHogBypassedForPhase
                ? "PHASE 后端自动旁路独占（输出至系统默认设备）"
                : (info.isHogOwnedByThisProcess
                    ? "Jacket 持有设备独占 owner=\(info.hogOwnerPID)"
                    : (hogReleasedOnPause ? "暂停已临时释放独占" : "未取得独占 owner=\(info.hogOwnerPID)")),
            passed: isHogBypassedForPhase || hogReleasedOnPause ? true : (hogModeEnabled && info.isHogOwnedByThisProcess)
        ))

        let deviceVolume = HardwareVolume.state(deviceID: device.id)
        items.append(OutputVerificationItem(
            id: "volume",
            label: "输出音量",
            detail: deviceVolume.hasVolumeControl
                ? String(
                    format: "%.1f dB · 标量 %.3f · 设备音量控制（与音频 MIDI 设置一致）",
                    deviceVolume.decibels ?? 0,
                    deviceVolume.scalar ?? 0
                )
                : "设备无软件音量控制 · 使用数字音量 \(volumeReadout)",
            passed: true
        ))

        if let filterInfo = activeFilterInfo {
            items.append(OutputVerificationItem(
                id: "filter",
                label: "升频滤波",
                detail: filterInfo.summary,
                passed: abs(Double(filterInfo.outputRate) - playbackSampleRate) < 1
            ))
        } else if sourceSampleRate > 0, abs(sourceSampleRate - playbackSampleRate) > 0.5 {
            items.append(OutputVerificationItem(id: "filter", label: "采样率转换",
                detail: srcMode.title + " · " + String(format: "%.1f → %.1f kHz", sourceSampleRate/1000, playbackSampleRate/1000),
                passed: !isLoading))
        } else if upsamplingEnabled {
            items.append(OutputVerificationItem(
                id: "filter",
                label: "升频滤波",
                detail: "源采样率直通（源已在目标速率或更高）",
                passed: true
            ))
        } else {
            items.append(OutputVerificationItem(
                id: "filter",
                label: "升频滤波",
                detail: "已关闭，按源采样率旁路",
                passed: true
            ))
        }

        if let prepared {
            let clean = (previewingExport || !spatialSettings.enabled && !peakProtection && !normalizationEnabled)
                && prepared.truncatedFrames == 0 && abs(prepared.sourceSampleRate - prepared.buffer.format.sampleRate) < 0.5
                && currentNodeGain == 1 && currentTrack?.channels == 2
            items.append(OutputVerificationItem(id:"pcm",label:"应用内 PCM",
                detail:(clean ? "同率、无增益或空间处理" : "存在处理、增益或截断") + " · 未验证 DAC 逐位输出",
                passed:true))
        }
        outputVerification = OutputVerificationReport(
            deviceName: device.name,
            items: items
        )

        // Put the transport back where it was. A paused/idle player is
        // rescheduled with autoplay off, so verification never makes sound.
        if let resumeAudio {
            do {
                try schedule(resumeAudio, offset: resumeTime, autoplay: resumeAutoplay)
                if !resumeAutoplay { isPlaying = false }
            } catch {
                isPlaying = false
                errorMessage = "验证后无法恢复播放状态：\(error.localizedDescription)"
            }
        } else if !wasPlaying, engine.isRunning {
            engine.stop()
        }
    }

    private func engineFormatName(_ format: AVAudioFormat) -> String {
        let common: String
        switch format.commonFormat {
        case .pcmFormatFloat32: common = "Float32"
        case .pcmFormatFloat64: common = "Float64"
        case .pcmFormatInt16: common = "Int16"
        case .pcmFormatInt32: common = "Int32"
        default: common = "PCM"
        }
        return common
    }

    public func refreshAvailableOutputDevices() {
        availableOutputDevices = OutputDeviceManager.availableOutputDevices()
        if let uid = selectedOutputUID,
           let current = availableOutputDevices.first(where: { $0.uid == uid }) {
            selectedOutputDevice = current
            outputDevice = selectedDeviceInfo()
        }
    }

    public func selectOutputDevice(uid: String) {
        guard let device = availableOutputDevices.first(where: { $0.uid == uid }) else { return }
        guard selectedOutputUID != uid || selectedOutputDevice?.id != device.id else { return }
        if liveInput.busy { liveInput.stop() }
        if isPlaying { updateTime() }
        let wasLoading = isLoading
        let resumeTime = wasLoading ? pendingStartOffset : currentTime
        // Keep existing behavior for a settled track: changing devices pauses
        // it. For an outstanding load/seek, preserve the latest play intent.
        let resumeAutoplay = wasLoading && pendingAutoplay
        let oldAudio = prepared
        let hadPrefix = prefixEnd != nil

        // Fence both preparation and transport callbacks before the HAL
        // switch, including callbacks already enqueued on the main queue.
        loadToken += 1
        scheduleToken += 1
        activePrepare?.cancel()
        activePrepare = nil
        streamingGate = nil
        stopTransport()
        isPlaying = false
        if engine.isRunning { engine.stop() }
        connectedFormat = nil
        connectedSpatial = false
        if let previous = selectedOutputDevice,
           let error = OutputDeviceManager.releaseIfOwned(deviceID: previous.id) {
            outputConfigurationMessage = error
        }

        selectedOutputDevice = device
        selectedOutputUID = device.uid
        UserDefaults.standard.set(device.uid, forKey: "output.deviceUID")

        let newRate = targetOutputSampleRate(for: currentTrack)
        switch OutputRouteTransition.action(
            hasPrepared: oldAudio != nil, wasLoading: wasLoading,
            hadPrefix: hadPrefix, preparedRate: oldAudio?.buffer.format.sampleRate, targetRate: newRate
        ) {
        case .reload:
            loadCurrent(autoplay: resumeAutoplay, resumeAt: resumeTime, preservingSession: true)
        case .reuse:
            guard let oldAudio, prepareOutputForPlayback(requestedSampleRate: newRate) else { return }
            do {
                try schedule(oldAudio, offset: resumeTime, autoplay: false)
            } catch {
                failLoading(error, token: loadToken)
            }
        case .idle:
            _ = lockEngineToSelectedDevice(reportError: true)
            configureOutputDevice(requestedSampleRate: device.sampleRate, changeSampleRate: false)
            attachVolumeMonitor()
            adoptDeviceVolume()
        }
    }

    private func configureInitialOutputSelection() {
        let savedUID = UserDefaults.standard.string(forKey: "output.deviceUID")
        let realDevices = availableOutputDevices.filter { !$0.looksLikeCoreAudioAggregate }
        // Infer each search independently so the compiler does not need to
        // type-check all nine optional alternatives as a single expression.
        let savedDevice = realDevices.first(where: { $0.uid == savedUID })
        let realHeadphones = realDevices.first(where: { $0.looksLikeHeadphones })
        let realDefault = realDevices.first(where: { $0.isDefault })
        let realSpeakers = realDevices.first(where: { $0.looksLikeBuiltInSpeakers })
        let realSelection = (savedDevice ?? realHeadphones) ?? (realDefault ?? realSpeakers)
        let selectedRealDevice = realSelection ?? realDevices.first

        let selected = selectedRealDevice ?? {
            let headphones = availableOutputDevices.first(where: { $0.looksLikeHeadphones })
            let speakers = availableOutputDevices.first(where: { $0.looksLikeBuiltInSpeakers })
            let systemDefault = availableOutputDevices.first(where: { $0.isDefault })
            return (headphones ?? speakers) ?? (systemDefault ?? availableOutputDevices.first)
        }()
        selectedOutputDevice = selected
        selectedOutputUID = selected?.uid
    }

    private func selectedDeviceInfo() -> OutputDeviceInfo {
        guard let id = selectedOutputDevice?.id else { return OutputDeviceInfo() }
        return OutputDeviceManager.deviceInfo(id)
    }

    @discardableResult
    private func lockEngineToSelectedDevice(reportError: Bool) -> Bool {
        guard let deviceID = selectedOutputDevice?.id, deviceID != 0 else {
            if reportError {
                errorMessage = "没有可用的输出设备，请连接耳机后重试。"
            }
            return false
        }
        guard let audioUnit = engine.outputNode.audioUnit else {
            if reportError {
                errorMessage = "无法访问 AUHAL 输出单元。"
            }
            return false
        }
        OutputDeviceManager.setDefaultOutputDeviceIfNeeded(deviceID)
        var mutableDeviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            if reportError {
                errorMessage = "无法锁定输出设备 \(selectedOutputDevice?.name ?? "")：OSStatus \(status)。"
            }
            return false
        }
        return true
    }

    /// Keep explicit device and exclusive-mode choices across seek, resume,
    /// and reload. Do not reset volume or mute state when adopting an endpoint.
    private func prepareOutputForPlayback(requestedSampleRate: Double) -> Bool {
        refreshAvailableOutputDevices()
        if selectedOutputUID == nil { configureInitialOutputSelection() }
        guard let uid = selectedOutputUID,
              let endpoint = availableOutputDevices.first(where: { $0.uid == uid }) else {
            errorMessage = "当前输出设备已断开，请在设置里选择可用的输出设备。"
            return false
        }
        if selectedOutputDevice?.id != endpoint.id { selectedOutputDevice = endpoint }
        if !engine.isRunning && !lockEngineToSelectedDevice(reportError:true) { return false }
        configureOutputDevice(requestedSampleRate:requestedSampleRate,changeSampleRate:!engine.isRunning)
        outputDevice = selectedDeviceInfo()
        attachVolumeMonitor()
        adoptDeviceVolume()
        return true
    }

    private func loadCurrent(autoplay: Bool, resumeAt: Double = 0, preservingSession: Bool = false) {
        phaseBackendTransitionToken += 1
        if liveInput.busy { liveInput.stop() }
        guard playlist.indices.contains(playlistIndex) else { return }
        let track = playlist[playlistIndex]
        MemoryDiagnostics.log(String(
            format: "load “%@” %.1fs %.0f Hz",
            track.title,
            track.duration,
            track.sampleRate
        ))
        activePrepare?.cancel()
        streamingGate = nil
        // A new track may use a different endpoint clock; force one graph
        // rebuild even when the PCM format happens to match the old track.
        connectedFormat = nil
        connectedSpatial = false
        let cancellation = PrepareCancellation()
        activePrepare = cancellation
        loadToken += 1
        scheduleToken += 1
        let token = loadToken
        stopTransport()
        isPlaying = false
        if !preservingSession { listeningEvent = nil; listeningBegan = nil }
        isLoading = true
        currentTrack = track
        prepared = nil
        analysis = nil
        activeFilterInfo = nil
        lastDSPStats = nil
        lastPreparationMs = nil
        firstReadyMs = nil
        preparedFraction = 0
        prefixEnd = nil
        waitFrame = nil
        prepareStart = ProcessInfo.processInfo.systemUptime
        pipelineEvents = []
        preparationStage = "准备输出设备"
        recordPipeline(preparationStage)
        sourceSampleRate = track.sampleRate
        currentTime = resumeAt
        playbackOffset = resumeAt
        pendingStartOffset = resumeAt
        pendingAutoplay = autoplay
        duration = track.duration
        errorMessage = nil

        let preview = previewID == track.id
        let targetRate = preview ? track.sampleRate : targetOutputSampleRate(for:track)
        playbackSampleRate = targetRate
        // Changing the device's nominal rate (e.g. 96k → 88.2k for a 44.1k
        // source) while AUHAL is rendering can leave a silent graph. Stop the
        // engine here; schedule() rebuilds the connection and restarts it.
        if engine.isRunning {
            engine.stop()
        }
        guard prepareOutputForPlayback(requestedSampleRate: targetRate) else {
            isLoading = false
            preparationStage = ""
            stopTrackers()
            return
        }

        recordPipeline("输出设备已准备")
        let protection = peakProtection && canUsePeakHeadroom
        let ceiling = ceilingDb
        let normalization = normalizationEnabled
        let loudnessTarget = normalizationTargetLufs
        let mode: SRCMode = upsamplingEnabled ? srcMode : .jacket
        let useApple = mode != .jacket && abs(targetRate - track.sampleRate) > 0.5
        // A failed Apple conversion must not activate a hidden comparison
        // interpolator or a two-phase preference when the device is at 4×.
        let spec = useApple ? FilterDesignSpec.standard : jacketFilterSpec(
            forSourceRate: track.sampleRate, targetRate: targetRate)
        let filter = spec.resolvedFilter
        var referenceSettings = spatialSettings
        if preview { referenceSettings.enabled = false }
        let plan = PlaybackPlan(referenceSettings,peakProtection:protection,normalization:normalization)
        if !plan.canAppend { rollingTransport = false }
        let spatialConfig = plan.spatial
        let gate = plan.streaming && plan.canAppend ? StreamingDecodeGate(leadSeconds:12) : nil
        gate?.orient(to:resumeAt)
        streamingGate = gate
        let requestedHRIR = referenceHRIR
        let headphone = referenceHeadphone
        let customHRIR = requestedHRIR.flatMap { dataset in
            OfflineHRIRPlayback.blockers(settings:referenceSettings,outputSampleRate:targetRate,
                datasetSampleRate:dataset.sampleRate).isEmpty && track.duration <= 600 ? dataset : nil
        }
        // 空间模式必须走带空间预处理的 prepare；直通快路径只留给纯立体声。
        let direct = preview || (usesDirectFloatPath && spatialConfig == nil && abs(targetRate - track.sampleRate) < 1)
        configureTrackers(force:true)
        rendererNote = ""
        guidanceStatus = ""
        preparationStage = upsamplingEnabled ? "解码与采样率转换" : "解码与波形分析"
        let publish: ((PreparedAudio,Int) -> Void)? = plan.canAppend ? { [weak self] audio, end in
            DispatchQueue.main.async { [weak self] in
                self?.accept(audio,through:end,token:token)
            }
        } : nil
        let work = PreparationWork(stage:{ [weak self] name in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadToken == token, !cancellation.isCancelled else { return }
                self.preparationStage = name
                self.recordPipeline(name)
            }
        },prefix:publish,streamingGate:gate)
        work.offlineWindows = plan.streaming
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            guard !cancellation.isCancelled else { return }
            do {
                func prepare(_ spatialConfig: SpatialPrepConfig?, converter: SRCMode, custom: Bool) throws -> PreparedAudio {
                    direct
                    ? try AudioPipeline.prepareDirect(url: track.url, isCancelled: { cancellation.isCancelled })
                    : try AudioPipeline.prepare(
                        url: track.url,
                        targetSampleRate: targetRate,
                        filter: filter,
                        designSpec: spec,
                        peakProtection: protection && !custom,
                        ceilingDb: ceiling,
                        normalizationEnabled: normalization,
                        targetLufs: loudnessTarget,
                        deferPeakCeiling: custom,
                        spatial: custom ? nil : spatialConfig, converter: converter, work: work,
                        isCancelled: { cancellation.isCancelled }
                    )
                }
                var result: PreparedAudio
                var note: String
                var completedConverter = mode
                do {
                    result = try prepare(spatialConfig, converter:mode, custom:customHRIR != nil)
                    note = useApple && abs(targetRate - result.sourceSampleRate) > 0.5 ? mode.title : ""
                } catch {
                    guard useApple, !cancellation.isCancelled,
                          !work.startedSpatial else { throw error }
                    work.stage("Apple SRC 失败 · 使用 Jacket 后备转换器")
                    completedConverter = .jacket
                    result = try prepare(spatialConfig, converter:.jacket, custom:customHRIR != nil)
                    note = "Apple SRC 不可用，已回退 Jacket Kaiser 18 kHz 线性相位"
                }
                if let dataset = customHRIR {
                    do {
                        work.stage("自定义双耳卷积")
                        let matching = headphone.flatMap { abs($0.sampleRate-dataset.sampleRate) < 0.01 ? $0 : nil }
                        result = try OfflineHRIRPlayback.render(result, dataset:dataset, headphone:matching,
                            settings:referenceSettings, protect:protection || normalization, ceilingDb:ceiling, cancelled:{ cancellation.isCancelled })
                        if case .brir = dataset { note += " · 实测 BRIR · 未叠加人工房间" }
                        else { note += " · 自定义 HRIR · 静态预渲染" }
                        if referenceSettings.outputLimiter { note += " · 双耳 PCM 联动限幅" }
                        if matching != nil { note += " · HpTF 校正" }
                        else if headphone != nil { note += " · HpTF 采样率不匹配，已旁路" }
                    } catch AudioPipelineError.cancelled { throw AudioPipelineError.cancelled }
                    catch {
                        // The Apple graph needs its own spatial buffers and dry/reserve protection.
                        // Never reuse the unprotected custom-renderer input on fallback.
                        note += " · 自定义双耳未启用（\(error.localizedDescription)），使用所选 Apple 后端"
                        result = try prepare(spatialConfig, converter:completedConverter, custom:false)
                    }
                } else if requestedHRIR != nil {
                    var reasons = OfflineHRIRPlayback.blockers(settings: referenceSettings,
                        outputSampleRate: result.buffer.format.sampleRate,
                        datasetSampleRate: requestedHRIR?.sampleRate)
                    if track.duration > 600 { reasons.append("超过 10 分钟上限") }
                    note += " · 自定义 HRIR 未启用（\(reasons.joined(separator: "；"))），已回退所选 Apple 后端"
                }
                let finished = result, completedNote = note
                DispatchQueue.main.async {
                    guard let self, self.loadToken == token else { return }
                    self.guidanceStatus = completedNote
                    self.accept(finished,through:nil,token:token)
                }
            } catch AudioPipelineError.cancelled {
                // A newer load already replaced this one; nothing to report.
                MemoryDiagnostics.log("prepare cancelled (superseded)")
            } catch {
                guard !cancellation.isCancelled else { return }
                DispatchQueue.main.async {
                    self?.failLoading(error, token: token)
                }
            }
        }
    }

    /// Each callback describes the same backing buffers with a longer immutable
    /// prefix. Only the final notification carries stats and may end the track.
    private func accept(_ result: PreparedAudio, through end: Int?, token: Int) {
        guard token == loadToken, activePrepare?.isCancelled == false else { return }
        let previous = prefixEnd
        if previous == nil { rollingTransport = end != nil }
        let limit = end ?? Int(result.buffer.frameLength)
        guard limit > 0, end == nil || limit > (previous ?? 0) else { return }
        // Final may have the same frame count as the last published prefix.
        // It still owns final analysis and completion state.
        prefixEnd = end
        preparedFraction = Double(limit)/Double(result.buffer.frameLength)
        if end == nil { recordPipeline("整曲 PCM 准备完成"); preparationStage = ""; lastPreparationMs = elapsedPreparation; streamingGate = nil }
        let waiting = isLoading
        prepared = result
        analysis = result.analysis
        MemoryDiagnostics.log(String(
            format: "prepared buffer=%.0f MB · %.2fs · “%@”",
            Double(result.buffer.frameLength) * Double(result.buffer.format.channelCount) * 4 / 1024 / 1024,
            result.preparationMs / 1000,
            result.sourceSampleRate > 0 ? currentTrack?.title ?? "-" : "-"
        ))
        activeFilterInfo = result.filterInfo
        sourceSampleRate = result.sourceSampleRate
        duration = result.duration
        if end != nil { guidanceStatus = result.spatial == nil ? "" : "后台处理中" }
        if let stats = result.dspStats {
            lastDSPStats = stats
            cumulativeDSPMs += stats.durationMs
            cumulativeDSPBlocks += stats.blockCount
        }
        do {
            if previous != nil, !waiting, pendingPCM != nil {
                try queueAvailable(result,token:scheduleToken)
            } else {
                try schedule(result,offset:pendingStartOffset,autoplay:pendingAutoplay)
                if !isLoading && firstReadyMs == nil { firstReadyMs = elapsedPreparation; recordPipeline("播放图已调度首批 PCM") }
            }
        } catch {
            failLoading(error,token:token)
        }
    }

    private func failLoading(_ error: Error, token: Int) {
        guard token == loadToken else { return }
        streamingGate = nil
        activePrepare?.cancel()
        scheduleToken += 1
        stopTransport()
        isPlaying = false
        prepared = nil
        prefixEnd = nil
        waitFrame = nil
        preparationStage = ""
        preparedFraction = 0
        guidanceStatus = ""
        stopTrackers()
        isLoading = false
        recordPipeline("失败 · " + error.localizedDescription)
        errorMessage = "无法播放 \(currentTrack?.title ?? "曲目")：\(error.localizedDescription)"
    }

    private func completion(for token: Int, end: Int?) -> () -> Void {
        { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.scheduleToken == token else { return }
                if let end {
                    // If the next batch was already queued, ignore this boundary.
                    guard self.prefixEnd == end else { return }
                    self.scheduleToken += 1
                    self.pendingStartOffset = Double(end)/self.playbackSampleRate
                    self.waitFrame = end
                    self.currentTime = self.pendingStartOffset
                    self.pendingAutoplay = self.isPlaying
                    self.isLoading = true
                    self.isPlaying = false
                    self.stopTransport()
                } else {
                    if self.adoptQueuedDirect() { return }
                    self.isPlaying = false
                    self.currentTime = self.duration
                    self.advanceTrack(direction:1,automatic:true)
                }
            }
        }
    }

    // Keep four short immutable windows in flight. Published but unscheduled
    // PCM lives in the seek cache. A new schedule token fences stale callbacks.
    private func queueAvailable(_ audio: PreparedAudio, token: Int, first: Bool = false) throws {
        guard let channels = audio.spatial, var queue = pendingPCM else { throw AudioPipelineError.invalidSource }
        let limit = prefixEnd ?? Int(audio.buffer.frameLength)
        var initial = first
        while queue.count < 4, queue.nextFrame < limit {
            let start = queue.nextFrame, end = min(limit,start + queue.frameLimitPerBlock)
            guard queue.enqueue(generation:queue.generation,start:start,count:end-start,payload:end) == .appended
            else { throw AudioPipelineError.invalidSource }
            let finished: () -> Void = { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.scheduleToken == token, let current = self.prepared,
                          let block = self.pendingPCM?.dequeue(), block.payload == end else { return }
                    do {
                        try self.queueAvailable(current,token:token)
                        if self.pendingPCM?.count == 0 {
                            self.completion(for:token,end:self.prefixEnd)()
                        }
                    } catch { self.failLoading(error,token:self.loadToken) }
                }
            }
            if initial {
                try spatialRenderer.schedule(channels:channels,stereoBuffer:audio.buffer,layout:.adaptive,
                    offset:Double(start)/audio.buffer.format.sampleRate,through:end,completion:finished)
                initial = false
            } else {
                try spatialRenderer.appendAdaptive(channels,frames:start..<end,completion:finished)
            }
        }
        pendingPCM = queue
    }

    private func schedule(_ audio: PreparedAudio, offset: Double, autoplay: Bool) throws {
        scheduleToken += 1
        nextPreparation?.cancel()
        nextPreparation = nil
        attemptedNext = nil
        queuedDirect = nil
        let token = scheduleToken
        let format = audio.buffer.format
        let at = min(max(0,offset),Double(max(0,Int(audio.buffer.frameLength)-1))/format.sampleRate)
        let target = (offset == pendingStartOffset ? waitFrame : nil) ?? Int((at*format.sampleRate).rounded())
        if let prefixEnd, target >= prefixEnd {
            pendingAutoplay = autoplay
            pendingStartOffset = at
            waitFrame = target
            currentTime = at
            isLoading = true
            return
        }
        waitFrame = nil
        isLoading = false
        let offset = Double(target)/format.sampleRate
        let useSpatial = !previewingExport && spatialSettings.enabled && !audio.usesPreparedBinauralBuffer
        if useSpatial && audio.spatial?.layout != spatialSettings.layout {
            throw AudioPipelineError.conversionFailed("空间准备结果与当前渲染模式不一致，请重新准备曲目。")
        }
        playbackOffset = offset
        playbackSampleRate = format.sampleRate
        currentTime = offset
        if autoplay { restoreHogBeforeScheduleIfNeeded() }

        let reusableGraph = engine.isRunning
            && connectedFormat?.isEqual(to: format) == true
            && connectedSpatial == useSpatial
            && (!useSpatial || (spatialRenderer.connectedLayout_ == spatialSettings.layout
                && spatialRenderer.hasIndependentCenter == spatialSettings.usesIndependentCenter))
        if !reusableGraph {
            // Rebuilding the node connection while the engine is running
            // leaves the render graph in a broken, silent state. Stop first.
            if engine.isRunning { engine.stop() }
            // AUHAL can read back the shared hardware's main (speaker) ID on
            // startup. Point the system default at the chosen endpoint and
            // re-bind while the engine is stopped, immediately before start.
            guard lockEngineToSelectedDevice(reportError: true) else {
                throw AudioPipelineError.conversionFailed("输出设备绑定失败，已停止播放。")
            }
            playerNode.stop()
            spatialRenderer.disconnect()
            engine.disconnectNodeOutput(playerNode)
            if useSpatial {
                spatialRenderer.apply(spatialSettings)
                try spatialRenderer.connect(layout: spatialSettings.layout, outputFormat: format)
            } else {
                engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            }
            connectedFormat = format
            connectedSpatial = useSpatial
            try engine.start()
        }
        MemoryDiagnostics.log("start \(renderFormatSummary) · reusedGraph=\(reusableGraph) · spatial=\(useSpatial)")

        pendingPCM = nil
        let advance = completion(for:token,end:prefixEnd)

        if useSpatial {
            spatialRenderer.apply(spatialSettings)
            spatialRenderer.setHeadroomGain(audio.spatialHeadroomGain)
            spatialRenderer.setVolume(currentNodeGain)
            if rollingTransport && !spatialSettings.usesPhase && spatialSettings.layout == .adaptive {
                pendingPCM = BoundedPrefetchQueue(blockCapacity:4,frameLimitPerBlock:Int(format.sampleRate * 2))
                pendingPCM?.reset(at:target)
                try queueAvailable(audio,token:token,first:true)
            } else {
                if spatialSettings.usesPhase, let devID = selectedOutputDevice?.id {
                    OutputDeviceManager.setDefaultOutputDeviceIfNeeded(devID)
                }
                try spatialRenderer.schedule(
                    channels: audio.spatial,
                    stereoBuffer: audio.buffer,
                    layout: spatialSettings.layout,
                    offset: offset,
                    through: prefixEnd,
                    completion: advance
                )
            }
            spatialRenderer.restoreListener()
            configureTrackers()
            if autoplay {
                spatialRenderer.play()
                isPlaying = true
            }
        } else {
            let startFrame = AVAudioFramePosition(target)
            let buffer = try slice(audio.buffer, from: startFrame)
            playerNode.scheduleBuffer(
                buffer,
                at: nil,
                options: [],
                completionCallbackType: .dataPlayedBack
            ) { _ in advance() }
            if autoplay {
                playerNode.play()
                isPlaying = true
            }
        }
        updateSpatialStatusText()
    }

    private func slice(_ source: AVAudioPCMBuffer, from startFrame: AVAudioFramePosition) throws -> AVAudioPCMBuffer {
        guard let result = PCMWindow.view(source,start:Int(max(0,startFrame))) else {
            throw AudioPipelineError.invalidSource
        }
        return result
    }

    public func spatialExportSettings(for track: Track? = nil, solo: Bool = false) throws -> SpatialExportSettings {
        guard !previewingExport || track?.id != previewID else { throw AudioPipelineError.conversionFailed("当前曲目已是双耳导出文件。") }
        let spatial = spatialSettings
        guard spatial.enabled else {
            throw AudioPipelineError.conversionFailed("请先启用空间音频并应用设置。")
        }
        let loaded = track?.id == currentTrack?.id ? prepared : nil
        let rate = loaded?.buffer.format.sampleRate ?? track.map { targetOutputSampleRate(for:$0) }
        let custom = OfflineHRIRPlayback.supports(spatial) && loaded?.usesPreparedBinauralBuffer != false ? referenceHRIR : nil
        let fallback = srcMode != .jacket && loaded?.filterInfo != nil
        return SpatialExportSettings(spatial:spatial, plannedRate:rate, audition:solo ? primaryAmbientAudition : .combined,
            upsample:upsamplingEnabled, fixed96:fixed96Active, factor:effectiveUpsamplingFactor,
            converter:fallback ? .jacket : srcMode, design:fallback ? .standard : jacketFilterSpec(forSourceRate: track?.sampleRate ?? sourceSampleRate, targetRate: rate ?? sourceSampleRate),
            protection:peakProtection && canUsePeakHeadroom, ceilingDb:ceilingDb,
            normalization:normalizationEnabled, targetLufs:normalizationTargetLufs,
            reference:custom, headphone:referenceHeadphone)
    }

    private func targetOutputSampleRate(for track: Track?) -> Double {
        guard let track, track.sampleRate > 0 else {
            return policyTargetRate(sourceRate: AudioPipeline.targetSampleRate, spatialEnabled: spatialSettings.enabled)
        }
        guard upsamplingEnabled else { return track.sampleRate }
        return policyTargetRate(sourceRate: track.sampleRate, spatialEnabled: spatialSettings.enabled)
    }

    public func policyTargetRatePreview(sourceRate: Double) -> Double {
        policyTargetRate(sourceRate: sourceRate, spatialEnabled: spatialSettings.enabled)
    }

    private func policyTargetRate(sourceRate: Double, spatialEnabled: Bool) -> Double {
        let baseSpec = familyBaseSpec(forSourceRate: sourceRate)
        let jacketFactor: Int
        if srcMode != .jacket {
            jacketFactor = upsamplingFactor == 4 ? 4 : 2
        } else {
            jacketFactor = baseSpec.effectiveUpsamplingFactor(upsamplingFactor)
        }
        let deviceID = selectedOutputDevice?.id
        let ceiling = deviceMaxRateMemoryGuardEnabled
            ? UpsamplingDevicePolicy.memoryGuardCeiling
            : UpsamplingDevicePolicy.absoluteRateCeiling
        return UpsamplingDevicePolicy.targetRate(
            sourceRate: sourceRate,
            spatialEnabled: spatialEnabled,
            deviceIsBuiltInLike: outputIsBuiltInLike,
            mode: upsamplingRateMode,
            preferredFactor: upsamplingFactor,
            effectiveJacketFactor: jacketFactor,
            fixed96Active: fixed96Active,
            maxDeviceRate: maxDeviceSupportedRateEstimate,
            ceiling: ceiling,
            isSupported: { rate in
                guard let deviceID, deviceID != 0 else { return false }
                return OutputDeviceManager.supports(nominalSampleRate: rate, deviceID: deviceID)
            }
        )
    }

    /// Rates an idle verification may legitimately find: the two 2x family
    /// rates, plus the device's own rate when upsampling is off.
    private var acceptableOutputRates: [Double] {
        if currentTrack != nil, playbackSampleRate > 0 {
            return [playbackSampleRate]
        }
        var rates: [Double] = [88_200, AudioPipeline.targetSampleRate]
        // Idle, whatever the endpoint is already clocked to is fine too: the
        // app only picks a transport rate when a track is loaded.
        if outputDevice.sampleRate > 0 {
            rates.append(outputDevice.sampleRate)
        }
        return rates
    }

    /// One preparation time per play action: decode → Float64 DSP → Float32
    /// output. No per-block averages or cumulative totals.
    /// What Audio MIDI Setup lists as available clocks for the selected device.
    public var deviceMaximumRateSummary: String {
        guard let device = selectedOutputDevice else { return "—" }
        return OutputDeviceManager.nominalRateSummary(device.id)
    }

    public var dspStatsSummary: String {
        guard let milliseconds = lastPreparationMs else { return "等待播放" }
        if milliseconds < 1_000 {
            return String(format: "本次准备 %.0f ms · 解码→FP64→输出", milliseconds)
        }
        return String(format: "本次准备 %.2f s · 解码→FP64→输出", milliseconds / 1_000)
    }

    /// Whether the selected device's nominal rate matches what the engine
    /// is rendering at (88.2 kHz or 96 kHz after 2x upsampling, native rate
    /// when bypassed).
    /// True while a track is loaded, i.e. when the engine's render rate is
    /// meaningful. Idle engines must not trigger a "rate mismatch" warning.
    public var hasActiveEngineRate: Bool { currentTrack != nil }

    /// Diagnostic snapshot of the render graph. A mismatch between the
    /// prepared buffer rate, the rate the engine hands AUHAL, and the rate the
    /// device is actually clocked at is exactly what makes playback change
    /// pitch.
    public var renderFormatSummary: String {
        let bufferRate = prepared?.buffer.format.sampleRate ?? 0
        let nodeRate = playerNode.outputFormat(forBus: 0).sampleRate
        let engineIn = engine.outputNode.inputFormat(forBus: 0).sampleRate
        let engineOut = engine.outputNode.outputFormat(forBus: 0).sampleRate
        return String(
            format: "buffer %.0f Hz · node %.0f Hz · engine.in %.0f Hz · AUHAL.out %.0f Hz · device %.0f Hz · engine %@ · hog %@",
            bufferRate,
            nodeRate,
            engineIn,
            engineOut,
            outputDevice.sampleRate,
            engine.isRunning ? "running" : "stopped",
            outputDevice.isHogOwnedByThisProcess ? "yes" : "no"
        )
    }

    public var binauralPostProcessing: BinauralPostProcessing? { prepared?.binauralPostProcessing }

    public var pipelineReport: PipelineReport {
        let audio = prepared
        let t = audio?.trace
        let graph = connectedFormat != nil && engine.isRunning
        let finished = audio != nil && prefixEnd == nil
        let preparedState = finished ? "已准备" : audio != nil ? "部分准备" : isLoading ? "等待 / 处理中" : "未准备"
        let connected = graph ? (connectedSpatial ? spatialRenderer.graphEvidence : (audio?.usesPreparedBinauralBuffer == true ? "预渲染双耳 PCM" : "立体声节点")) : "输出图未连接"
        let processing = t?.precision ?? "待实际解码"
        let device = outputDevice
        var rows = [
            PipelineRow("输入与解码",preparedState,audio.map { String(format:"%.4g kHz · %d 输入声道 → 2ch Float32 · %d 帧", $0.sourceSampleRate/1000,t?.sourceChannels ?? 0,$0.buffer.frameLength) } ?? (isLoading ? preparationStage : "未载入 PCM")),
            PipelineRow("采样率转换",t?.src == "同率旁路" ? "旁路" : preparedState,t.map { $0.src + " · " + processing } ?? "待确认实际转换器"),
            PipelineRow("静态电平",t?.staticGain == "关闭" ? "旁路" : preparedState,t.map { $0.staticGain + (finished ? String(format:" · 实际干声增益 %+.2f dB",audio?.analysis.gainAppliedDb ?? 0) : " · 完成后显示统计") } ?? "待准备"),
            PipelineRow("成分分析",t?.analysis.hasPrefix("旁路") == true || t?.analysis.hasPrefix("P/A 旁路") == true ? "旁路" : preparedState,t?.analysis ?? "待准备"),
            PipelineRow("声源分配",preparedState,t?.scene ?? "待准备"),
            PipelineRow("人工房间",preparedState,(t?.room ?? "待准备") + (graph && connectedSpatial ? " · 后级见渲染图" : "")),
            PipelineRow("双耳渲染",graph ? (isPlaying ? "已调度" : "已连接 / 暂停") : "未连接",connected + (t?.customBinaural.map { " · " + $0 } ?? "")),
            PipelineRow("头动与试听",graph && connectedSpatial ? "运行状态" : "旁路 / 未连接",graph && connectedSpatial ? spatialStatusText + " · " + primaryAmbientAudition.title : "未运行空间渲染器"),
            PipelineRow("输出增益与设备",graph ? (abs(device.sampleRate-playbackSampleRate)>1 ? "时钟不一致" : "已连接") : "未连接",
                graph ? String(format:"空间余量 %+.2f dB · 镜像 %+.2f dB · 节点 %+.2f dB · %@ · %.4g kHz · %@ · Hog %@",
                    20*log10(max(1e-15,Double(audio?.spatialHeadroomGain ?? 1))),
                    connectedSpatial ? spatialRenderer.mirrorAttenuationDb : 0,20*log10(max(1e-15,Double(currentNodeGain))),
                    device.name,device.sampleRate/1000,device.physicalFormatName,device.isHogOwnedByThisProcess ? "是":"否") : "未验证设备实际输出"),
            PipelineRow("调度",finished ? "已完成" : isLoading || audio != nil ? "处理中" : "未运行",t?.scheduling ?? preparationStage)
        ]
        if let b = audio?.binauralPostProcessing {
            rows.append(.init("自定义双耳 PCM 电平","已准备",
                String(format:"目标 %.2f dB · 静态衰减 %+.2f dB · 限幅最大衰减 %+.2f dB · 输出峰值 %.2f dBFS · 估算真峰值 %.2f dBTP",
                    b.ceilingDb,b.staticGainDb,b.minimumLimiterGainDb,b.analysis.samplePeakDb,b.analysis.truePeakDb)))
        }
        if let audio, audio.truncatedFrames > 0 { rows.append(.init("解码完整性","警告","容器少解码 \(audio.truncatedFrames) 帧，末尾已淡出")) }
        if !rendererNote.isEmpty { rows.append(.init("渲染器通知","通知",rendererNote)) }
        if !guidanceStatus.isEmpty { rows.append(.init("准备与回退","通知",guidanceStatus)) }
        if let errorMessage { rows.append(.init("错误","失败",errorMessage)) }
        return .init(rows:rows,events:pipelineEvents,observations:t?.observations ?? [],spatialParameters:t?.spatialParameters ?? [])
    }

    public var appliedPathDetails: String {
        guard let audio = prepared else { return "等待曲目准备" }
        let rate = audio.buffer.format.sampleRate
        let converted = abs(audio.sourceSampleRate-rate) > 0.5
        let src = audio.trace?.src ?? (!converted ? "同率旁路" : "未记录转换器")
        let mirror = connectedSpatial ? spatialRenderer.mirrorAttenuationDb : 0
        let node = Double(currentNodeGain)
        let backend = connectedSpatial || audio.usesPreparedBinauralBuffer
            ? audio.effectivePath(settings:spatialSettings,converter:srcMode)
            : (queuedDirect == nil ? "双声道" : "双声道 · 下一首已连续排程")
        let levels = String(format:"前级 %.2f · 空间余量 %.2f · 镜像 %.2f · 播放 %.2f dB",
            audio.analysis.gainAppliedDb,20 * log10(max(1e-12,Double(audio.spatialHeadroomGain))),
            mirror,20 * log10(max(1e-12,node)))
        let clock = String(format:"解码 Float32 %.4g → %.4g kHz · %@ · HAL %.4g kHz",
                           audio.sourceSampleRate/1000,rate/1000,src,outputDevice.sampleRate/1000)
        let warning = abs(rate-outputDevice.sampleRate) > 1 ? " · 时钟不一致，可能有系统 SRC" : ""
        let custom = audio.binauralPostProcessing.map {
            String(format:"双耳后级静态 %+.2f dB · 限幅最大衰减 %+.2f dB", $0.staticGainDb,$0.minimumLimiterGainDb)
        }
        return ([clock + warning,backend,levels] + (custom.map { [$0] } ?? [])).joined(separator:"\n")
    }

    public var deviceRateMatchesEngine: Bool {
        abs(outputDevice.sampleRate - playbackSampleRate) < 1
    }

    public var engineRateSummary: String {
        if let track = currentTrack, track.sampleRate > 0,
           abs(track.sampleRate - playbackSampleRate) > 1 {
            return String(
                format: "%.1f kHz → %.1f kHz",
                track.sampleRate / 1000,
                playbackSampleRate / 1000
            )
        }
        return String(format: "%.1f kHz", playbackSampleRate / 1000)
    }

    /// `changeSampleRate: false` keeps the device clock where it is. It is
    /// used for the resume path, where the engine may still be running: moving
    /// the clock under a live AUHAL leaves it streaming at the old rate and the
    /// playback changes speed.
    private func configureOutputDevice(
        requestedSampleRate: Double = AudioPipeline.targetSampleRate,
        changeSampleRate: Bool? = nil
    ) {
        guard let deviceID = selectedOutputDevice?.id else {
            outputConfigurationMessage = "未选择输出设备。"
            return
        }
        // Idle, there is no meaningful transport rate: leave the clock alone
        // instead of parking the device at 96 kHz whenever Hog or the output
        // selection is touched. Never re-clock a non-exclusive device while
        // audio is actively flowing through an already-running engine.
        let allowRateChange = (changeSampleRate ?? (currentTrack != nil))
            && (changeSampleRate == true || !isPlaying || !engine.isRunning)
        let effectiveHog = hogModeEnabled && !isHogBypassedForPhase
        let result = OutputDeviceManager.configure(
            hogEnabled: effectiveHog,
            requestedSampleRate: requestedSampleRate,
            deviceID: deviceID,
            allowSampleRateChange: allowRateChange,
            syncNominalRateWithoutHog: true
        )
        outputDevice = result.info
        outputConfigurationMessage = result.message
        if effectiveHog, result.info.hogOwnerPID == getpid() {
            hogReleasedOnPause = false
        }
        if result.message != nil && effectiveHog {
            errorMessage = result.message
        }
    }

    private func resetPausedEngineForHogReacquireIfNeeded() {
        guard hogModeEnabled, !isHogBypassedForPhase, !previewingExport,
              let deviceID = selectedOutputDevice?.id, deviceID != 0 else { return }
        let info = OutputDeviceManager.deviceInfo(deviceID)
        if hogReleasedOnPause || !info.isHogOwnedByThisProcess || abs(info.sampleRate - playbackSampleRate) > 1 {
            if engine.isRunning { engine.stop() }
            connectedFormat = nil
        }
    }

    private func restoreHogBeforeScheduleIfNeeded() {
        hogPausedSinceUptime = nil
        guard hogModeEnabled, !isHogBypassedForPhase, !previewingExport,
              let deviceID = selectedOutputDevice?.id, deviceID != 0 else { return }
        let info = OutputDeviceManager.deviceInfo(deviceID)
        let clockMismatch = abs(info.sampleRate - playbackSampleRate) > 1
        if hogReleasedOnPause || !info.isHogOwnedByThisProcess || clockMismatch {
            if engine.isRunning { engine.stop() }
            let result = OutputDeviceManager.configure(
                hogEnabled: true,
                requestedSampleRate: playbackSampleRate,
                deviceID: deviceID,
                allowSampleRateChange: true
            )
            outputDevice = result.info
            connectedFormat = nil
            if result.message != nil && result.info.hogOwnerPID != getpid() {
                outputConfigurationMessage = result.message
            }
        }
        hogReleasedOnPause = false
    }

    private func updateHogPauseRelease() {
        let now = ProcessInfo.processInfo.systemUptime
        let hasTrack = currentTrack != nil && (prepared != nil || prefixEnd != nil)
        let eligible = hogModeEnabled && !isHogBypassedForPhase && !isPlaying && !isLoading && hasTrack
        guard eligible, hogPauseAutoReleaseEnabled, !hogReleasedOnPause else {
            hogPausedSinceUptime = nil
            return
        }
        if hogPausedSinceUptime == nil { hogPausedSinceUptime = now }
        let elapsed = now - (hogPausedSinceUptime ?? now)
        let delay = hogPauseReleaseDelayOverride ?? UpsamplingDevicePolicy.hogPauseReleaseDelaySeconds
        guard let deviceID = selectedOutputDevice?.id, deviceID != 0 else { return }
        let info = OutputDeviceManager.deviceInfo(deviceID)
        if UpsamplingDevicePolicy.shouldReleaseHogOnPause(
            userHogEnabled: hogModeEnabled,
            pauseAutoReleaseEnabled: hogPauseAutoReleaseEnabled,
            isPhaseBackend: isHogBypassedForPhase,
            isPlaying: isPlaying,
            isLoading: isLoading,
            hasPreparedTrack: hasTrack,
            hogOwnedBySelf: info.isHogOwnedByThisProcess,
            alreadyReleased: hogReleasedOnPause,
            pausedDuration: elapsed,
            delaySeconds: delay
        ) {
            if let err = OutputDeviceManager.releaseIfOwned(deviceID: deviceID) {
                errorMessage = err
            }
            hogReleasedOnPause = true
            hogPausedSinceUptime = nil
            outputDevice = selectedDeviceInfo()
        }
    }

    // MARK: - Output volume

    /// True when the endpoint itself is doing the attenuation (the normal
    /// case for the built-in jack); false when Jacket falls back to the node
    /// gain because the device has no software volume control.
    public var usesHardwareVolume: Bool { volumeState.hasVolumeControl }

    /// "−13.97 dB" — the same value Audio MIDI Setup shows for the same
    /// slider position, converted by the device's own scalar→dB curve.
    public var volumeReadout: String {
        guard volumeState.hasVolumeControl else {
            guard volume > 0.0005 else { return "−∞ dB" }
            return String(format: "-%.1f dB", abs(20 * log10(Double(volume))))
        }
        guard !volumeState.isSilent, let decibels = volumeState.decibels else {
            return "−∞ dB"
        }
        if decibels > -0.05 { return "0.0 dB" }
        return String(format: "-%.1f dB", abs(decibels))
    }

    public var volumeSymbol: String {
        if volumeState.isSilent { return "speaker.slash.fill" }
        if volume < 0.45 { return "speaker.fill" }
        return "speaker.wave.2.fill"
    }

    /// The device's own dB range, e.g. "−63.5…0.0 dB".
    public var volumeRangeSummary: String {
        guard volumeState.hasVolumeControl else { return "数字音量" }
        guard volumeState.hasDecibelRange else { return "设备音量" }
        return String(
            format: "%.1f…%.1f dB",
            volumeState.minimumDecibels,
            volumeState.maximumDecibels
        )
    }

    private func attachVolumeMonitor() {
        volumeMonitor.onChange = { [weak self] state in
            DispatchQueue.main.async {
                self?.receiveVolumeState(state)
            }
        }
        volumeMonitor.observe(deviceID: selectedOutputDevice?.id ?? 0)
    }

    /// Mirrors a change made outside Jacket (Control Center, keyboard volume
    /// keys, a MIDI controller, another player) so the slider never disagrees
    /// with the system.
    private func receiveVolumeState(_ state: HardwareVolumeState) {
        guard state.deviceID == (selectedOutputDevice?.id ?? 0) else { return }
        if volumeState != state { volumeState = state }
        // Keep exactly one gain stage: the device when it exposes a volume
        // control, otherwise the player node. Without this, an endpoint that
        // gains or loses its control mid-session would either attenuate twice
        // or play at unity.
        setNodeGain(state.hasVolumeControl ? 1 : volume)
        guard !isApplyingDeviceVolume, let scalar = state.scalar else { return }
        // Ignore matching echoes, not every event during a time window:
        // a keyboard volume step immediately after a drag is independent.
        guard abs(scalar - volume) > 0.001 else { return }
        isApplyingDeviceVolume = true
        volume = scalar
        isApplyingDeviceVolume = false
    }

    /// Live samples from a continuous control, not a new saved preference.
    public func previewControlVolume(_ value: Float) {
        guard value.isFinite else { return }
        let value = min(1, max(0, value))
        guard value != volume else { return }
        isPreviewingControlVolume = true
        defer { isPreviewingControlVolume = false }
        volume = value
    }

    /// Commit the final scalar even when it matches the last preview.
    public func commitControlVolume(_ value: Float) {
        guard value.isFinite else { return }
        let value = min(1, max(0, value))
        if value != volume {
            volume = value
        } else {
            UserDefaults.standard.set(volume, forKey: "player.volume")
            applyVolumeToDevice()
        }
    }

    private func applyVolumeToDevice() {
        guard let deviceID = selectedOutputDevice?.id else {
            setNodeGain(volume)
            return
        }
        guard HardwareVolume.supportsVolume(deviceID: deviceID) else {
            setNodeGain(volume)
            volumeState = HardwareVolume.state(deviceID: deviceID)
            return
        }
        isApplyingDeviceVolume = true
        let applied = HardwareVolume.setScalar(volume, deviceID: deviceID)
        if applied, volume > 0.0005,
           !isPreviewingControlVolume || volumeState.deviceID != deviceID || volumeState.isMuted {
            HardwareVolume.setMuted(false, deviceID: deviceID)
        }
        isApplyingDeviceVolume = false
        // Unity on the node when the device attenuates: exactly one gain
        // stage, no double scaling and no extra quantisation.
        setNodeGain(1)
        if !applied {
            // Another process owns the device (Hog Mode), so Jacket cannot
            // move this control. Follow the real value instead of showing a
            // slider that does nothing — the playback path still plays at
            // unity into the device's own gain.
            if let scalar = HardwareVolume.state(deviceID: deviceID).scalar,
               abs(scalar - volume) > 0.001 {
                isApplyingDeviceVolume = true
                volume = scalar
                isApplyingDeviceVolume = false
            }
        }
        // Successful previews let the device listener refresh the readout;
        // commit and failure still read the actual endpoint synchronously.
        if !isPreviewingControlVolume || !applied {
            volumeState = HardwareVolume.state(deviceID: deviceID)
        }
    }

    /// The system owns the endpoint's initial level and mute state.
    private func adoptDeviceVolume() {
        guard let deviceID = selectedOutputDevice?.id else {
            setNodeGain(volume)
            return
        }
        let state = HardwareVolume.state(deviceID: deviceID)
        volumeState = state
        guard state.hasVolumeControl else {
            setNodeGain(volume)
            return
        }
        setNodeGain(1)

        if let scalar = state.scalar, abs(scalar - volume) > 0.001 {
            isApplyingDeviceVolume = true
            volume = scalar
            isApplyingDeviceVolume = false
        }
    }

    private func refreshVolumeState() {
        guard let deviceID = selectedOutputDevice?.id else { return }
        let state = HardwareVolume.state(deviceID: deviceID)
        // CoreAudio hands out a fresh device ID when an endpoint is
        // re-enumerated (format change, jack replug). Re-resolve it by UID so
        // the slider keeps tracking the real device.
        if !HardwareVolume.isAlive(deviceID: deviceID) {
            refreshAvailableOutputDevices()
            if let refreshed = selectedOutputDevice?.id, refreshed != deviceID {
                attachVolumeMonitor()
                adoptDeviceVolume()
                return
            }
        }
        receiveVolumeState(state)
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        self.timer = timer
        timer.resume()
    }

    /// `JACKET_MEMLOG=1` writes one line every 10 s with the resident size and
    /// the size of the buffer currently held for playback.
    private func startMemoryLogTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5, repeating: 10)
        timer.setEventHandler { [weak self] in
            self?.logMemoryTick()
        }
        memoryTimer = timer
        timer.resume()
    }

    private func logMemoryTick() {
        var bufferMB: Double = 0
        if let buffer = prepared?.buffer {
            let samples = Double(buffer.frameLength) * Double(buffer.format.channelCount)
            bufferMB = samples * 4.0 / 1048576.0
        }
        let playing = isPlaying ? "yes" : "no"
        let state = engine.isRunning ? "running" : "stopped"
        let hog: Int32 = hogModeEnabled ? 1 : 0
        let title = currentTrack?.title ?? "-"
        MemoryDiagnostics.log(String(
            format: "tick buffer=%.0f MB playing=%@ engine=%@ hog=%d track=%@",
            bufferMB, playing, state, hog, title
        ))
    }

    // Same-clock native stereo only. Append to the running node so there is
    // no player or device restart at the boundary. Never decode on the RT thread.
    private func prefetchDirect() {
        guard isPlaying, duration-currentTime <= 15, duration-currentTime > 0.25,
              !connectedSpatial, !previewingExport, usesDirectFloatPath,
              playbackMode == .sequential || playbackMode == .loopList,
              queuedDirect == nil, nextPreparation == nil, attemptedNext != playlistIndex,
              playlist.count > 1, let audio = prepared, audio.truncatedFrames == 0,
              audio.sourceSampleRate == playbackSampleRate else { return }
        let idx = playlistIndex + 1 == playlist.count && playbackMode == .loopList ? 0 : playlistIndex+1
        guard playlist.indices.contains(idx) else { return }
        attemptedNext = playlistIndex
        let track = playlist[idx], rate = playbackSampleRate, token = scheduleToken
        guard track.sampleRate == rate, track.channels == 2, targetOutputSampleRate(for:track) == rate else { return }
        let cancel = PrepareCancellation()
        nextPreparation = cancel
        DispatchQueue.global(qos:.utility).async { [weak self] in
            guard let file = try? AVAudioFile(forReading:track.url),
                  file.processingFormat.sampleRate == rate, file.processingFormat.channelCount == 2,
                  file.length > 0, file.length <= 16_777_216,
                  let result = try? AudioPipeline.prepareDirect(url:track.url,isCancelled:{ cancel.isCancelled }),
                  result.truncatedFrames == 0 else { return }
            DispatchQueue.main.async {
                guard let self, !cancel.isCancelled, self.scheduleToken == token,
                      self.nextPreparation === cancel, self.usesDirectFloatPath,
                      self.playlist.indices.contains(idx), self.playlist[idx].id == track.id,
                      self.duration-self.currentTime > 0.12, self.engine.isRunning,
                      result.buffer.format == self.prepared?.buffer.format else { return }
                self.nextPreparation = nil
                self.queuedDirect = (idx,track.id,result)
                let advance = self.completion(for:token,end:nil)
                self.playerNode.scheduleBuffer(result.buffer,at:nil,options:[],completionCallbackType:.dataPlayedBack) { _ in advance() }
            }
        }
    }

    private func adoptQueuedDirect() -> Bool {
        guard let next = queuedDirect, playlist.indices.contains(next.index),
              playlist[next.index].id == next.id, usesDirectFloatPath else { return false }
        queuedDirect = nil
        attemptedNext = nil
        flushListening(pausing:true)
        listeningEvent = nil
        playlistIndex = next.index
        currentTrack = playlist[next.index]
        prepared = next.audio
        prepareStart = ProcessInfo.processInfo.systemUptime
        pipelineEvents = []
        recordPipeline("预取 PCM · 连续切换")
        preparedFraction = 1
        analysis = next.audio.analysis
        lastDSPStats = next.audio.dspStats
        lastPreparationMs = next.audio.preparationMs
        firstReadyMs = nil
        playbackOffset -= duration
        currentTime = 0
        duration = next.audio.duration
        if isPlaying { beginListening() }
        return true
    }

    private func invalidateDirectQueue() {
        nextPreparation?.cancel()
        nextPreparation = nil
        attemptedNext = nil
        guard queuedDirect != nil else { return }
        queuedDirect = nil
        seek(to:currentTime)
    }

    private func tick() {
        spatialRenderer.expireTrackedPoseIfNeeded()
        updateTime()
        updateHogPauseRelease()
        if isPlaying { streamingGate?.orient(to:currentTime); prefetchDirect() }
        if isPlaying && ProcessInfo.processInfo.systemUptime - lastListeningFlush >= 30 { flushListening(pausing: false) }
        tickCount += 1
        if tickCount % 5 == 0 {
            updateSpatialStatusText()
        }
        if tickCount % 50 == 0 {
            outputDevice = selectedDeviceInfo()
            // Property listeners cover the normal case; this slow re-read is
            // the safety net for endpoints that refuse listener registration.
            refreshVolumeState()
        }
    }

    // MARK: - 头追空间音频（集成）

    private var currentNodeGain: Float { volumeState.hasVolumeControl ? 1 : volume }

    private func setNodeGain(_ value: Float) {
        playerNode.volume = value
        spatialRenderer.setVolume(value)
    }

    private func pauseTransport() {
        if connectedSpatial { spatialRenderer.pause() } else { playerNode.pause() }
    }

    private func resumeTransport() {
        if connectedSpatial { spatialRenderer.play() } else { playerNode.play() }
    }

    private func stopTransport() {
        nextPreparation?.cancel()
        nextPreparation = nil
        attemptedNext = nil
        queuedDirect = nil
        playerNode.stop()
        spatialRenderer.stop()
    }

    /// 用户参数编辑统一入口：先归一化再写入（触发持久化与必要的重载/实时更新）。
    public func updateSpatialSettings(_ mutate: (inout SpatialSettings) -> Void) {
        var s = spatialSettings
        mutate(&s)
        s.normalize()
        guard s != spatialSettings else { return }
        spatialSettings = s
    }

    public func customRendererBlockers(for value:SpatialSettings) -> [String] {
        var reasons = OfflineHRIRPlayback.blockers(settings:value,
            outputSampleRate:expectedCustomHRIROutputSampleRate, datasetSampleRate:referenceHRIRSampleRate)
        if let track = currentTrack, track.duration > 600 { reasons.append("当前曲目超过自定义双耳的 10 分钟上限") }
        if liveInput.busy { reasons.append("实时输入不支持自定义双耳预渲染") }
        return reasons
    }

    public func customRendererLabel(for value:SpatialSettings) -> String? {
        guard let referenceHRIR, customRendererBlockers(for:value).isEmpty else { return nil }
        if case .brir = referenceHRIR { return "实测 BRIR" }
        return "自定义 HRIR"
    }

    private func spatialChange(_ value:SpatialSettings, from old:SpatialSettings) -> SpatialChange {
        if referenceHRIR != nil {
            let before = OfflineHRIRPlayback.supports(old), after = OfflineHRIRPlayback.supports(value)
            if before != after || (after && (value.sideAzimuthDeg != old.sideAzimuthDeg || value.outputLimiter != old.outputLimiter)) { return .audio }
        }
        return value.change(from:old,accumulating:prefixEnd != nil || isLoading)
    }

    public func changeForDraft(_ value: SpatialSettings) -> SpatialChange {
        spatialChange(value,from:spatialSettings)
    }

    private func applySpatialSettingsChange(from old: SpatialSettings) {
        // The external renderer owns a snapshot. Editing settings must
        // never restart the previously paused library track behind it.
        guard !liveInput.busy else { return }
        let change: SpatialChange = forcePresetReload ? .audio : spatialChange(spatialSettings,from:old)
        let s = spatialSettings
        if !s.enabled { guidanceStatus = ""; rendererNote = "" }
        if !s.enabled || s.layout != .adaptive || s.adaptiveAmbientBlend == 0 || old.layout != s.layout {
            primaryAmbientAudition = .combined
        }
        spatialRenderer.apply(s)
        if s.enabled, s.layout.usesHeadTracking, s.manualYawEnabled {
            spatialRenderer.setManualListener(yawDegrees: s.manualYawDeg)
        } else if !s.enabled || !s.layout.usesHeadTracking || !s.trackingEnabled
            || old.manualYawEnabled || old.trackerSource != s.trackerSource
            || old.trackingEnabled != s.trackingEnabled {
            // Turning tracking off returns to straight ahead rather than
            // freezing the scene at the last (possibly stale) head angle.
            spatialRenderer.resetListener()
            lastPoseYaw = 0; lastPosePitch = 0; lastPoseRoll = 0
            lastTrackedPoseTime=nil
            lastTrackedPosition = .zero
        } else if s.effectiveYawSign != old.effectiveYawSign {
            spatialRenderer.resetListener()
            if let time=lastTrackedPoseTime,ProcessInfo.processInfo.systemUptime-time<0.35 {
                spatialRenderer.ingestPose(yaw:lastPoseYaw,pitch:lastPosePitch,roll:lastPoseRoll,position:lastTrackedPosition)
            }
        }
        configureTrackers()
        phaseBackendTransitionToken += 1
        let transitionToken = phaseBackendTransitionToken
        let wasPhase = old.enabled && !previewingExport && old.usesPhase
        if wasPhase != isHogBypassedForPhase {
            handlePhaseHogBackendTransition(wasPhase: wasPhase, change: change, token: transitionToken)
            updateSpatialStatusText()
            return
        }
        switch change {
        case .live: break
        case .audio: reloadPreservingTransport()
        case .graph:
            // An in-flight DSP job is still valid. Its deferred schedule
            // resolves the current settings when the next prefix arrives.
            connectedFormat = nil
            if let audio = prepared, !isLoading {
                if isPlaying { updateTime() }
                let resume = isPlaying
                rendererNote = ""
                isPlaying = false
                do { try schedule(audio,offset:currentTime,autoplay:resume) }
                catch { errorMessage = error.localizedDescription }
            }
        }
        updateSpatialStatusText()
    }

    private func handlePhaseHogBackendTransition(wasPhase: Bool, change: SpatialChange, token: Int) {
        hogPausedSinceUptime = nil
        hogReleasedOnPause = false
        if !wasPhase {
            // Entering PHASE: release Hog now, then wait deterministically until
            // both system default and nominal clock match the selected target
            // (PHASE's internal engine only reads default output at start).
            let targetRate = (prepared?.buffer.format.sampleRate ?? playbackSampleRate)
            _ = OutputDeviceManager.releaseIfOwned(deviceID: selectedOutputDevice?.id)
            hogReleasedOnPause = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                var stablePolls = 0
                for _ in 0..<30 {
                    if Task.isCancelled || self.phaseBackendTransitionToken != token { return }
                    guard let devID = self.selectedOutputDevice?.id else { return }
                    let info = OutputDeviceManager.deviceInfo(devID)
                    if abs(info.sampleRate - targetRate) > 1 || OutputDeviceManager.defaultOutputDeviceID() != devID {
                        _ = OutputDeviceManager.configure(
                            hogEnabled: false,
                            requestedSampleRate: targetRate,
                            deviceID: devID,
                            allowSampleRateChange: true,
                            syncNominalRateWithoutHog: true
                        )
                        OutputDeviceManager.setDefaultOutputDeviceIfNeeded(devID)
                        stablePolls = 0
                    } else {
                        stablePolls += 1
                        if stablePolls >= 2 { break }
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                guard !Task.isCancelled, self.phaseBackendTransitionToken == token else { return }
                self.outputDevice = self.selectedDeviceInfo()
                if change == .audio || self.isLoading || self.prepared == nil {
                    self.reloadPreservingTransport()
                    self.updateSpatialStatusText()
                    return
                }
                guard let audio = self.prepared, !self.isLoading else { return }
                let offset = self.currentTime
                let resume = self.isPlaying
                if self.engine.isRunning { self.engine.stop() }
                self.connectedFormat = nil
                do {
                    try self.schedule(audio, offset: offset, autoplay: resume)
                    self.isPlaying = resume
                } catch {
                    self.errorMessage = error.localizedDescription
                }
                self.updateSpatialStatusText()
            }
        } else {
            // Leaving PHASE: HRTF HQ binds its AUHAL by device ID directly.
            // Restore Hog immediately if the user's preference enables it.
            if engine.isRunning { engine.stop() }
            connectedFormat = nil
            configureOutputDevice(requestedSampleRate: playbackSampleRate)
            if change == .audio || isLoading || prepared == nil {
                reloadPreservingTransport()
            } else if let audio = prepared {
                let offset = currentTime
                let resume = isPlaying
                do {
                    try schedule(audio, offset: offset, autoplay: resume)
                    isPlaying = resume
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func listeningPreset(name:String) -> ListeningPreset {
        ListeningPreset(name:name,spatial:spatialSettings.withoutYawCalibration(),upsampling:upsamplingEnabled,
                        factor:upsamplingFactor,converter:srcMode,filter:designSpec,
                        normalization:normalizationEnabled,targetLUFS:normalizationTargetLufs,
                        peakProtection:peakProtection,ceilingDB:ceilingDb,
                        filter44k:perFamilyFilterEnabled ? designSpec44 : nil,
                        filter48k:perFamilyFilterEnabled ? designSpec48 : nil)
    }

    public func applyListeningPreset(_ preset: ListeningPreset) throws {
        let value=try preset.validated()
        guard !liveInput.busy && !liveInput.awaitingTapCleanup else {
            throw LiveInputError("请先停止外部输入，再应用整组参数。")
        }
        // All local DSP preferences must be committed before the spatial
        // change can schedule a replacement track. Reload at most once.
        let previous=listeningPreset(name:value.name)
        let reload=previous.upsampling != value.upsampling || previous.factor != value.factor ||
            previous.converter != value.converter || previous.filter != value.filter ||
            previous.filter44k != value.filter44k || previous.filter48k != value.filter48k ||
            previous.normalization != value.normalization || previous.targetLUFS != value.targetLUFS ||
            previous.peakProtection != value.peakProtection || previous.ceilingDB != value.ceilingDB
        upsamplingEnabled=value.upsampling
        upsamplingFactor=value.factor
        srcMode=value.converter
        designSpec=value.filter
        perFamilyFilterEnabled = value.filter44k != nil || value.filter48k != nil
        if let f44 = value.filter44k { designSpec44 = f44.normalized() }
        if let f48 = value.filter48k { designSpec48 = f48.normalized() }
        if value.upsampling && (value.factor == 2 || value.factor == 4) {
            prefersFixed96 = false
        }
        normalizationEnabled=value.normalization
        normalizationTargetLufs=value.targetLUFS
        peakProtection=value.peakProtection
        ceilingDb=value.ceilingDB
        primaryAmbientAudition = .combined
        forcePresetReload=reload
        defer { forcePresetReload=false }
        let spatial=value.spatial.preservingYawCalibration(from:spatialSettings)
        if spatialSettings != spatial { spatialSettings=spatial }
        else if reload { reloadPreservingTransport() }
    }
    private var forcePresetReload=false

    public func applyDSPSettingsToCurrentTrack() {
        reloadPreservingTransport()
    }

    private func reloadPreservingTransport() {
        guard !liveInput.busy else { return }
        guard currentTrack != nil else { return }
        if isLoading {
            // Supersede an in-flight preparation with its intended play/pause
            // state and offset; never schedule stale spatial buffers.
            loadCurrent(autoplay: pendingAutoplay, resumeAt: pendingStartOffset, preservingSession: true)
            return
        }
        guard prepared != nil else { return }
        if isPlaying { updateTime() }
        loadCurrent(autoplay: isPlaying, resumeAt: currentTime, preservingSession: true)
    }

    /// 校准当前头位为正前方（yaw = 0）。
    @discardableResult
    public func calibrateSpatialCenter() -> Bool {
        guard !previewingExport, spatialSettings.enabled, !spatialSettings.usesObjectScene, spatialSettings.layout.usesHeadTracking,
              spatialSettings.trackingEnabled, !spatialSettings.manualYawEnabled else { return false }
        let ok: Bool
        switch spatialSettings.trackerSource {
        case .system: return false
        case .visionCamera: ok = faceTracker.calibrate()
        case .airPodsMotion: ok = headphoneTracker.calibrateZero()
        }
        if ok {
            spatialRenderer.resetListener()
            lastPoseYaw = 0
            lastPosePitch = 0
            lastPoseRoll = 0
            lastTrackedPoseTime=nil
            lastTrackedPosition = .zero
        }
        updateSpatialStatusText()
        return ok
    }

    /// 重置 listener 与校准基线。
    public func resetSpatialListener() {
        spatialRenderer.resetListener()
        faceTracker.resetCalibration()
        headphoneTracker.stop()
        lastTrackerRequest = nil
        lastPoseYaw = 0
        lastPosePitch = 0
        lastPoseRoll = 0
        lastTrackedPoseTime=nil
        lastTrackedPosition = .zero
        if spatialSettings.manualYawEnabled {
            updateSpatialSettings { $0.manualYawDeg = 0 }
        }
        configureTrackers()
        updateSpatialStatusText()
    }

    private func handleTrackedPose(yaw: Double, pitch: Double, roll: Double, position: SIMD3<Float> = .zero,timing:PoseTiming) {
        guard !previewingExport, spatialSettings.enabled, !spatialSettings.usesObjectScene, spatialSettings.layout.usesHeadTracking, spatialSettings.trackingEnabled, !spatialSettings.manualYawEnabled else { return }
        lastPoseYaw = yaw
        lastPosePitch = pitch
        lastPoseRoll = roll
        lastTrackedPosition=position
        lastTrackedPoseTime=ProcessInfo.processInfo.systemUptime
        spatialRenderer.ingestPose(yaw: yaw, pitch: pitch, roll: roll, position: position,timing:timing)
    }

    /// User explicitly confirms the current physical pose is to the right.
    /// Store only a local per-source mapping, never a song-dependent sign.
    @discardableResult public func confirmRightTurnDirection() -> Bool {
        let s=spatialSettings
        guard !liveInput.busy,s.enabled,s.layout.usesHeadTracking,s.trackingEnabled,!s.manualYawEnabled,
              s.trackerSource != .system,let t=lastTrackedPoseTime,
              ProcessInfo.processInfo.systemUptime-t < 0.35,
              let sign=HeadYawCalibration.signForRightTurn(rawYaw:lastPoseYaw) else { return false }
        if s.trackerSource == .visionCamera {
            let snapshot=faceTracker.snapshot
            guard faceTracker.isRunningNow,snapshot.detected,snapshot.yawCueTrusted else { return false }
        } else if !headphoneTracker.isRunning { return false }
        updateSpatialSettings {
            $0.next.setYawOverride(sign == HeadYawCalibration.defaultSign ? nil : sign,for:s.trackerSource)
        }
        return true
    }

    private func configureTrackers(force: Bool = false) {
        let s = spatialSettings
        let config = HeadTrackingConfiguration(settings:s, previewing:previewingExport)
        let request = TrackerRequest(configuration:config,trackReady:config.source != nil && currentTrack != nil,
            cameraAuthorization:config.source == .visionCamera ? AVCaptureDevice.authorizationStatus(for:.video) : nil)
        guard force || request != lastTrackerRequest else { return }
        let previousSource = lastTrackerRequest?.configuration.source
        lastTrackerRequest = request
        // Invalidate pending starts only for a lifecycle transition. Filter
        // changes update the active tracker without resetting its baseline.
        if previousSource != config.source { trackerRequestToken += 1 }
        guard let source = config.source else {
            faceTracker.stop()
            headphoneTracker.stop()
            updateSpatialStatusText()
            return
        }
        switch source {
        case .system:
            stopTrackers()
        case .visionCamera:
            if previousSource != source { headphoneTracker.stop() }
            faceTracker.configure(
                sensitivity: s.sensitivity,
                maxYawDeg: s.maxYawDeg,
                minCutoff: s.oneEuroMinCutoff,
                beta: s.oneEuroBeta,
                derivativeCutoff: s.oneEuroDerivativeCutoff,
                softYawLimit: s.experiments.softYawLimit
            )
            // 权限与启动分开处理：即使还没载入曲目，只要开启了空间音频 + 摄像头追踪，
            // 就主动触发系统授权弹窗；真正启动采集要等有曲目时再做。
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            if status == .notDetermined {
                requestSpatialCameraPermission()
                updateSpatialStatusText()
                return
            }
            guard status == .authorized else {
                trackerRequestToken += 1
                faceTracker.stop()
                updateSpatialStatusText()
                return
            }
            guard currentTrack != nil else {
                trackerRequestToken += 1
                faceTracker.stop()
                updateSpatialStatusText()
                return
            }
            if !faceTracker.isRunningNow {
                trackerRequestToken += 1
                let token = trackerRequestToken
                Task { @MainActor [weak self] in
                    guard let self, self.trackerRequestToken == token else { return }
                    do {
                        try self.faceTracker.start()
                    } catch {
                        self.errorMessage = "摄像头启动失败：\(error.localizedDescription)"
                    }
                    self.updateSpatialStatusText()
                }
            }
        case .airPodsMotion:
            if previousSource != source { faceTracker.stop() }
            guard currentTrack != nil else {
                headphoneTracker.stop()
                updateSpatialStatusText()
                return
            }
            headphoneTracker.configure(
                sensitivity: s.sensitivity,
                maxYawDeg: s.maxYawDeg,
                minCutoff: s.oneEuroMinCutoff,
                beta: s.oneEuroBeta,
                derivativeCutoff: s.oneEuroDerivativeCutoff,
                softYawLimit: s.experiments.softYawLimit
            )
            headphoneTracker.start()
        }
        updateSpatialStatusText()
    }

    private func stopTrackers() {
        lastTrackerRequest = nil
        trackerRequestToken += 1
        faceTracker.stop()
        headphoneTracker.stop()
    }

    /// 主动请求摄像头权限：未决定时弹系统授权框；已拒绝时提示去系统设置。
    public func requestSpatialCameraPermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            errorMessage = nil
            configureTrackers()
            updateSpatialStatusText()
        case .notDetermined:
            guard !cameraPermissionRequestInFlight else { return }
            cameraPermissionRequestInFlight = true
            NSApplication.shared.activate(ignoringOtherApps: true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.faceTracker.requestAccess()
                self.cameraPermissionRequestInFlight = false
                if granted {
                    self.errorMessage = nil
                } else {
                    self.errorMessage = "摄像头权限未授权：请点“打开摄像头设置”，在 隐私与安全性 → 摄像头 中勾选 Jacket，然后完全退出并重开 Jacket。"
                }
                self.configureTrackers()
                self.updateSpatialStatusText()
            }
        case .denied, .restricted:
            errorMessage = "摄像头权限被拒绝：请点“打开摄像头设置”，在 隐私与安全性 → 摄像头 中勾选 Jacket，然后完全退出并重开 Jacket。"
            updateSpatialStatusText()
        @unknown default:
            break
        }
    }

    /// 打开 系统设置 → 隐私与安全性 → 摄像头。
    public func openCameraPrivacySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera"
        ]
        for item in candidates {
            if let url = URL(string: item), NSWorkspace.shared.open(url) { return }
        }
    }

    private func updateSpatialStatusText() {
        let s = spatialSettings
        let authNow = FacePoseTracker.cameraAuthorizationText
        if spatialCameraAuthorizationText != authNow { spatialCameraAuthorizationText = authNow }
        let text: String
        if s.enabled, s.layout.usesHeadTracking, s.trackingEnabled, !s.manualYawEnabled,
           s.trackerSource != .system, spatialRenderer.poseIsStale {
            text = "头动数据中断 · 暂时回到正前方，保留原校准"
        } else if !s.enabled {
            text = "空间音频未启用（立体声直出）"
        } else if !s.layout.usesHeadTracking {
            text = "独立 Crossfeed · 无 HRTF 或头动追踪"
        } else if s.manualYawEnabled {
            text = String(format: "手动 listener yaw %+.0f°（旁路追踪）", s.manualYawDeg)
        } else if !s.trackingEnabled {
            text = "空间音频已启用 · 头追关闭（静态声场）"
        } else {
            switch s.trackerSource {
            case .system:
                text = s.nativeTracking ? "系统自动头追已请求，需兼容 AirPods" : "缺少系统头追签名权限，已固定正前方"
            case .visionCamera:
                let st = faceTracker.snapshot
                let auth = FacePoseTracker.cameraAuthorizationText
                if faceTracker.isRunningNow {
                    text = String(
                        format: "摄像头%@ · %@ · 头部 %@%.0f° · 正前声源相对 %@%.0f° · %@",
                        auth, st.detected ? "已检测人脸":"等待人脸",
                        spatialRenderer.listenerYawDegrees >= 0 ? "右":"左",abs(spatialRenderer.listenerYawDegrees),
                        spatialRenderer.listenerYawDegrees >= 0 ? "左":"右",abs(spatialRenderer.listenerYawDegrees),
                        st.yawFallbackVerified ? "Vision 备用方向已验证":"使用关键点 / 等待备用方向验证"
                    )
                } else if auth == "已授权" {
                    text = currentTrack == nil ? "摄像头已授权 · 播放曲目后启动" : "摄像头已授权 · 等待启动"
                } else if auth == "尚未授权" {
                    text = "摄像头尚未授权 · 点“请求摄像头权限”弹系统授权框"
                } else {
                    text = "摄像头\(auth) · 点“打开摄像头设置”放行 Jacket"
                }
            case .airPodsMotion:
                text = String(
                    format: "%@ · 头部 %@%.0f° · 正前声源相对 %@%.0f°",
                    headphoneTracker.statusText,
                    spatialRenderer.listenerYawDegrees >= 0 ? "右":"左",abs(spatialRenderer.listenerYawDegrees),
                    spatialRenderer.listenerYawDegrees >= 0 ? "左":"右",abs(spatialRenderer.listenerYawDegrees)
                )
            }
        }
        let extra = s.trackingEnabled && s.enabled && !s.manualYawEnabled && s.trackerSource != .system
            ? spatialRenderer.predictionStatus : ""
        let report = extra.isEmpty ? text : text+"\n"+extra
        if spatialStatusText != report { spatialStatusText = report }
    }

    /// 高级设置页/状态栏用的空间链路摘要。
    public var spatialRenderSummary: String {
        if previewingExport { return "双耳 WAV · 直通试听" }
        let s = spatialSettings
        guard s.enabled else { return "空间音频关闭 · 立体声输出" }
        if let prepared, !isLoading {
            return prepared.effectivePath(settings:s,converter:srcMode)
        }
        let state = isLoading ? "正在准备" : (connectedSpatial ? "空间图已连接" : "待播放")
        var parts = [s.sceneTitle, state, String(format: "%.1f kHz", playbackSampleRate / 1000)]
        if s.layout == .crossfeed {
            parts.append("无 HRTF")
        } else {
            if s.layout.hasPointSources { parts.append(String(format: "±%.0f°", s.sideAzimuthDeg)) }
            parts.append(s.effectiveBackend.rawValue)
            if s.layout == .adaptive { parts.append(s.effectiveAmbient.rawValue) }
            if s.effectiveRoomEnabled { parts.append(s.effectiveRoomEngine.rawValue) }
            if s.usesObjectScene { parts.append("R9 动态对象") }
            else if s.usesNextScene { parts.append(String(format:"Next R10 · %.0f%%",s.experiments.nextMix * 100)) }
            else if s.layout == .msThree { parts.append(String(format:"S ×%.2f",s.sideGain)) }
        }
        return parts.joined(separator: " · ")
    }

    private func updateTime() {
        guard isPlaying, prepared != nil else { return }
        if connectedSpatial {
            guard let elapsed = spatialRenderer.currentElapsedSeconds() else { return }
            currentTime = min(duration, max(0, playbackOffset + elapsed))
            return
        }
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else { return }
        let elapsed = Double(playerTime.sampleTime) / playbackSampleRate
        currentTime = min(duration, max(0, playbackOffset + elapsed))
    }
}
