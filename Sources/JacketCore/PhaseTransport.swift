import AVFAudio
import CoreAudio
import Foundation
import PHASE
import simd

/// Real-time binaural transport backed by Apple's `PHASEEngine` and push streams.
///
/// Only used for local playback into the system default output device. Offline
/// rendering (`AVAudioEngine.isInManualRenderingMode`) and continuous external
/// input never instantiate this type; they stay on the HRTF HQ path.
@MainActor
final class PhaseTransport {
    enum TransportError: LocalizedError {
        case emptyBuffer
        case unsupportedChannelCount(Int)
        case pipelineUnavailable
        case missingPushStream(String)
        case engineStartFailed

        var errorDescription: String? {
            switch self {
            case .emptyBuffer: return "PHASE 输入总线为空"
            case .unsupportedChannelCount(let n): return "PHASE 不支持 \(n) 声道总线"
            case .pipelineUnavailable: return "PHASE 空间管道创建失败"
            case .missingPushStream(let id): return "PHASE 推流节点缺失：\(id)"
            case .engineStartFailed: return "PHASE 引擎启动失败"
            }
        }
    }

    private enum PosSpec {
        case frontL, frontR, frontC
        case ambient(Int)
    }

    private struct StreamSlot {
        let node: PHASEPushStreamNode
        let source: PHASESource?
        let posSpec: PosSpec?
        let isFront: Bool
    }

    private let engine: PHASEEngine
    private let listener: PHASEListener
    private let event: PHASESoundEvent
    private let slots: [StreamSlot]
    private let frontCount: Int
    private var pendingFront: [AVAudioPCMBuffer]
    private var pendingAmbient: [AVAudioPCMBuffer]
    private let completion: () -> Void

    private var started = false
    private var paused = false
    private var stopped = false
    private var finished = false
    private var completionFired = false
    private var useEngineClock = false
    private var engineSampleRate: Double = 48_000
    private var startEngineSample: Int64 = 0
    private var pausedSamples: Int64 = 0
    private var pauseBeganSample: Int64?
    private var startUptime: Double = 0
    private var pausedWall: Double = 0
    private var pauseWallBegan: Double?

    init(
        frontBuffers: [AVAudioPCMBuffer],
        ambientBuffers: [AVAudioPCMBuffer],
        settings: SpatialSettings,
        completion: @escaping () -> Void
    ) throws {
        guard !frontBuffers.isEmpty,
              frontBuffers.allSatisfy({ $0.frameLength > 0 }),
              ambientBuffers.allSatisfy({ $0.frameLength > 0 }) else {
            throw TransportError.emptyBuffer
        }
        self.completion = completion

        let engine = PHASEEngine(updateMode: .automatic)
        engine.outputSpatializationMode = .alwaysUseBinaural
        self.engine = engine

        let listener = PHASEListener(engine: engine)
        try engine.rootObject.addChild(listener)
        listener.gain = 1
        self.listener = listener

        let roomOn = settings.effectiveRoomEnabled && settings.sideReverbBlend > 0
        let roomSend = min(1, max(0, settings.sideReverbBlend))
        engine.defaultReverbPreset = roomOn ? Self.reverbPreset(for: settings.erPreset) : .none

        let tree = PHASEContainerNodeDefinition(identifier: "jacket-phase-tree")
        let mixerParams = PHASEMixerParameters()
        let assetID = "jacket-phase-\(UUID().uuidString)"

        var orderedIDs: [String] = []
        var slotPlans: [(source: PHASESource?, posSpec: PosSpec?, isFront: Bool)] = []

        var canonicalFront: [AVAudioPCMBuffer] = []
        for (i, buffer) in frontBuffers.enumerated() {
            let (fmt, _) = try Self.canonicalFormat(for: buffer)
            guard let copy = Self.copySamples(from: buffer, format: fmt) else { throw TransportError.emptyBuffer }
            canonicalFront.append(copy)
            let spec: PosSpec = (frontBuffers.count >= 3 && i == 2) ? .frontC : (i == 0 ? .frontL : .frontR)
            let streamID = "front-\(i)-\(UUID().uuidString.prefix(6))"
            let mixID = "front-mix-\(i)-\(UUID().uuidString.prefix(6))"

            var flags: PHASESpatialPipeline.Flags = [.directPathTransmission]
            if roomOn {
                flags.insert(.earlyReflections)
                if settings.next.lateEnabled { flags.insert(.lateReverb) }
            }
            guard let pipe = PHASESpatialPipeline(flags: flags) else { throw TransportError.pipelineUnavailable }
            if roomOn {
                pipe.entries[.earlyReflections]?.sendLevel = roomSend
                pipe.entries[.lateReverb]?.sendLevel = roomSend
            }
            let mixDef = PHASESpatialMixerDefinition(spatialPipeline: pipe, identifier: mixID)
            let dm = PHASEGeometricSpreadingDistanceModelParameters()
            dm.rolloffFactor = 0
            mixDef.distanceModelParameters = dm

            let source = PHASESource(engine: engine)
            try engine.rootObject.addChild(source)
            source.gain = 1
            Self.setTranslation(Self.frontPosition(for: spec, settings: settings), on: source)

            mixerParams.addSpatialMixerParameters(identifier: mixID, source: source, listener: listener)
            let stDef = PHASEPushStreamNodeDefinition(mixerDefinition: mixDef, format: fmt, identifier: streamID)
            stDef.normalize = false
            stDef.gainMetaParameterDefinition = PHASENumberMetaParameterDefinition(value: 1.0, minimum: 0.0, maximum: 1.0, identifier: "\(streamID)-gain")
            tree.addSubtree(stDef)
            orderedIDs.append(streamID)
            slotPlans.append((source, spec, true))
        }

        var canonicalAmbient: [AVAudioPCMBuffer] = []
        var monoAmbientIndex = 0
        for (j, buffer) in ambientBuffers.enumerated() {
            let (fmt, layout) = try Self.canonicalFormat(for: buffer)
            guard let copy = Self.copySamples(from: buffer, format: fmt) else { throw TransportError.emptyBuffer }
            canonicalAmbient.append(copy)
            let streamID = "amb-\(j)-\(UUID().uuidString.prefix(6))"
            let mixID = "amb-mix-\(j)-\(UUID().uuidString.prefix(6))"

            if Int(fmt.channelCount) == 1 {
                let spec = PosSpec.ambient(monoAmbientIndex)
                monoAmbientIndex += 1
                guard let pipe = PHASESpatialPipeline(flags: [.directPathTransmission]) else {
                    throw TransportError.pipelineUnavailable
                }
                let mixDef = PHASESpatialMixerDefinition(spatialPipeline: pipe, identifier: mixID)
                let dm = PHASEGeometricSpreadingDistanceModelParameters()
                dm.rolloffFactor = 0
                mixDef.distanceModelParameters = dm

                let source = PHASESource(engine: engine)
                try engine.rootObject.addChild(source)
                source.gain = 1
                Self.setTranslation(Self.ambientPosition(for: spec, settings: settings), on: source)

                mixerParams.addSpatialMixerParameters(identifier: mixID, source: source, listener: listener)
                let stDef = PHASEPushStreamNodeDefinition(mixerDefinition: mixDef, format: fmt, identifier: streamID)
                stDef.normalize = false
                stDef.gainMetaParameterDefinition = PHASENumberMetaParameterDefinition(value: 1.0, minimum: 0.0, maximum: 1.0, identifier: "\(streamID)-gain")
                tree.addSubtree(stDef)
                slotPlans.append((source, spec, false))
            } else {
                let ambDef = PHASEAmbientMixerDefinition(
                    channelLayout: layout,
                    orientation: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)),
                    identifier: mixID
                )
                mixerParams.addAmbientMixerParameters(identifier: mixID, listener: listener)
                let stDef = PHASEPushStreamNodeDefinition(mixerDefinition: ambDef, format: fmt, identifier: streamID)
                stDef.normalize = false
                stDef.gainMetaParameterDefinition = PHASENumberMetaParameterDefinition(value: 1.0, minimum: 0.0, maximum: 1.0, identifier: "\(streamID)-gain")
                tree.addSubtree(stDef)
                slotPlans.append((nil, nil, false))
            }
            orderedIDs.append(streamID)
        }

        _ = try engine.assetRegistry.registerSoundEventAsset(rootNode: tree, identifier: assetID)
        let event = try PHASESoundEvent(engine: engine, assetIdentifier: assetID, mixerParameters: mixerParams)
        self.event = event

        var builtSlots: [StreamSlot] = []
        for (i, plan) in slotPlans.enumerated() {
            let id = orderedIDs[i]
            guard let node = event.pushStreamNodes[id] else { throw TransportError.missingPushStream(id) }
            builtSlots.append(StreamSlot(node: node, source: plan.source, posSpec: plan.posSpec, isFront: plan.isFront))
        }
        self.slots = builtSlots
        self.frontCount = canonicalFront.count
        self.pendingFront = canonicalFront
        self.pendingAmbient = canonicalAmbient

        try engine.start()
        event.prepare(completion: nil)
        applyHeadTracking(settings)
    }

    var isPlaying: Bool {
        !stopped && !finished && started && !paused && event.renderingState == .started
    }

    var elapsed: Double {
        guard started, !stopped else { return 0 }
        if useEngineClock {
            let now = pauseBeganSample ?? currentEngineSample()
            let played = now - startEngineSample - pausedSamples
            return max(0, Double(played) / engineSampleRate)
        }
        let now = pauseWallBegan ?? ProcessInfo.processInfo.systemUptime
        return max(0, now - startUptime - pausedWall)
    }

    func play() {
        guard !stopped, !finished else { return }
        if !started {
            for i in 0..<min(frontCount, slots.count) where i < pendingFront.count {
                slots[i].node.scheduleBuffer(buffer: pendingFront[i])
            }
            for j in 0..<pendingAmbient.count where frontCount + j < slots.count {
                slots[frontCount + j].node.scheduleBuffer(buffer: pendingAmbient[j])
            }
            pendingFront.removeAll()
            pendingAmbient.removeAll()

            // Short trailing silence on one stream guarantees every equal-length
            // stream has finished rendering before the single completion fires.
            if let fmt = slots.first?.node.format,
               let tail = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount((0.05 * fmt.sampleRate).rounded())) {
                tail.frameLength = AVAudioFrameCount((0.05 * fmt.sampleRate).rounded())
                if let d = tail.floatChannelData {
                    for c in 0..<Int(fmt.channelCount) { memset(d[c], 0, Int(tail.frameLength) * MemoryLayout<Float>.size) }
                }
                slots[0].node.scheduleBuffer(buffer: tail, completionCallbackType: .dataRendered, completionHandler: { [weak self] cbType in
                    Task { @MainActor in self?.handleTailCallback(cbType) }
                })
            }

            if #available(macOS 26.0, *), let lrt = engine.lastRenderTime, lrt.sampleRate > 0 {
                engineSampleRate = lrt.sampleRate
                useEngineClock = true
                startEngineSample = lrt.sampleTime + Int64((0.06 * lrt.sampleRate).rounded())
                event.start(at: AVAudioTime(sampleTime: startEngineSample, atRate: lrt.sampleRate), completion: nil)
            } else {
                engineSampleRate = 48_000
                useEngineClock = false
                startUptime = ProcessInfo.processInfo.systemUptime
                event.start(completion: nil)
            }
            started = true
            paused = false
            applyAuditionGains(front: lastFrontGain, rear: lastRearGain, duration: 0.001)
        } else if paused {
            if useEngineClock {
                let now = currentEngineSample()
                if let began = pauseBeganSample { pausedSamples += max(0, now - began) }
                pauseBeganSample = nil
            } else {
                if let began = pauseWallBegan { pausedWall += max(0, ProcessInfo.processInfo.systemUptime - began) }
                pauseWallBegan = nil
            }
            paused = false
            if #available(macOS 26.0, *) {
                event.resume(at: nil)
            } else {
                event.resume()
            }
        }
    }

    func pause() {
        guard started, !paused, !stopped, !finished else { return }
        if useEngineClock {
            pauseBeganSample = currentEngineSample()
        } else {
            pauseWallBegan = ProcessInfo.processInfo.systemUptime
        }
        paused = true
        event.pause()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        finished = true
        pendingFront.removeAll()
        pendingAmbient.removeAll()
        event.stopAndInvalidate()
        engine.stop()
    }

    func audition(_ selection: PrimaryAmbientAudition) {
        let f: Double = selection == .ambient ? 0 : 1
        let r: Double = selection == .primary ? 0 : 1
        applyAuditionGains(front: f, rear: r, duration: 0.03)
    }

    private var lastFrontGain: Double = 1
    private var lastRearGain: Double = 1

    private func applyAuditionGains(front: Double, rear: Double, duration: Double) {
        lastFrontGain = front
        lastRearGain = rear
        for slot in slots {
            let target = slot.isFront ? front : rear
            if let meta = slot.node.gainMetaParameter {
                meta.fade(value: target, duration: duration)
            } else if let source = slot.source {
                source.gain = target
            }
        }
    }

    func setGain(_ gain: Float) {
        listener.gain = min(1, max(0, Double(gain)))
    }

    func applyLiveSettings(_ settings: SpatialSettings) {
        applyHeadTracking(settings)
        let roomOn = settings.effectiveRoomEnabled && settings.sideReverbBlend > 0
        engine.defaultReverbPreset = roomOn ? Self.reverbPreset(for: settings.erPreset) : .none
        for slot in slots {
            if let source = slot.source, let spec = slot.posSpec {
                let p: SIMD3<Float>
                switch spec {
                case .frontL, .frontR, .frontC: p = Self.frontPosition(for: spec, settings: settings)
                case .ambient: p = Self.ambientPosition(for: spec, settings: settings)
                }
                Self.setTranslation(p, on: source)
            }
        }
    }

    func pose(_ yawDeg: Double, _ pitchDeg: Double, _ rollDeg: Double, position: SIMD3<Float>) {
        if #available(macOS 15.0, *), listener.automaticHeadTrackingFlags.contains(.orientation) { return }
        let k = Float.pi / 180
        let qYaw = simd_quatf(angle: -Float(yawDeg) * k, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: Float(pitchDeg) * k, axis: SIMD3<Float>(1, 0, 0))
        let qRoll = simd_quatf(angle: -Float(rollDeg) * k, axis: SIMD3<Float>(0, 0, 1))
        var m = simd_float4x4(qYaw * qPitch * qRoll)
        m.columns.3 = SIMD4<Float>(position.x, position.y, position.z, 1)
        listener.transform = m
    }

    private func applyHeadTracking(_ settings: SpatialSettings) {
        if #available(macOS 15.0, *) {
            listener.automaticHeadTrackingFlags = settings.nativeTracking ? [.orientation] : []
        }
    }

    private func handleTailCallback(_ cbType: PHASEPushStreamCompletionCallbackCondition) {
        guard cbType == .dataRendered, !stopped, !finished, !completionFired else { return }
        finished = true
        completionFired = true
        completion()
    }

    private func currentEngineSample() -> Int64 {
        if #available(macOS 26.0, *), let lrt = engine.lastRenderTime, lrt.sampleRate > 0 {
            return lrt.sampleTime
        }
        return Int64((ProcessInfo.processInfo.systemUptime - startUptime - pausedWall) * engineSampleRate)
    }

    private static func canonicalFormat(for buffer: AVAudioPCMBuffer) throws -> (AVAudioFormat, AVAudioChannelLayout) {
        let ch = Int(buffer.format.channelCount)
        guard buffer.format.commonFormat == .pcmFormatFloat32, !buffer.format.isInterleaved else {
            throw TransportError.unsupportedChannelCount(ch)
        }
        let tag: AudioChannelLayoutTag
        switch ch {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 4: tag = kAudioChannelLayoutTag_Quadraphonic
        default: throw TransportError.unsupportedChannelCount(ch)
        }
        guard let layout = AVAudioChannelLayout(layoutTag: tag) else {
            throw TransportError.unsupportedChannelCount(ch)
        }
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, interleaved: false, channelLayout: layout)
        return (fmt, layout)
    }

    private static func copySamples(from src: AVAudioPCMBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let dst = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: src.frameLength),
              let s = src.floatChannelData, let d = dst.floatChannelData else { return nil }
        let n = Int(src.frameLength)
        let ch = Int(format.channelCount)
        guard ch == Int(src.format.channelCount) else { return nil }
        for c in 0..<ch {
            memcpy(d[c], s[c], n * MemoryLayout<Float>.size)
        }
        dst.frameLength = src.frameLength
        return dst
    }

    private static func frontPosition(for spec: PosSpec, settings s: SpatialSettings) -> SIMD3<Float> {
        let sR = Float(s.speakerRadiusMeters * s.sideDistanceFactor)
        let sY = Float(s.sideElevationMeters)
        let az = Float(s.frontAngle) * Float.pi / 180
        switch spec {
        case .frontC:
            return SIMD3<Float>(0, sY, -sR)
        case .frontL:
            return SIMD3<Float>(-sin(az) * sR, sY, -cos(az) * sR)
        case .frontR:
            return SIMD3<Float>(sin(az) * sR, sY, -cos(az) * sR)
        case .ambient:
            return .zero
        }
    }

    private static func ambientPosition(for spec: PosSpec, settings s: SpatialSettings) -> SIMD3<Float> {
        guard case .ambient(let i) = spec else { return .zero }
        let sR = Float(s.speakerRadiusMeters * s.sideDistanceFactor)
        let sY = Float(s.sideElevationMeters)
        let angle = Float(s.ambientPointAzimuth(i)) * Float.pi / 180
        return SIMD3<Float>(sin(angle) * sR, sY, -cos(angle) * sR)
    }

    private static func setTranslation(_ p: SIMD3<Float>, on object: PHASEObject) {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(p.x, p.y, p.z, 1)
        object.transform = m
    }

    private static func reverbPreset(for preset: SpatialReverbPreset) -> PHASEReverbPreset {
        switch preset {
        case .smallRoom: return .smallRoom
        case .mediumRoom: return .mediumRoom
        case .largeRoom: return .largeRoom
        case .mediumHall: return .mediumHall
        case .largeHall: return .largeHall
        case .plate, .mediumChamber: return .mediumChamber
        case .largeChamber: return .largeChamber
        case .cathedral: return .cathedral
        case .largeRoom2: return .largeRoom2
        case .mediumHall2: return .mediumHall2
        case .mediumHall3: return .mediumHall3
        case .largeHall2: return .largeHall2
        }
    }
}
