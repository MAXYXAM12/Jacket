import Foundation
import AVFoundation
import JacketCore

private struct PAABPair {
    var left: [Float]
    var right: [Float]
    var count: Int { left.count }
    func adding(_ other: Self) -> Self { .init(left: zip(left, other.left).map { $0.0 + $0.1 }, right: zip(right, other.right).map { $0.0 + $0.1 }) }
    func subtracting(_ other: Self) -> Self { .init(left: zip(left, other.left).map { $0.0 - $0.1 }, right: zip(right, other.right).map { $0.0 - $0.1 }) }
    func powers(in range: Range<Int>) -> (left: Double, right: Double) {
        range.reduce(into: (left: 0.0, right: 0.0)) { s, i in s.left += Double(left[i])*Double(left[i]); s.right += Double(right[i])*Double(right[i]) }
    }
    func power(in range: Range<Int>) -> Double { let p = powers(in: range); return p.left + p.right }
    func amplitudeAngle(in range: Range<Int>) -> Double { let p = powers(in: range); return atan2(sqrt(p.right), sqrt(p.left)) * 180 / .pi }
}

private func checkPAPresets() throws -> SpatialSettings {
    for name in ["EXT-1", "EXT-2", "FID-1", "FID-2"] {
        let url = URL(fileURLWithPath: "Resources/Presets/\(name).json")
        let preset = try ListeningPreset.imported(Data(contentsOf: url), existing: [])
        let roundTrip = try ListeningPreset.imported(preset.exported(), existing: [])
        try expect(roundTrip.spatial == preset.spatial && roundTrip.name == preset.name, "\(name) round-trip")
        try expect(!preset.spatial.manualYawEnabled, "\(name) manual yaw off")
        if name.hasPrefix("EXT") {
            try expect(preset.spatial.trackingEnabled && abs(preset.spatial.sensitivity - 2.0) < 1e-9, "\(name) default head tracking on with sensitivity 2")
        } else {
            try expect(!preset.spatial.trackingEnabled, "\(name) fidelity preset tracking off")
        }
    }
    return SpatialSettings.adaptiveReference
}

private func ablationSeparate(_ input: PAABPair, rate: Double, settings: SpatialSettings,
                              mode: (protect: Bool, shrink: Double)) throws -> (PAABPair, PAABPair) {
    var requested = settings
    requested.primaryAmbientAlgorithm = .covarianceModel
    requested.modelVersion = SpatialModelVersion.legacy
    requested.next.confidenceProtectionEnabled = mode.protect
    requested.primaryStatisticalShrinkage = mode.shrink
    requested.erEnabled = false; requested.next.adaptiveRoom = false
    let config = SpatialPrepConfig(settings: requested)
    let model = try require(ModelPrimaryAmbientProcessor(
        sampleRate: rate, transientProtection: config.primaryTransientProtection,
        bassProtection: config.primaryBassProtection, ambientLearning: config.primaryAmbientLearning,
        imagePreservation: config.primaryImagePreservation,
        statisticalShrinkage: config.primaryStatisticalShrinkage, stabilizeCenter: config.stabilizeCenter,
        confidenceProtection: config.confidenceProtection), "P/A FFT setup")
    var pl = [Float](repeating: 0, count: input.count), pr = pl, al = pl, ar = pl
    try expect(model.process(left: input.left, right: input.right, primaryLeft: &pl, primaryRight: &pr,
                             ambientLeft: &al, ambientRight: &ar, frameCount: input.count, parallel: false),
               "P/A ablation processing")
    for i in input.left.indices {
        try expect(abs(pl[i] + al[i] - input.left[i]) <= 1e-6 && abs(pr[i] + ar[i] - input.right[i]) <= 1e-6, "P/A closure")
    }
    return (.init(left: pl, right: pr), .init(left: al, right: ar))
}

func checkPrimaryAmbientAblation() throws {
    let settings = try checkPAPresets()
    print("PA_ABLATION,rate_hz,fixture,protect,shrink,primary_nmse,dry_to_ambient,ambient_retained,pan_error_deg")
    for rate in [44_100.0, 48_000.0, 88_200.0, 96_000.0] {
        let count = Int(rate * 1.5) + 17
        let span = Int(rate * 0.25)..<Int(rate * 1.25)
        var seed: UInt64 = 0xe894e82c48139a57
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 32) / 2147483648.0 - 1)
        }
        let ambient = PAABPair(left: (0..<count).map { _ in 0.085 * noise() }, right: (0..<count).map { _ in 0.045 * noise() })
        let tone = (0..<count).map { i -> Float in Float(0.11 * sin(2 * .pi * 179 * Double(i)/rate) + 0.06 * cos(2 * .pi * 697 * Double(i)/rate)) }
        let pulse = (0..<count).map { i -> Float in Float(0.22 * exp(-Double(i % Int(rate * 0.103))/rate * 210) * cos(2 * .pi * 1370 * Double(i % Int(rate * 0.103))/rate)) }
        let fixtures = [("off_center_sustain", PAABPair(left: tone, right: tone.map { 0.55 * $0 })),
                        ("hard_pan_attack", PAABPair(left: pulse, right: Array(repeating: 0, count: count)))]
        let modes = [(protect: false, shrink: 0.3), (protect: true, shrink: 0.3), (protect: false, shrink: 0.8), (protect: true, shrink: 0.8)]
        for mode in modes {
            let (_, ambientOutput) = try ablationSeparate(ambient, rate: rate, settings: settings, mode: mode)
            let retention = ambientOutput.power(in: span) / ambient.power(in: span)
            for (label, dry) in fixtures {
                let mix = dry.adding(ambient)
                let (p, _) = try ablationSeparate(mix, rate: rate, settings: settings, mode: mode)
                let (dryOutput, dryResidual) = try ablationSeparate(dry, rate: rate, settings: settings, mode: mode)
                let (swapped, _) = try ablationSeparate(.init(left: mix.right, right: mix.left), rate: rate, settings: settings, mode: mode)
                var maxMirror: Float = 0
                for i in mix.left.indices {
                    maxMirror = max(maxMirror, abs(p.left[i] - swapped.right[i]), abs(p.right[i] - swapped.left[i]))
                }
                try expect(maxMirror < 1e-5, "\(label): L/R symmetry differed by \(maxMirror)")
                let dryPower = dry.power(in: span)
                let nmse = p.subtracting(dry).power(in: span) / dryPower
                let leakage = dryResidual.power(in: span) / dryPower
                try expect(dryOutput.power(in: span) > 1e-12, "\(label): primary vanished")
                let panError = abs(dryOutput.amplitudeAngle(in: span) - dry.amplitudeAngle(in: span))
                try expect([retention, nmse, leakage, panError].allSatisfy(\.isFinite), "\(label): non-finite metric")
                print(String(format: "PA_ABLATION,%.0f,%@,%d,%.2f,%.7f,%.7f,%.7f,%.5f",
                             locale: Locale(identifier: "en_US_POSIX"), rate, label, mode.protect ? 1 : 0, mode.shrink, nmse, leakage, retention, panError))
            }
        }
    }
    print("PASS  P/A surviving protection & shrinkage axes: closure, L/R symmetry, finite metrics")
}
