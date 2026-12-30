import CoreAudio
import Foundation

/// Pure policy for choosing the jacket output sample rate by clock family and
/// device kind. Reading device properties never mutates device state.
public enum UpsamplingDevicePolicy {
    public enum RateMode: String, Codable, CaseIterable, Sendable {
        case familyFactor
        case deviceMaxRate
        case deviceFamilyMaxRate
    }

    public static let memoryGuardCeiling: Double = 192_000
    public static let absoluteRateCeiling: Double = 384_000

    /// Non-2x fallback when the user's base filter is a Halfband (2x-only):
    /// keeps 0-18 kHz flat (0.0000 dB), strict linear phase and low pre/post
    /// ringing (-48.9 dB at 44.1k, -70.9 dB at 48k outside +/-0.5 ms) while
    /// trading off the 19-20 kHz transition edge. User-authored non-halfband
    /// specs are never rewritten to this default.
    public static let nonTwoXLinearKaiserSpec = FilterDesignSpec(
        passbandEdgeHz: 18_000,
        stopbandAttenuationDb: 120,
        passbandRippleDb: 0.01,
        designMethod: .kaiser,
        phaseResponse: .linear,
        interpolation: .polyphaseSinc
    )

    public static func jacketKernelSpec(base: FilterDesignSpec, sourceRate: Double, targetRate: Double) -> FilterDesignSpec {
        let isTwoX = sourceRate.isFinite && targetRate.isFinite && sourceRate > 0 && abs(targetRate - sourceRate * 2) <= 0.5
        if !isTwoX, base.resolvedFilter == .halfband {
            return nonTwoXLinearKaiserSpec.compatibleWithConversion(inputRate: sourceRate, outputRate: targetRate)
        }
        return base.compatibleWithConversion(inputRate: sourceRate, outputRate: targetRate)
    }

    /// Pause this long before Hog auto-release yields the device to other apps.
    public static let hogPauseReleaseDelaySeconds: Double = 1.5

    public static func effectiveHogEnabled(userHogEnabled: Bool, isPhaseBackend: Bool) -> Bool {
        userHogEnabled && !isPhaseBackend
    }

    /// Nominal rate to write to a device without Hog. Only returns a rate when
    /// the caller opted in, clock changes are allowed, the rate actually changes
    /// by more than 1 Hz, and the device reports support for that exact rate.
    public static func nonHogNominalRateTarget(
        requestedRate: Double,
        currentRate: Double,
        allowRateChange: Bool,
        syncWithoutHog: Bool,
        isSupported: (Double) -> Bool
    ) -> Double? {
        guard syncWithoutHog, allowRateChange,
              requestedRate.isFinite, requestedRate > 0, currentRate.isFinite,
              abs(currentRate - requestedRate) > 1 else { return nil }
        guard isSupported(requestedRate) else { return nil }
        return requestedRate
    }

    public static func shouldReleaseHogOnPause(
        userHogEnabled: Bool,
        pauseAutoReleaseEnabled: Bool,
        isPhaseBackend: Bool,
        isPlaying: Bool,
        isLoading: Bool,
        hasPreparedTrack: Bool,
        hogOwnedBySelf: Bool,
        alreadyReleased: Bool,
        pausedDuration: Double,
        delaySeconds: Double = hogPauseReleaseDelaySeconds
    ) -> Bool {
        userHogEnabled && pauseAutoReleaseEnabled && !isPhaseBackend
            && !isPlaying && !isLoading && hasPreparedTrack
            && hogOwnedBySelf && !alreadyReleased
            && pausedDuration.isFinite && pausedDuration >= delaySeconds
    }

    public static func isBuiltInLikeDevice(
        name: String,
        uid: String,
        transportType: UInt32? = nil
    ) -> Bool {
        if let transportType {
            return transportType == UInt32(kAudioDeviceTransportTypeBuiltIn)
        }
        let lowerUID = uid.lowercased()
        if lowerUID.contains("builtin") || lowerUID.contains("built-in") { return true }
        let lowerName = name.lowercased()
        return lowerName == "external headphones" || name == "外置耳机"
    }

    public static func maxSupportedNominalRate(deviceID: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 {
            let count = Int(size) / MemoryLayout<AudioValueRange>.stride
            if count > 0 {
                var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
                let status = ranges.withUnsafeMutableBytes { buffer -> OSStatus in
                    guard let base = buffer.baseAddress else { return -1 }
                    return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, base)
                }
                if status == noErr {
                    var maxRate = 0.0
                    ranges.withUnsafeBytes { buffer in
                        guard let base = buffer.baseAddress else { return }
                        for offset in stride(from: 0, through: Int(size) - MemoryLayout<AudioValueRange>.size, by: MemoryLayout<AudioValueRange>.stride) where offset + MemoryLayout<AudioValueRange>.size <= buffer.count {
                            let range = base.load(fromByteOffset: offset, as: AudioValueRange.self)
                            if range.mMaximum.isFinite, range.mMaximum > maxRate {
                                maxRate = range.mMaximum
                            }
                        }
                    }
                    if maxRate > 0 { return maxRate }
                }
            }
        }

        var nominalAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nominalRate = 0.0
        var nominalSize = UInt32(MemoryLayout<Double>.size)
        if AudioObjectGetPropertyData(deviceID, &nominalAddress, 0, nil, &nominalSize, &nominalRate) == noErr,
           nominalRate.isFinite, nominalRate > 0 {
            return nominalRate
        }
        return 96_000
    }

    public static func targetRate(
        sourceRate: Double,
        spatialEnabled: Bool,
        deviceIsBuiltInLike: Bool,
        mode: RateMode,
        preferredFactor: Int,
        effectiveJacketFactor: Int,
        fixed96Active: Bool,
        maxDeviceRate: Double,
        ceiling: Double = memoryGuardCeiling,
        isSupported: (Double) -> Bool
    ) -> Double {
        guard sourceRate.isFinite, sourceRate > 0 else {
            return isSupported(96_000) ? 96_000 : max(44_100, maxDeviceRate.isFinite ? maxDeviceRate : 96_000)
        }

        let family = SampleRateFamilyPolicy.family(of: sourceRate)
        func familyLadder() -> [Double] {
            switch family {
            case .family44: return [352_800, 176_400, 88_200, 44_100]
            case .family48: return [384_000, 192_000, 96_000, 48_000]
            case .other: return [192_000, 96_000, 88_200, 48_000, 44_100]
            }
        }

        if spatialEnabled && !deviceIsBuiltInLike {
            let target = SampleRateFamilyPolicy.target(sourceRate: sourceRate, factor: 2)
            if abs(target - sourceRate) > 0.5, isSupported(target) {
                return target
            }
            if abs(target - sourceRate) <= 0.5, isSupported(sourceRate) {
                return sourceRate
            }
            if let candidate = familyLadder().first(where: { isSupported($0) && $0 <= target + 0.5 }) {
                return candidate
            }
            if isSupported(sourceRate) { return sourceRate }
            return target
        }

        if mode == .deviceMaxRate {
            let deviceCeiling = (maxDeviceRate.isFinite && maxDeviceRate > 0) ? maxDeviceRate : ceiling
            let cap = min(deviceCeiling, ceiling)
            if isSupported(cap) { return cap }
            let ladder = [768_000.0, 705_600, 384_000, 352_800, 192_000, 176_400, 96_000, 88_200, 48_000, 44_100]
            if let candidate = ladder.first(where: { isSupported($0) && $0 <= cap + 0.5 }) {
                return candidate
            }
            return familyFactorTarget(
                sourceRate: sourceRate,
                preferredFactor: preferredFactor,
                effectiveJacketFactor: effectiveJacketFactor,
                fixed96Active: fixed96Active,
                isSupported: isSupported
            )
        }

        if mode == .deviceFamilyMaxRate {
            let limit = min(ceiling, maxDeviceRate.isFinite && maxDeviceRate > 0 ? maxDeviceRate : ceiling)
            let ladder: [Double]
            switch family {
            case .family44: ladder = [176_400, 88_200, 44_100]
            case .family48: ladder = [192_000, 96_000, 48_000]
            case .other: ladder = [sourceRate * 4, sourceRate * 2, sourceRate]
            }
            if let candidate = ladder.first(where: {
                isSupported($0) && $0 <= limit + 0.5 && $0 >= sourceRate - 0.5
            }) {
                return candidate
            }
            if let candidate = ladder.first(where: { isSupported($0) && $0 <= limit + 0.5 }) {
                return candidate
            }
            return familyFactorTarget(
                sourceRate: sourceRate,
                preferredFactor: preferredFactor,
                effectiveJacketFactor: effectiveJacketFactor,
                fixed96Active: fixed96Active,
                isSupported: isSupported
            )
        }

        return familyFactorTarget(
            sourceRate: sourceRate,
            preferredFactor: preferredFactor,
            effectiveJacketFactor: effectiveJacketFactor,
            fixed96Active: fixed96Active,
            isSupported: isSupported
        )
    }

    public static func ruleExplanation(
        sourceRate: Double,
        spatialEnabled: Bool,
        deviceIsBuiltInLike: Bool,
        mode: RateMode
    ) -> String {
        if spatialEnabled && !deviceIsBuiltInLike {
            return "外置设备开启空间音频：按 HRTF HQ 配套策略限制最高 2× 升频"
        }
        switch mode {
        case .deviceMaxRate:
            return "按设备支持的最高输入采样率输出（受内存保护上限约束）"
        case .deviceFamilyMaxRate:
            return "按源时钟家族在设备支持的最高 2×/4× 整数倍采样率输出"
        case .familyFactor:
            return "内置耳机端/常规策略：跟随源时钟家族倍率（或用户固定 96 kHz 偏好）"
        }
    }

    private static func familyFactorTarget(
        sourceRate: Double,
        preferredFactor: Int,
        effectiveJacketFactor: Int,
        fixed96Active: Bool,
        isSupported: (Double) -> Bool
    ) -> Double {
        let target: Double
        if fixed96Active && SampleRateFamilyPolicy.canUseFixed96(sourceRate) {
            target = 96_000
        } else {
            let factor = [2, 4].contains(effectiveJacketFactor)
                ? effectiveJacketFactor
                : ([2, 4].contains(preferredFactor) ? preferredFactor : 2)
            target = SampleRateFamilyPolicy.target(sourceRate: sourceRate, factor: factor)
        }
        if abs(target - sourceRate) <= 0.5, isSupported(target) {
            return target
        }
        if isSupported(target) { return target }
        let ladder: [Double]
        switch SampleRateFamilyPolicy.family(of: sourceRate) {
        case .family44: ladder = [352_800, 176_400, 88_200, 44_100]
        case .family48: ladder = [384_000, 192_000, 96_000, 48_000]
        case .other: ladder = [192_000, 96_000, 88_200, 48_000, 44_100]
        }
        if let candidate = ladder.first(where: { isSupported($0) && $0 <= target + 0.5 }) {
            return candidate
        }
        if isSupported(sourceRate) { return sourceRate }
        return target
    }
}
