import CoreAudio
import Foundation

public struct OutputConfigurationResult: Sendable {
    public let info: OutputDeviceInfo
    public let message: String?
}

public struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let sampleRate: Double
    public let physicalFormatName: String
    public let isFloat32: Bool
    public let isDefault: Bool

    public var looksLikeHeadphones: Bool {
        let value = name.lowercased()
        return value.contains("headphone")
            || value.contains("headset")
            || name.contains("耳机")
    }

    /// CoreAudio auto-created aggregate pseudo devices (e.g.
    /// "CADefaultDeviceAggregate-...") often cannot host AUHAL; prefer real
    /// endpoints when picking an output.
    public var looksLikeCoreAudioAggregate: Bool {
        name.lowercased().contains("aggregate")
    }

    /// Built-in speakers are the reliable fallback when no 3.5 mm headphone
    /// endpoint is plugged in.
    public var looksLikeBuiltInSpeakers: Bool {
        let value = name.lowercased()
        return value.contains("speaker") || name.contains("扬声器")
    }

    /// MacBook / iMac built-in-speaker and headphone endpoints expose a native
    /// 32-bit float stream. They get a fixed float output and no integer
    /// headroom control (the OS owns the endpoint's sample conversion).
    public var isBuiltInEndpoint: Bool {
        let value = uid.lowercased()
        return value.contains("builtin") || value.contains("built-in")
    }
}

public enum OutputDeviceManager {
    public static func current() -> OutputDeviceInfo {
        let deviceID = defaultOutputDeviceID()
        return deviceID == 0 ? OutputDeviceInfo() : deviceInfo(deviceID)
    }

    public static func deviceInfo(_ deviceID: AudioDeviceID) -> OutputDeviceInfo {
        deviceID == 0 ? OutputDeviceInfo() : info(for: deviceID)
    }

    public static func availableOutputDevices() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        var deviceIDs = [AudioDeviceID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioDeviceID>.stride
        )
        var mutableSize = size
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &mutableSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        let defaultID = defaultOutputDeviceID()
        return deviceIDs.compactMap { deviceID in
            guard !outputStreamIDs(deviceID).isEmpty else { return nil }
            let info = info(for: deviceID)
            return AudioOutputDevice(
                id: deviceID,
                uid: deviceUID(deviceID),
                name: info.name,
                sampleRate: info.sampleRate,
                physicalFormatName: info.physicalFormatName,
                isFloat32: info.isFloat32,
                isDefault: deviceID == defaultID
            )
        }
        .sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func info(for deviceID: AudioDeviceID) -> OutputDeviceInfo {
        var info = OutputDeviceInfo(deviceID: deviceID)
        info.name = deviceName(deviceID)
        info.sampleRate = nominalSampleRate(deviceID)
        info.hogOwnerPID = hogOwner(deviceID)

        guard let streamID = outputStreamIDs(deviceID).first else {
            return info
        }
        let physical = physicalFormat(streamID)
        info.physicalFormatName = formatName(physical)
        info.isFloat32 = isFloat32(physical)
        info.supportsFloat32 = availablePhysicalFormats(streamID).contains { description in
            guard isFloat32(description.mFormat) else { return false }
            // Playback is either 88.2 kHz (44.1k sources) or 96 kHz (48k
            // sources), or native passthrough rates below that.
            return rateSupported(requested: 88_200, by: description.mSampleRateRange)
                || rateSupported(requested: 96_000, by: description.mSampleRateRange)
        }
        return info
    }

    /// Built-in headphone and speaker endpoints share one hardware device.
    /// AUHAL binds to the hardware's main device ID unless the system default
    /// output is first pointed at the selected endpoint.
    public static func setDefaultOutputDeviceIfNeeded(_ deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var current = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &current
        ) == noErr, current != deviceID else { return }
        var target = deviceID
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &target
        )
    }

    /// Highest supported clock in each of the two clock families. Core Audio
    /// often reports the supported rates as continuous AudioValueRanges
    /// (e.g. 44100–96000), so printing the range bounds is meaningless. Only
    /// the highest multiple of 44.1 kHz and of 48 kHz is useful in Settings.
    public static func nominalRateSummary(_ deviceID: AudioDeviceID) -> String {
        let rates = nominalRateRanges(deviceID)
        func supports(_ rate: Double) -> Bool {
            rates.contains { rate >= $0.mMinimum - 0.5 && rate <= $0.mMaximum + 0.5 }
        }
        let family44 = [44_100.0, 88_200, 176_400, 352_800]
        let family48 = [48_000.0, 96_000, 192_000, 384_000]
        let top44 = family44.last(where: supports)
        let top48 = family48.last(where: supports)
        var titles: [String] = []
        if let top44 { titles.append(String(format: "%.1f", top44 / 1000)) }
        if let top48, top48 != top44 { titles.append(String(format: "%.1f", top48 / 1000)) }
        return titles.isEmpty ? "—" : titles.joined(separator: " / ") + " kHz"
    }

    private static func nominalRateRanges(_ deviceID: AudioDeviceID) -> [AudioValueRange] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            deviceID, &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioValueRange>.stride
        var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
        var mutableSize = size
        guard AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &mutableSize, &ranges
        ) == noErr else { return [] }
        return ranges.filter { $0.mMinimum > 0 }
    }

    public static func configure(
        hogEnabled: Bool,
        requestedSampleRate: Double,
        deviceID requestedDeviceID: AudioDeviceID? = nil,
        allowSampleRateChange: Bool = true,
        syncNominalRateWithoutHog: Bool = false
    ) -> OutputConfigurationResult {
        let deviceID = requestedDeviceID ?? defaultOutputDeviceID()
        guard deviceID != 0 else {
            return OutputConfigurationResult(
                info: OutputDeviceInfo(),
                message: "找不到系统默认输出设备。"
            )
        }

        if !hogEnabled {
            var message: String?
            if let error = releaseHog(deviceID) {
                message = error
            }
            if let target = UpsamplingDevicePolicy.nonHogNominalRateTarget(
                requestedRate: requestedSampleRate,
                currentRate: nominalSampleRate(deviceID),
                allowRateChange: allowSampleRateChange,
                syncWithoutHog: syncNominalRateWithoutHog,
                isSupported: { supports(nominalSampleRate: $0, deviceID: deviceID) }
            ) {
                if let error = setNominalRateAndSettle(deviceID, rate: target), message == nil {
                    message = error
                }
            }
            return OutputConfigurationResult(info: info(for: deviceID), message: message)
        }

        if let error = acquireHog(deviceID) {
            return OutputConfigurationResult(info: current(), message: error)
        }

        var messages: [String] = []
        if allowSampleRateChange {
            // The clock is the authority and the stream format follows it. The
            // other way round (stream at 88.2 kHz while the hardware is locked
            // to 96 kHz) makes playback run at the wrong speed, i.e. the pitch
            // shifts.
            if abs(nominalSampleRate(deviceID) - requestedSampleRate) > 1 {
                if let error = setNominalRateAndSettle(deviceID, rate: requestedSampleRate) {
                    messages.append(error)
                }
            }
            let clockRate = nominalSampleRate(deviceID)
            if let error = setFloat32PhysicalFormatIfAvailable(
                deviceID: deviceID,
                requestedSampleRate: clockRate
            ) {
                messages.append(error)
            }
            if clockRate > 0, abs(clockRate - requestedSampleRate) > 1 {
                messages.append(
                    "设备只接受 \(Int(clockRate.rounded())) Hz，已按该时钟速率输出。"
                )
            }
        } else if let error = setFloat32PhysicalFormatIfAvailable(
            deviceID: deviceID,
            requestedSampleRate: nominalSampleRate(deviceID)
        ) {
            // Never move the clock under a running engine; only the sample
            // format may be adjusted.
            messages.append(error)
        }
        let info = info(for: deviceID)
        if info.hogOwnerPID != getpid() {
            messages.append("Hog Mode 未取得（owner \(info.hogOwnerPID)）。")
        }
        return OutputConfigurationResult(
            info: info,
            message: messages.isEmpty ? nil : messages.joined(separator: "\n")
        )
    }

    public static func releaseIfOwned(deviceID: AudioDeviceID? = nil) -> String? {
        let resolvedID = deviceID ?? defaultOutputDeviceID()
        guard resolvedID != 0 else { return nil }
        return releaseHog(resolvedID)
    }

    public static func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private static func deviceUID(_ deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return String(deviceID) }
        return value?.takeUnretainedValue() as String? ?? String(deviceID)
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return "默认输出" }
        return value?.takeUnretainedValue() as String? ?? "默认输出"
    }

    private static func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : 0
    }

    private static func hogOwner(_ deviceID: AudioDeviceID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var owner: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &owner)
        return status == noErr ? owner : -1
    }

    private static func acquireHog(_ deviceID: AudioDeviceID) -> String? {
        let currentOwner = hogOwner(deviceID)
        if currentOwner == getpid() { return nil }
        if currentOwner != -1 {
            return "输出设备已被 PID \(currentOwner) 独占，Jacket 无法获取 Hog Mode。"
        }

        // HogMode is a toggle: the input value is ignored by CoreAudio and the
        // updated value is returned in the same buffer.
        var owner: pid_t = -1
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &owner)
        guard status == noErr else {
            return "无法获取 Hog Mode：CoreAudio 返回 OSStatus \(status)。"
        }
        size = UInt32(MemoryLayout<pid_t>.size)
        let verifyStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &owner)
        guard verifyStatus == noErr, owner == getpid() else {
            return "Hog Mode 未被当前进程取得（owner \(owner)，本进程 \(getpid())）。"
        }
        return nil
    }

    private static func releaseHog(_ deviceID: AudioDeviceID) -> String? {
        guard hogOwner(deviceID) == getpid() else { return nil }
        var owner: pid_t = -1
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &owner)
        guard status == noErr else {
            return "无法释放 Hog Mode：CoreAudio 返回 OSStatus \(status)。"
        }
        size = UInt32(MemoryLayout<pid_t>.size)
        let verifyStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &owner)
        return verifyStatus == noErr && owner == -1
            ? nil
            : "Hog Mode 尚未释放（owner \(owner)）。"
    }

    private static func outputStreamIDs(_ deviceID: AudioDeviceID) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var streamIDs = [AudioStreamID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioStreamID>.stride
        )
        var mutableSize = size
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &mutableSize, &streamIDs)
        return status == noErr ? streamIDs : []
    }

    /// HAL visibility ends at the driver. Matching clocks cannot prove DAC internals.
    public static func clockAudit(_ deviceID: AudioDeviceID, expected: Double) -> (detail: String, matches: Bool) {
        let nominal = nominalSampleRate(deviceID)
        let streams = outputStreamIDs(deviceID)
        var matches = !streams.isEmpty && expected > 0 && abs(nominal - expected) < 0.5
        var lines = ["标称 \(Int(nominal)) Hz"]
        for stream in streams {
            let virtual = streamFormat(stream, selector: kAudioStreamPropertyVirtualFormat)
            let physical = physicalFormat(stream)
            let v = virtual.mSampleRate, p = physical.mSampleRate
            matches = matches && abs(v - expected) < 0.5 && abs(p - expected) < 0.5
            lines.append("流 \(stream) 虚拟 \(Int(v)) / 物理 \(Int(p)) Hz")
        }
        if streams.isEmpty { lines.append("未读取到输出流") }
        return (lines.joined(separator: " · "), matches)
    }

    private static func physicalFormat(_ streamID: AudioStreamID) -> AudioStreamBasicDescription {
        streamFormat(streamID, selector: kAudioStreamPropertyPhysicalFormat)
    }

    private static func streamFormat(_ streamID: AudioStreamID, selector: AudioObjectPropertySelector) -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &format)
        return status == noErr ? format : AudioStreamBasicDescription()
    }

    private static func availablePhysicalFormats(_ streamID: AudioStreamID) -> [AudioStreamRangedDescription] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(streamID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var entries = [AudioStreamRangedDescription](
            repeating: AudioStreamRangedDescription(
                mFormat: AudioStreamBasicDescription(),
                mSampleRateRange: AudioValueRange(mMinimum: 0, mMaximum: 0)
            ),
            count: Int(size) / MemoryLayout<AudioStreamRangedDescription>.stride
        )
        var mutableSize = size
        let status = AudioObjectGetPropertyData(streamID, &address, 0, nil, &mutableSize, &entries)
        return status == noErr ? entries : []
    }

    private static func setFloat32PhysicalFormatIfAvailable(
        deviceID: AudioDeviceID,
        requestedSampleRate: Double
    ) -> String? {
        for streamID in outputStreamIDs(deviceID) {
            let current = physicalFormat(streamID)
            if isFloat32(current), abs(current.mSampleRate - requestedSampleRate) < 0.5 {
                return nil
            }
            let available = availablePhysicalFormats(streamID)
            guard let candidate = available.first(where: {
                isFloat32($0.mFormat)
                    && rateSupported(requested: requestedSampleRate, by: $0.mSampleRateRange)
            }) else {
                continue
            }

            var format = candidate.mFormat
            format.mSampleRate = requestedSampleRate
            if !rateSupported(requested: requestedSampleRate, by: candidate.mSampleRateRange),
               let exact = available.first(where: {
                   isFloat32($0.mFormat)
                       && abs($0.mSampleRateRange.mMinimum - requestedSampleRate) < 0.5
               }) {
                format = exact.mFormat
            }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioStreamPropertyPhysicalFormat,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectSetPropertyData(
                streamID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &format
            )
            if status != noErr {
                return "无法切换为 32-bit Float 物理格式：OSStatus \(status)。"
            }
            return nil
        }

        let info = current()
        if !info.isFloat32 {
            return "当前输出设备未报告可用的 32-bit Float 物理格式。"
        }
        return nil
    }

    /// Whether the device can lock its clock to `rate`. Used to keep the 2x
    /// target inside what the endpoint can actually do (the built-in jack tops
    /// out at 96 kHz, so a 192 kHz source is resampled by our own FIR instead
    /// of by the engine).
    public static func supports(nominalSampleRate rate: Double, deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0, rate > 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return false
        }
        var ranges = [AudioValueRange](
            repeating: AudioValueRange(mMinimum: 0, mMaximum: 0),
            count: Int(size) / MemoryLayout<AudioValueRange>.stride
        )
        var mutableSize = size
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &mutableSize, &ranges) == noErr else {
            return false
        }
        return ranges.contains { rate >= $0.mMinimum - 0.5 && rate <= $0.mMaximum + 0.5 }
    }

    private static func setNominalRateAndSettle(_ deviceID: AudioDeviceID, rate: Double) -> String? {
        if let error = setNominalSampleRate(deviceID, rate: rate) {
            return error
        }
        // Re-clocking is asynchronous on the built-in jack (measured 0–370 ms).
        // Starting AUHAL before it settles keeps the old stream format and shifts pitch.
        var waited = 0
        while waited < 800, abs(nominalSampleRate(deviceID) - rate) > 1 {
            Thread.sleep(forTimeInterval: 0.01)
            waited += 10
        }
        return nil
    }

    private static func setNominalSampleRate(_ deviceID: AudioDeviceID, rate: Double) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = rate
        let size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
        return status == noErr ? nil : "无法将输出设备采样率设为 \(Int(rate.rounded())) Hz：OSStatus \(status)。"
    }

    private static func rateSupported(requested: Double, by range: AudioValueRange) -> Bool {
        if range.mMinimum == 0 && range.mMaximum == 0 { return true }
        return requested >= range.mMinimum - 0.1 && requested <= range.mMaximum + 0.1
    }

    private static func isFloat32(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && format.mBitsPerChannel == 32
    }

    private static func formatName(_ format: AudioStreamBasicDescription) -> String {
        guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel > 0 else {
            return "未知"
        }
        if (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 {
            return "\(format.mBitsPerChannel)-bit Float"
        }
        return "\(format.mBitsPerChannel)-bit Integer"
    }
}
