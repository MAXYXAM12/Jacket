import AVFAudio
import Foundation
import PHASE
import simd

/// One container starts all streams together. No PHASE signal is fed to
/// AVAudioEnvironmentNode. Keep the AV graph parked for start failures.
@MainActor
final class PhaseTransport {
    private let engine: PHASEEngine
    private let listener: PHASEListener
    private let event: PHASESoundEvent
    private let sources: [PHASESource]
    private var playingSince: TimeInterval?
    private var accumulated = 0.0
    private var started = false
    private var valid = true
    private var finished = false
    private var failure: (() -> Void)?
    private var sourceGain = 1.0
    private var selection: PrimaryAmbientAudition = .combined

    init(buffers: [AVAudioPCMBuffer], settings s: SpatialSettings,
         completion: @escaping () -> Void, onFailure: @escaping () -> Void) throws {
        let e = PHASEEngine(updateMode: .automatic)
        engine = e
        e.outputSpatializationMode = .alwaysUseBinaural
        let ear = PHASEListener(engine: e)
        listener = ear
        try e.rootObject.addChild(ear)
        if s.effectiveRoomEnabled {
            switch s.erPreset.canonical {
            case .smallRoom: e.defaultReverbPreset = .smallRoom
            case .largeRoom: e.defaultReverbPreset = .largeRoom
            case .mediumHall: e.defaultReverbPreset = .mediumHall
            case .largeHall: e.defaultReverbPreset = .largeHall
            case .cathedral: e.defaultReverbPreset = .cathedral
            default: e.defaultReverbPreset = .mediumRoom
            }
        }
        let tree = PHASEContainerNodeDefinition(identifier:"scene")
        let parameters = PHASEMixerParameters()
        var emitters: [PHASESource] = []
        for (i, buffer) in buffers.enumerated() {
            let room = i < 2 && s.effectiveRoomEnabled
            var flags: PHASESpatialPipeline.Flags = [.directPathTransmission]
            if room && s.usesEarlyRoomStage { flags.insert(.earlyReflections) }
            if room && s.usesLateRoomStage { flags.insert(.lateReverb) }
            guard let pipeline = PHASESpatialPipeline(flags: flags) else { throw Fault.pipeline }
            pipeline.entries[.earlyReflections]?.sendLevel = s.sideReverbBlend * pow(10,s.earlyLevelDb/20)
            pipeline.entries[.lateReverb]?.sendLevel = s.sideReverbBlend * pow(10,s.lateLevelDb/20)
            let mixer = PHASESpatialMixerDefinition(spatialPipeline:pipeline,identifier:"mix\(i)")
            let emitter = PHASESource(engine:e)
            try e.rootObject.addChild(emitter)
            emitters.append(emitter)
            parameters.addSpatialMixerParameters(identifier:"mix\(i)",source:emitter,listener:ear)
            let stream = PHASEPushStreamNodeDefinition(mixerDefinition:mixer,format:buffer.format,identifier:"pcm\(i)")
            stream.normalize = false
            tree.addSubtree(stream)
        }
        sources = emitters
        _ = try e.assetRegistry.registerSoundEventAsset(rootNode:tree, identifier:"music")
        event = try PHASESoundEvent(engine:e, assetIdentifier:"music", mixerParameters:parameters)
        failure = onFailure
        try e.start()
        guard !buffers.isEmpty, event.pushStreamNodes.count == buffers.count else { e.stop(); throw Fault.stream }
        for (i, buffer) in buffers.enumerated() {
            guard let node = event.pushStreamNodes["pcm\(i)"] else { e.stop(); throw Fault.stream }
            if i == 0 {
                node.scheduleBuffer(buffer:buffer, completionCallbackType:.dataRendered) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.valid, !self.finished else { return }
                        self.finished = true
                        completion()
                    }
                }
            } else { node.scheduleBuffer(buffer:buffer) }
        }
        apply(s)
    }
    enum Fault: Error { case pipeline, stream }

    func apply(_ s: SpatialSettings) {
        if #available(macOS 15, *) {
            listener.automaticHeadTrackingFlags = s.nativeTracking ? [.orientation] : []
        }
        let radius = s.speakerRadiusMeters * s.sideDistanceFactor
        let distance = hypot(radius,s.sideElevationMeters)
        sourceGain = s.distanceReferenceMeters / (s.distanceReferenceMeters +
                    s.distanceRolloffFactor * max(0,distance-s.distanceReferenceMeters))
        for (i, source) in sources.enumerated() {
            var transform = matrix_identity_float4x4
            transform.columns.3 = s.phaseSourceTranslation(index: i)
            source.transform = transform
        }
        audition(selection)
    }
    func pose(_ o: AVAudio3DAngularOrientation, _ p: AVAudio3DPoint) {
        let k: Float = .pi/180
        let y = simd_quatf(angle:-o.yaw*k,axis:[0,1,0])
        let x = simd_quatf(angle:o.pitch*k,axis:[1,0,0])
        let z = simd_quatf(angle:-o.roll*k,axis:[0,0,1])
        var m = simd_float4x4(y*x*z)
        m.columns.3 = SIMD4(p.x,p.y,p.z,1)
        listener.transform = m
    }
    func setGain(_ gain: Float) { listener.gain = Double(gain) }
    func audition(_ value: PrimaryAmbientAudition) {
        selection = value
        for (i, source) in sources.enumerated() {
            let muted = sources.count > 2 && (i<2 ? value == .ambient : value == .primary)
            source.gain = muted ? 0 : sourceGain
        }
    }
    var isPlaying: Bool { playingSince != nil }
    var elapsed: Double {
        accumulated + (playingSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
    }
    func play() {
        guard playingSince == nil, valid else { return }
        playingSince = ProcessInfo.processInfo.systemUptime
        if started { event.resume(); return }
        started = true
        event.start { [weak self] reason in
            guard reason == .failure else { return }
            Task { @MainActor [weak self] in
                guard let self, self.valid else { return }
                let restore = self.failure
                self.stop()
                restore?()
            }
        }
    }
    func pause() {
        guard playingSince != nil else { return }
        accumulated = elapsed; playingSince = nil
        event.pause()
    }
    func stop() {
        valid = false
        failure = nil
        event.stopAndInvalidate()
        engine.stop()
    }
}

extension SpatialSettings {
    /// The actual PHASE transform column, kept independent of an audio device
    /// so the signed front and rear positions can be regression tested.
    @_spi(Validation) public func phaseSourceTranslation(index: Int) -> SIMD4<Float> {
        let degrees = index < 2 ? (index == 0 ? -frontAngle : frontAngle) : ambientPointAzimuth(index - 2)
        let angle = degrees * .pi / 180
        let radius = speakerRadiusMeters * sideDistanceFactor
        return SIMD4(Float(sin(angle) * radius), Float(sideElevationMeters), Float(-cos(angle) * radius), 1)
    }
}
