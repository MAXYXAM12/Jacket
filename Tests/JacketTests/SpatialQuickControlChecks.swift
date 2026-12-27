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
    print("PASS  spatial shortcut activation, bounded mapping and exact scoped undo")
}
