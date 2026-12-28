import Foundation
import JacketCore

func checkSpatialQuickControls() throws {
    let file = URL(fileURLWithPath: "Experiments/014/Presets/M0.json")
    let original = try ListeningPreset.imported(Data(contentsOf: file), existing: []).spatial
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
    implicitDefault.next.ambient = .multiband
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
    s.next.refinement = .wpe
    s.next.centerAllocation = 0
    s.chooseFront(.center)
    try expect(s.frontLayout == .center && s.next.refinement == .combined &&
               s.frontAzimuths == [-40,40,0], "center needs NMF and preserves WPE")
    s.chooseFront(.five)
    try expect(s.frontAzimuths == [-40,40,0,-20,20] && !s.next.independentCenter, "exclusive front layout")
    s.next.backend = .phase
    try expect(s.frontLayout == .pair, "PHASE front fallback")
    s.next.backend = .hrtfHQ
    s.next.ambient = .multiband
    s.next.diffusionAmount = 0
    try expect(s.frontLayout == .five && s.ambientAzimuths.count == 2, "rear pair")
    s.next.diffusionAmount = 0.5
    try expect(s.ambientAzimuths.count == 4, "multiband diffusion")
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
    print("PASS  spatial shortcut activation, bounded mapping and exact scoped undo")
}
