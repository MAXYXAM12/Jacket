import CoreAudio
import Foundation

/// The two-clock topology that lets web playback go through Jacket's own DSP.
///
/// On Apple Silicon the built-in speakers and the built-in headphone jack are
/// *separate* AudioDevice objects with independent nominal sample rates. That
/// is the key fact: the web player can render at 44.1 kHz into a muted
/// "capture" device while Jacket renders the 2x-upsampled result at 88.2 kHz
/// into the headphone device with Hog Mode. A single device cannot do this —
/// its one clock would force the source to resample before we ever see it.
///
/// Verified on this machine (macOS 27):
///   speakers 48000 → 44100 leaves headphones at 96000  (INDEPENDENT=true)
///   tap format: 2ch / 32-bit Float / follows the capture device clock
///   tap RMS of a 0.25 sine: 0.17675, peak 0.2500 (theoretical 0.25/sqrt(2))
public struct WebAudioTopology: Equatable, Sendable {
    public var captureDeviceID: AudioDeviceID
    public var captureUID: String
    public var captureRate: Double
    public var outputDeviceID: AudioDeviceID
    public var outputUID: String
    public var outputRate: Double

    /// 44.1-family source on the capture side, 88.2 on the output side.
    public static let fortyFourOne = (capture: 44_100.0, output: 88_200.0)
    /// 48-family source on the capture side, 96 on the output side.
    public static let fortyEight = (capture: 48_000.0, output: 96_000.0)
}

/// Captures another process's *pre-device* PCM through a Core Audio process
/// tap. This is the audio half of "web playback through Jacket": the web view
/// still decodes and controls playback, but its output is muted on the
/// capture device and handed to us as Float32 samples.
///
/// Two non-obvious requirements, both established by measurement:
/// 1. `kAudioAggregateDeviceTapListKey` needs an array of **dictionaries**
///    (`[{SubTapUID: uid, SubTapDriftCompensation: true}]`). Passing an array
///    of UID strings creates an aggregate with no input stream at all.
/// 2. The host app must declare `NSAudioCaptureUsageDescription` and have
///    been granted system-audio recording permission. Without it the HAL
///    returns success, creates the streams and runs the IOProc, but fills
///    every buffer with zeros — no error anywhere.
public final class WebAudioCapture: @unchecked Sendable {
    public enum CaptureError: Error, LocalizedError {
        case noCaptureDevice(String)
        case noProcess(String)
        case tapCreation(OSStatus)
        case aggregateCreation(OSStatus)
        case ioProcCreation(OSStatus)
        case ioProcStart(OSStatus)
        case sampleRate(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .noCaptureDevice(let uid): return "找不到捕获设备 \(uid)"
            case .noProcess(let reason): return "找不到要捕获的音频进程：\(reason)"
            case .tapCreation(let s): return "创建进程 tap 失败（\(s)）"
            case .aggregateCreation(let s): return "创建聚合设备失败（\(s)）"
            case .ioProcCreation(let s): return "创建 IOProc 失败（\(s)）"
            case .ioProcStart(let s): return "启动 IOProc 失败（\(s)）"
            case .sampleRate(let s): return "设置捕获设备采样率失败（\(s)）"
            }
        }
    }

    /// Called on the real-time audio thread. Do not allocate, lock or do Swift
    /// ARC work here. `channels` is the interleaved channel count.
    public typealias SampleSink = (UnsafePointer<Float>, Int, Int) -> Void

    /// Which processes the tap should see.
    public enum TapScope {
        /// Only the listed processes, and only audio destined for the capture
        /// device's stream 0. Precise, but WebKit's media process can change.
        case device(processes: [AudioObjectID])
        /// Everything except the listed processes. Used in production: after
        /// Jacket has pointed the system default output at the capture device,
        /// all other audio lands there anyway, so this is both simpler and
        /// robust against WebKit moving playback between helper processes.
        case global(excluding: [AudioObjectID])
    }

    private var tapID: AudioObjectID = 0
    private var aggregateID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private var captureDeviceID: AudioDeviceID = 0
    private var originalCaptureRate: Double?
    private var sink: SampleSink?
    private var running = false

    /// Smoothed RMS of the most recent block, for UI level meters (not a
    /// measurement instrument — it is written from the audio thread).
    public private(set) var level: Double = 0

    /// The format the tap actually handed us, which is *not* necessarily the
    /// rate we asked the device for (the write is asynchronous and is refused
    /// while another client holds the device). Building the 2x kernel from the
    /// requested rate instead of this one shifts the pitch by the ratio.
    public private(set) var tapFormat: AudioStreamBasicDescription?
    public private(set) var aggregateInputFormats: [AudioStreamBasicDescription] = []
    public private(set) var effectiveCaptureRate: Double = 0
    private var counters: WebAudioCounters?

    /// Requested vs. actual clock, for the startup report.
    public private(set) var clockBefore: Double = 0
    public private(set) var clockAfterChange: Double = 0

    public var isRunning: Bool { running }

    deinit { stop() }

    // MARK: - Device discovery

    public static func allDevices() -> [(id: AudioDeviceID, uid: String, name: String, rate: Double, rates: [Double])] {
        var address = addressOf(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.map { id in
            (id, stringProperty(kAudioDevicePropertyDeviceUID, on: id),
             stringProperty(kAudioObjectPropertyName, on: id),
             doubleProperty(kAudioDevicePropertyNominalSampleRate, on: id),
             availableRates(id))
        }
    }

    /// Resolves the default built-in pair and checks that both clocks can be
    /// set to the requested rates. Does not change anything.
    public static func resolveTopology(
        captureUID: String = "BuiltInSpeakerDevice",
        outputUID: String = "BuiltInHeadphoneOutputDevice",
        rates: (capture: Double, output: Double) = WebAudioTopology.fortyFourOne
    ) -> WebAudioTopology? {
        let devices = allDevices()
        guard let capture = devices.first(where: { $0.uid == captureUID }),
              let output = devices.first(where: { $0.uid == outputUID }),
              capture.id != output.id else { return nil }
        guard capture.rates.contains(rates.capture), output.rates.contains(rates.output) else { return nil }
        return WebAudioTopology(
            captureDeviceID: capture.id, captureUID: capture.uid, captureRate: rates.capture,
            outputDeviceID: output.id, outputUID: output.uid, outputRate: rates.output
        )
    }

    /// Audio process objects currently visible to the HAL, with their PIDs and
    /// bundle IDs. WebKit media playback lives in `com.apple.WebKit.GPU`.
    public static func audioProcesses() -> [(object: AudioObjectID, pid: pid_t, bundle: String)] {
        var address = addressOf(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.map { object in
            var pidAddress = addressOf(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectGetPropertyData(object, &pidAddress, 0, nil, &pidSize, &pid)
            return (object, pid, stringProperty(kAudioProcessPropertyBundleID, on: object))
        }
    }

    // MARK: - Lifecycle

    /// Starts capturing on the topology's capture device, muting the tapped
    /// processes' contribution to that device so nothing is heard twice.
    public func start(
        topology: WebAudioTopology,
        scope: TapScope,
        counters: WebAudioCounters? = nil,
        sink: @escaping SampleSink
    ) throws {
        stop()
        self.counters = counters
        switch scope {
        case .device(let processes):
            guard !processes.isEmpty else { throw CaptureError.noProcess("列表为空") }
        case .global:
            break
        }
        captureDeviceID = topology.captureDeviceID

        // The capture clock is the source clock. Changing it is asynchronous
        // (measured 0/7/370 ms), so poll before creating the tap — its format
        // mirrors the device stream format at creation time.
        let before = Self.doubleProperty(kAudioDevicePropertyNominalSampleRate, on: topology.captureDeviceID)
        clockBefore = before
        if abs(before - topology.captureRate) > 1 {
            originalCaptureRate = before
            var address = Self.addressOf(kAudioDevicePropertyNominalSampleRate)
            var wanted = topology.captureRate
            let status = AudioObjectSetPropertyData(
                topology.captureDeviceID, &address, 0, nil,
                UInt32(MemoryLayout<Double>.size), &wanted
            )
            guard status == noErr else { throw CaptureError.sampleRate(status) }
            for _ in 0..<16 {
                let now = Self.doubleProperty(
                    kAudioDevicePropertyNominalSampleRate, on: topology.captureDeviceID
                )
                if abs(now - topology.captureRate) <= 1 { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        // Whatever the loop achieved is the truth; the caller must build the
        // kernel from this, not from `topology.captureRate`. A refused re-clock
        // (another client still holds the device) otherwise silently runs the
        // whole chain at the wrong ratio: wrong pitch *and* a permanent
        // overflow/underrun.
        clockAfterChange = Self.doubleProperty(
            kAudioDevicePropertyNominalSampleRate, on: topology.captureDeviceID
        )

        let description: CATapDescription
        switch scope {
        case .device(let processes):
            // Only audio *destined for the capture device's stream 0*. Nothing
            // else on the machine is relevant.
            description = CATapDescription(
                __processes: processes.map { NSNumber(value: $0) },
                andDeviceUID: topology.captureUID,
                withStream: 0
            )
        case .global(let excluding):
            // `stereoGlobalTapButExcludeProcesses:` is a designated
            // initialiser and therefore produces a description the HAL
            // accepts (unlike `CATapDescription()`).
            description = CATapDescription(
                stereoGlobalTapButExcludeProcesses: excluding
            )
        }
        description.name = "Jacket Web Audio"
        description.isPrivate = true
        description.muteBehavior = .muted

        var createdTap = AudioObjectID(0)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTap)
        guard tapStatus == noErr, createdTap != 0 else { throw CaptureError.tapCreation(tapStatus) }
        tapID = createdTap

        let tapUID = Self.stringProperty(kAudioTapPropertyUID, on: tapID)
        guard !tapUID.isEmpty else { throw CaptureError.tapCreation(-1) }

        // The tap's format is authoritative: it is what will actually arrive in
        // `inData`, regardless of what we asked the device for.
        let format = Self.streamDescription(kAudioTapPropertyFormat, on: tapID)
        tapFormat = format
        effectiveCaptureRate = format.map(\.mSampleRate) ?? clockAfterChange

        // The aggregate must be built in one call with the tap list as
        // dictionaries. Setting `kAudioAggregateDevicePropertyTapList` after
        // creation produces an input stream that stays silent here.
        var aggregate = AudioObjectID(0)
        let aggregateStatus = AudioHardwareCreateAggregateDevice([
            kAudioAggregateDeviceNameKey: "Jacket Web Audio",
            kAudioAggregateDeviceUIDKey: "app.jacket.webaudio.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: topology.captureUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: topology.captureUID] as CFDictionary
            ],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUID,
                 kAudioSubTapDriftCompensationKey: true] as CFDictionary
            ]
        ] as CFDictionary, &aggregate)
        guard aggregateStatus == noErr, aggregate != 0 else {
            throw CaptureError.aggregateCreation(aggregateStatus)
        }
        aggregateID = aggregate

        // The aggregate is created synchronously but its streams are
        // published by coreaudiod a moment later. Registering the IOProc
        // immediately can block forever in `_TellServerAboutStreamUsage`
        // (reproduced on macOS 27). Wait until the input stream exists.
        for _ in 0..<20 {
            if Self.inputStreamCount(aggregate) > 0 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        aggregateInputFormats = Self.inputStreams(aggregate)
            .compactMap { Self.streamDescription(kAudioStreamPropertyVirtualFormat, on: $0) }
        if let first = aggregateInputFormats.first, effectiveCaptureRate == 0 {
            effectiveCaptureRate = first.mSampleRate
        }

        // Even when the input stream is already published, coreaudiod may still
        // be wiring the aggregate. Registering an IOProc in that window blocks
        // forever inside `_TellServerAboutStreamUsage` (reproduced on macOS 27;
        // it looks like a permission hang but is a race). The earlier clock
        // polling used to hide this by accident.
        Thread.sleep(forTimeInterval: 0.25)

        self.sink = sink
        var proc: AudioDeviceIOProcID?
        let creation = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) {
            [weak self] _, inData, _, outData, _ in
            guard let self else { return }
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            var squared = 0.0
            var frames = 0
            if let counters = self.counters, counters.inputBuffers == 0, let first = input.first {
                // Recorded once: whether the tap delivers one interleaved buffer
                // or one buffer per channel is the difference between a correct
                // 2x stream and one running at twice the intended rate.
                counters.inputBuffers = input.count
                counters.inputChannels = Int(first.mNumberChannels)
                counters.bufferSize = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            }
            for buffer in input {
                guard let data = buffer.mData else { continue }
                let samples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let channels = max(1, Int(buffer.mNumberChannels))
                let framesInBuffer = samples / channels
                self.sink?(data.assumingMemoryBound(to: Float.self), framesInBuffer, channels)
                let floats = data.assumingMemoryBound(to: Float.self)
                for index in 0..<samples {
                    let value = Double(floats[index])
                    squared += value * value
                }
                frames += samples
            }
            if frames > 0 {
                let rms = (squared / Double(frames)).squareRoot()
                self.level = self.level * 0.8 + rms * 0.2
            }
            // The aggregate owns the real device as a sub-device; we must not
            // write the captured audio back to it.
            for buffer in UnsafeMutableAudioBufferListPointer(outData) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
        guard creation == noErr, let proc else { throw CaptureError.ioProcCreation(creation) }
        ioProcID = proc
        let startStatus = AudioDeviceStart(aggregate, proc)
        guard startStatus == noErr else { throw CaptureError.ioProcStart(startStatus) }
        running = true
    }

    public func stop() {
        if let proc = ioProcID, aggregateID != 0 {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
        }
        ioProcID = nil
        if aggregateID != 0 { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = 0
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
        tapID = 0
        if let original = originalCaptureRate, captureDeviceID != 0 {
            // The clock write is asynchronous and is refused while another
            // client still has I/O running on the device. Callers should stop
            // their source IOProc first; retry anyway so a stray client does
            // not leave the machine on the wrong sample rate.
            var address = Self.addressOf(kAudioDevicePropertyNominalSampleRate)
            var value = original
            for _ in 0..<8 {
                if AudioObjectSetPropertyData(
                    captureDeviceID, &address, 0, nil,
                    UInt32(MemoryLayout<Double>.size), &value
                ) == noErr { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            for _ in 0..<10 {
                let now = Self.doubleProperty(
                    kAudioDevicePropertyNominalSampleRate, on: captureDeviceID
                )
                if abs(now - original) <= 1 { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            originalCaptureRate = nil
        }
        captureDeviceID = 0
        sink = nil
        running = false
        level = 0
    }

    // MARK: - Core Audio helpers

    private static func addressOf(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Sets a device clock and waits for it to settle (the write is
    /// asynchronous). Returns what the device actually reports afterwards, so a
    /// caller can build a resampler from the truth instead of the request.
    @discardableResult
    public static func setClock(deviceID: AudioDeviceID, rate: Double, timeout: TimeInterval = 1.2) -> Double {
        var address = addressOf(kAudioDevicePropertyNominalSampleRate)
        var wanted = rate
        if AudioObjectSetPropertyData(
            deviceID, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &wanted
        ) != noErr {
            return doubleProperty(kAudioDevicePropertyNominalSampleRate, on: deviceID)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let now = doubleProperty(kAudioDevicePropertyNominalSampleRate, on: deviceID)
            if abs(now - rate) <= 1 { return now }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return doubleProperty(kAudioDevicePropertyNominalSampleRate, on: deviceID)
    }

    private static func inputStreamCount(_ device: AudioDeviceID) -> Int {
        inputStreams(device).count
    }

    private static func inputStreams(_ device: AudioDeviceID) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            device, &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var streams = [AudioStreamID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else {
            return []
        }
        return streams
    }

    /// Any `AudioStreamBasicDescription`-shaped Core Audio property (tap
    /// format, stream virtual format).
    private static func streamDescription(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID
    ) -> AudioStreamBasicDescription? {
        var address = addressOf(selector)
        var value = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    /// Human-readable one-liner used by the startup report.
    public static func describe(_ format: AudioStreamBasicDescription?) -> String {
        guard let format else { return "nil" }
        let interleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        return String(
            format: "%.0f Hz · %d ch · %d bit · %@ · bytesPerFrame=%d",
            format.mSampleRate, format.mChannelsPerFrame, format.mBitsPerChannel,
            interleaved ? "interleaved" : "non-interleaved",
            format.mBytesPerFrame
        )
    }

    private static func stringProperty(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID
    ) -> String {
        var address = addressOf(selector)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? ((value as String?) ?? "") : ""
    }

    private static func doubleProperty(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID
    ) -> Double {
        var address = addressOf(selector)
        var value = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        _ = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return value
    }

    private static func availableRates(_ device: AudioDeviceID) -> [Double] {
        var address = addressOf(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ranges) == noErr else {
            return []
        }
        return ranges.map(\.mMinimum)
    }
}

// MARK: - Self test

private final class WebAudioMeter: @unchecked Sendable {
    var sumSquares = 0.0
    var peak = 0.0
    var frames = 0
}

extension WebAudioCapture {
    /// End-to-end check of the production configuration: a 0.25-amplitude sine
    /// is generated on the capture device, then the *muted* device-scoped tap
    /// must deliver it unchanged. A healthy result is RMS ≈ 0.1768 / peak 0.25.
    ///
    /// This only returns real audio when called inside a bundled app that
    /// declares `NSAudioCaptureUsageDescription` and has been granted system
    /// audio recording permission — a bare command-line binary silently gets
    /// zeros. Run it from the GUI session via the `webtap.trigger` hook.
    public static func runSelfTest(seconds: Double = 2) -> String {
        var report = ""
        guard let topology = resolveTopology() else {
            return "topology=FAILED 找不到 BuiltInSpeakerDevice / BuiltInHeadphoneOutputDevice 这一对设备\n"
        }
        report += "topology capture=\(topology.captureUID)@\(topology.captureRate) "
        report += "output=\(topology.outputUID)@\(topology.outputRate)\n"

        var phase = 0.0
        var sourceProc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(
            &sourceProc, topology.captureDeviceID, nil
        ) { _, _, _, outData, _ in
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
            }
        }
        guard created == noErr, let sourceProc else {
            return report + "source IOProc creation=\(created) FAILED\n"
        }
        let sourceStart = AudioDeviceStart(topology.captureDeviceID, sourceProc)
        report += "source IOProc=\(created) start=\(sourceStart)\n"
        if sourceStart != noErr {
            AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
            return report + "RESULT Speakers 无法启动 I/O（耳机插入时被禁用？）\n"
        }
        Thread.sleep(forTimeInterval: 0.4)

        let me = getpid()
        let candidates = audioProcesses().filter { $0.pid == me }.map(\.object)
        report += "self process objects=\(candidates.count)\n"
        guard !candidates.isEmpty else {
            AudioDeviceStop(topology.captureDeviceID, sourceProc)
            AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
            return report + "RESULT 进程未在 HAL 中出现\n"
        }

        let meter = WebAudioMeter()
        let capture = WebAudioCapture()
        do {
            try capture.start(topology: topology, scope: .device(processes: candidates)) { samples, frames, channels in
                let count = frames * channels
                for index in 0..<count {
                    let value = Double(samples[index])
                    meter.sumSquares += value * value
                    meter.peak = max(meter.peak, abs(value))
                }
                meter.frames += frames
            }
            report += "capture started (tap muted, device-scoped)\n"
            Thread.sleep(forTimeInterval: seconds)
        } catch {
            report += "capture FAILED: \(error.localizedDescription)\n"
        }
        // Release the source I/O before restoring the clock: macOS refuses a
        // nominal-rate write while a client still runs on the device.
        AudioDeviceStop(topology.captureDeviceID, sourceProc)
        AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
        capture.stop()

        let total = meter.frames * 2
        let rms = total > 0 ? (meter.sumSquares / Double(total)).squareRoot() : 0
        report += String(
            format: "RESULT frames=%d rms=%.5f peak=%.4f expectedRMS=0.17678 expectedPeak=0.2500 PCM_OK=%@\n",
            meter.frames, rms, meter.peak, rms > 0.05 ? "YES" : "NO"
        )
        let rates = allDevices().filter { $0.uid == topology.captureUID || $0.uid == topology.outputUID }
        for device in rates {
            report += "restored \(device.uid)=\(device.rate)\n"
        }
        return report
    }
}
