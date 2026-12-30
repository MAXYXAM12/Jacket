import AVFAudio
import Foundation
import QuartzCore
import Darwin

/// 实时空间渲染节点组：在 Jacket 现有的同一台 `AVAudioEngine` 里管理
/// `三路/两路 mono player（或 stereo 环境床 player）→ AVAudioEnvironmentNode → mainMixerNode`。
///
/// 不拥有 engine、不碰 outputNode（outputNode 只有 1 个输入总线，统一由 mainMixerNode 进）。
@MainActor
public final class SpatialRenderer {

    private let engine: AVAudioEngine
    private var environment: AVAudioEnvironmentNode?
    private let centerPlayer = AVAudioPlayerNode()
    private let leftPlayer = AVAudioPlayerNode()
    private let rightPlayer = AVAudioPlayerNode()
    private let bedPlayer = AVAudioPlayerNode()

    private var ambientNodes: [AVAudioPlayerNode] = []
    private var filters = [AVAudioNode]()
    private var latePlayer: AVAudioPlayerNode?
    private var latePoints = [AVAudioPlayerNode]()
    private var rays: [(player: AVAudioPlayerNode, mixer: AVAudioMixerNode?, side: Int, path: ImageSourceRoom.Reflection)] = []
    private var stereoBedMode = false
    private var limiter: AVAudioUnitEffect?
    private var phase: PhaseTransport?
    public var phaseActive: Bool { phase != nil }
    private var transportWantsPlay = false
    private var extraNodes: [AVAudioPlayerNode] = []
    private var route: AmbientRoute = .quad
    private var lastPreset: SpatialReverbPreset?
    public var onNote: ((String) -> Void)?
    private var connectedLayout: SpatialLayout?
    private(set) var hasIndependentCenter = false
    var hasFiveDirections: Bool { false }
    private var inner: [AVAudioPlayerNode] = []
    private var frontCount: Int { hasIndependentCenter ? 3 + inner.count : 2 }
    /// Internal read-only node counts for offline basis diagnostics (same
    /// module scope as `graphEvidence`).
    var topologyCounts: (front: Int, ambientPoints: Int, mirrors: Int, latePoints: Int) {
        (frontCount, ambientNodes.count, rays.count, latePoints.count)
    }
    private var activeClockNode: AVAudioPlayerNode?
    private var currentSettings = SpatialSettings()
    private var volume: Float = 1
    private var auditionFade: Task<Void,Never>?
    private var frontMix: Float = 1, rearMix: Float = 1
    private var adaptiveAudition: PrimaryAmbientAudition = .combined

    private var smoothedYaw: Float = 0
    private var smoothedPitch: Float = 0
    private var smoothedRoll: Float = 0
    private var hasListenerState = false
    private var lastPoseTime: Double?
    private var poseTimer: Timer?
    private var cameraTarget = SIMD3<Float>.zero
    private var cameraPosition = SIMD3<Float>.zero
    private var lastCameraUpdate = 0.0
    private var prediction=HeadPrediction()
    private var cameraMeasuredYaw: Float=0
    private var nextLatencyRead=0.0
    private var outputLag=0.0
    public private(set) var predictionStatus=""

    public private(set) var isConnected = false
    public var connectedLayout_: SpatialLayout? { connectedLayout }
    public var listenerYawDegrees: Float { smoothedYaw }
    public var listenerOrientation: AVAudio3DAngularOrientation {
        AVAudio3DAngularOrientation(yaw: smoothedYaw, pitch: smoothedPitch, roll: smoothedRoll)
    }

    public init(engine: AVAudioEngine) {
        self.engine = engine
        for node in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] as [AVAudioNode] {
            engine.attach(node)
        }
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] {
            player.sourceMode = .pointSource
            player.reverbBlend = 0
            player.volume = 1
        }
        currentSettings = SpatialSettings()
    }

    // MARK: - 图连接

    /// 连接空间分支。`outputFormat` 为升频后 stereo Float32（设备同速率）。
    /// 调用前 engine 必须处于停止状态，且旧连接已全部断开。
    /// Report graph connection failures to the settings UI on SDKs which
    /// expose the throwing graph API.
    private func link(_ from: AVAudioNode, _ to: AVAudioNode, _ format: AVAudioFormat) throws {
        if #available(macOS 27, *) {
            // `connectNode(_:to:format:)` was introduced in the macOS 27 SDK even though a
            // Swift 6.4 compiler can build against SDK 26.5. Invoke the underlying Objective-C
            // method via IMP so SDK 26.5 builds keep throwing-error reporting on macOS 27.
            let selector = NSSelectorFromString("connect:to:format:error:")
            if engine.responds(to: selector),
               let method = class_getInstanceMethod(object_getClass(engine) ?? AVAudioEngine.self, selector) {
                let implementation = method_getImplementation(method)
                typealias ConnectIMP = @convention(c) (AnyObject, Selector, AVAudioNode, AVAudioNode, AVAudioFormat?, UnsafeMutablePointer<NSError?>) -> Bool
                let call = unsafeBitCast(implementation, to: ConnectIMP.self)
                var error: NSError?
                let ok = withUnsafeMutablePointer(to: &error) { ptr in
                    call(engine, selector, from, to, format, ptr)
                }
                if ok { return }
                throw error ?? AudioPipelineError.conversionFailed("空间分支连接失败")
            }
        }
        engine.connect(from,to:to,format:format)
    }

    public func connect(layout: SpatialLayout, outputFormat: AVAudioFormat, stereoBed: Bool = false) throws {
        disconnect()
        stereoBedMode = stereoBed
        connectedLayout = layout
        defer { if !isConnected { disconnect() } }
        if layout == .crossfeed {
            bedPlayer.sourceMode = .bypass
            try link(bedPlayer, engine.mainMixerNode, outputFormat)
            isConnected = true
            apply(currentSettings)
            return
        }
        guard AppleCapabilities.spatialMixer else {
            throw AudioPipelineError.conversionFailed("当前系统环境未提供 Apple 空间混音组件。可选择立体声直通或 Crossfeed。")
        }
        if environment == nil {
            let node = AVAudioEnvironmentNode()
            engine.attach(node)
            node.reverbParameters.enable = false
            node.volume = 1
            node.outputVolume = 1
            environment = node
        }
        guard let environment else { throw AudioPipelineError.invalidSource }
        if currentSettings.outputLimiter {
            guard AppleCapabilities.limiter else {
                throw AudioPipelineError.conversionFailed("找不到 Apple Peak Limiter，请在空间设置中关闭限幅。")
            }
            let effect = AVAudioUnitEffect(audioComponentDescription:AppleCapabilities.limiterComponent)
            limiter = effect
            engine.attach(effect)
            try link(environment,effect,outputFormat)
            try link(effect,engine.mainMixerNode,outputFormat)
        } else {
            try link(environment,engine.mainMixerNode,outputFormat)
        }

        environment.outputType = .headphones
        if #available(macOS 15.0, *) {
            environment.isListenerHeadTrackingEnabled = false
        }

        let s = currentSettings
        hasIndependentCenter = layout == .adaptive && s.usesIndependentCenter && !stereoBed
        route = layout == .adaptive ? s.effectiveAmbient : .points
        let algorithm: AVAudio3DMixingRenderingAlgorithm = .HRTFHQ
        environment.renderingAlgorithm = algorithm
        guard let mono = monoFormat(for:outputFormat.sampleRate) else { throw AudioPipelineError.invalidSource }
        func point(_ player: AVAudioPlayerNode) throws {
            try link(player, environment, mono)
            player.sourceMode = .pointSource
            player.renderingAlgorithm = algorithm
            player.reverbBlend = 0
        }
        func extra() throws -> AVAudioPlayerNode {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            extraNodes.append(node)
            try point(node)
            return node
        }
        if layout.hasPointSources {
            if layout == .msThree || hasIndependentCenter { try point(centerPlayer) }
            try point(leftPlayer); try point(rightPlayer)
        }
        if stereoBed {
            try link(bedPlayer, environment, outputFormat)
            bedPlayer.sourceMode = .ambienceBed
            bedPlayer.renderingAlgorithm = algorithm
        } else if layout == .adaptive {
            if route == .points || route == .diffuse {
                ambientNodes = try (0..<(route == .points ? 2 : 4)).map { _ in try extra() }
            } else {
                let format = route == .quad ? SpatialScene.quadFormat(outputFormat.sampleRate) : outputFormat
                try link(bedPlayer, environment, format)
                bedPlayer.sourceMode = .ambienceBed
                bedPlayer.renderingAlgorithm = algorithm
            }
        }
        if s.usesCalibratedRoom && s.next.lateEnabled && s.next.fdnEnabled {
            latePoints = try (0..<8).map { _ in try extra() }
        } else if s.usesCalibratedRoom && s.next.lateEnabled {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            extraNodes.append(node)
            latePlayer = node
            try link(node,environment,outputFormat)
            node.sourceMode = .ambienceBed
            node.renderingAlgorithm = algorithm
            node.reverbBlend = 0
        }
        if s.usesCalibratedRoom {
            for side in 0..<frontCount {
                for path in SpatialScene.reflections(s, side: side) {
                    let player = AVAudioPlayerNode()
                    engine.attach(player)
                    extraNodes.append(player)
                    let eq = DirectionalRoom.makeEQ(path, rate: outputFormat.sampleRate)
                    let mix = AVAudioMixerNode()
                    engine.attach(eq); engine.attach(mix)
                    filters.append(eq); filters.append(mix)
                    try link(player, eq, mono)
                    try link(eq, mix, mono)
                    try link(mix, environment, mono)
                    mix.sourceMode = .pointSource
                    mix.renderingAlgorithm = algorithm
                    mix.reverbBlend = 0
                    rays.append((player, mix, side, path))
                }
            }
        }
        lastPreset = nil
        isConnected = true
        apply(currentSettings)
    }

    /// 断开所有空间节点的输出连接（不影响其它节点）。
    public func disconnect() {
        endCameraInterpolation()
        phase?.stop()
        phase = nil
        transportWantsPlay = false
        for node in extraNodes {
            node.stop()
            engine.disconnectNodeOutput(node)
            engine.detach(node)
        }
        inner.removeAll()
        extraNodes.removeAll()
        latePlayer = nil
        latePoints.removeAll()
        for node in filters {
            engine.disconnectNodeOutput(node)
            engine.detach(node)
        }
        filters.removeAll()
        ambientNodes.removeAll()
        rays.removeAll()
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] {
            player.stop()
            engine.disconnectNodeOutput(player)
        }
        if let environment { engine.disconnectNodeOutput(environment) }
        if let limiter {
            engine.disconnectNodeOutput(limiter)
            engine.detach(limiter)
            self.limiter = nil
        }
        hasIndependentCenter = false
        connectedLayout = nil
        activeClockNode = nil
        isConnected = false
        stereoBedMode = false
    }

    private func monoFormat(for rate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
    }

    // MARK: - 参数应用（实时）

    /// 应用全部实时参数（几何位置、距离衰减、混响、各源 reverbBlend、音量）。
    public func apply(_ settings: SpatialSettings) {
        if currentSettings.next.predictionMS != settings.next.predictionMS {
            resetPrediction()
        }
        currentSettings = settings
        if #available(macOS 15, *) {
            environment?.isListenerHeadTrackingEnabled = settings.nativeTracking
        }
        if !settings.next.translation || !settings.trackingEnabled || settings.manualYawEnabled || settings.trackerSource != .visionCamera {
            setTranslation(.zero)
        }
        applyGeometry(settings)
        applyDistance(settings)
        applyReverb(settings)
        applyOutputGain()
        if !settings.usesPhase, let oldPhase = phase {
            oldPhase.stop()
            phase = nil
        }
        phase?.applyLiveSettings(settings)
    }

    private func applyGeometry(_ s: SpatialSettings) {
        let radius = Float(s.speakerRadiusMeters)
        let azimuth = s.frontAngle
        let az = Float(azimuth) * Float.pi / 180
        let cY = Float(s.centerElevationMeters)
        let sY = Float(s.sideElevationMeters)
        let cR = radius * Float(s.centerDistanceFactor)
        let sR = radius * Float(s.sideDistanceFactor)

        centerPlayer.position = hasIndependentCenter
            ? AVAudio3DPoint(x:0,y:sY,z:-sR)
            : AVAudio3DPoint(x:0,y:cY,z:-cR)
        leftPlayer.position = AVAudio3DPoint(x: -sin(az) * sR, y: sY, z: -cos(az) * sR)
        rightPlayer.position = AVAudio3DPoint(x: sin(az) * sR, y: sY, z: -cos(az) * sR)
        for (i,node) in inner.enumerated() {
            node.position = AVAudio3DPoint(x:(i == 0 ? -1 : 1)*sin(az/2)*sR,y:sY,z:-cos(az/2)*sR)
        }
        for (i,node) in latePoints.enumerated() {
            let angle=Float(DiffuseFDN.Multiband.angles[i])*Float.pi/180
            let r=Float(s.distanceReferenceMeters)
            let h:Float=(i/2)%2==0 ? 0.25 : -0.25
            node.position=AVAudio3DPoint(x:sin(angle)*r*sqrt(1-h*h),y:h*r,z:-cos(angle)*r*sqrt(1-h*h))
        }
        for (i,node) in ambientNodes.enumerated() {
            let angle = Float(s.ambientPointAzimuth(i)) * .pi/180
            node.position = AVAudio3DPoint(x:sin(angle)*sR,y:sY,z:-cos(angle)*sR)
        }
        for ray in rays {
            let v = ray.path.direction * (ray.mixer == nil ? s.distanceReferenceMeters : DirectionalRoom.directRadius(s))
            let position = AVAudio3DPoint(x:Float(v.x),y:Float(v.y),z:Float(v.z))
            if let mixer = ray.mixer { mixer.position = position }
            else { ray.player.position = position }
        }

        // 侧声道声像（直放布局的左右互换由缓冲顺序决定，这里不需要 pan）
        centerPlayer.pan = 0
    }

    private func applyDistance(_ s: SpatialSettings) {
        guard let params = environment?.distanceAttenuationParameters else { return }
        params.distanceAttenuationModel = .inverse
        params.referenceDistance = Float(s.distanceReferenceMeters)
        params.rolloffFactor = Float(s.distanceRolloffFactor)
    }

    private func applyReverb(_ s: SpatialSettings) {
        let enabled = s.usesLateRoomStage && !s.usesCalibratedRoom && !s.usesPhase
        guard let reverb = environment?.reverbParameters else { return }
        if enabled && lastPreset != s.erPreset {
            reverb.loadFactoryReverbPreset(s.erPreset.nativePreset)
            lastPreset = s.erPreset
        }
        reverb.enable = enabled
        if enabled { reverb.level = Float(s.lateLevelDb) }
        let send = enabled ? Float(s.sideReverbBlend) : 0
        centerPlayer.reverbBlend = hasIndependentCenter ? send : (enabled ? Float(s.centerReverbBlend) : 0)
        for node in inner { node.reverbBlend = send }
        leftPlayer.reverbBlend = send
        rightPlayer.reverbBlend = send
        bedPlayer.reverbBlend = 0
    }

    /// Actual graph topology, not the requested preference. Apple does not
    /// expose the impulse response or PCM between its internal spatial nodes.
    var graphEvidence: String {
        guard isConnected, let layout = connectedLayout else { return "未连接" }
        if phase != nil { return "PHASE · 实时双耳渲染 · 系统默认输出" }
        if layout == .crossfeed { return "双声道 Crossfeed · 无 HRTF" }
        let renderer = environment?.renderingAlgorithm == .auto ? "Apple Auto" : "HRTF HQ"
        let fronts = layout == .msThree ? 3 : layout.hasPointSources ? frontCount : 0
        let reverb = environment?.reverbParameters.enable == true ? "Apple Reverb 开启" : "Apple Reverb 关闭"
        return "\(renderer) · 前方 \(fronts) 路 · 环境点 \(ambientNodes.count) · 镜像 \(rays.count) 路 · 晚场点 \(latePoints.count) · \(reverb) · \(limiter == nil ? "无后级限幅" : "Apple Peak Limiter")"
    }

    private(set) var mirrorAttenuationDb = 0.0
    private var headroomGain: Float = 1

    /// Conservative static pre-render headroom; not a final-output limiter.
    public func setHeadroomGain(_ value: Float) {
        headroomGain = min(max(value, 0), 1)
        applyOutputGain()
    }

    private func applyOutputGain() {
        let rayGain = DirectionalRoom.earlySend(currentSettings)
        // The centre replaces part of a correlated pair. Avoid adding a
        // second full reserve just for enabling another set of mirror paths.
        let stereoRays = rays.reduce(0.0) { $0 + ($1.side < 2 ? $1.path.gain * rayGain : 0) }
        let centerRays = rays.reduce(0.0) { $0 + ($1.side == 2 ? $1.path.gain * rayGain : 0) }
        let innerRays = rays.reduce(0.0) { $0 + ($1.side > 2 ? $1.path.gain * rayGain : 0) }
        let extra = max(stereoRays, sqrt(2.0) * centerRays, innerRays)
        mirrorAttenuationDb = -20 * log10(1 + extra)
        let gain = volume * headroomGain / Float(1 + extra)
        environment?.outputVolume = gain
        phase?.setGain(gain)
        let adaptive = connectedLayout == .adaptive
        let foreground: Float = adaptive ? frontMix : 1
        latePlayer?.volume = foreground
        for point in latePoints { point.volume=foreground }
        for node in inner { node.volume = foreground }
        leftPlayer.volume = foreground
        rightPlayer.volume = foreground
        for ray in rays {
            let level = foreground * Float(rayGain*ray.path.gain)
            // Set gain on the node feeding the environment, downstream of EQ.
            if let mixer = ray.mixer { mixer.outputVolume = level }
            else { ray.player.volume = level }
        }
        for node in ambientNodes { node.volume = adaptive ? rearMix : 1 }
        centerPlayer.volume = hasIndependentCenter ? foreground : 1
        bedPlayer.volume = stereoBedMode ? 1 : (connectedLayout == .crossfeed ? volume * headroomGain : (adaptive ? rearMix : 1))
    }

    public func setAdaptiveAudition(_ selection: PrimaryAmbientAudition) {
        adaptiveAudition = selection
        auditionFade?.cancel()
        let front: Float = selection == .ambient ? 0 : 1
        let rear: Float = selection == .primary ? 0 : 1
        if let phase {
            frontMix = front; rearMix = rear
            phase.audition(selection)
            return
        }
        guard connectedLayout == .adaptive, isPlaying, !engine.isInManualRenderingMode else {
            frontMix = front; rearMix = rear
            applyOutputGain()
            return
        }
        let a = frontMix, b = rearMix
        auditionFade = Task { @MainActor [weak self] in
            for step in 1...10 {
                guard !Task.isCancelled, let self else { return }
                let t = Float(0.5 - 0.5*cos(Double.pi*Double(step)/10))
                self.frontMix = a + t*(front-a)
                self.rearMix = b + t*(rear-b)
                self.applyOutputGain()
                if step < 10 { try? await Task.sleep(nanoseconds:2_000_000) }
            }
        }
    }

    public func setVolume(_ value: Float) {
        volume = min(max(value, 0), 1)
        applyOutputGain()
    }

    // MARK: - 调度与传输

    /// 按偏移调度当前曲目（偏移单位为秒）。`completion` 在音频实际播完时回调。
    public func schedule(
        channels: SpatialChannels?,
        stereoBuffer: AVAudioPCMBuffer,
        layout: SpatialLayout,
        offset: Double,
        through: Int? = nil,
        completion: @escaping () -> Void
    ) throws {
        stopPlayers()
        guard channels?.layout == layout, layout == connectedLayout else { throw AudioPipelineError.invalidSource }
        defer { if activeClockNode == nil && phase == nil { stopPlayers() } }
        let rate = stereoBuffer.format.sampleRate
        let startFrame = AVAudioFramePosition((max(0, offset) * rate).rounded())

        if stereoBedMode {
            guard let buffer = slice(channels?.stereoBuffer ?? stereoBuffer, from: startFrame) else { throw AudioPipelineError.invalidSource }
            activeClockNode = bedPlayer
            bedPlayer.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                completion()
            }
            return
        }

        switch layout {
        case .crossfeed:
            guard channels?.stereoBuffer != nil else { throw AudioPipelineError.invalidSource }
            guard let buffer = slice(channels?.stereoBuffer ?? stereoBuffer, from: startFrame) else { throw AudioPipelineError.invalidSource }
            activeClockNode = bedPlayer
            bedPlayer.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                completion()
            }
        case .msThree:
            guard let channels, channels.buffers.count == 3 else { throw AudioPipelineError.invalidSource }
            let buffers = channels.buffers.compactMap { slice($0, from: startFrame) }
            guard buffers.count == 3 else { throw AudioPipelineError.invalidSource }
            let players = [centerPlayer, leftPlayer, rightPlayer]
            for (index, player) in players.enumerated() {
                let buffer = buffers[index]
                if index == 0 {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                        completion()
                    }
                    activeClockNode = player
                } else {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
                }
            }
        case .directStereo, .adaptive:
            guard let channels, channels.buffers.count == frontCount else { throw AudioPipelineError.invalidSource }
            let front = channels.buffers.compactMap { PCMWindow.view($0,start:Int(startFrame),end:through) }
            guard front.count == frontCount else { throw AudioPipelineError.invalidSource }
            var rear: [AVAudioPCMBuffer] = []
            if layout == .adaptive {
                let buffers = channels.routed.isEmpty ? [channels.stereoBuffer].compactMap { $0 } : channels.routed
                rear = buffers.compactMap { PCMWindow.view($0,start:Int(startFrame),end:through) }
            }
            if currentSettings.usesPhase && !engine.isInManualRenderingMode {
                let expectedAmbient = layout != .adaptive ? 0 : (currentSettings.effectiveAmbient == .quad ? 1 : (currentSettings.effectiveAmbient == .points ? 2 : 4))
                if rear.count == expectedAmbient, front.allSatisfy({ $0.frameLength > 0 }), ambientBuffersValid(rear) {
                    do {
                        let t = try PhaseTransport(frontBuffers: front, ambientBuffers: rear, settings: currentSettings, completion: completion)
                        phase = t
                        t.audition(adaptiveAudition)
                        applyOutputGain()
                        t.applyLiveSettings(currentSettings)
                        t.pose(Double(listenerOrientation.yaw), Double(listenerOrientation.pitch), Double(listenerOrientation.roll), position: phasePosition)
                        onNote?("PHASE 实时渲染至系统默认输出设备 · 暂停/继续与跳转已同步")
                        return
                    } catch {
                        phase = nil
                        onNote?("PHASE 启动失败，已回退 HRTF HQ（\(error.localizedDescription)）")
                    }
                } else {
                    onNote?("PHASE 总线不匹配，已回退 HRTF HQ")
                }
            }
            if layout == .adaptive {
                let nodes = ambientNodes.isEmpty ? [bedPlayer] : ambientNodes
                guard rear.count == nodes.count else { throw AudioPipelineError.invalidSource }
                for (node, b) in zip(nodes, rear) {
                    guard b.format.channelCount == node.outputFormat(forBus: 0).channelCount else { throw AudioPipelineError.invalidSource }
                    node.scheduleBuffer(b)
                }
            }
            try scheduleLatePoints(channels,start:Int(startFrame),end:through)
            if let latePlayer {
                guard let bed = channels.lateBed, let slice = PCMWindow.view(bed,start:Int(startFrame),end:through) else {
                    throw AudioPipelineError.invalidSource
                }
                latePlayer.scheduleBuffer(slice)
            }
            leftPlayer.scheduleBuffer(front[0],at:nil,options:[],completionCallbackType:.dataPlayedBack) { _ in completion() }
            rightPlayer.scheduleBuffer(front[1])
            if hasIndependentCenter { centerPlayer.scheduleBuffer(front[2]) }
            for (i,node) in inner.enumerated() { node.scheduleBuffer(front[i+3]) }
            activeClockNode = leftPlayer
            for ray in rays {
                let delay = AVAudioFramePosition((ray.path.relativeDelaySeconds * rate).rounded())
                let time = AVAudioTime(sampleTime:delay,atRate:rate)
                ray.player.scheduleBuffer(front[ray.side],at:time,options:[])
            }
        }
    }

    private func scheduleLatePoints(_ channels:SpatialChannels,start:Int,end:Int?) throws {
        guard !latePoints.isEmpty else { return }
        guard let bed=channels.lateBed,Int(bed.format.channelCount)==latePoints.count else {
            throw AudioPipelineError.invalidSource
        }
        let mono=latePoints.indices.compactMap { PCMWindow.view(bed,start:start,end:end,channel:$0) }
        guard mono.count==latePoints.count else { throw AudioPipelineError.invalidSource }
        for (node,b) in zip(latePoints,mono) { node.scheduleBuffer(b) }
    }

    /// Queue exactly the new, immutable PCM interval. The initial rays already
    /// carry their propagation delays, so subsequent slices use contiguous time.
    private func ambientBuffersValid(_ buffers: [AVAudioPCMBuffer]) -> Bool {
        buffers.allSatisfy { $0.frameLength > 0 && Int($0.format.channelCount) > 0 && Int($0.format.channelCount) <= 4 }
    }

    private var phasePosition: SIMD3<Float> {
        guard let p = environment?.listenerPosition else { return .zero }
        return SIMD3<Float>(p.x, p.y, p.z)
    }

    func appendAdaptive(_ channels: SpatialChannels, frames: Range<Int>,
                        completion: @escaping () -> Void) throws {
        guard phase == nil, connectedLayout == .adaptive, !frames.isEmpty else {
            throw AudioPipelineError.invalidSource
        }
        let nodes = ambientNodes.isEmpty ? [bedPlayer] : ambientNodes
        let rear = channels.routed.isEmpty ? [channels.stereoBuffer].compactMap { $0 } : channels.routed
        let windows = (channels.buffers + rear).compactMap {
            PCMWindow.view($0,start:frames.lowerBound,end:frames.upperBound)
        }
        guard channels.buffers.count == frontCount, rear.count == nodes.count,
              windows.count == frontCount+nodes.count else { throw AudioPipelineError.invalidSource }
        try scheduleLatePoints(channels,start:frames.lowerBound,end:frames.upperBound)
        if let latePlayer {
            guard let bed = channels.lateBed, let slice = PCMWindow.view(bed,start:frames.lowerBound,end:frames.upperBound) else {
                throw AudioPipelineError.invalidSource
            }
            latePlayer.scheduleBuffer(slice)
        }
        for (i,node) in nodes.enumerated() { node.scheduleBuffer(windows[i+frontCount]) }
        for ray in rays { ray.player.scheduleBuffer(windows[ray.side]) }
        rightPlayer.scheduleBuffer(windows[1])
        if hasIndependentCenter { centerPlayer.scheduleBuffer(windows[2]) }
        for (i,node) in inner.enumerated() { node.scheduleBuffer(windows[i+3]) }
        leftPlayer.scheduleBuffer(windows[0],at:nil,options:[],completionCallbackType:.dataPlayedBack) { _ in completion() }
    }

    /// Append one complete, immutable live block. All sources receive the
    /// same frame count; the front clock signals actual playback completion.
    func appendLive(_ channels: SpatialChannels, completion: @escaping () -> Void) throws {
        guard phase == nil, let layout = connectedLayout, channels.layout == layout, activeClockNode != nil else {
            throw AudioPipelineError.invalidSource
        }
        if layout == .adaptive {
            guard let frames = channels.buffers.first?.frameLength else { throw AudioPipelineError.invalidSource }
            try appendAdaptive(channels, frames: 0..<Int(frames), completion: completion)
            return
        }
        if layout == .crossfeed {
            guard let b=channels.stereoBuffer,b.frameLength>0 else { throw AudioPipelineError.invalidSource }
            bedPlayer.scheduleBuffer(b,at:nil,options:[],completionCallbackType:.dataPlayedBack) { _ in completion() }
            return
        }
        let players = layout == .msThree ? [centerPlayer,leftPlayer,rightPlayer] : [leftPlayer,rightPlayer]
        guard channels.buffers.count==players.count,let frames=channels.buffers.first?.frameLength,frames>0,
              channels.buffers.allSatisfy({$0.frameLength==frames}) else { throw AudioPipelineError.invalidSource }
        for i in players.indices {
            if i == 0 { players[i].scheduleBuffer(channels.buffers[i],at:nil,options:[],completionCallbackType:.dataPlayedBack) { _ in completion() } }
            else { players[i].scheduleBuffer(channels.buffers[i]) }
        }
        try scheduleLatePoints(channels,start:0,end:nil)
        if let latePlayer {
            guard let bed = channels.lateBed else { throw AudioPipelineError.invalidSource }
            latePlayer.scheduleBuffer(bed)
        }
        for ray in rays { ray.player.scheduleBuffer(channels.buffers[ray.side]) }
    }

    public func play() {
        transportWantsPlay = true
        if let phase {
            phase.play()
            return
        }
        let players = activePlayers.filter { !$0.isPlaying }
        guard !players.isEmpty else { return }
        if !engine.isInManualRenderingMode, players.count > 1 {
            // Shared future host time keeps all source nodes on the same sample clock.
            let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.04))
            for player in players { player.play(at: start) }
        } else {
            for player in players { player.play() }
        }
    }

    public func pause() {
        transportWantsPlay = false
        phase?.pause()
        for player in activePlayers { player.pause() }
    }

    public func stop() {
        stopPlayers()
    }

    private func stopPlayers() {
        phase?.stop()
        phase = nil
        auditionFade?.cancel()
        auditionFade = nil
        frontMix = adaptiveAudition == .ambient ? 0 : 1
        rearMix = adaptiveAudition == .primary ? 0 : 1
        if connectedLayout == .adaptive { applyOutputGain() }
        activeClockNode = nil
        transportWantsPlay = false
        for node in extraNodes { node.stop() }
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] { player.stop() }
    }

    private var activePlayers: [AVAudioPlayerNode] {
        if stereoBedMode { return [bedPlayer] }
        switch connectedLayout {
        case .msThree: return [centerPlayer, leftPlayer, rightPlayer]
        case .directStereo: return [leftPlayer, rightPlayer] + extraNodes
        case .adaptive:
            let front = hasIndependentCenter ? [leftPlayer,rightPlayer,centerPlayer] : [leftPlayer,rightPlayer]
            let rear = ambientNodes.isEmpty ? [bedPlayer] : ambientNodes
            let direct = front + inner
            return direct + rear + rays.map { $0.player } + (latePlayer.map { [$0] } ?? []) + latePoints
        case .crossfeed: return [bedPlayer]
        case nil: return []
        }
    }

    public var isPlaying: Bool {
        if let phase { return phase.isPlaying }
        return activePlayers.contains { $0.isPlaying }
    }

    /// 当前时钟节点（用于读取播放进度）。
    public var clockNode: AVAudioPlayerNode? { activeClockNode }

    public func currentElapsedSeconds() -> Double? {
        if let phase { return phase.elapsed }
        guard let node = activeClockNode,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else { return nil }
        return Double(playerTime.sampleTime) / playerTime.sampleRate
    }

    // MARK: - 姿态 / listener

    /// 写入追踪到的姿态（度）。按设置做符号、限幅与指数平滑。
    private var poseFreshness = PoseFreshness()

    var poseIsStale: Bool { poseFreshness.expired }

    func expireTrackedPoseIfNeeded() {
        let s = currentSettings
        guard s.enabled, s.layout.usesHeadTracking, s.trackingEnabled, !s.manualYawEnabled,
              s.trackerSource != .system,
              poseFreshness.expireIfNeeded(at: CACurrentMediaTime()) else { return }
        centerListener()
    }

    public func ingestPose(yaw: Double, pitch: Double, roll: Double, position: SIMD3<Float> = .zero,
                           timing:PoseTiming? = nil) {
        guard !currentSettings.nativeTracking, yaw.isFinite, pitch.isFinite, roll.isFinite,
              position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        let s = currentSettings
        let now=CACurrentMediaTime()
        poseFreshness.receive(at: now)
        var estimate=yaw
        if let timing, s.next.predictionMS>0, s.trackingEnabled, !s.manualYawEnabled {
            if now>=nextLatencyRead {
                nextLatencyRead=now+0.5
                outputLag = engine.isRunning ? (environment?.outputPresentationLatency ?? 0) : 0
                if !outputLag.isFinite || outputLag<0 || outputLag>1 { outputLag=0 }
            }
            estimate=prediction.predict(filtered:yaw,timing:timing,now:now,outputDelay:outputLag,limitMS:s.next.predictionMS)
            let age=now-timing.captured
            if age.isFinite && age>=0 && age<0.5 {
                let output=outputLag>0 ? String(format:"%.0f ms",outputLag*1000) : "未知"
                predictionStatus=String(format:"帧龄 %.0f ms（处理 %.0f）· 滤波估计 %.0f ms · 输出上限 %@ · 预测 %.0f ms",
                    age*1000,timing.processing*1000,prediction.filterLag*1000,output,prediction.horizon*1000)
            } else { predictionStatus="姿态时钟未同步，暂停预测" }
        }
        let limitYaw: (Float) -> Float = { raw in
            s.experiments.softYawLimit
                ? Float(SpatialSettings.softLimitedYaw(Double(raw), limit: s.maxYawDeg))
                : self.clamp(raw, Float(s.maxYawDeg))
        }
        let target = SIMD3(limitYaw(Float(estimate)*Float(s.effectiveYawSign)),
                           clamp(Float(pitch)*Float(s.pitchSign), 45),
                           clamp(Float(roll)*Float(s.rollSign), 45))
        if s.trackerSource == .visionCamera && s.trackingEnabled && !s.manualYawEnabled {
            cameraTarget = target
            cameraMeasuredYaw = limitYaw(Float(yaw)*Float(s.effectiveYawSign))
            cameraPosition = position
            lastCameraUpdate = now
            if poseTimer == nil {
                advance(target, now:now, position:position)
                let timer = Timer(timeInterval:1.0/60, repeats:true) { [weak self] timer in
                    MainActor.assumeIsolated {
                        guard let self else { timer.invalidate(); return }
                        self.cameraTick()
                    }
                }
                poseTimer = timer
                RunLoop.main.add(timer, forMode:.common)
            }
        } else {
            advance(target, now:now, position:.zero)
        }
    }

    private func cameraTick() {
        let now = CACurrentMediaTime()
        let age = now - lastCameraUpdate
        guard currentSettings.trackingEnabled, !currentSettings.manualYawEnabled,
              currentSettings.trackerSource == .visionCamera, age < 0.5 else {
            endCameraInterpolation()
            return
        }
        if age>0.08 { cameraTarget.x=cameraMeasuredYaw }
        advance(cameraTarget, now:now, position:currentSettings.next.translation ? cameraPosition : .zero)
    }

    private func resetPrediction() {
        prediction=HeadPrediction()
        predictionStatus=""
        cameraTarget.x=cameraMeasuredYaw
        nextLatencyRead=0
    }

    private func endCameraInterpolation() {
        resetPrediction()
        poseTimer?.invalidate()
        poseTimer = nil
        lastPoseTime = nil
    }

    private func advance(_ target: SIMD3<Float>, now: Double, position: SIMD3<Float>) {
        let dt = lastPoseTime.map { now - $0 } ?? 1/60
        lastPoseTime = now
        let delta = target - SIMD3(smoothedYaw, smoothedPitch, smoothedRoll)
        let error = Double(max(abs(delta.x), max(abs(delta.y), abs(delta.z))))
        let coefficient = Self.motionResponse(currentSettings.smoothing, angularError: error)
        let factor = hasListenerState ? Self.response(coefficient, dt:dt) : 1
        hasListenerState = true
        smoothedYaw += factor * (target.x-smoothedYaw)
        smoothedPitch += factor * (target.y-smoothedPitch)
        smoothedRoll += factor * (target.z-smoothedRoll)
        if let environment {
            let old = environment.listenerPosition
            let p = SIMD3(old.x,old.y,old.z)
            let updated = p + (position-p)*factor
            if updated != p { environment.listenerPosition = AVAudio3DPoint(x:updated.x,y:updated.y,z:updated.z) }
            environment.listenerAngularOrientation = listenerOrientation
        }
        phase?.pose(Double(listenerOrientation.yaw), Double(listenerOrientation.pitch), Double(listenerOrientation.roll), position: phasePosition)
    }

    /// Retain nearly stationary jitter suppression but reduce cascaded lag
    /// during intentional turns. A zero/one slider still means frozen/direct.
    public nonisolated static func motionResponse(_ base: Double, angularError: Double) -> Double {
        let c = min(1, max(0, base))
        guard c > 0 && c < 1 else { return c }
        let x = min(1, max(0, (angularError - 0.5) / 5.5))
        return c + (max(c, 0.65) - c) * x * x * (3 - 2 * x)
    }

    public nonisolated static func response(_ coefficient: Double, dt: Double) -> Float {
        Float(1 - pow(1 - min(1,max(0,coefficient)), 60*min(0.05,max(0.001,dt))))
    }

    /// 手动 listener yaw（度，直接写环境角度，不做符号翻转），用于无摄像头测试。
    public func setManualListener(yawDegrees: Double) {
        endCameraInterpolation()
        let y = clamp(Float(yawDegrees), 180)
        smoothedYaw = y
        smoothedPitch = 0
        smoothedRoll = 0
        hasListenerState = true
        environment?.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: y, pitch: 0, roll: 0)
        phase?.pose(Double(y), 0, 0, position: .zero)
        setTranslation(.zero)
    }

    public func setTranslation(_ vector: SIMD3<Float>) {
        let position = AVAudio3DPoint(x:vector.x,y:vector.y,z:vector.z)
        environment?.listenerPosition = position
        phase?.pose(Double(listenerOrientation.yaw), Double(listenerOrientation.pitch), Double(listenerOrientation.roll), position: vector)
    }

    /// Reapply the current head pose after graph/song/seek scheduling. Only
    /// an explicit recenter, tracker change or tracking off resets calibration.
    public func restoreListener() {
        let s=currentSettings
        if s.manualYawEnabled { setManualListener(yawDegrees:s.manualYawDeg); return }
        if s.nativeTracking { return }
        guard s.enabled,s.layout.usesHeadTracking,s.trackingEnabled,hasListenerState else {
            resetListener(); return
        }
        environment?.listenerAngularOrientation=listenerOrientation
        phase?.pose(Double(listenerOrientation.yaw), Double(listenerOrientation.pitch), Double(listenerOrientation.roll), position: phasePosition)
    }

    public func resetListener() {
        poseFreshness = PoseFreshness()
        centerListener()
    }

    private func centerListener() {
        endCameraInterpolation()
        smoothedYaw = 0
        smoothedPitch = 0
        smoothedRoll = 0
        hasListenerState = false
        lastPoseTime = nil
        setTranslation(.zero)
        environment?.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
        phase?.pose(0, 0, 0, position: .zero)
    }

    private func clamp(_ v: Float, _ limit: Float) -> Float {
        min(max(v, -limit), limit)
    }

    // MARK: - 缓冲切片

    private func slice(_ source: AVAudioPCMBuffer, from startFrame: AVAudioFramePosition) -> AVAudioPCMBuffer? {
        PCMWindow.view(source,start:Int(max(0,startFrame)))
    }

    // MARK: - 诊断

    public var debugSummary: String {
        let orient = environment?.listenerAngularOrientation ?? listenerOrientation
        return String(
            format: "layout=%@ connected=%@ yaw=%.1f pitch=%.1f roll=%.1f",
            connectedLayout?.rawValue ?? "-",
            isConnected ? "yes" : "no",
            orient.yaw, orient.pitch, orient.roll
        )
    }
}
