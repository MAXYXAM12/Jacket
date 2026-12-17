import Accelerate
import CoreAudio
import Foundation

/// Measurement instruments for the web-playback chain.
///
/// The chain has exactly three electrical stages:
///
///   WebKit → [1] system mixer + muted device tap → [2] 2x FIR → [3] headphone
///   device (Float32 into an 88.2 kHz Hog'd stream)
///
/// Stage 2 can be measured completely offline (`runFrequencyResponseProbe`).
/// Stage 1 is the only one that can silently colour the signal — macOS may
/// place device-specific DSP (bass protection, volume scaling) before or after
/// the tap point — so it gets its own bundled-app test (`runTapToneTest`).
/// Stage 3 is a plain Float32 write to a stream whose physical format is set to
/// Float32, so it cannot shape the spectrum; it needs no separate probe.
public enum WebAudioVerification {
    /// Tones used by both the offline and the in-app probes. Low frequencies
    /// dominate the list on purpose: "bass sounds weaker" is the symptom being
    /// tested, and 30 Hz is where a protective high-pass would show up first.
    public static let probeTones: [Double] = [30, 60, 120, 240, 480, 1000, 4000]

    // MARK: - Tone measurement

    /// Least-squares projection onto sine/cosine at `frequency`, returning the
    /// fitted amplitude, phase and the RMS of whatever did not fit (THD+N when
    /// the input is a single tone).
    static func analyse(
        _ samples: [Double],
        rate: Double,
        frequency: Double
    ) -> (amplitude: Double, phase: Double, residualRms: Double) {
        let count = samples.count
        guard count > 8 else { return (0, 0, 0) }
        let omega = 2 * Double.pi * frequency / rate
        var sinSum = 0.0
        var cosSum = 0.0
        for index in 0..<count {
            let angle = omega * Double(index)
            sinSum += samples[index] * sin(angle)
            cosSum += samples[index] * cos(angle)
        }
        let a = 2 * sinSum / Double(count)   // coefficient of sin
        let b = 2 * cosSum / Double(count)   // coefficient of cos
        let amplitude = (a * a + b * b).squareRoot()
        let phase = atan2(b, a)
        var residual = 0.0
        for index in 0..<count {
            let angle = omega * Double(index)
            let fitted = a * sin(angle) + b * cos(angle)
            let error = samples[index] - fitted
            residual += error * error
        }
        return (amplitude, phase, (residual / Double(count)).squareRoot())
    }

    static func decibels(_ ratio: Double) -> Double {
        ratio > 1e-12 ? 20 * log10(ratio) : -240
    }

    // MARK: - Offline: the 2x FIR stage

    /// Streams one tone through the *production* `RealtimeUpsampler` (not the
    /// whole-file reference) and returns the output of the left channel.
    ///
    /// Push and pull are interleaved exactly like the two IOProcs do; pushing
    /// the whole file at once would lap the 32k-frame ring and is not a valid
    /// test of a streaming renderer.
    static func renderTone(
        kernel: FilterKernel,
        frequency: Double,
        seconds: Double,
        amplitude: Double = 0.25,
        inputRate: Double = 44_100
    ) -> [Double] {
        guard let stream = RealtimeUpsampler(kernel: kernel, channels: 2) else { return [] }
        let inputFrames = Int(inputRate * seconds)
        let pushBlock = 512
        let pullBlock = 1024

        let interleaved = UnsafeMutablePointer<Float>.allocate(capacity: inputFrames * 2)
        defer { interleaved.deallocate() }
        var phase = 0.0
        let step = 2 * Double.pi * frequency / inputRate
        for frame in 0..<inputFrames {
            let value = frequency == 0 ? Float(amplitude) : Float(amplitude * sin(phase))
            interleaved[frame * 2] = value
            interleaved[frame * 2 + 1] = value
            phase += step
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
        }

        // Production layout: one interleaved buffer, two channels.
        let buffers = AudioBufferList.allocate(maximumBuffers: 1)
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: pullBlock * 2)
        defer { storage.deallocate(); free(buffers.unsafeMutablePointer) }
        buffers[0].mNumberChannels = 2
        buffers[0].mDataByteSize = UInt32(pullBlock * 2 * MemoryLayout<Float>.size)
        buffers[0].mData = UnsafeMutableRawPointer(storage)

        var collected = [Double]()
        collected.reserveCapacity(Int(Double(inputFrames) * 2))
        var pushed = 0
        var idleRounds = 0
        while true {
            if pushed < inputFrames {
                let count = min(pushBlock, inputFrames - pushed)
                stream.push(interleaved.advanced(by: pushed * 2), frames: count, channels: 2)
                pushed += count
            }
            let count = stream.pull(buffers, frames: pullBlock)
            for frame in 0..<count {
                collected.append(Double(storage[frame * 2]))
            }
            if pushed >= inputFrames {
                if count == 0 { idleRounds += 1 } else { idleRounds = 0 }
                // Two consecutive empty pulls after the last push: the ring has
                // drained as far as it will go.
                if idleRounds > 2 { break }
            }
        }
        return collected
    }

    /// Sweeps the 2x stage and reports the gain relative to the input tone, the
    /// residual (THD+N) and the peak-to-peak envelope ripple.
    ///
    /// A flat result here means the filter cannot be the reason anything sounds
    /// thin: the only stage that can still colour the signal is the tap.
    public static func runFrequencyResponseProbe(filter: UpsamplingFilter = .polySincExt2) -> String {
        let inputRate = 44_100.0
        let outputRate = 88_200.0
        guard let kernel = PolyphaseResampler.makeKernel(
            inputRate: inputRate,
            outputRate: outputRate,
            filter: filter,
            designSpec: nil
        ) else {
            return "WEBFREQ kernel=FAILED\n"
        }
        // Emitted line by line so a long sweep shows progress (and where it
        // stopped) instead of going silent for minutes.
        func emit(_ line: String) {
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        emit("WEBFREQ \(kernel.info.summary) in=\(Int(inputRate)) out=\(Int(outputRate))\n")
        emit(String(
            format: "WEBFREQ lookahead=%d taps latency=%.2f ms\n",
            kernel.info.tapsPerPhase - kernel.info.tapsPerPhase / 2,
            Double(kernel.info.tapsPerPhase - kernel.info.tapsPerPhase / 2) / inputRate * 1000
        ))
        emit("    freq      gain     thd+n    ripple   note\n")

        let amplitude = 0.25
        let frequencies: [Double] = [
            10, 20, 30, 40, 50, 60, 70, 80, 100, 120, 150, 200, 300, 440,
            500, 700, 1000, 2000, 3000, 4000, 5000, 8000, 10000, 12000,
            15000, 17000, 18000, 19000, 20000, 20500, 21000, 22000
        ]
        for frequency in frequencies {
            let output = renderTone(kernel: kernel, frequency: frequency, seconds: 4, amplitude: amplitude)
            let windowFrames = Int(outputRate)   // exactly one second
            guard output.count > windowFrames * 2 else {
                emit(String(format: "%8.0f   NO OUTPUT\n", frequency))
                continue
            }
            // Skip the first second: the FIR's start-up transient and the
            // prefill silence live there.
            let window = Array(output[Int(outputRate)..<(Int(outputRate) + windowFrames)])
            let measured = analyse(window, rate: outputRate, frequency: frequency)
            let gain = decibels(measured.amplitude / amplitude)
            let toneRms = measured.amplitude / 2.0.squareRoot()
            let thd = decibels(measured.residualRms / max(1e-12, toneRms))

            // Amplitude modulation at the block rate would show up here; a
            // linear-phase FIR must be flat to a hundredth of a dB. The window
            // must span several cycles or a low tone's own envelope looks like
            // ripple, so it is stretched to eight cycles for bass frequencies.
            var minimum = Double.infinity
            var maximum = 0.0
            let minimumStep = Int(outputRate / 200)   // 5 ms
            let cycleStep = frequency > 0 ? Int((8 * outputRate / frequency).rounded()) : minimumStep
            let step = max(minimumStep, cycleStep)
            var index = 0
            while index + step <= window.count {
                var sum = 0.0
                for offset in 0..<step {
                    let value = window[index + offset]
                    sum += value * value
                }
                let rms = (sum / Double(step)).squareRoot()
                minimum = min(minimum, rms)
                maximum = max(maximum, rms)
                index += step
            }
            let ripple = maximum > 0 ? decibels(maximum / max(1e-12, minimum)) : 0

            var note = ""
            if frequency >= 19_000 { note = "transition band" }
            if frequency >= 22_000 { note = "at input Nyquist" }
            emit(String(
                format: "%8.0f %9.3f %9.1f %9.3f   %@\n",
                frequency, gain, thd, ripple, note
            ))
        }

        // DC: a constant input must come back as the same constant.
        let dc = renderTone(kernel: kernel, frequency: 0, seconds: 3, amplitude: amplitude)
        if dc.count > 44_100 {
            let tail = dc.suffix(44_100)
            let mean = tail.reduce(0, +) / Double(tail.count)
            emit(String(
                format: "     DC   %9.4f (abs)  input=%.4f  error=%.2e\n",
                mean, amplitude, abs(mean - amplitude)
            ))
        }

        // Channel isolation: a left-only tone must not appear on the right.
        if let isolated = isolateChannels(kernel: kernel, frequency: 1_000) {
            emit(String(
                format: "     XTALK left=%.3f dB right=%.1f dB\n",
                isolated.left, isolated.right
            ))
        }
        emit("WEBFREQ done\n")
        return ""
    }

    static func isolateChannels(kernel: FilterKernel, frequency: Double) -> (left: Double, right: Double)? {
        guard let stream = RealtimeUpsampler(kernel: kernel, channels: 2) else { return nil }
        let inputFrames = 44_100 * 3
        let pushBlock = 512
        let pullBlock = 1024
        var phase = 0.0
        let step = 2 * Double.pi * frequency / 44_100.0
        var left = [Double]()
        var right = [Double]()
        var pushed = 0
        let input = UnsafeMutablePointer<Float>.allocate(capacity: pushBlock * 2)
        defer { input.deallocate() }
        let buffers = AudioBufferList.allocate(maximumBuffers: 1)
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: pullBlock * 2)
        defer { storage.deallocate(); free(buffers.unsafeMutablePointer) }
        buffers[0].mNumberChannels = 2
        buffers[0].mDataByteSize = UInt32(pullBlock * 2 * MemoryLayout<Float>.size)
        buffers[0].mData = UnsafeMutableRawPointer(storage)
        while pushed < inputFrames {
            let count = min(pushBlock, inputFrames - pushed)
            for frame in 0..<count {
                input[frame * 2] = Float(0.25 * sin(phase))
                input[frame * 2 + 1] = 0
                phase += step
                if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            }
            stream.push(input, frames: count, channels: 2)
            pushed += count
            let produced = stream.pull(buffers, frames: pullBlock)
            for frame in 0..<produced {
                left.append(Double(storage[frame * 2]))
                right.append(Double(storage[frame * 2 + 1]))
            }
        }
        guard left.count > 88_200 * 2 else { return nil }
        let start = 88_200
        let window = 88_200
        let leftTone = analyse(Array(left[start..<(start + window)]), rate: 88_200, frequency: frequency)
        let rightTone = analyse(Array(right[start..<(start + window)]), rate: 88_200, frequency: frequency)
        return (decibels(leftTone.amplitude / 0.25), decibels(rightTone.amplitude / 0.25))
    }

    // MARK: - In-app: the capture stage

    /// Feeds a seven-tone probe into the capture device and measures what the
    /// production tap actually hands us.
    ///
    /// This is the only way to see whether macOS colours the signal between
    /// WebKit and the tap: a protective high-pass on the built-in speakers, or
    /// a volume stage after the tap point, both show up as a per-tone offset
    /// here and nowhere else.
    ///
    /// Requires the bundled app (system-audio recording permission). Silent:
    /// the tap's mute behaviour suppresses the probe tone on the device.
    public static func runTapToneTest(seconds: Double = 3, amplitude: Double = 0.05) -> String {
        var report = "LF start\n"
        guard let topology = WebAudioCapture.resolveTopology() else {
            return report + "LF topology=FAILED 找不到 BuiltInSpeakerDevice / BuiltInHeadphoneOutputDevice\n"
        }
        report += "LF topology capture=\(topology.captureUID) output=\(topology.outputUID)\n"
        let rate = WebAudioCapture.setClock(deviceID: topology.captureDeviceID, rate: topology.captureRate)
        report += "LF capture clock=\(Int(rate))\n"
        let tones = probeTones
        let steps = tones.map { 2 * Double.pi * $0 / rate }

        var phases = [Double](repeating: 0, count: tones.count)
        var sourceProc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(
            &sourceProc, topology.captureDeviceID, nil
        ) { _, _, _, outData, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(outData) {
                guard let data = buffer.mData else { continue }
                let samples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let channels = max(1, Int(buffer.mNumberChannels))
                let floats = data.assumingMemoryBound(to: Float.self)
                var local = phases
                for index in stride(from: 0, to: samples, by: channels) {
                    var value = 0.0
                    for tone in 0..<tones.count { value += amplitude * sin(local[tone]) }
                    for channel in 0..<channels where index + channel < samples {
                        floats[index + channel] = Float(value)
                    }
                    for tone in 0..<tones.count {
                        local[tone] += steps[tone]
                        if local[tone] > 2 * Double.pi { local[tone] -= 2 * Double.pi }
                    }
                }
                phases = local
            }
        }
        guard created == noErr, let sourceProc else {
            return report + "LF source IOProc FAILED \(created)\n"
        }
        let sourceStart = AudioDeviceStart(topology.captureDeviceID, sourceProc)
        report += "LF source IOProc start=\(sourceStart)\n"
        guard sourceStart == noErr else {
            AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
            return report + "LF RESULT 捕获设备无法启动 I/O（耳机插入时扬声器被禁用？）\n"
        }
        Thread.sleep(forTimeInterval: 0.4)

        let selfObjects = WebAudioCapture.audioProcesses()
            .filter { $0.pid == getpid() }.map(\.object)
        report += "LF self process objects=\(selfObjects.count)\n"
        guard !selfObjects.isEmpty else {
            AudioDeviceStop(topology.captureDeviceID, sourceProc)
            AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
            return report + "LF RESULT 进程未出现在 HAL\n"
        }

        let capacity = Int(rate * (seconds + 2))
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        storage.initialize(repeating: 0, count: capacity * 2)
        defer { storage.deallocate() }
        var written = 0
        var peak = 0.0

        let capture = WebAudioCapture()
        do {
            try capture.start(topology: topology, scope: .device(processes: selfObjects)) {
                samples, frames, channels in
                guard written < capacity else { return }
                let take = min(frames, capacity - written)
                let sourceChannels = max(1, channels)
                for frame in 0..<take {
                    for channel in 0..<2 {
                        let value = channel < sourceChannels
                            ? samples[frame * sourceChannels + channel]
                            : 0
                        storage[(written + frame) * 2 + channel] = value
                        peak = max(peak, Double(abs(value)))
                    }
                }
                written += take
            }
            report += "LF capture started \(WebAudioCapture.describe(capture.tapFormat))\n"
            report += "LF effective capture rate=\(Int(capture.effectiveCaptureRate))\n"
            Thread.sleep(forTimeInterval: seconds)
        } catch {
            report += "LF capture FAILED \(error.localizedDescription)\n"
        }
        AudioDeviceStop(topology.captureDeviceID, sourceProc)
        AudioDeviceDestroyIOProcID(topology.captureDeviceID, sourceProc)
        capture.stop()

        let capturedRate = capture.effectiveCaptureRate > 0 ? capture.effectiveCaptureRate : rate
        report += "LF captured frames=\(written) peak=\(String(format: "%.4f", peak))\n"
        guard written > Int(capturedRate) else {
            return report + "LF RESULT 采集不足一帧秒，无法分析\n"
        }

        // Skip the first 0.4 s: the generator starts mid-block and the device
        // mixer ramps its first buffers.
        let skip = Int(capturedRate * 0.4)
        let available = written - skip
        let window = min(Int(capturedRate * 1.5), available)
        guard window > Int(capturedRate) else {
            return report + "LF RESULT 可用窗口太短（\(window) 帧）\n"
        }
        var mono = [Double](repeating: 0, count: window)
        for frame in 0..<window {
            mono[frame] = (Double(storage[(skip + frame) * 2])
                + Double(storage[(skip + frame) * 2 + 1])) * 0.5
        }
        report += String(format: "LF analysis window=%d frames @%.0f Hz\n", window, capturedRate)
        report += "    tone      in       out     gain     thd+n\n"
        for tone in tones {
            let measured = analyse(mono, rate: capturedRate, frequency: tone)
            let toneRms = measured.amplitude / 2.0.squareRoot()
            report += String(
                format: "%8.0f %8.4f %9.4f %8.3f %9.1f\n",
                tone, amplitude, measured.amplitude,
                decibels(measured.amplitude / amplitude), decibels(measured.residualRms / max(1e-12, toneRms))
            )
        }

        // Reference RMS of the generated sum, for a level sanity check.
        let expected = amplitude * (Double(tones.count) / 2).squareRoot()
        var sumSquares = 0.0
        for value in mono { sumSquares += value * value }
        let rms = (sumSquares / Double(mono.count)).squareRoot()
        report += String(
            format: "LF rms=%.5f expected=%.5f (%.2f dB)\n",
            rms, expected, decibels(rms / expected)
        )

        let url = URL(fileURLWithPath: WebAudioDiagnostics.shared.path)
            .deletingLastPathComponent()
            .appendingPathComponent("weblf.wav")
        do {
            try writeFloatWav(url: url, storage: storage, frames: written, channels: 2, rate: capturedRate)
            report += "LF wav=\(url.path)\n"
        } catch {
            report += "LF wav FAILED \(error.localizedDescription)\n"
        }
        return report
    }

    // MARK: - WAV

    /// IEEE-float WAV so the measurement keeps its full resolution (a 16-bit
    /// file would put its own quantisation noise floor at -96 dB).
    static func writeFloatWav(
        url: URL,
        storage: UnsafePointer<Float>,
        frames: Int,
        channels: Int,
        rate: Double
    ) throws {
        guard frames > 0, channels > 0 else { return }
        var data = Data()
        let blockAlign = UInt16(channels * MemoryLayout<Float>.size)
        let byteRate = UInt32(rate) * UInt32(blockAlign)
        let payload = UInt32(frames * channels * MemoryLayout<Float>.size)

        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }

        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + payload)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(3))                 // IEEE float
        append(UInt16(channels))
        append(UInt32(rate))
        append(byteRate)
        append(blockAlign)
        append(UInt16(32))
        data.append(contentsOf: Array("data".utf8))
        append(payload)
        let count = frames * channels
        data.append(contentsOf: UnsafeRawBufferPointer(
            start: UnsafeRawPointer(storage), count: count * MemoryLayout<Float>.size
        ))
        try data.write(to: url)
    }
}
