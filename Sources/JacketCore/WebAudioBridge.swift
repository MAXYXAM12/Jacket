import Accelerate
import AVFoundation
import Combine
import CoreAudio
import Darwin
import Foundation

// MARK: - Real-time 2x polyphase upsampler

/// A streaming version of `PolyphaseStreamRenderer` that is safe to call from
/// a Core Audio IOProc: everything is allocated once in `init`, the FIR runs
/// through `vDSP_dotprD`, and the only shared state is two Int64 indices
/// guarded by an unfair lock held for a few integer assignments.
///
/// Because a 2x FIR kernel needs `taps - half` *future* input samples to
/// produce the output for input frame n, this renderer has an inherent
/// latency of `(taps - half) / inputRate` seconds (11.6 ms for 1024 taps at
/// 44.1 kHz). That is the price of doing the interpolation ourselves instead
/// of letting WebKit's SRC do it.
final class RealtimeUpsampler: @unchecked Sendable {
    private let coefficients: UnsafeMutablePointer<Double>
    private let taps: Int
    private let phases: Int
    private let historyFrames: Int
    private let lookahead: Int
    private let channelCount: Int

    private let historyCapacity: Int
    private let historyMask: Int
    private let history: UnsafeMutablePointer<Double>
    private let scratch: UnsafeMutablePointer<Double>

    private let outputCapacity: Int
    private let outputMask: Int
    private let output: UnsafeMutablePointer<Float>

    // Producer side only (the capture device's IOProc).
    private var written: Int64 = 0
    private var produced: Int64 = 0

    // Diagnostic dump: a pre-allocated copy of the frames that were actually
    // handed to the output device. Guarded by its own lock; only ever armed by
    // the `webdump.trigger` hook.
    private var dumpLock = os_unfair_lock()
    private var dumpStorage: UnsafeMutablePointer<Float>?
    private var dumpCapacity = 0
    private var dumpFrames = 0
    private var dumpArmed = false

    // Shared indices. The lock is held only for the assignments, never while
    // samples are being copied or the FIR is running.
    private var indexLock = os_unfair_lock()
    private var outWrite: Int64 = 0
    private var outRead: Int64 = 0
    private var primed = false

    /// Output frames that must accumulate before the output side starts
    /// pulling, so the two device clocks' jitter never causes an underrun.
    private let prefillFrames: Int
    private let counters: WebAudioCounters?

    init?(kernel: FilterKernel, channels: Int = 2, maxInputFrames: Int = 4096, counters: WebAudioCounters? = nil) {
        let taps = kernel.info.tapsPerPhase
        let phases = kernel.upFactor
        guard phases == 2, kernel.downFactor == 1, taps > 0,
              kernel.coefficients.count >= phases * taps else { return nil }

        self.counters = counters
        self.taps = taps
        self.phases = phases
        self.historyFrames = kernel.history
        self.lookahead = kernel.lookahead
        self.channelCount = max(1, channels)

        func powerOfTwo(_ minimum: Int) -> Int {
            var value = 1
            while value < minimum { value <<= 1 }
            return value
        }
        historyCapacity = powerOfTwo(taps + maxInputFrames + 16)
        historyMask = historyCapacity - 1
        outputCapacity = powerOfTwo(maxInputFrames * phases * 4)
        outputMask = outputCapacity - 1
        prefillFrames = min(outputCapacity / 2, 4096)

        coefficients = UnsafeMutablePointer<Double>.allocate(capacity: phases * taps)
        coefficients.initialize(repeating: 0, count: phases * taps)
        for index in 0..<(phases * taps) { coefficients[index] = kernel.coefficients[index] }
        history = UnsafeMutablePointer<Double>.allocate(capacity: channelCount * historyCapacity)
        history.initialize(repeating: 0, count: channelCount * historyCapacity)
        scratch = UnsafeMutablePointer<Double>.allocate(capacity: taps)
        scratch.initialize(repeating: 0, count: taps)
        output = UnsafeMutablePointer<Float>.allocate(capacity: channelCount * outputCapacity)
        output.initialize(repeating: 0, count: channelCount * outputCapacity)
    }

    deinit {
        coefficients.deallocate()
        history.deallocate()
        scratch.deallocate()
        output.deallocate()
        dumpStorage?.deallocate()
    }

    // MARK: - Diagnostic dump

    /// Arms a copy of everything `pull` hands to the device, for `frames`
    /// frames. Used to compare the live chain against a local file.
    func beginDump(frames: Int) {
        guard frames > 0 else { return }
        os_unfair_lock_lock(&dumpLock)
        dumpStorage?.deallocate()
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: frames * channelCount)
        storage.initialize(repeating: 0, count: frames * channelCount)
        dumpStorage = storage
        dumpCapacity = frames
        dumpFrames = 0
        dumpArmed = true
        os_unfair_lock_unlock(&dumpLock)
    }

    /// Copies the dump out and releases it. Copying under the same lock the
    /// audio thread uses means the caller never holds a pointer the IOProc
    /// might still write to.
    func endDump() -> [Float]? {
        os_unfair_lock_lock(&dumpLock)
        dumpArmed = false
        defer { os_unfair_lock_unlock(&dumpLock) }
        guard let storage = dumpStorage, dumpFrames > 0 else {
            dumpStorage?.deallocate()
            dumpStorage = nil
            dumpFrames = 0
            dumpCapacity = 0
            return nil
        }
        let count = dumpFrames * channelCount
        var copy = [Float](repeating: 0, count: count)
        copy.withUnsafeMutableBufferPointer { destination in
            guard let base = destination.baseAddress else { return }
            base.update(from: storage, count: count)
        }
        storage.deallocate()
        dumpStorage = nil
        dumpFrames = 0
        dumpCapacity = 0
        return copy
    }

    /// Interleaved Float32 input from the tapped process. Called on the
    /// capture device's real-time thread.
    func push(_ input: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        counters?.inputFrames += Int64(frames)
        let usableChannels = min(channels, channelCount)

        for frame in 0..<frames {
            let slot = Int((written + Int64(frame)) & Int64(historyMask))
            for channel in 0..<channelCount {
                let value = channel < usableChannels
                    ? Double(input[frame * channels + channel])
                    : 0
                history[channel * historyCapacity + slot] = value
            }
        }
        written += Int64(frames)

        // Input frame n needs samples up to n + lookahead.
        let upper = written - Int64(lookahead)
        let count = Int(max(0, upper - produced))
        guard count > 0 else { return }
        let firstOutputFrame = produced * Int64(phases)

        for offset in 0..<count {
            let inputIndex = produced + Int64(offset)
            let windowStart = inputIndex - Int64(historyFrames)
            for channel in 0..<channelCount {
                for tap in 0..<taps {
                    let index = windowStart + Int64(tap)
                    scratch[tap] = (index >= 0 && index < written)
                        ? history[channel * historyCapacity + (Int(index) & historyMask)]
                        : 0
                }
                for phase in 0..<phases {
                    var value = 0.0
                    vDSP_dotprD(
                        coefficients.advanced(by: phase * taps), 1,
                        scratch, 1, &value, vDSP_Length(taps)
                    )
                    let outFrame = firstOutputFrame + Int64(offset) * Int64(phases) + Int64(phase)
                    output[channel * outputCapacity + (Int(outFrame) & outputMask)] = Float(value)
                }
            }
        }
        produced += Int64(count)

        os_unfair_lock_lock(&indexLock)
        outWrite += Int64(count * phases)
        // If the producer laps the reader, the oldest unread frames were just
        // overwritten: that is the source of the tearing noise, and counting it
        // is what makes the difference between "clock mismatch" and "our bug".
        let backlog = outWrite - outRead
        if backlog > Int64(outputCapacity) {
            counters?.overrunFrames += backlog - Int64(outputCapacity)
        }
        os_unfair_lock_unlock(&indexLock)
    }

    /// Fills the output device's buffers. Returns how many frames contained
    /// real audio; the rest is zero-filled (an underrun or the startup gap).
    @discardableResult
    func pull(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) -> Int {
        os_unfair_lock_lock(&indexLock)
        let write = outWrite
        let read = outRead
        let ready = primed
        os_unfair_lock_unlock(&indexLock)

        // If the producer lapped us, drop everything it overwrote.
        var start = read
        if write - start > Int64(outputCapacity) { start = write - Int64(outputCapacity) }
        let available = Int(max(0, write - start))

        guard ready || available >= prefillFrames else {
            zero(buffers, frames: frames)
            return 0
        }

        let toRead = min(frames, available)
        if toRead < frames { counters?.underrunFrames += Int64(frames - toRead) }
        counters?.outputFrames += Int64(toRead)
        let interleaved = buffers.count == 1 && buffers[0].mNumberChannels >= channelCount

        if interleaved {
            let buffer = buffers[0]
            guard let data = buffer.mData else { return 0 }
            let floats = data.assumingMemoryBound(to: Float.self)
            let stride = Int(buffer.mNumberChannels)
            for frame in 0..<toRead {
                let slot = Int((start + Int64(frame)) & Int64(outputMask))
                for channel in 0..<channelCount {
                    floats[frame * stride + channel] = output[channel * outputCapacity + slot]
                }
            }
            if toRead < frames {
                memset(floats.advanced(by: toRead * stride), 0,
                       (frames - toRead) * stride * MemoryLayout<Float>.size)
            }
            // Diagnostic: an exact copy of what the device is about to play.
            // Production never arms this, so the branch is one predicted load.
            if dumpArmed, toRead > 0 {
                os_unfair_lock_lock(&dumpLock)
                if dumpArmed, let storage = dumpStorage, dumpFrames < dumpCapacity {
                    let take = min(toRead, dumpCapacity - dumpFrames)
                    for frame in 0..<take {
                        for channel in 0..<channelCount {
                            storage[(dumpFrames + frame) * channelCount + channel]
                                = floats[frame * stride + channel]
                        }
                    }
                    dumpFrames += take
                    if dumpFrames >= dumpCapacity { dumpArmed = false }
                }
                os_unfair_lock_unlock(&dumpLock)
            }
        } else {
            let usable = min(buffers.count, channelCount)
            for channel in 0..<usable {
                let buffer = buffers[channel]
                guard let data = buffer.mData else { continue }
                let floats = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<toRead {
                    let slot = Int((start + Int64(frame)) & Int64(outputMask))
                    floats[frame] = output[channel * outputCapacity + slot]
                }
                if toRead < frames {
                    memset(floats.advanced(by: toRead), 0,
                           (frames - toRead) * MemoryLayout<Float>.size)
                }
            }
        }

        os_unfair_lock_lock(&indexLock)
        primed = true
        outRead = start + Int64(toRead)
        os_unfair_lock_unlock(&indexLock)
        return toRead
    }

    private func zero(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        for buffer in buffers {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
    }
}

// MARK: - Render state (owned by the output IOProc closure)

/// Holds the upsampler across the two-phase start: the capture IOProc must
/// exist before its real format is known, and the upsampler can only be built
/// once that format is read. Written once on the setup thread before the output
/// IOProc starts, then read-only from both audio threads.
private final class UpsamplerHolder: @unchecked Sendable {
    var upsampler: RealtimeUpsampler?
}


/// A plain reference object strongly captured by the IOProc closure, so the
/// callback never does ARC work on `weak`/`unowned` references.
private final class WebAudioRenderState: @unchecked Sendable {
    let upsampler: RealtimeUpsampler
    let diagnosticMute: Bool
    let counters: WebAudioCounters?

    // Diagnostics only, written from the output thread and read after stop.
    var sumSquares = 0.0
    var peak = 0.0
    var sampleCount = 0
    var crossings = 0
    var previous: Double = 0
    var hasPrevious = false
    var playedFrames = 0
    var totalFrames = 0

    init(upsampler: RealtimeUpsampler, diagnosticMute: Bool, counters: WebAudioCounters? = nil) {
        self.upsampler = upsampler
        self.diagnosticMute = diagnosticMute
        self.counters = counters
    }

    func render(_ outData: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(outData)
        guard let first = buffers.first else { return }
        let frames = Self.frameCount(buffers)
        guard frames > 0 else { return }
        if let counters, counters.outputBuffers == 0 {
            counters.outputBuffers = buffers.count
            counters.outputChannels = Int(first.mNumberChannels)
            counters.bufferSize = frames
        }
        let played = upsampler.pull(buffers, frames: frames)

        if diagnosticMute {
            if let data = buffers[0].mData {
                let floats = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    let value = Double(floats[frame])
                    sumSquares += value * value
                    peak = max(peak, abs(value))
                    sampleCount += 1
                    if hasPrevious, (value >= 0) != (previous >= 0) { crossings += 1 }
                    previous = value
                    hasPrevious = true
                }
            }
            // Never play the test tone out loud.
            for buffer in buffers {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            playedFrames += played
            totalFrames += frames
        }
    }

    /// `mDataByteSize` is per buffer. For a non-interleaved layout (one buffer
    /// per channel) that is already the frame count; for a single interleaved
    /// buffer it covers every channel, so it must be divided by the channel
    /// count. Getting this wrong makes the output side ask for twice the frames
    /// it can hold — audible as tearing noise and a pitch shift.
    static func frameCount(_ buffers: UnsafeMutableAudioBufferListPointer) -> Int {
        guard let first = buffers.first else { return 0 }
        let bytes = Int(first.mDataByteSize)
        guard bytes > 0 else { return 0 }
        if buffers.count > 1 {
            return bytes / MemoryLayout<Float>.size
        }
        let channels = max(1, Int(first.mNumberChannels))
        return bytes / (MemoryLayout<Float>.size * channels)
    }
}

// MARK: - Bridge

/// Ties the two-clock topology together:
///
///   WebKit -> system default output (BuiltInSpeakerDevice @44.1, muted tap)
///         -> Jacket 2x FIR -> BuiltInHeadphoneOutputDevice @88.2 + Hog Mode
///
/// The speakers never make a sound; the headphones are the only audible path
/// and Jacket owns them exclusively. Both device clocks are independent on
/// Apple Silicon, which is what makes this possible without a virtual driver.
public final class WebAudioBridge: ObservableObject, @unchecked Sendable {
    /// Shared instance: the bridge is process-wide (it owns exclusive access
    /// to the output device), so every view drives the same object.
    public static let shared = WebAudioBridge()

    public static let enabledKey = "webAudio.bridgeEnabled"

    @Published public private(set) var isActive = false
    @Published public private(set) var status = "关闭"
    @Published public private(set) var lastError: String?
    @Published public private(set) var level: Double = 0
    @Published public var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }

    private var capture: WebAudioCapture?
    private var topology: WebAudioTopology?
    private var outputProc: AudioDeviceIOProcID?
    private var outputDevice: AudioDeviceID = 0
    private var originalDefaultDevice: AudioDeviceID = 0
    private var originalOutputRate: Double = 0
    private var renderState: WebAudioRenderState?
    /// Frames the tap has delivered, for the self test report.
    private var inputFrameCount: Int64 { counters?.inputFrames ?? 0 }
    private var didConfigureOutput = false
    private var isStarting = false
    private var counters: WebAudioCounters?
    private var reportTask: Task<Void, Never>?
    /// Sample rate captured at `startOutputDump`, for the WAV header.
    private var dumpRate: Double = 88_200

    public init() {
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? false
    }

    public var summary: String {
        guard isEnabled else { return "网页 DSP 未启用" }
        if isActive { return "44.1 → 88.2 kHz · 2× FIR · 独占" }
        if let lastError { return lastError }
        return "网页播放时自动接管"
    }

    /// HAL calls can block (a pending TCC prompt makes them wait), so the
    /// whole chain runs off the main thread and only the observable state is
    /// published back on main.
    public func start() {
        guard isEnabled, !isActive, !isStarting else { return }
        isStarting = true
        // A pending system-audio-recording prompt makes the HAL call block
        // indefinitely. Surface that instead of leaving the UI silently idle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if self.isStarting {
                self.status = "等待系统音频录制授权…"
                self.lastError = "若没有弹出授权窗口，请到「系统设置 → 隐私与安全性 → 音频录制」允许 Jacket，然后重新点 2×。"
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let topology = WebAudioCapture.resolveTopology() else {
                    throw ChainError.noTopology
                }
                // A device-scoped *include* tap is the configuration that has
                // been verified end-to-end. A global/exclusive tap can block
                // the HAL when the IOProc is registered.
                let others = WebAudioCapture.audioProcesses()
                    .filter { $0.pid != getpid() }
                    .map(\.object)
                guard !others.isEmpty else { throw ChainError.noProcesses }
                try self.startChain(
                    topology: topology,
                    scope: .device(processes: others),
                    diagnosticMute: false
                )
                DispatchQueue.main.async {
                    self.isStarting = false
                    self.isActive = true
                    self.lastError = nil
                    self.status = "44.1 → 88.2 kHz · 2× FIR · 独占"
                }
            } catch {
                self.teardown()
                DispatchQueue.main.async {
                    self.isStarting = false
                    self.isActive = false
                    self.level = 0
                    self.lastError = error.localizedDescription
                    self.status = "启动失败"
                }
            }
        }
    }

    public func stop() {
        teardown()
        DispatchQueue.main.async {
            self.isStarting = false
            self.isActive = false
            self.level = 0
            self.status = self.isEnabled ? "网页播放时自动接管" : "关闭"
        }
    }

    private func teardown() {
        if let proc = outputProc, outputDevice != 0 {
            AudioDeviceStop(outputDevice, proc)
            AudioDeviceDestroyIOProcID(outputDevice, proc)
        }
        outputProc = nil
        capture?.stop()
        capture = nil
        renderState = nil

        if outputDevice != 0, didConfigureOutput {
            _ = OutputDeviceManager.configure(
                hogEnabled: false,
                requestedSampleRate: originalOutputRate,
                deviceID: outputDevice,
                allowSampleRateChange: false
            )
            if originalOutputRate > 0 {
                Self.setNominalRate(outputDevice, originalOutputRate)
            }
        }
        didConfigureOutput = false
        if originalDefaultDevice != 0 {
            Self.setDefaultOutputDevice(originalDefaultDevice)
        }
        outputDevice = 0
        originalDefaultDevice = 0
        originalOutputRate = 0
        topology = nil
        reportTask?.cancel()
        reportTask = nil
        counters = nil
    }

    public func setEnabled(_ value: Bool) {
        isEnabled = value
        if value { start() } else { stop() }
    }

    // MARK: - Diagnostic dump (the `webdump.trigger` hook)

    /// Arms an exact capture of the frames handed to the output device. The
    /// point is an A/B against a local file of the same track: if the two
    /// spectra agree, the difference the ear reports is in the stream, not in
    /// the chain.
    public func startOutputDump(seconds: Double) -> String {
        guard isActive, let state = renderState else {
            return "dump FAILED：2× 没有在运行（先打开 2× 并开始播放）"
        }
        let rate = outputDevice != 0 ? Self.nominalRate(outputDevice) : 88_200
        guard rate > 0 else { return "dump FAILED：读不到输出采样率" }
        dumpRate = rate
        let frames = Int(rate * max(1, min(seconds, 120)))
        state.upsampler.beginDump(frames: frames)
        return "dump armed rate=\(Int(rate)) frames=\(frames) seconds=\(Int(Double(frames) / rate))"
    }

    public func finishOutputDump() -> String {
        guard let state = renderState else { return "dump FAILED：链路已停止" }
        guard let samples = state.upsampler.endDump(), samples.count > 0 else {
            return "dump FAILED：没有采到任何帧（设备没有在拉数据？）"
        }
        let url = URL(fileURLWithPath: WebAudioDiagnostics.shared.path)
            .deletingLastPathComponent()
            .appendingPathComponent("webdump.wav")
        let frames = samples.count / 2
        do {
            try samples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                try WebAudioVerification.writeFloatWav(
                    url: url, storage: base, frames: frames, channels: 2, rate: dumpRate
                )
            }
            return "dump wav=\(url.path) frames=\(frames) rate=\(Int(dumpRate))\n"
        } catch {
            return "dump write FAILED \(error.localizedDescription)\n"
        }
    }

    deinit { stop() }

    // MARK: - Chain

    private func startChain(
        topology resolved: WebAudioTopology,
        scope: WebAudioCapture.TapScope,
        diagnosticMute: Bool,
        configureOutput: Bool = true
    ) throws {
        topology = resolved
        outputDevice = resolved.outputDeviceID
        originalDefaultDevice = Self.defaultOutputDevice()
        originalOutputRate = Self.nominalRate(resolved.outputDeviceID)
        didConfigureOutput = false

        let counters = WebAudioCounters()
        self.counters = counters
        WebAudioDiagnostics.shared.reset()
        WebAudioDiagnostics.shared.line(
            "=== start \(diagnosticMute ? "selftest" : "live") requested capture=\(Int(resolved.captureRate)) output=\(Int(resolved.outputRate)) ==="
        )

        // 1. Build the capture chain *before* touching routing or the audible
        //    device. Registering an aggregate IOProc while coreaudiod is
        //    migrating clients (or while the other endpoint is hogged) can
        //    block the HAL indefinitely — measured on macOS 27.
        //
        //    The kernel cannot be built yet: the tap's real rate is only known
        //    after it exists, and building from the *requested* rate is exactly
        //    how the pitch ends up wrong when the re-clock is refused.
        let holder = UpsamplerHolder()
        let captureEngine = WebAudioCapture()
        try captureEngine.start(topology: resolved, scope: scope, counters: counters) {
            samples, frames, channels in
            holder.upsampler?.push(samples, frames: frames, channels: channels)
        }
        capture = captureEngine

        let captureRate = captureEngine.effectiveCaptureRate > 0
            ? captureEngine.effectiveCaptureRate
            : resolved.captureRate
        WebAudioDiagnostics.shared.line(
            "capture clock before=\(Int(captureEngine.clockBefore)) after=\(Int(captureEngine.clockAfterChange)) effective=\(Int(captureRate))"
        )
        WebAudioDiagnostics.shared.line("tap: \(WebAudioCapture.describe(captureEngine.tapFormat))")
        for (index, format) in captureEngine.aggregateInputFormats.enumerated() {
            WebAudioDiagnostics.shared.line("aggregate input #\(index): \(WebAudioCapture.describe(format))")
        }
        if abs(captureRate - resolved.captureRate) > 1 {
            WebAudioDiagnostics.shared.line(
                "WARNING capture clock stayed at \(Int(captureRate)) instead of \(Int(resolved.captureRate)); the chain will follow the real clock"
            )
        }

        // 2. Audible device: clock, physical format, Hog. Asking for exactly
        //    2x the real capture clock keeps the ratio right even when the
        //    capture side refused to move.
        if configureOutput {
            let target = captureRate * 2
            let configured = OutputDeviceManager.configure(
                hogEnabled: true,
                requestedSampleRate: target,
                deviceID: resolved.outputDeviceID,
                allowSampleRateChange: true
            )
            guard configured.info.hogOwnerPID == getpid() else {
                throw ChainError.noHog(
                    configured.message ?? "Hog 属于 PID \(configured.info.hogOwnerPID)"
                )
            }
            didConfigureOutput = true
        }

        let outputRate = configureOutput
            ? Self.nominalRate(resolved.outputDeviceID)
            : resolved.outputRate
        let ratio = outputRate / max(1, captureRate)
        WebAudioDiagnostics.shared.line(
            "output clock=\(Int(outputRate)) ratio=\(String(format: "%.4f", ratio))"
        )
        if configureOutput {
            // Anything but 2x means we would be resampling by a ratio the kernel
            // does not implement — refuse instead of playing at the wrong pitch.
            guard abs(ratio - 2) <= 0.02 else {
                throw ChainError.rateRatio(captureRate, outputRate, ratio)
            }
        }

        guard let kernel = PolyphaseResampler.makeKernel(
            inputRate: captureRate,
            outputRate: configureOutput ? outputRate : captureRate * 2,
            filter: .polySincExt2,
            designSpec: nil
        ), let upsampler = RealtimeUpsampler(kernel: kernel, channels: 2, counters: counters) else {
            throw ChainError.noKernel
        }
        holder.upsampler = upsampler

        let state = WebAudioRenderState(
            upsampler: upsampler, diagnosticMute: diagnosticMute, counters: counters
        )
        renderState = state

        // 3. Our own output IOProc, bound to an explicit device ID.
        var proc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(
            &proc, resolved.outputDeviceID, nil
        ) { _, _, _, outData, _ in
            state.render(outData)
        }
        guard created == noErr, let proc else { throw ChainError.ioProc(created) }
        outputProc = proc
        let started = AudioDeviceStart(resolved.outputDeviceID, proc)
        guard started == noErr else { throw ChainError.ioStart(started) }

        // 4. Last: make the silent device the system default so WebKit renders
        //    into the already-running tap. Jacket's output is unaffected.
        Self.setDefaultOutputDevice(resolved.captureDeviceID)

        startReporting(capture: captureEngine, counters: counters, captureRate: captureRate, outputRate: outputRate)
    }

    private func startReporting(
        capture: WebAudioCapture,
        counters: WebAudioCounters,
        captureRate: Double,
        outputRate: Double
    ) {
        reportTask?.cancel()
        reportTask = Task { @MainActor [weak self] in
            var lastIn: Int64 = 0
            var lastOut: Int64 = 0
            var lastUnder: Int64 = 0
            var lastOver: Int64 = 0
            var lastStamp = Date()
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.renderState != nil else { return }
                // Only the first half minute is logged: enough to see whether
                // the two clocks agree, without growing a file forever.
                guard tick < 30 else { return }
                tick += 1
                // Rates must be divided by the *measured* interval: a main
                // actor wake-up that lands 4% late would otherwise report a
                // 4% pitch error that does not exist.
                let now = Date()
                let elapsed = max(0.2, now.timeIntervalSince(lastStamp))
                lastStamp = now
                let inFrames = counters.inputFrames - lastIn
                let outFrames = counters.outputFrames - lastOut
                let under = counters.underrunFrames - lastUnder
                let over = counters.overrunFrames - lastOver
                lastIn = counters.inputFrames
                lastOut = counters.outputFrames
                lastUnder = counters.underrunFrames
                lastOver = counters.overrunFrames
                if tick == 1 || tick % 2 == 0 {
                    let inLayout = "\(counters.inputBuffers)x ch\(counters.inputChannels)"
                    let outLayout = "\(counters.outputBuffers)x ch\(counters.outputChannels) frame\(counters.bufferSize)"
                    WebAudioDiagnostics.shared.line(String(
                        format: "tick %d in=%.0f/s out=%.0f/s ratio=%.4f under=%lld over=%lld level=%.3f inLayout=%@ outLayout=%@ dt=%.2fs",
                        tick, Double(inFrames) / elapsed, Double(outFrames) / elapsed,
                        Double(outFrames) / max(1, Double(inFrames)),
                        under, over, capture.level, inLayout, outLayout, elapsed
                    ))
                }
            }
        }
    }

    private enum ChainError: LocalizedError {
        case noTopology
        case noProcesses
        case noHog(String)
        case clockMismatch
        case noKernel
        case ioProc(OSStatus)
        case ioStart(OSStatus)
        case rateRatio(Double, Double, Double)

        var errorDescription: String? {
            switch self {
            case .noTopology: return "找不到内置扬声器 / 耳机这一对设备"
            case .noProcesses: return "HAL 里没有可捕获的音频进程"
            case .noHog(let reason): return "无法独占耳机输出：\(reason)"
            case .clockMismatch: return "耳机时钟没有切到目标采样率"
            case .noKernel: return "无法生成 2× 多相滤波器"
            case .ioProc(let s): return "输出 IOProc 创建失败（\(s)）"
            case .ioStart(let s): return "输出 IOProc 启动失败（\(s)）"
            case .rateRatio(let capture, let output, let ratio):
                return String(
                    format: "采样率比例不是 2×：捕获 %.0f Hz、输出 %.0f Hz（%.4f）。已在 webdsp.log 记录实际格式。",
                    capture, output, ratio
                )
            }
        }
    }

    // MARK: - Core Audio helpers

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var value = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &value
        )
        return value
    }

    private static func setDefaultOutputDevice(_ device: AudioDeviceID) {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var value = device
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &value
        )
    }

    private static func nominalRate(_ device: AudioDeviceID) -> Double {
        var address = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        var value = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        _ = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return value
    }

    private static func setNominalRate(_ device: AudioDeviceID, _ rate: Double) {
        guard rate > 0, abs(nominalRate(device) - rate) > 1 else { return }
        var address = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        for _ in 0..<8 {
            if AudioObjectSetPropertyData(
                device, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &value
            ) == noErr { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        for _ in 0..<12 where abs(nominalRate(device) - rate) > 1 {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}

// MARK: - Self test

// MARK: - Self test

extension WebAudioBridge {
    /// Full-chain verification from inside a bundled app: generate a 440 Hz
    /// sine on the capture device, let the *muted device-scoped* tap feed the
    /// 2x FIR, and measure what the headphone IOProc would have written. The
    /// output is muted for the test so nothing is audible.
    ///
    /// Expected: RMS ≈ 0.1768, zero-crossing rate ≈ 440/captureRate, and the
    /// output runs at exactly twice the capture rate. A crossing rate twice
    /// that value would mean the 2x stage was skipped.
    public static func runSelfTest(seconds: Double = 2) -> String {
        let bridge = WebAudioBridge()
        bridge.isEnabled = true
        var report = ""
        // Use the 48/96 family: both devices are already there, so no clock
        // write is attempted while the sine generator has I/O running.
        guard let topology = WebAudioCapture.resolveTopology() else {
            return "topology=FAILED\n"
        }
        report += "topology capture=\(topology.captureUID)@\(topology.captureRate) "
        report += "output=\(topology.outputUID)@\(topology.outputRate) (Speakers reclocked)\n"

        // Re-clock before starting the generator: a clock write tears down the
        // device's existing streams, so doing it afterwards would kill the very
        // tone we are measuring and make every rate reading meaningless.
        let settled = WebAudioCapture.setClock(
            deviceID: topology.captureDeviceID, rate: topology.captureRate
        )
        report += "capture clock settled at \(Int(settled))\n"

        // The tone must start first, otherwise this process has no audio
        // object in the HAL and the include-scoped tap has nothing to tap.
        var phase = 0.0
        var sourceFrames = 0
        var sourceCalls = 0
        var sourceBlockFrames = 0
        var sourceProc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(
            &sourceProc, topology.captureDeviceID, nil
        ) { _, _, _, outData, _ in
            sourceCalls += 1
            for buffer in UnsafeMutableAudioBufferListPointer(outData) {
                guard let data = buffer.mData else { continue }
                let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let channels = max(1, Int(buffer.mNumberChannels))
                let floats = data.assumingMemoryBound(to: Float.self)
                var localPhase = phase
                for index in stride(from: 0, to: count, by: channels) {
                    let value = Float(0.25 * sin(localPhase))
                    for channel in 0..<channels where index + channel < count {
                        floats[index + channel] = value
                    }
                    localPhase += 2 * Double.pi * 440 / topology.captureRate
                }
                phase = localPhase.truncatingRemainder(dividingBy: 2 * Double.pi)
                sourceFrames += count / channels
                if sourceBlockFrames == 0 { sourceBlockFrames = count / channels }
            }
        }
        guard created == noErr, let sourceProc else {
            return report + "source IOProc FAILED \(created)\n"
        }
        let startStatus = AudioDeviceStart(topology.captureDeviceID, sourceProc)
        report += "source IOProc=\(created) start=\(startStatus)\n"
        Thread.sleep(forTimeInterval: 0.4)

        func stopSource() {
            AudioDeviceStop(topology.captureDeviceID, sourceProc)
            AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
        }

        let me = getpid()
        let selfObjects = WebAudioCapture.audioProcesses()
            .filter { $0.pid == me }.map(\.object)
        report += "self process objects=\(selfObjects.count)\n"
        guard !selfObjects.isEmpty else {
            stopSource()
            return report + "RESULT 进程未出现在 HAL\n"
        }

        do {
            try bridge.startChain(
                topology: topology,
                scope: .device(processes: selfObjects),
                diagnosticMute: true,
                configureOutput: false
            )
            report += "chain started (muted device tap + 2x FIR, output device untouched)\n"
        } catch {
            stopSource()
            bridge.stop()
            return report + "chain FAILED: \(error.localizedDescription)\n"
        }

        Thread.sleep(forTimeInterval: seconds)
        stopSource()

        let state = bridge.renderState
        let inputFrames = bridge.inputFrameCount
        let rms = (state?.sampleCount ?? 0) > 0
            ? ((state?.sumSquares ?? 0) / Double(state?.sampleCount ?? 1)).squareRoot()
            : 0
        let crossingRate = (state?.sampleCount ?? 0) > 1
            ? Double(state?.crossings ?? 0) / Double(state?.sampleCount ?? 1)
            : 0
        let expected = 440.0 / topology.captureRate
        let healthy = rms > 0.05 && abs(crossingRate - expected) < expected * 0.35
        report += String(
            format: "RESULT inputFrames=%lld outputFrames=%lld rms=%.5f peak=%.4f crossingRate=%.5f expected=%.5f DSP_OK=%@\n",
            inputFrames, state?.totalFrames ?? 0, rms, state?.peak ?? 0,
            crossingRate, expected, healthy ? "YES" : "NO"
        )
        report += String(
            format: "playedFrames=%d/%d (startup prefill is expected silence)\n",
            state?.playedFrames ?? 0, state?.totalFrames ?? 0
        )
        // Distinguishes "the tap under-delivers" from "our generator does".
        report += String(
            format: "source frames=%d calls=%d block=%d ≈%.0f fps\n",
            sourceFrames, sourceCalls, sourceBlockFrames,
            Double(sourceFrames) / max(0.001, seconds)
        )
        report += "webdsp.log: \(WebAudioDiagnostics.shared.path)\n"
        bridge.stop()
        for device in WebAudioCapture.allDevices()
        where device.uid == topology.captureUID || device.uid == topology.outputUID {
            report += "restored \(device.uid)=\(device.rate)\n"
        }
        report += "defaultOutput=\(defaultOutputDevice())\n"
        return report
    }
}

// MARK: - Offline DSP verification

extension WebAudioBridge {
    /// Verifies the real-time upsampler against the already-validated
    /// whole-file `PolyphaseStreamRenderer`, without touching Core Audio or
    /// requiring the system-audio recording permission.
    ///
    /// Feeds two seconds of 440 Hz stereo at 44.1 kHz through both renderers
    /// and compares sample-by-sample; also checks the output is exactly 2x
    /// and that the tone's frequency is unchanged (zero-crossing rate).
    public static func runOfflineDSPCheck() -> String {
        let inputRate = 44_100.0
        let outputRate = 88_200.0
        let frames = 44_100 * 2
        guard let kernel = PolyphaseResampler.makeKernel(
            inputRate: inputRate,
            outputRate: outputRate,
            filter: .polySincExt2,
            designSpec: nil
        ), let stream = RealtimeUpsampler(kernel: kernel, channels: 2) else {
            return "WEBDSP kernel=FAILED\n"
        }

        let interleaved = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        let mono = UnsafeMutablePointer<Double>.allocate(capacity: frames)
        defer {
            interleaved.deallocate()
            mono.deallocate()
        }
        for frame in 0..<frames {
            let value = 0.25 * sin(2 * Double.pi * 440 * Double(frame) / inputRate)
            mono[frame] = value
            let short = Float(value)
            interleaved[frame * 2] = short
            interleaved[frame * 2 + 1] = short
        }

        // Whole-file reference: one block plus the final zero flush.
        let reference = PolyphaseResampler.PolyphaseStreamRenderer(kernel: kernel, channelCount: 2)
        let block: [[Double]] = [
            Array(UnsafeBufferPointer(start: mono, count: frames)),
            Array(UnsafeBufferPointer(start: mono, count: frames))
        ]
        let head = reference.process(block)
        let tail = reference.finish()
        let expected = head[0] + tail[0]

        // Real-time renderer: interleave push and pull exactly like the two
        // IOProcs do. Pushing the whole file at once would lap the 32k-frame
        // ring and is not a valid test of a streaming renderer.
        let pushBlock = 512
        let pullBlock = 1024
        let buffers = AudioBufferList.allocate(maximumBuffers: 2)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: pullBlock)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: pullBlock)
        defer { left.deallocate(); right.deallocate() }
        buffers[0].mNumberChannels = 1
        buffers[0].mDataByteSize = UInt32(pullBlock * MemoryLayout<Float>.size)
        buffers[0].mData = UnsafeMutableRawPointer(left)
        buffers[1].mNumberChannels = 1
        buffers[1].mDataByteSize = UInt32(pullBlock * MemoryLayout<Float>.size)
        buffers[1].mData = UnsafeMutableRawPointer(right)

        var collected = [Double]()
        collected.reserveCapacity(expected.count)
        var pushed = 0
        var played = 0
        var iterations = 0
        let iterationLimit = frames * 4 / pushBlock + 64
        while iterations < iterationLimit {
            iterations += 1
            if pushed < frames {
                let count = min(pushBlock, frames - pushed)
                stream.push(interleaved.advanced(by: pushed * 2), frames: count, channels: 2)
                pushed += count
            }
            let count = stream.pull(buffers, frames: pullBlock)
            // Only the first `count` frames are real audio; the prefill gap
            // and any underrun are zero-filled and must not shift alignment.
            for frame in 0..<count {
                collected.append(Double(left[frame]))
            }
            played += count
            if pushed >= frames, collected.count >= expected.count { break }
            if pushed >= frames, count == 0, played > 0 { break }
        }

        let comparable = min(collected.count, expected.count)
        var maxError = 0.0
        var sumSquares = 0.0
        var crossings = 0
        var previous = 0.0
        var hasPrevious = false
        for index in 0..<comparable {
            let value = collected[index]
            maxError = max(maxError, abs(value - expected[index]))
            sumSquares += value * value
            if hasPrevious, (value >= 0) != (previous >= 0) { crossings += 1 }
            previous = value
            hasPrevious = true
        }
        let rms = (sumSquares / Double(max(1, comparable))).squareRoot()
        let crossingRate = Double(crossings) / Double(max(1, comparable))
        let expectedCrossing = 440 / inputRate
        let healthy = maxError < 1e-6   // Float32 tap input quantises vs the Double reference
            && abs(crossingRate - expectedCrossing) < expectedCrossing * 0.05
            && rms > 0.15
        return String(
            format: "WEBDSP taps=%d referenceFrames=%d streamFrames=%d played=%d maxError=%.3e rms=%.5f crossing=%.5f expected=%.5f PASS=%@\n",
            kernel.info.tapsPerPhase, expected.count, collected.count, played,
            maxError, rms, crossingRate, expectedCrossing, healthy ? "YES" : "NO"
        )
    }
}
