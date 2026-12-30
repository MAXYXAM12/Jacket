// Contract checks for clock-family detection, device-type upsampling policy,
// and per-family filter persistence in ListeningPreset.

import CoreAudio
import Foundation
import JacketCore

func checkUpsamplingPolicyContract() throws {
    try expect(SampleRateFamilyPolicy.family(of: 44_100) == .family44, "44.1k belongs to family44")
    try expect(SampleRateFamilyPolicy.family(of: 88_200) == .family44, "88.2k belongs to family44")
    try expect(SampleRateFamilyPolicy.family(of: 22_050) == .family44, "22.05k belongs to family44")
    try expect(SampleRateFamilyPolicy.family(of: 48_000) == .family48, "48k belongs to family48")
    try expect(SampleRateFamilyPolicy.family(of: 96_000) == .family48, "96k belongs to family48")
    try expect(SampleRateFamilyPolicy.family(of: 192_000) == .family48, "192k belongs to family48")
    try expect(SampleRateFamilyPolicy.family(of: 12_345) == .other, "12345 is other family")
    try expect(SampleRateFamilyPolicy.family(of: -1) == .other, "negative rate is other family")
    try expect(SampleRateFamilyPolicy.family(of: .nan) == .other, "NaN rate is other family")

    let builtInConstant = UInt32(kAudioDeviceTransportTypeBuiltIn)
    try expect(
        UpsamplingDevicePolicy.isBuiltInLikeDevice(
            name: "Headphones",
            uid: "AppleUSBAudioEngine:Apple:External Headphones:000:1:2:builtin",
            transportType: builtInConstant
        ),
        "built-in transport type is built-in-like"
    )
    try expect(
        UpsamplingDevicePolicy.isBuiltInLikeDevice(name: "Headphones", uid: "builtin:1", transportType: nil),
        "builtin UID is built-in-like"
    )
    try expect(
        UpsamplingDevicePolicy.isBuiltInLikeDevice(name: "External Headphones", uid: "some-uid", transportType: nil),
        "External Headphones name is built-in-like"
    )
    try expect(
        !UpsamplingDevicePolicy.isBuiltInLikeDevice(
            name: "USB DAC HD",
            uid: "vendor:usb:dac123",
            transportType: nil
        ),
        "USB DAC is not built-in-like"
    )

    let supportedSet: Set<Double> = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000]
    let isSupported: (Double) -> Bool = { supportedSet.contains($0) }
    let maxDev = 384_000.0

    let builtInSpatial44 = UpsamplingDevicePolicy.targetRate(
        sourceRate: 44_100, spatialEnabled: true, deviceIsBuiltInLike: true,
        mode: .familyFactor, preferredFactor: 4, effectiveJacketFactor: 4,
        fixed96Active: false, maxDeviceRate: maxDev, isSupported: isSupported
    )
    try expect(builtInSpatial44 == 176_400, "built-in spatial keeps 4x for 44.1k")
    let builtInSpatial48 = UpsamplingDevicePolicy.targetRate(
        sourceRate: 48_000, spatialEnabled: true, deviceIsBuiltInLike: true,
        mode: .familyFactor, preferredFactor: 4, effectiveJacketFactor: 4,
        fixed96Active: false, maxDeviceRate: maxDev, isSupported: isSupported
    )
    try expect(builtInSpatial48 == 192_000, "built-in spatial keeps 4x for 48k")

    for mode in [UpsamplingDevicePolicy.RateMode.deviceMaxRate, .familyFactor] {
        let usb44 = UpsamplingDevicePolicy.targetRate(
            sourceRate: 44_100, spatialEnabled: true, deviceIsBuiltInLike: false,
            mode: mode, preferredFactor: 4, effectiveJacketFactor: 4,
            fixed96Active: true, maxDeviceRate: maxDev, isSupported: isSupported
        )
        try expect(usb44 == 88_200, "USB spatial forces 2x for 44.1k in \(mode)")
        let usb48 = UpsamplingDevicePolicy.targetRate(
            sourceRate: 48_000, spatialEnabled: true, deviceIsBuiltInLike: false,
            mode: mode, preferredFactor: 4, effectiveJacketFactor: 4,
            fixed96Active: true, maxDeviceRate: maxDev, isSupported: isSupported
        )
        try expect(usb48 == 96_000, "USB spatial forces 2x for 48k in \(mode)")
    }

    for source in [44_100.0, 48_000.0] {
        let maxRate = UpsamplingDevicePolicy.targetRate(
            sourceRate: source, spatialEnabled: false, deviceIsBuiltInLike: false,
            mode: .deviceMaxRate, preferredFactor: 4, effectiveJacketFactor: 4,
            fixed96Active: false, maxDeviceRate: maxDev,
            ceiling: UpsamplingDevicePolicy.absoluteRateCeiling, isSupported: isSupported
        )
        try expect(maxRate == 384_000, "deviceMaxRate respects absolute ceiling for \(source)")
        let guardedRate = UpsamplingDevicePolicy.targetRate(
            sourceRate: source, spatialEnabled: false, deviceIsBuiltInLike: false,
            mode: .deviceMaxRate, preferredFactor: 4, effectiveJacketFactor: 4,
            fixed96Active: false, maxDeviceRate: maxDev,
            ceiling: UpsamplingDevicePolicy.memoryGuardCeiling, isSupported: isSupported
        )
        try expect(guardedRate == 192_000, "deviceMaxRate respects memory guard ceiling for \(source)")
    }

    let cappedByDevice = UpsamplingDevicePolicy.targetRate(
        sourceRate: 44_100, spatialEnabled: false, deviceIsBuiltInLike: false,
        mode: .deviceMaxRate, preferredFactor: 4, effectiveJacketFactor: 4,
        fixed96Active: false, maxDeviceRate: 192_000,
        ceiling: UpsamplingDevicePolicy.absoluteRateCeiling,
        isSupported: { $0 != 384_000 && supportedSet.contains($0) }
    )
    try expect(cappedByDevice == 192_000, "deviceMaxRate capped by maxDeviceRate when 384k unsupported")

    for ceiling in [UpsamplingDevicePolicy.memoryGuardCeiling, UpsamplingDevicePolicy.absoluteRateCeiling] {
        let familyMax44 = UpsamplingDevicePolicy.targetRate(
            sourceRate: 44_100, spatialEnabled: false, deviceIsBuiltInLike: false,
            mode: .deviceFamilyMaxRate, preferredFactor: 2, effectiveJacketFactor: 2,
            fixed96Active: false, maxDeviceRate: maxDev, ceiling: ceiling, isSupported: isSupported
        )
        try expect(familyMax44 == 176_400, "deviceFamilyMaxRate 4x integer multiple for 44.1k")
        let familyMax48 = UpsamplingDevicePolicy.targetRate(
            sourceRate: 48_000, spatialEnabled: false, deviceIsBuiltInLike: false,
            mode: .deviceFamilyMaxRate, preferredFactor: 2, effectiveJacketFactor: 2,
            fixed96Active: false, maxDeviceRate: maxDev, ceiling: ceiling, isSupported: isSupported
        )
        try expect(familyMax48 == 192_000, "deviceFamilyMaxRate 4x integer multiple for 48k")
    }

    let familyLimitedByDevice = UpsamplingDevicePolicy.targetRate(
        sourceRate: 44_100, spatialEnabled: false, deviceIsBuiltInLike: false,
        mode: .deviceFamilyMaxRate, preferredFactor: 2, effectiveJacketFactor: 2,
        fixed96Active: false, maxDeviceRate: 96_000, ceiling: UpsamplingDevicePolicy.absoluteRateCeiling,
        isSupported: { $0 <= 96_000 }
    )
    try expect(familyLimitedByDevice == 88_200, "deviceFamilyMaxRate respects maxDeviceRate 96k -> 88.2k for 44.1k")

    let onlyBase: (Double) -> Bool = { $0 == 44_100 || $0 == 48_000 }
    let fallback44 = UpsamplingDevicePolicy.targetRate(
        sourceRate: 44_100, spatialEnabled: false, deviceIsBuiltInLike: false,
        mode: .familyFactor, preferredFactor: 2, effectiveJacketFactor: 2,
        fixed96Active: false, maxDeviceRate: maxDev, isSupported: onlyBase
    )
    try expect(fallback44 == 44_100, "falls back to supported base rate for 44.1k")
    let fallback48 = UpsamplingDevicePolicy.targetRate(
        sourceRate: 48_000, spatialEnabled: false, deviceIsBuiltInLike: false,
        mode: .familyFactor, preferredFactor: 2, effectiveJacketFactor: 2,
        fixed96Active: false, maxDeviceRate: maxDev, isSupported: onlyBase
    )
    try expect(fallback48 == 48_000, "falls back to supported base rate for 48k")

    for invalidSource in [0.0, Double.nan] {
        let rate = UpsamplingDevicePolicy.targetRate(
            sourceRate: invalidSource, spatialEnabled: false, deviceIsBuiltInLike: true,
            mode: .familyFactor, preferredFactor: 2, effectiveJacketFactor: 2,
            fixed96Active: false, maxDeviceRate: maxDev, isSupported: isSupported
        )
        try expect(rate.isFinite && rate > 0, "invalid source rate returns finite positive rate")
    }

    let f44 = FilterDesignSpec(
        passbandEdgeHz: 19_000, stopbandAttenuationDb: 120, passbandRippleDb: 0.01,
        designMethod: .halfband, phaseResponse: .linear
    )
    let f48 = FilterDesignSpec(
        passbandEdgeHz: 19_500, stopbandAttenuationDb: 110, passbandRippleDb: 0.01,
        designMethod: .kaiser, phaseResponse: .linear
    )
    let preset = ListeningPreset(
        name: "Family Filter Test", spatial: SpatialSettings.adaptiveReference,
        upsampling: true, factor: 2, converter: .jacket, filter: .standard,
        normalization: false, targetLUFS: -14, peakProtection: false, ceilingDB: -1,
        filter44k: f44, filter48k: f48
    )
    let exported = try preset.exported()
    let exportedString = String(data: exported, encoding: .utf8) ?? ""
    try expect(exportedString.contains("\"filter44k\""), "exported JSON contains filter44k")
    try expect(exportedString.contains("\"filter48k\""), "exported JSON contains filter48k")

    let imported = try ListeningPreset.imported(exported, existing: [])
    try expect(imported.filter44k == f44, "imported filter44k matches")
    try expect(imported.filter48k == f48, "imported filter48k matches")
    try expect(imported.upsampling && imported.factor == 2, "imported upsampling settings preserved")

    guard var root = try JSONSerialization.jsonObject(with: exported) as? [String: Any] else {
        throw CheckError(message: "exported preset root is not a dictionary")
    }
    root.removeValue(forKey: "filter44k")
    root.removeValue(forKey: "filter48k")
    let legacyData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    let legacyImported = try ListeningPreset.imported(legacyData, existing: [])
    try expect(legacyImported.filter44k == nil && legacyImported.filter48k == nil, "legacy JSON decodes nil family filters")
    let reExportedString = String(data: try legacyImported.exported(), encoding: .utf8) ?? ""
    try expect(!reExportedString.contains("\"filter44k\""), "nil filter44k omitted on re-export")
    let hbBase = FilterDesignSpec(passbandEdgeHz: 19_000, stopbandAttenuationDb: 120, passbandRippleDb: 0.01, designMethod: .halfband, phaseResponse: .linear)
    let twoXKernel = UpsamplingDevicePolicy.jacketKernelSpec(base: hbBase, sourceRate: 44_100, targetRate: 88_200)
    try expect(twoXKernel.designMethod == .halfband && abs(twoXKernel.passbandEdgeHz - 19_000) < 1e-6, "2x keeps Halfband family spec")
    let nonTwoXKernel = UpsamplingDevicePolicy.jacketKernelSpec(base: hbBase, sourceRate: 44_100, targetRate: 192_000)
    try expect(nonTwoXKernel.designMethod == .kaiser && nonTwoXKernel.phaseResponse == .linear, "non-2x Halfband falls back to linear Kaiser")
    try expect(abs(nonTwoXKernel.passbandEdgeHz - 18_000) < 1e-6 && abs(nonTwoXKernel.stopbandAttenuationDb - 120) < 1e-6, "non-2x Halfband fallback uses 18kHz/120dB low-ringing spec")
    try expect(FilterDesign.verifiedKernel(inputRate: 44_100, outputRate: 192_000, spec: nonTwoXKernel).kernel != nil, "44.1k->192k non-2x kernel builds and verifies")
    let userKaiser = FilterDesignSpec(passbandEdgeHz: 18_500, stopbandAttenuationDb: 140, passbandRippleDb: 0.01, designMethod: .kaiser, phaseResponse: .linear)
    let userResolved = UpsamplingDevicePolicy.jacketKernelSpec(base: userKaiser, sourceRate: 44_100, targetRate: 192_000)
    try expect(abs(userResolved.passbandEdgeHz - 18_500) < 1e-6 && abs(userResolved.stopbandAttenuationDb - 140) < 1e-6 && userResolved.phaseResponse == .linear, "user-authored Kaiser spec respected with linear phase")
    try expect(UpsamplingDevicePolicy.effectiveHogEnabled(userHogEnabled: true, isPhaseBackend: false), "Hog pref true non-PHASE stays on")
    try expect(!UpsamplingDevicePolicy.effectiveHogEnabled(userHogEnabled: true, isPhaseBackend: true), "PHASE bypasses Hog even with pref on")
    try expect(UpsamplingDevicePolicy.effectiveHogEnabled(userHogEnabled: true, isPhaseBackend: true) == false, "Hog pref retained separately from bypass")

    let alwaysSup: (Double) -> Bool = { _ in true }
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 88_200, currentRate: 48_000, allowRateChange: true, syncWithoutHog: true, isSupported: alwaysSup) == 88_200, "non-Hog target accepted")
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 88_200, currentRate: 88_200, allowRateChange: true, syncWithoutHog: true, isSupported: alwaysSup) == nil, "same nominal rate no-op")
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 88_200, currentRate: 48_000, allowRateChange: false, syncWithoutHog: true, isSupported: alwaysSup) == nil, "allowRateChange false blocks non-Hog clock change")
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 88_200, currentRate: 48_000, allowRateChange: true, syncWithoutHog: false, isSupported: alwaysSup) == nil, "syncWithoutHog false keeps legacy behavior")
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 88_200, currentRate: 48_000, allowRateChange: true, syncWithoutHog: true, isSupported: { _ in false }) == nil, "unsupported nominal rate never written")
    try expect(UpsamplingDevicePolicy.nonHogNominalRateTarget(requestedRate: 0, currentRate: 48_000, allowRateChange: true, syncWithoutHog: true, isSupported: alwaysSup) == nil, "invalid requested rate rejected")

    let delay = UpsamplingDevicePolicy.hogPauseReleaseDelaySeconds
    func pauseShould(playing: Bool = false, loading: Bool = false, owned: Bool = true, already: Bool = false, dur: Double = delay + 0.01, pref: Bool = true, autoRel: Bool = true, phase: Bool = false) -> Bool {
        UpsamplingDevicePolicy.shouldReleaseHogOnPause(
            userHogEnabled: pref, pauseAutoReleaseEnabled: autoRel, isPhaseBackend: phase,
            isPlaying: playing, isLoading: loading, hasPreparedTrack: true,
            hogOwnedBySelf: owned, alreadyReleased: already, pausedDuration: dur, delaySeconds: delay
        )
    }
    try expect(pauseShould(), "paused >= delay releases Hog")
    try expect(!pauseShould(dur: delay - 0.05), "not released before delay")
    try expect(!pauseShould(playing: true, dur: delay + 10), "playing never releases Hog on pause timer")
    try expect(!pauseShould(loading: true, dur: delay + 10), "loading never auto-releases Hog")
    try expect(!pauseShould(owned: false), "unowned device not touched")
    try expect(!pauseShould(already: true), "already released not released twice")
    try expect(!pauseShould(phase: true), "PHASE bypass never triggers pause-reacquire logic")
    try expect(!pauseShould(pref: false), "Hog pref off does not run pause release")
    try expect(!pauseShould(autoRel: false), "auto-release toggle off never releases")
    print("INFO upsampling policy contract checks passed")
}
