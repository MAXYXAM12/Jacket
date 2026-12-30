import Foundation
import JacketCore

func checkSpatialQuickControls() throws {
    let file = URL(fileURLWithPath: "Experiments/014/Presets/M0.json")
    var original = try ListeningPreset.imported(Data(contentsOf: file), existing: []).spatial
    original.selectPAModel(SpatialModelVersion.legacy)
    original.next.ambient = .diffuse
    original.experiments.parametricScene = true
    original.next.room = .calibrated
    original.roomEnabledAcrossLayouts = true
    original.sideReverbBlend = 0.4
    original.next.lateEnabled = true
    let config = SpatialPrepConfig(settings: original)
    try expect(SpatialQuickControl.allCases.allSatisfy { $0.isActive(in: original, effective: config) },
               "M0 shortcut mapping must be fully active")
    for control in SpatialQuickControl.allCases {
        var next = original
        control.set(.infinity, in: &next)
        try expect(next == original, "nonfinite input must not change requested settings")
        control.set(control.range.upperBound + 1, in: &next)
        try expect(control.value(in: next) == control.range.upperBound, "shortcut input clamp")
        next.maxYawDeg = 45
        control.restore(from: original, in: &next)
        var expected = original
        expected.maxYawDeg = 45
        try expect(next == expected, "shortcut undo must preserve unrelated settings")
    }
    // Restoring a default diffusion amount must restore its absent encoded form.
    var implicitDefault = SpatialSettings.adaptiveReference
    implicitDefault.next.ambient = .diffuse
    var edited = implicitDefault
    SpatialQuickControl.diffusion.set(0.22, in: &edited)
    SpatialQuickControl.diffusion.restore(from: implicitDefault, in: &edited)
    try expect(edited == implicitDefault, "default diffusion undo changed prior preset shape")
    var inactive = original
    inactive.adaptiveAmbientBlend = 0
    inactive.next.adaptiveRoom = false
    let without = SpatialPrepConfig(settings: inactive)
    try expect(SpatialQuickControl.allCases.filter { $0.isActive(in: inactive, effective: without) } == [.distance],
               "inactive analysis/room controls surfaced")
    inactive.enabled = false
    try expect(SpatialQuickControl.allCases.allSatisfy { !$0.isActive(in: inactive, effective: without) },
               "disabled spatial mode surfaced controls")
    var s = SpatialSettings.adaptiveReference
    s.sideAzimuthDeg = 40
    s.next.centerAllocation = 0
    s.chooseFront(.center)
    try expect(s.frontLayout == .center && abs(s.next.centerAllocation - 0.35) < 1e-12 &&
               s.frontAzimuths == [-40,40,0], "center recovers 0.35 allocation")
    s.chooseFront(.pair)
    try expect(s.frontAzimuths == [-40,40] && !s.next.independentCenter, "pair front layout")
    s.next.ambient = .diffuse
    try expect(s.frontLayout == .pair && s.ambientAzimuths.count == 4, "diffuse four-point ambient")
    s.adaptiveAmbientBlend = 0
    try expect(s.frontLayout == .pair && s.ambientAzimuths.isEmpty, "bypass analysis")

    s.layout = .msThree
    s.bassMonoEnabled = false
    s.sideGain = 0.5
    s.sideLowGainDb = 0
    s.sideMidGainDb = 0
    s.sideUpperMidGainDb = 0
    s.sideHighGainDb = 0
    for f in [20, s.bassMonoHz, s.sideMidCrossoverHz, s.hfSoftenFcHz, 20000] {
        try expect(abs(s.sideResponseDb(at:f) + 6.0206) < 0.0001, "complementary Side response")
    }
    s.bassMonoEnabled = true
    try expect(abs(s.sideResponseDb(at:s.bassMonoHz) + 12.0412) < 0.0001, "zero-phase cutoff")
    s.sideGain = 0
    try expect(s.sideResponseDb(at:1000).isFinite, "silent Side chart")
    var ms = original
    ms.layout = .msThree
    ms.erEnabled = true
    ms.next.room = .apple
    ms.sideReverbBlend = 0
    ms.centerReverbBlend = 0.2
    ms.next.lateEnabled = true
    let midOnly = SpatialPrepConfig(settings: ms)
    try expect(ms.hasRoomSend && !SpatialQuickControl.reflections.isActive(in: ms, effective: midOnly) &&
               SpatialQuickControl.late.isActive(in: ms, effective: midOnly),
               "Apple room exposes late level but not separate early gain")
    var calS = SpatialSettings.modeDefaults(.adaptive)
    calS.enabled = true; calS.layout = .adaptive; calS.next.room = .calibrated
    calS.roomEnabledAcrossLayouts = true; calS.sideReverbBlend = 0.3; calS.next.lateEnabled = true
    let calCfg = SpatialPrepConfig(settings: calS)
    try expect(SpatialQuickControl.reflections.isActive(in: calS, effective: calCfg) &&
               SpatialQuickControl.late.isActive(in: calS, effective: calCfg),
               "calibrated room exposes early and late controls")
    let apple = SpatialPrepConfig(settings: ms)
    try expect(!SpatialQuickControl.reflections.isActive(in: ms, effective: apple) &&
               SpatialQuickControl.late.isActive(in: ms, effective: apple), "Apple exposes late but not separate early gain")
    ms.centerReverbBlend = 0
    try expect(!ms.hasArtificialRoomWetSignal, "an enabled room with zero sends is dry")
    ms.sideMidCrossoverHz = 4000
    ms.hfSoftenFcHz = 3000
    ms.normalize()
    try expect(ms.hfSoftenFcHz == 3000 && SpatialPrepConfig(settings: ms).hfSoftenFcHz == 4500,
               "ordering must not rewrite the requested high crossover")
    ms.sideMidCrossoverHz = 2000
    ms.normalize()
    try expect(SpatialPrepConfig(settings: ms).hfSoftenFcHz == 3000, "undoing the mid edit must restore the original high cutoff")

    ms.next.room = .calibrated
    ms.normalize()
    try expect(ms.effectiveBackend == .hrtfHQ && ms.effectiveRoomEngine == .apple,
               "unsupported layout must use Apple room fallback")
    ms.layout = .directStereo
    ms.normalize()
    try expect(ms.effectiveRoomEngine == .calibrated && ms.next.room == .calibrated,
               "a layout round trip must not erase calibrated room preferences")
    ms.next.lateEnabled = true
    try expect(!ms.hasRoomSend && ms.hasArtificialRoomWetSignal, "separate tail is not silenced by the early send")
    ms.erEnabled = false
    ms.trackingEnabled = false
    ms.manualYawEnabled = false
    ms.outputLimiter = false
    try expect(ms.customBinauralBlockers.isEmpty, "eligible custom renderer should have no settings blockers")
    ms.outputLimiter = true
    try expect(ms.customBinauralBlockers.isEmpty, "custom rendering must remain eligible with the optional limiter")
    let saved = try JSONDecoder().decode(SpatialSettings.self, from: Data(#"{"erToneFrequencyHz":3100}"#.utf8))
    try expect(saved.lateDampingHz == SpatialSettings().lateDampingHz, "legacy early EQ must not choose late damping")
    var separate = SpatialSettings()
    separate.layout = .crossfeed
    separate.activeCrossfeedGain = -21
    separate.activeCrossfeedGain = -18
    try expect(abs(separate.activeCrossfeedGain - -18) < 1e-9, "crossfeed direct write")
    // Names and activation conditions match the advanced panels and DSP.
    try expect(SpatialQuickControl.primary.title == "声像保真" && SpatialQuickControl.allCases.count == 5,
               "shortcut titles and remaining set")
    print("PASS  spatial shortcut activation, bounded mapping, scoped undo and effective settings")
}
