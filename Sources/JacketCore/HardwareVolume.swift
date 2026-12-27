import CoreAudio
import Foundation

/// The output endpoint's own volume control, read and written through
/// CoreAudio.
///
/// macOS stores one 0…1 scalar per endpoint and converts it to dB with a
/// device-supplied curve (`kAudioDevicePropertyVolumeScalarToDecibels`). That
/// is exactly the pair Audio MIDI Setup, Control Center and the keyboard
/// volume keys show, which is why the dB readout must come from the device
/// converter instead of `20 * log10(scalar)` — on the built-in headphone jack
/// the two differ by tens of dB.
public struct HardwareVolumeState: Sendable, Equatable {
    public var deviceID: AudioDeviceID
    /// 0…1 device scalar. `nil` when the endpoint exposes no software volume
    /// (some USB DACs driven by a hardware knob).
    public var scalar: Float?
    public var decibels: Float?
    public var minimumDecibels: Float
    public var maximumDecibels: Float
    public var hasDecibelRange: Bool
    public var isMuted: Bool

    public init(
        deviceID: AudioDeviceID = 0,
        scalar: Float? = nil,
        decibels: Float? = nil,
        minimumDecibels: Float = -96,
        maximumDecibels: Float = 0,
        hasDecibelRange: Bool = false,
        isMuted: Bool = false
    ) {
        self.deviceID = deviceID
        self.scalar = scalar
        self.decibels = decibels
        self.minimumDecibels = minimumDecibels
        self.maximumDecibels = maximumDecibels
        self.hasDecibelRange = hasDecibelRange
        self.isMuted = isMuted
    }

    public var hasVolumeControl: Bool { scalar != nil }

    /// Muted, or parked at the very bottom of the scale (-63.5 dB on the
    /// built-in jack, i.e. inaudible).
    public var isSilent: Bool { isMuted || (scalar ?? 1) <= 0.0005 }
}

public enum HardwareVolume {
    private static let outputScope = kAudioObjectPropertyScopeOutput
    private static let mainElement = kAudioObjectPropertyElementMain

    // MARK: - Discovery

    /// False once CoreAudio has dropped the device object (it re-enumerates
    /// endpoints with a new ID after format changes or a jack replug).
    public static func isAlive(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(deviceID, &address)
    }

    public static func supportsVolume(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        return !elements(deviceID: deviceID).isEmpty
    }

    /// Element 0 is the "main" control on almost every device; a few expose
    /// one volume per channel instead, so fall back to channels 1/2.
    private static func elements(deviceID: AudioDeviceID) -> [UInt32] {
        guard deviceID != 0 else { return [] }
        if hasProperty(deviceID, kAudioDevicePropertyVolumeScalar, mainElement) {
            return [mainElement]
        }
        let channels = (1...8)
            .map(UInt32.init)
            .filter { hasProperty(deviceID, kAudioDevicePropertyVolumeScalar, $0) }
        return channels
    }

    // MARK: - Reading

    public static func state(deviceID: AudioDeviceID) -> HardwareVolumeState {
        var state = HardwareVolumeState(deviceID: deviceID)
        guard deviceID != 0 else { return state }

        let resolved = elements(deviceID: deviceID)
        guard let first = resolved.first else { return state }

        var scalars: [Float] = []
        for element in resolved {
            if let value = readScalar(deviceID: deviceID, element: element) {
                scalars.append(value)
            }
        }
        guard !scalars.isEmpty else { return state }
        let scalar = scalars.count > 1
            ? scalars.reduce(0, +) / Float(scalars.count)
            : scalars[0]
        state.scalar = scalar

        if let range = decibelRange(deviceID: deviceID, element: first) {
            state.minimumDecibels = Float(range.mMinimum)
            state.maximumDecibels = Float(range.mMaximum)
            state.hasDecibelRange = true
        }
        // The device's own dB property is what Audio MIDI Setup displays. It
        // follows the real (square-law) volume curve; the scalar→dB converter
        // is a separate, linearized mapping that disagrees with it by more
        // than 10 dB at mid scale, so it is only a fallback.
        state.decibels = readDecibels(deviceID: deviceID, element: first)
            ?? decibels(forScalar: scalar, deviceID: deviceID, elements: resolved)
        state.isMuted = readMuted(deviceID: deviceID)
        return state
    }

    private static func readScalar(deviceID: AudioDeviceID, element: UInt32) -> Float? {
        var address = self.address(kAudioDevicePropertyVolumeScalar, element: element)
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return min(1, max(0, value))
    }

    private static func readDecibels(deviceID: AudioDeviceID, element: UInt32) -> Float? {
        guard hasProperty(deviceID, kAudioDevicePropertyVolumeDecibels, element) else { return nil }
        var address = self.address(kAudioDevicePropertyVolumeDecibels, element: element)
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, value.isFinite else { return nil }
        return value
    }

    private static func readMuted(deviceID: AudioDeviceID) -> Bool {
        guard hasProperty(deviceID, kAudioDevicePropertyMute, mainElement) else { return false }
        var address = self.address(kAudioDevicePropertyMute, element: mainElement)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr && value != 0
    }

    private static func decibelRange(
        deviceID: AudioDeviceID,
        element: UInt32
    ) -> AudioValueRange? {
        guard hasProperty(deviceID, kAudioDevicePropertyVolumeRangeDecibels, element) else {
            return nil
        }
        var address = self.address(kAudioDevicePropertyVolumeRangeDecibels, element: element)
        var value = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, value.mMaximum > value.mMinimum else { return nil }
        return value
    }

    // MARK: - Scalar ↔ dB

    /// dB for a given scalar on this device.
    ///
    /// At the device's current setting the `VolumeDecibels` property is read
    /// directly (that is the number Audio MIDI Setup shows). For any other
    /// scalar the device's own dB→scalar curve is inverted by bisection, which
    /// keeps the two directions consistent. The scalar→dB converter property is
    /// only used when the device has no dB property at all.
    public static func decibels(
        forScalar scalar: Float,
        deviceID: AudioDeviceID,
        elements: [UInt32]? = nil
    ) -> Float? {
        let resolved = elements ?? self.elements(deviceID: deviceID)
        guard let element = resolved.first else { return nil }

        if let current = readScalar(deviceID: deviceID, element: element),
           abs(current - scalar) < 0.0005,
           let measured = readDecibels(deviceID: deviceID, element: element) {
            return measured
        }

        if let range = decibelRange(deviceID: deviceID, element: element),
           let lowScalar = self.scalar(forDecibels: Float(range.mMinimum), deviceID: deviceID),
           let highScalar = self.scalar(forDecibels: Float(range.mMaximum), deviceID: deviceID),
           highScalar > lowScalar {
            var low = Float(range.mMinimum)
            var high = Float(range.mMaximum)
            for _ in 0..<24 {
                let mid = (low + high) / 2
                guard let value = self.scalar(forDecibels: mid, deviceID: deviceID) else { break }
                if value < scalar { low = mid } else { high = mid }
            }
            return (low + high) / 2
        }

        if hasProperty(deviceID, kAudioDevicePropertyVolumeScalarToDecibels, element) {
            var address = self.address(
                kAudioDevicePropertyVolumeScalarToDecibels,
                element: element
            )
            var value = min(1, max(0, scalar))
            var size = UInt32(MemoryLayout<Float>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
               value.isFinite {
                return value
            }
        }
        guard scalar > 0.0005 else { return nil }
        return 20 * log10(min(1, scalar))
    }

    /// Inverse of `decibels(forScalar:)`: the device's own dB→scalar curve.
    ///
    /// `kAudioDevicePropertyVolumeScalarToDecibels` is *not* the inverse of this
    /// converter (it is linearized over the dB range, while the device curve is
    /// square-law), so the scalar→dB direction never feeds back into it.
    public static func scalar(
        forDecibels decibels: Float,
        deviceID: AudioDeviceID
    ) -> Float? {
        let resolved = elements(deviceID: deviceID)
        guard let element = resolved.first else { return nil }
        if hasProperty(deviceID, kAudioDevicePropertyVolumeDecibelsToScalar, element) {
            var address = self.address(
                kAudioDevicePropertyVolumeDecibelsToScalar,
                element: element
            )
            var value = decibels
            var size = UInt32(MemoryLayout<Float>.size)
            let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
            if status == noErr, value.isFinite {
                return min(1, max(0, value))
            }
        }
        guard let range = decibelRange(deviceID: deviceID, element: element),
              range.mMaximum > range.mMinimum else { return nil }
        let ratio = (Double(decibels) - range.mMinimum) / (range.mMaximum - range.mMinimum)
        return Float(min(1, max(0, ratio)))
    }

    // MARK: - Writing

    @discardableResult
    public static func setScalar(_ scalar: Float, deviceID: AudioDeviceID) -> Bool {
        let resolved = elements(deviceID: deviceID)
        guard !resolved.isEmpty else { return false }
        var applied = true
        for element in resolved {
            var address = address(kAudioDevicePropertyVolumeScalar, element: element)
            var value = min(1, max(0, scalar))
            let status = AudioObjectSetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<Float>.size),
                &value
            )
            if status != noErr { applied = false }
        }
        return applied
    }

    @discardableResult
    public static func setMuted(_ muted: Bool, deviceID: AudioDeviceID) -> Bool {
        guard hasProperty(deviceID, kAudioDevicePropertyMute, mainElement) else { return false }
        var address = address(kAudioDevicePropertyMute, element: mainElement)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &value
        ) == noErr
    }

    // MARK: - Helpers

    static func address(
        _ selector: AudioObjectPropertySelector,
        element: UInt32
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
    }

    private static func hasProperty(
        _ deviceID: AudioDeviceID,
        _ selector: AudioObjectPropertySelector,
        _ element: UInt32
    ) -> Bool {
        var address = address(selector, element: element)
        return AudioObjectHasProperty(deviceID, &address)
    }
}

/// Watches one endpoint's volume/mute so the UI mirrors Control Center, the
/// keyboard keys, a MIDI controller or any other app that moves the same
/// control.
public final class HardwareVolumeMonitor: @unchecked Sendable {
    private final class Registration {
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock

        init(address: AudioObjectPropertyAddress, block: @escaping AudioObjectPropertyListenerBlock) {
            self.address = address
            self.block = block
        }
    }

    /// Called on an internal queue; hop to the main queue before touching UI.
    public var onChange: (@Sendable (HardwareVolumeState) -> Void)?

    private let queue = DispatchQueue(label: "app.jacket.hardware-volume", qos: .userInitiated)
    private var deviceID: AudioDeviceID = 0
    private var registrations: [Registration] = []

    public init() {}

    public func observe(deviceID newDeviceID: AudioDeviceID) {
        stop()
        guard newDeviceID != 0 else { return }
        deviceID = newDeviceID

        var selectors: [(AudioObjectPropertySelector, UInt32)] = [
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        ]
        if !HardwareVolume.supportsVolume(deviceID: newDeviceID) {
            for element in UInt32(1)...UInt32(2) {
                selectors.append((kAudioDevicePropertyVolumeScalar, element))
            }
        }

        for (selector, element) in selectors {
            let address = HardwareVolume.address(selector, element: element)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.publish(for:newDeviceID)
            }
            var mutableAddress = address
            if AudioObjectAddPropertyListenerBlock(newDeviceID, &mutableAddress, queue, block) == noErr {
                registrations.append(Registration(address: address, block: block))
            }
        }
    }

    public func stop() {
        for registration in registrations {
            var address = registration.address
            AudioObjectRemovePropertyListenerBlock(
                deviceID,
                &address,
                queue,
                registration.block
            )
        }
        registrations.removeAll()
        deviceID = 0
    }

    private func publish(for source:AudioDeviceID) {
        guard let onChange else { return }
        let snapshot = HardwareVolume.state(deviceID:source)
        onChange(snapshot)
    }

    deinit {
        stop()
    }
}
