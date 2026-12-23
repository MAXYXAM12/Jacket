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
    private let environment = AVAudioEnvironmentNode()
    private let centerPlayer = AVAudioPlayerNode()
    private let leftPlayer = AVAudioPlayerNode()
    private let rightPlayer = AVAudioPlayerNode()
    private let bedPlayer = AVAudioPlayerNode()

    private var connectedLayout: SpatialLayout?
    private var activeClockNode: AVAudioPlayerNode?
    private var currentSettings = SpatialSettings()
    private var volume: Float = 1

    private var smoothedYaw: Float = 0
    private var smoothedPitch: Float = 0
    private var smoothedRoll: Float = 0
    private var hasListenerState = false
    private var lastPoseTime: Double?

    public private(set) var isConnected = false
    public var connectedLayout_: SpatialLayout? { connectedLayout }
    public var listenerYawDegrees: Float { smoothedYaw }
    public var listenerOrientation: AVAudio3DAngularOrientation {
        AVAudio3DAngularOrientation(yaw: smoothedYaw, pitch: smoothedPitch, roll: smoothedRoll)
    }

    public init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(environment)
        for node in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] as [AVAudioNode] {
            engine.attach(node)
        }
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] {
            player.sourceMode = .pointSource
            player.reverbBlend = 0
            player.volume = 1
        }
        environment.outputType = .headphones
        environment.renderingAlgorithm = .HRTFHQ
        if #available(macOS 15.0, *) {
            environment.isListenerHeadTrackingEnabled = false
        }
        environment.reverbParameters.enable = false
        environment.volume = 1
        environment.outputVolume = 1
        environment.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
        currentSettings = SpatialSettings()
    }

    // MARK: - 图连接

    /// 连接空间分支。`outputFormat` 为升频后 stereo Float32（设备同速率）。
    /// 调用前 engine 必须处于停止状态，且旧连接已全部断开。
    public func connect(layout: SpatialLayout, outputFormat: AVAudioFormat) {
        disconnect()
        connectedLayout = layout
        if layout != .crossfeed { engine.connect(environment, to: engine.mainMixerNode, format: outputFormat) }

        environment.outputType = .headphones
        environment.renderingAlgorithm = .HRTFHQ
        if #available(macOS 15.0, *) {
            environment.isListenerHeadTrackingEnabled = false
        }

        switch layout {
        case .crossfeed:
            bedPlayer.sourceMode = .bypass
            engine.connect(bedPlayer, to: engine.mainMixerNode, format: outputFormat)
        case .ambienceBed:
            engine.connect(bedPlayer, to: environment, format: outputFormat)
            bedPlayer.sourceMode = .ambienceBed
            bedPlayer.renderingAlgorithm = .HRTFHQ
            bedPlayer.reverbBlend = Float(currentSettings.sideReverbBlend)
        case .msThree:
            guard let mono = monoFormat(for: outputFormat.sampleRate) else { return }
            for player in [centerPlayer, leftPlayer, rightPlayer] {
                engine.connect(player, to: environment, format: mono)
                player.sourceMode = .pointSource
                player.renderingAlgorithm = .HRTFHQ
            }
        case .directStereo, .speakerNatural, .stereoMonitor, .adaptive:
            guard let mono = monoFormat(for: outputFormat.sampleRate) else { return }
            for player in [leftPlayer, rightPlayer] {
                engine.connect(player, to: environment, format: mono)
                player.sourceMode = .pointSource
                player.renderingAlgorithm = .HRTFHQ
            }
        }
        if layout == .adaptive {
            engine.connect(bedPlayer, to: environment, format: outputFormat)
            bedPlayer.sourceMode = .ambienceBed
            bedPlayer.renderingAlgorithm = .HRTFHQ
        }
        isConnected = true
        apply(currentSettings)
    }

    /// 断开所有空间节点的输出连接（不影响其它节点）。
    public func disconnect() {
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] {
            player.stop()
            engine.disconnectNodeOutput(player)
        }
        engine.disconnectNodeOutput(environment)
        connectedLayout = nil
        activeClockNode = nil
        isConnected = false
    }

    private func monoFormat(for rate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
    }

    // MARK: - 参数应用（实时）

    /// 应用全部实时参数（几何位置、距离衰减、混响、各源 reverbBlend、音量）。
    public func apply(_ settings: SpatialSettings) {
        currentSettings = settings
        applyGeometry(settings)
        applyDistance(settings)
        applyReverb(settings)
        applyOutputGain()
    }

    private func applyGeometry(_ s: SpatialSettings) {
        let radius = Float(s.speakerRadiusMeters)
        let azimuth = connectedLayout == .speakerNatural ? 32.0 : s.sideAzimuthDeg
        let az = Float(azimuth) * Float.pi / 180
        let cY = Float(s.centerElevationMeters)
        let sY = Float(s.sideElevationMeters)
        let cR = radius * Float(s.centerDistanceFactor)
        let sR = radius * Float(s.sideDistanceFactor)

        centerPlayer.position = AVAudio3DPoint(x: 0, y: cY, z: -cR)
        leftPlayer.position = AVAudio3DPoint(x: -sin(az) * sR, y: sY, z: -cos(az) * sR)
        rightPlayer.position = AVAudio3DPoint(x: sin(az) * sR, y: sY, z: -cos(az) * sR)
        bedPlayer.position = AVAudio3DPoint(x: 0, y: 0, z: -radius)

        // 侧声道声像（直放布局的左右互换由缓冲顺序决定，这里不需要 pan）
        centerPlayer.pan = 0
    }

    private func applyDistance(_ s: SpatialSettings) {
        let params = environment.distanceAttenuationParameters
        params.distanceAttenuationModel = .inverse
        params.referenceDistance = Float(s.distanceReferenceMeters)
        params.rolloffFactor = Float(s.distanceRolloffFactor)
    }

    private func applyReverb(_ s: SpatialSettings) {
        // ER / Late 已在离线预处理中生成，环境节点不再叠加第二套混响。
        environment.reverbParameters.enable = false
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] {
            player.reverbBlend = 0
        }
    }

    private var headroomGain: Float = 1

    /// Conservative static pre-render headroom; not a final-output limiter.
    public func setHeadroomGain(_ value: Float) {
        headroomGain = min(max(value, 0), 1)
        applyOutputGain()
    }

    private func applyOutputGain() {
        environment.outputVolume = volume * headroomGain
        bedPlayer.volume = connectedLayout == .crossfeed ? volume * headroomGain : 1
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
        completion: @escaping () -> Void
    ) {
        stopPlayers()
        let rate = stereoBuffer.format.sampleRate
        let startFrame = AVAudioFramePosition(max(0, offset) * rate)

        switch layout {
        case .ambienceBed, .crossfeed:
            guard let buffer = slice(channels?.stereoBuffer ?? stereoBuffer, from: startFrame) else { return }
            activeClockNode = bedPlayer
            bedPlayer.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                completion()
            }
        case .msThree:
            guard let channels, channels.buffers.count == 3 else { return }
            let players = [centerPlayer, leftPlayer, rightPlayer]
            for (index, player) in players.enumerated() {
                guard let buffer = slice(channels.buffers[index], from: startFrame) else { return }
                if index == 0 {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                        completion()
                    }
                    activeClockNode = player
                } else {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
                }
            }
        case .directStereo, .speakerNatural, .stereoMonitor, .adaptive:
            guard let channels, channels.buffers.count == 2 else { return }
            for (index, player) in [leftPlayer, rightPlayer].enumerated() {
                guard let buffer = slice(channels.buffers[index], from: startFrame) else { return }
                if index == 0 {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                        completion()
                    }
                    activeClockNode = player
                } else {
                    player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
                }
            }
            if layout == .adaptive, let residual = channels.stereoBuffer,
               let buffer = slice(residual, from: startFrame) {
                bedPlayer.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            }
        }
    }

    public func play() {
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
        for player in activePlayers { player.pause() }
    }

    public func stop() {
        stopPlayers()
    }

    private func stopPlayers() {
        for player in [centerPlayer, leftPlayer, rightPlayer, bedPlayer] { player.stop() }
    }

    private var activePlayers: [AVAudioPlayerNode] {
        switch connectedLayout {
        case .msThree: return [centerPlayer, leftPlayer, rightPlayer]
        case .directStereo, .speakerNatural, .stereoMonitor: return [leftPlayer, rightPlayer]
        case .adaptive: return [leftPlayer, rightPlayer, bedPlayer]
        case .ambienceBed, .crossfeed: return [bedPlayer]
        case nil: return []
        }
    }

    public var isPlaying: Bool { activePlayers.contains { $0.isPlaying } }

    /// 当前时钟节点（用于读取播放进度）。
    public var clockNode: AVAudioPlayerNode? { activeClockNode }

    public func currentElapsedSeconds() -> Double? {
        guard let node = activeClockNode,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else { return nil }
        return Double(playerTime.sampleTime) / playerTime.sampleRate
    }

    // MARK: - 姿态 / listener

    /// 写入追踪到的姿态（度）。按设置做符号、限幅与指数平滑。
    public func ingestPose(yaw: Double, pitch: Double, roll: Double) {
        let s = currentSettings
        let targetYaw = clamp(Float(yaw) * Float(s.yawSign), Float(s.maxYawDeg))
        let targetPitch = clamp(Float(pitch) * Float(s.pitchSign), 45)
        let targetRoll = clamp(Float(roll) * Float(s.rollSign), 45)
        let now = CACurrentMediaTime()
        let delta = min(max(lastPoseTime.map { now - $0 } ?? 1 / 60, 0.001), 0.25)
        lastPoseTime = now
        // Interpret legacy smoothing as a coefficient at 60 Hz.
        let coefficient = min(max(s.smoothing, 0), 1)
        let a = Float(1 - pow(1 - coefficient, delta * 60))
        if !hasListenerState {
            smoothedYaw = targetYaw
            smoothedPitch = targetPitch
            smoothedRoll = targetRoll
            hasListenerState = true
        } else {
            smoothedYaw += a * (targetYaw - smoothedYaw)
            smoothedPitch += a * (targetPitch - smoothedPitch)
            smoothedRoll += a * (targetRoll - smoothedRoll)
        }
        environment.listenerAngularOrientation = AVAudio3DAngularOrientation(
            yaw: smoothedYaw, pitch: smoothedPitch, roll: smoothedRoll
        )
    }

    /// 手动 listener yaw（度，直接写环境角度，不做符号翻转），用于无摄像头测试。
    public func setManualListener(yawDegrees: Double) {
        let y = clamp(Float(yawDegrees), 180)
        smoothedYaw = y
        smoothedPitch = 0
        smoothedRoll = 0
        hasListenerState = true
        environment.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: y, pitch: 0, roll: 0)
    }

    public func resetListener() {
        smoothedYaw = 0
        smoothedPitch = 0
        smoothedRoll = 0
        hasListenerState = false
        lastPoseTime = nil
        environment.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)
    }

    private func clamp(_ v: Float, _ limit: Float) -> Float {
        min(max(v, -limit), limit)
    }

    // MARK: - 缓冲切片

    private func slice(_ source: AVAudioPCMBuffer, from startFrame: AVAudioFramePosition) -> AVAudioPCMBuffer? {
        let total = AVAudioFramePosition(source.frameLength)
        let start = min(total, max(0, startFrame))
        if start == 0 { return source }
        guard start < total,
              let target = AVAudioPCMBuffer(
                pcmFormat: source.format,
                frameCapacity: AVAudioFrameCount(total - start)
              ),
              let src = source.floatChannelData,
              let dst = target.floatChannelData else { return nil }
        let count = Int(total - start)
        target.frameLength = AVAudioFrameCount(count)
        let bytes = count * MemoryLayout<Float>.stride
        for channel in 0..<Int(source.format.channelCount) {
            memcpy(dst[channel], src[channel].advanced(by: Int(start)), bytes)
        }
        return target
    }

    // MARK: - 诊断

    public var debugSummary: String {
        let orient = environment.listenerAngularOrientation
        return String(
            format: "layout=%@ connected=%@ yaw=%.1f pitch=%.1f roll=%.1f",
            connectedLayout?.rawValue ?? "-",
            isConnected ? "yes" : "no",
            orient.yaw, orient.pitch, orient.roll
        )
    }
}
