import Foundation
import JacketCore

private struct PAABPair {
    var left: [Float]
    var right: [Float]

    var count: Int { left.count }

    func adding(_ other: Self) -> Self {
        .init(left: zip(left, other.left).map { $0.0 + $0.1 }, right: zip(right, other.right).map { $0.0 + $0.1 })
    }

    func subtracting(_ other: Self) -> Self {
        .init(left: zip(left, other.left).map { $0.0 - $0.1 }, right: zip(right, other.right).map { $0.0 - $0.1 })
    }

    func powers(in range: Range<Int>) -> (left: Double, right: Double) {
        range.reduce(into: (left: 0.0, right: 0.0)) { sum, index in
            let l = Double(left[index]), r = Double(right[index])
            sum.left += l * l
            sum.right += r * r
        }
    }

    func power(in range: Range<Int>) -> Double {
        let p = powers(in: range)
        return p.left + p.right
    }

    // Equal-power pan proxy only; not a source azimuth or a binaural measurement.
    func amplitudeAngle(in range: Range<Int>) -> Double {
        let p = powers(in: range)
        return atan2(sqrt(p.right), sqrt(p.left)) * 180 / .pi
    }
}

private func checkPAPresets() throws -> SpatialSettings {
    let matrix: [(String, String, Bool, Double, Bool)] = [
        ("014", "M0", false, 0, false), ("014", "M1", true, 0, false),
        ("014", "M2", false, 0.65, false), ("014", "M3", true, 0.65, false),
        ("014", "M4", false, 0, true), ("015b", "N6", true, 0, true),
        ("015b", "N7", false, 0.65, true), ("014", "M5", true, 0.65, true)
    ]
    var baseline: ListeningPreset?
    for (folder, name, multi, target, fdn) in matrix {
        let url = URL(fileURLWithPath: "Experiments/\(folder)/Presets/\(name).json")
        let preset = try ListeningPreset.imported(Data(contentsOf: url), existing: [])
        let roundTrip = try ListeningPreset.imported(preset.exported(), existing: [])
        try expect(roundTrip.spatial == preset.spatial && roundTrip.name == preset.name,
                   "\(name): round-trip changed spatial settings or name")
        var settings = preset.spatial
        try expect(settings.next.multiResolution == multi && settings.next.covarianceStrength == target
                   && settings.next.fdnEnabled == fdn && !settings.trackingEnabled
                   && !settings.manualYawEnabled && settings.next.predictionMS == 0,
                   "\(name): ablation flags or fixed pose changed")
        settings.next.multiResolution = false
        settings.next.covarianceStrength = 0
        settings.next.fdnEnabled = false
        if let base = baseline {
            try expect(settings == base.spatial && preset.converter == base.converter
                       && preset.upsampling == base.upsampling && preset.factor == base.factor
                       && preset.filter == base.filter && preset.normalization == base.normalization
                       && preset.targetLUFS == base.targetLUFS && preset.peakProtection == base.peakProtection
                       && preset.ceilingDB == base.ceilingDB,
                       "\(name): a setting outside the three ablation axes changed")
        } else {
            baseline = preset
        }
    }
    print("PASS  2×2×2 preset matrix: only three axes vary; fixed pose, import and round-trip")
    return try require(baseline, "missing M0").spatial
}

private func ablationSeparate(_ input: PAABPair, rate: Double, settings: SpatialSettings,
                              mode: (multi: Bool, target: Double)) throws -> (PAABPair, PAABPair) {
    var requested = settings
    requested.next.multiResolution = mode.multi
    requested.next.covarianceStrength = mode.target
    let config = SpatialPrepConfig(settings: requested)
    let model = try require(ModelPrimaryAmbientProcessor(
        sampleRate: rate, transientProtection: config.primaryTransientProtection,
        bassProtection: config.primaryBassProtection, ambientLearning: config.primaryAmbientLearning,
        imagePreservation: config.primaryImagePreservation, focus: config.refine ? 0 : config.effectiveFocus,
        statisticalShrinkage: config.primaryStatisticalShrinkage, stabilizeCenter: config.stabilizeCenter,
        multiResolution: config.multiResolution, covarianceStrength: config.covarianceStrength), "P/A FFT setup")
    var pl = [Float](repeating: 0, count: input.count), pr = pl, al = pl, ar = pl
    try expect(model.process(left: input.left, right: input.right, primaryLeft: &pl, primaryRight: &pr,
                             ambientLeft: &al, ambientRight: &ar, frameCount: input.count, parallel: false),
               "P/A ablation processing")
    for i in input.left.indices {
        try expect(abs(pl[i] + al[i] - input.left[i]) <= 1e-6 &&
                   abs(pr[i] + ar[i] - input.right[i]) <= 1e-6,
                   "P/A ablation non-finite output or reconstruction error")
    }
    return (.init(left: pl, right: pr), .init(left: al, right: ar))
}

func checkPrimaryAmbientAblation() throws {
    let settings = try checkPAPresets()
    print("PA_ABLATION,rate_hz,fixture,multires,target,primary_nmse,dry_to_ambient,ambient_retained,pan_error_deg")
    for rate in [44_100.0, 48_000.0, 88_200.0, 96_000.0] {
        let count = Int(rate * 1.5) + 17
        let span = Int(rate * 0.25)..<Int(rate * 1.25)
        var seed: UInt64 = 0xe894e82c48139a57
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 32) / 2147483648.0 - 1)
        }
        let ambient = PAABPair(left: (0..<count).map { _ in 0.085 * noise() },
                               right: (0..<count).map { _ in 0.045 * noise() })
        let tone = (0..<count).map { i -> Float in
            let t = Double(i) / rate
            return Float(0.11 * sin(2 * .pi * 179 * t) + 0.06 * cos(2 * .pi * 697 * t))
        }
        let pulse = (0..<count).map { i -> Float in
            let t = Double(i % Int(rate * 0.103)) / rate
            return Float(0.22 * exp(-t * 210) * cos(2 * .pi * 1370 * t))
        }
        let fixtures = [("off_center_sustain", PAABPair(left: tone, right: tone.map { 0.55 * $0 })),
                        ("hard_pan_attack", PAABPair(left: pulse, right: Array(repeating: 0, count: count)))]
        let modes = [(multi: false, target: 0.0), (multi: true, target: 0.0),
                     (multi: false, target: 0.65), (multi: true, target: 0.65)]
        for mode in modes {
            let (_, ambientOutput) = try ablationSeparate(ambient, rate: rate, settings: settings, mode: mode)
            let retention = ambientOutput.power(in: span) / ambient.power(in: span)
            for (label, dry) in fixtures {
                let mix = dry.adding(ambient)
                let (p, _) = try ablationSeparate(mix, rate: rate, settings: settings, mode: mode)
                let (dryOutput, dryResidual) = try ablationSeparate(dry, rate: rate, settings: settings, mode: mode)
                let (swapped, _) = try ablationSeparate(.init(left: mix.right, right: mix.left),
                                                         rate: rate, settings: settings, mode: mode)
                var maxMirror: Float = 0
                for i in mix.left.indices {
                    maxMirror = max(maxMirror, abs(p.left[i] - swapped.right[i]), abs(p.right[i] - swapped.left[i]))
                }
                try expect(maxMirror < 1e-5, "\(label): L/R symmetry differed by \(maxMirror)")
                let dryPower = dry.power(in: span)
                let nmse = p.subtracting(dry).power(in: span) / dryPower
                let leakage = dryResidual.power(in: span) / dryPower
                try expect(dryOutput.power(in: span) > 1e-12, "\(label): primary signal vanished")
                let panError = abs(dryOutput.amplitudeAngle(in: span) - dry.amplitudeAngle(in: span))
                try expect([retention, nmse, leakage, panError].allSatisfy(\.isFinite), "\(label): non-finite metric")
                print(String(format: "PA_ABLATION,%.0f,%@,%d,%.2f,%.7f,%.7f,%.7f,%.5f",
                             locale: Locale(identifier: "en_US_POSIX"),
                             rate, label, mode.multi ? 1 : 0, mode.target, nmse, leakage, retention, panError))
            }
        }
    }
    print("PASS  P/A synthetic fixtures: finite, complementary, L/R symmetric")
}
