import Foundation

// MARK: - User-facing design parameters

/// Passband edge: the highest frequency the filter keeps flat.
public enum PassbandEdgeOption: Double, CaseIterable, Codable, Identifiable, Sendable {
    case khz16 = 16_000
    case khz17_5 = 17_500
    case khz18 = 18_000
    case khz19 = 19_000
    case khz20 = 20_000

    public var id: Double { rawValue }
    public var label: String {
        String(format: "%.1f kHz", rawValue / 1000)
    }
}

public enum StopbandAttenuationOption: Double, CaseIterable, Codable, Identifiable, Sendable {
    case db100 = 100
    case db120 = 120
    case db140 = 140
    case db150 = 150
    case db160 = 160

    public var id: Double { rawValue }
    public var label: String { "-\(Int(rawValue)) dB" }
}

public enum PassbandRippleOption: Double, CaseIterable, Codable, Identifiable, Sendable {
    case db0_1 = 0.1
    case db0_05 = 0.05
    case db0_01 = 0.01
    case db0_005 = 0.005
    case db0_001 = 0.001

    public var id: Double { rawValue }
    public var label: String {
        rawValue >= 0.01
            ? String(format: "%.2f dB", rawValue)
            : String(format: "%.3f dB", rawValue)
    }
}

/// Interpolation kernel family. Windowed sinc is the reference quality path;
/// the two short kernels are available for A/B listening and for understanding
/// why a long polyphase filter is needed in the first place.
public enum InterpolationAlgorithm: String, CaseIterable, Codable, Identifiable, Sendable {
    case polyphaseSinc = "多相 Sinc"
    case linear = "线性插值"
    case cubic = "三次插值 (Catmull–Rom)"

    public var id: String { rawValue }

    public var summary: String {
        switch self {
        case .polyphaseSinc:
            return "按所选窗函数/优化方法求出的多相 FIR，通带平坦且阻带受控（推荐）"
        case .linear:
            return "两相邻样本直接连线：计算最轻，但镜像失真很大，仅用于对比"
        case .cubic:
            return "四样本 Catmull–Rom 立方插值：比线性平滑，镜像抑制仍远低于多相 FIR"
        }
    }
}

public struct FilterDesignSpec: Codable, Equatable, Sendable {
    public var passbandEdgeHz: Double
    public var stopbandAttenuationDb: Double
    public var passbandRippleDb: Double
    public var designMethod: DesignMethod
    public var phaseResponse: PhaseResponse
    public var interpolation: InterpolationAlgorithm

    public static let standard = FilterDesignSpec(
        passbandEdgeHz: 18_000,
        stopbandAttenuationDb: 150,
        passbandRippleDb: 0.01,
        designMethod: .kaiser,
        phaseResponse: .linear
    )

    public init(
        passbandEdgeHz: Double = 18_000,
        stopbandAttenuationDb: Double = 150,
        passbandRippleDb: Double = 0.01,
        designMethod: DesignMethod = .kaiser,
        phaseResponse: PhaseResponse = .linear,
        interpolation: InterpolationAlgorithm = .polyphaseSinc
    ) {
        self.passbandEdgeHz = PassbandEdgeOption.allCases
            .min(by: { abs($0.rawValue - passbandEdgeHz) < abs($1.rawValue - passbandEdgeHz) })?.rawValue ?? 18_000
        self.stopbandAttenuationDb = StopbandAttenuationOption.allCases
            .min(by: { abs($0.rawValue - stopbandAttenuationDb) < abs($1.rawValue - stopbandAttenuationDb) })?.rawValue ?? 150
        self.passbandRippleDb = PassbandRippleOption.allCases
            .min(by: { abs($0.rawValue - passbandRippleDb) < abs($1.rawValue - passbandRippleDb) })?.rawValue ?? 0.01
        self.designMethod = designMethod
        self.phaseResponse = phaseResponse
        self.interpolation = interpolation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        passbandEdgeHz = try container.decodeIfPresent(Double.self, forKey: .passbandEdgeHz) ?? 18_000
        stopbandAttenuationDb = try container.decodeIfPresent(Double.self, forKey: .stopbandAttenuationDb) ?? 150
        passbandRippleDb = try container.decodeIfPresent(Double.self, forKey: .passbandRippleDb) ?? 0.01
        designMethod = try container.decodeIfPresent(DesignMethod.self, forKey: .designMethod) ?? .kaiser
        phaseResponse = try container.decodeIfPresent(PhaseResponse.self, forKey: .phaseResponse) ?? .linear
        interpolation = try container.decodeIfPresent(
            InterpolationAlgorithm.self, forKey: .interpolation
        ) ?? .polyphaseSinc
    }

    public var designMethodName: String { designMethod.rawValue }
    public var phaseResponseName: String { phaseResponse.rawValue }

    /// The kernel family this spec resolves to. Halfband is a structural
    /// choice; every other method is a windowed / optimised low-pass.
    public var resolvedFilter: UpsamplingFilter {
        if interpolation != .polyphaseSinc { return .parametricKaiser }
        return designMethod == .halfband ? .halfband : .parametricKaiser
    }

    /// The current Equiripple, halfband and phase-shaping implementations are
    /// two-phase only. Short interpolation and linear Kaiser/Gaussian support 4×.
    public var supportsFourTimes: Bool {
        interpolation != .polyphaseSinc || (phaseResponse == .linear &&
            (designMethod == .kaiser || designMethod == .gaussian))
    }

    public func effectiveUpsamplingFactor(_ requested: Int) -> Int {
        requested == 4 && supportsFourTimes ? 4 : 2
    }

    /// A hardware-imposed non-2× conversion must not silently claim an
    /// unsupported two-phase algorithm. Use a linear Kaiser general SRC.
    public func compatibleWithConversion(inputRate: Double, outputRate: Double) -> FilterDesignSpec {
        var copy = normalized()
        if copy.interpolation == .polyphaseSinc && !copy.supportsFourTimes &&
            abs(outputRate - inputRate * 2) > 0.5 {
            copy.designMethod = .kaiser
            copy.phaseResponse = .linear
        }
        return copy
    }

    /// Enforces the constraints a method imposes on its own parameters, so the
    /// stored spec can never describe a combination the design cannot build.
    public mutating func normalize() {
        if designMethod.locksPhase {
            phaseResponse = .linear
        }
        // Free-form numeric fields in Settings are clamped here so a typo
        // cannot produce an impossible kernel (e.g. a passband above Nyquist).
        passbandEdgeHz = min(21_000, max(1_000, passbandEdgeHz))
        stopbandAttenuationDb = min(200, max(60, stopbandAttenuationDb))
        passbandRippleDb = min(1, max(0.0001, passbandRippleDb))
    }

    public func normalized() -> FilterDesignSpec {
        var copy = self
        copy.normalize()
        return copy
    }

    /// Stopband edge for this spec at a given input rate. Halfband trades a
    /// wider, symmetric transition for the cheaper structure.
    public func stopbandEdgeHz(inputRate: Double) -> Double {
        if designMethod.derivesSymmetricStopband {
            return max(1, inputRate) - min(passbandEdgeHz, inputRate / 2 - 500)
        }
        return max(1, inputRate) / 2
    }
}

// MARK: - Automatically derived design values

public struct FilterDesignSolution: Sendable {
    public let inputRate: Double
    public let passbandEdgeHz: Double
    public let stopbandEdgeHz: Double
    public let transitionWidthHz: Double
    public let effectiveAttenuationDb: Double
    public let kaiserBeta: Double
    public let tapsPerPhase: Int
    public let cutoffHz: Double
    public let groupDelayMs: Double

    public var summary: String {
        String(
            format: "f_stop %.2f kHz · Δf %.2f kHz · β %.2f · %d taps · GD %.3f ms",
            stopbandEdgeHz / 1000,
            transitionWidthHz / 1000,
            kaiserBeta,
            tapsPerPhase,
            groupDelayMs
        )
    }
}

// MARK: - Measured response of the coefficients actually in use

public struct FilterResponseMeasurement: Sendable {
    public let frequenciesHz: [Double]
    public let magnitudeDb: [Double]
    public let groupDelayMs: [Double]
    public let impulse: [Double]
    /// Largest |deviation from 0 dB| anywhere in the passband. This is the
    /// definition used by the design spec ("maximum absolute deviation"),
    /// not the peak-to-peak ripple.
    public let passbandMaxDeviationDb: Double
    /// max(|H|) - min(|H|) across the passband, reported separately because
    /// the two numbers are often confused.
    public let passbandPeakToPeakDb: Double
    public let worstStopbandDb: Double
    public let passbandEdgeHz: Double
    public let stopbandEdgeHz: Double
    public let tapsPerPhase: Int

    /// Kept for existing call sites; equals the maximum absolute deviation.
    public var passbandRippleDb: Double { passbandMaxDeviationDb }

    /// Worst-case numbers are taken over the whole band, not a single tone.
    public func meets(_ spec: FilterDesignSpec, toleranceDb: Double = 1.0) -> Bool {
        passbandMaxDeviationDb <= spec.passbandRippleDb + toleranceDb
            && worstStopbandDb <= -spec.stopbandAttenuationDb + toleranceDb
    }

    /// Group delay measured at a specific frequency (nearest grid point), as
    /// suggested by the verification section of the research report.
    public func groupDelayMs(at frequencyHz: Double) -> Double {
        guard let index = frequenciesHz.indices.min(by: {
            abs(frequenciesHz[$0] - frequencyHz) < abs(frequenciesHz[$1] - frequencyHz)
        }) else { return 0 }
        return groupDelayMs[index]
    }

    public var groupDelaySummary: String {
        let points = [100.0, 1_000.0, 10_000.0, 17_000.0]
        return points.map {
            String(format: "%.0f Hz %.2f ms", $0, groupDelayMs(at: $0))
        }.joined(separator: " · ")
    }
}

public enum FilterDesign {
    /// Kaiser's design equations: stopband edge is the input Nyquist frequency,
    /// the transition width follows from the user's passband edge, beta and FIR
    /// length follow from the tighter of stopband attenuation and passband ripple.
    public static func solve(spec: FilterDesignSpec, inputRate: Double, tapsOverride: Int? = nil) -> FilterDesignSolution {
        if spec.designMethod == .halfband {
            return solveHalfband(spec: spec, inputRate: inputRate, tapsOverride: tapsOverride)
        }
        let rate = max(1, inputRate)
        let stopEdge = rate / 2
        let passEdge = min(spec.passbandEdgeHz, stopEdge - 1_000)
        let transition = max(1, stopEdge - passEdge)

        let deltaStop = pow(10.0, -spec.stopbandAttenuationDb / 20.0)
        let deltaPass = pow(10.0, spec.passbandRippleDb / 20.0) - 1.0
        let delta = min(deltaStop, deltaPass)
        let effectiveA = -20.0 * log10(max(delta, 1e-300))
        let beta = kaiserBeta(attenuationDb: effectiveA)

        let deltaOmega = 2.0 * Double.pi * transition / rate
        var estimated = tapsOverride ?? Int(ceil((effectiveA - 8.0) / (2.285 * deltaOmega))) + 1
        // Equiripple designs reach the same tolerance with fewer taps.
        if tapsOverride == nil, spec.designMethod == .equiripple {
            estimated = Int((Double(estimated) * 0.82).rounded())
        }
        let taps = oddTapCount(estimated)

        let cutoff = (passEdge + stopEdge) / 2
        let groupDelayMs = (Double(taps - 1) / 2) / rate * 1000
        return FilterDesignSolution(
            inputRate: rate,
            passbandEdgeHz: passEdge,
            stopbandEdgeHz: stopEdge,
            transitionWidthHz: transition,
            effectiveAttenuationDb: effectiveA,
            kaiserBeta: beta,
            tapsPerPhase: taps,
            cutoffHz: cutoff,
            groupDelayMs: groupDelayMs
        )
    }

    public static func kaiserBeta(attenuationDb: Double) -> Double {
        if attenuationDb > 50 { return 0.1102 * (attenuationDb - 8.7) }
        if attenuationDb >= 21 {
            return 0.5842 * pow(attenuationDb - 21, 0.4) + 0.07886 * (attenuationDb - 21)
        }
        return 0
    }

    public static func oddTapCount(_ value: Int) -> Int {
        var taps = max(65, min(4096, value))
        if taps % 2 == 0 { taps += 1 }
        return taps
    }

    /// Builds a 2-phase linear-phase kernel. The window follows the chosen
    /// design method: Kaiser (reference), Gaussian-Sinc (different time
    /// envelope) or the equiripple solver. Every phase is DC-normalised.
    public static func makeKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec,
        tapsOverride: Int? = nil,
        gaussianSigma: Double? = nil
    ) -> FilterKernel? {
        if spec.interpolation != .polyphaseSinc {
            return makeShortInterpolationKernel(
                inputRate: inputRate,
                outputRate: outputRate,
                algorithm: spec.interpolation
            )
        }
        if spec.designMethod == .halfband {
            return makeHalfbandKernel(
                inputRate: inputRate,
                outputRate: outputRate,
                spec: spec,
                tapsOverride: tapsOverride
            )
        }
        let inRate = max(1, Int(inputRate.rounded()))
        let outRate = max(1, Int(outputRate.rounded()))
        let divisor = greatestCommonDivisor(inRate, outRate)
        let up = outRate / divisor
        let down = inRate / divisor
        guard up > 0 else { return nil }

        let solution = solve(spec: spec, inputRate: Double(inRate), tapsOverride: tapsOverride)
        let taps = tapsOverride.map { oddTapCount($0) } ?? solution.tapsPerPhase
        let half = taps / 2
        let beta = solution.kaiserBeta
        let cutoff = solution.cutoffHz / Double(inRate)
        let denominator = besselI0(beta)
        let gaussianDenominator = gaussianSigma.map { 1.0 / (2 * $0 * $0) }

        // Base linear-phase coefficients (windowed sinc).
        var table = [Double](repeating: 0, count: up * taps)
        for phase in 0..<up {
            let fraction = Double(phase) / Double(up)
            for tap in 0..<taps {
                // Keep the same alignment as the render path: phase p sits
                // p/up input samples *after* the even output sample.
                let offset = tap - half + 1
                let distance = Double(offset) - fraction
                let ratio = distance / Double(half)
                let clamped = max(-1.0, min(1.0, ratio))
                let window: Double
                if let gaussianDenominator {
                    // Gaussian-Sinc: the envelope is evaluated on the
                    // upsampled time axis so both phases share one window.
                    window = exp(-(distance * distance) * gaussianDenominator)
                } else {
                    window = denominator > 0
                        ? besselI0(beta * sqrt(max(0.0, 1.0 - clamped * clamped))) / denominator
                        : 1.0
                }
                let sinc = abs(distance) < 1e-14
                    ? 2 * cutoff
                    : sin(2 * Double.pi * cutoff * distance) / (Double.pi * distance)
                table[phase * taps + tap] = sinc * window
            }
        }

        if up == 2, spec.designMethod == .equiripple || spec.phaseResponse != .linear {
            // Equiripple replaces the whole interpolation kernel; phase
            // shaping then moves energy towards its start (minimum phase).
            var impulse: [Double]
            if spec.designMethod == .equiripple {
                guard let designed = EquirippleDesign.design(
                    taps: taps - 1,
                    passbandEdgeHz: solution.passbandEdgeHz,
                    stopbandEdgeHz: solution.stopbandEdgeHz,
                    outputRate: Double(outRate),
                    passbandRippleDb: spec.passbandRippleDb,
                    stopbandAttenuationDb: spec.stopbandAttenuationDb
                ) else { return nil }
                impulse = Array(designed.prefix(2 * taps))
                while impulse.count < 2 * taps { impulse.append(0) }
            } else {
                impulse = interleave(table: table, taps: taps)
            }

            impulse = PhaseShaper.shape(impulse, mix: spec.phaseResponse.mixFactor)
            table = deinterleave(impulse: impulse, taps: taps)
        }

        // DC-normalise each phase of the final coefficients (the ones the
        // player will actually use), including after phase shaping.
        for phase in 0..<up {
            var sum = 0.0
            for tap in 0..<taps { sum += table[phase * taps + tap] }
            if abs(sum) > 1e-30 {
                for tap in 0..<taps { table[phase * taps + tap] /= sum }
            }
        }

        let info = FilterKernelInfo(
            filter: .parametricKaiser,
            inputRate: inRate,
            outputRate: outRate,
            phaseCount: up,
            tapsPerPhase: taps,
            coefficientCount: table.count,
            apodizing: false
        )
        return FilterKernel(info: info, coefficients: table, upFactor: up, downFactor: down)
    }

    /// Linear / cubic interpolation as short polyphase kernels. They are
    /// intentionally not windowed sincs: the point of the choice is to hear
    /// (and measure) how much imaging a short kernel leaves behind.
    private static func makeShortInterpolationKernel(
        inputRate: Double,
        outputRate: Double,
        algorithm: InterpolationAlgorithm
    ) -> FilterKernel? {
        let inRate = max(1, Int(inputRate.rounded()))
        let outRate = max(1, Int(outputRate.rounded()))
        let divisor = greatestCommonDivisor(inRate, outRate)
        let up = outRate / divisor
        let down = inRate / divisor
        guard down == 1, up >= 2 else { return nil }
        let taps = algorithm == .linear ? 5 : 7
        let half = taps / 2
        var table = [Double](repeating: 0, count: up * taps)
        for phase in 0..<up {
            let fraction = Double(phase) / Double(up)
            for tap in 0..<taps {
                let distance = Double(tap - half + 1) - fraction
                let magnitude = abs(distance)
                let value: Double
                switch algorithm {
                case .linear:
                    value = max(0, 1 - magnitude)
                case .cubic:
                    if magnitude < 1 {
                        value = 1.5 * magnitude * magnitude * magnitude
                            - 2.5 * magnitude * magnitude + 1
                    } else if magnitude < 2 {
                        value = -0.5 * magnitude * magnitude * magnitude
                            + 2.5 * magnitude * magnitude - 4 * magnitude + 2
                    } else {
                        value = 0
                    }
                case .polyphaseSinc:
                    value = 0
                }
                table[phase * taps + tap] = value
            }
            var sum = 0.0
            for tap in 0..<taps { sum += table[phase * taps + tap] }
            if abs(sum) > 1e-30 {
                for tap in 0..<taps { table[phase * taps + tap] /= sum }
            }
        }
        let info = FilterKernelInfo(
            filter: .parametricKaiser,
            inputRate: inRate,
            outputRate: outRate,
            phaseCount: up,
            tapsPerPhase: taps,
            coefficientCount: table.count,
            apodizing: false
        )
        return FilterKernel(info: info, coefficients: table, upFactor: up, downFactor: down)
    }

    /// Reconstruct the interpolation kernel: h[2t] = c0[t], h[2t+1] = c1[t+1].
    private static func interleave(table: [Double], taps: Int) -> [Double] {
        var impulse = [Double](repeating: 0, count: 2 * taps)
        for tap in 0..<taps {
            impulse[2 * tap] = table[tap]
            if tap + 1 < taps { impulse[2 * tap + 1] = table[taps + tap + 1] }
        }
        return impulse
    }

    private static func deinterleave(impulse: [Double], taps: Int) -> [Double] {
        var table = [Double](repeating: 0, count: 2 * taps)
        for tap in 0..<taps {
            table[tap] = impulse[2 * tap]
            table[taps + tap] = tap == 0 ? 0 : impulse[2 * tap - 1]
        }
        return table
    }

    /// Solves the filter length, then verifies the *actual* coefficients and
    /// lengthens the kernel until the measured passband ripple and worst-case
    /// stopband response both satisfy the spec.
    public static func verifiedKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec
    ) -> (kernel: FilterKernel?, measurement: FilterResponseMeasurement?) {
        let spec = spec.compatibleWithConversion(inputRate: inputRate, outputRate: outputRate)
        if spec.interpolation != .polyphaseSinc {
            guard let kernel = makeKernel(inputRate: inputRate, outputRate: outputRate, spec: spec) else {
                return (nil, nil)
            }
            var reference = FilterDesignSpec.standard
            reference.interpolation = spec.interpolation
            return (kernel, measure(kernel: kernel, spec: reference))
        }
        if spec.designMethod == .halfband {
            return verifiedHalfbandKernel(
                inputRate: inputRate,
                outputRate: outputRate,
                spec: spec
            )
        }
        var taps = solve(spec: spec, inputRate: inputRate).tapsPerPhase
        var lastResult: (FilterKernel, FilterResponseMeasurement)?
        // Longer kernels reduce the cyclic-boundary leakage of phase-shaped
        // responses, so the same verified-lengthening loop applies to all modes.
        let attempts = 6
        for _ in 0..<attempts {
            // Gaussian-Sinc has no closed-form sigma for a target attenuation;
            // search a small set and keep the best measured result.
            let sigmaFactors: [Double] = spec.designMethod == .gaussian
                ? [0.10, 0.13, 0.16, 0.19, 0.22, 0.26]
                : []
            let candidates: [Double?] = sigmaFactors.isEmpty
                ? [nil]
                : sigmaFactors.map { Optional($0 * Double(taps / 2)) }
            var best: (FilterKernel, FilterResponseMeasurement)?
            for sigma in candidates {
                guard let kernel = makeKernel(
                    inputRate: inputRate,
                    outputRate: outputRate,
                    spec: spec,
                    tapsOverride: taps,
                    gaussianSigma: sigma
                ) else { continue }
                let measurement = measure(kernel: kernel, spec: spec)
                if measurement.meets(spec) {
                    return (kernel, measurement)
                }
                if best == nil || measurement.worstStopbandDb < best!.1.worstStopbandDb {
                    best = (kernel, measurement)
                }
            }
            if let best { lastResult = best }
            let grown = oddTapCount(Int(Double(taps) * 1.3) + 2)
            if grown <= taps { break }
            taps = grown
        }
        // Return the longest attempt even if the numerical target was not hit;
        // the measurement is always reported so the UI never shows untested numbers.
        return (lastResult?.0, lastResult?.1)
    }

    // MARK: - Halfband (2x structural optimisation)

    /// Standard halfband edges are symmetric around F_out/4 = F_in/2:
    /// f_pass + f_stop = F_in. With an 18 kHz passband this means the stopband
    /// starts at 26.1 / 30 kHz, not at the input Nyquist frequency. The report
    /// is explicit that this is a different (wider) transition band.
    public static func solveHalfband(
        spec: FilterDesignSpec,
        inputRate: Double,
        tapsOverride: Int? = nil
    ) -> FilterDesignSolution {
        let rate = max(1, inputRate)
        let passEdge = min(spec.passbandEdgeHz, rate / 2 - 500)
        let stopEdge = rate - passEdge
        let transition = max(1, stopEdge - passEdge)

        let deltaStop = pow(10.0, -spec.stopbandAttenuationDb / 20.0)
        let deltaPass = pow(10.0, spec.passbandRippleDb / 20.0) - 1.0
        let effectiveA = -20.0 * log10(max(min(deltaStop, deltaPass), 1e-300))
        let beta = kaiserBeta(attenuationDb: effectiveA)
        let deltaOmega = 2.0 * Double.pi * transition / rate
        let estimated = tapsOverride
            ?? Int(ceil((effectiveA - 8.0) / (2.285 * deltaOmega))) + 1
        let taps = oddTapCount(estimated)

        return FilterDesignSolution(
            inputRate: rate,
            passbandEdgeHz: passEdge,
            stopbandEdgeHz: stopEdge,
            transitionWidthHz: transition,
            effectiveAttenuationDb: effectiveA,
            kaiserBeta: beta,
            tapsPerPhase: taps,
            cutoffHz: (passEdge + stopEdge) / 2,
            groupDelayMs: (Double(taps - 1) / 2) / rate * 1000
        )
    }

    /// True halfband kernel: phase 0 is a single delay tap, phase 1 carries
    /// the half-length filter. The renderer exploits the zero coefficients and
    /// skips half of the multiply-accumulates for 2x output.
    public static func makeHalfbandKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec,
        tapsOverride: Int? = nil,
        apodizing: Bool = false
    ) -> FilterKernel? {
        let inRate = max(1, Int(inputRate.rounded()))
        let outRate = max(1, Int(outputRate.rounded()))
        guard outRate == inRate * 2 else { return nil }

        let solution = solveHalfband(spec: spec, inputRate: Double(inRate), tapsOverride: tapsOverride)
        let taps = tapsOverride.map { oddTapCount($0) } ?? solution.tapsPerPhase
        let half = taps / 2
        let denominator = besselI0(solution.kaiserBeta)
        var table = [Double](repeating: 0, count: 2 * taps)
        table[half - 1] = 1.0

        var sum = 0.0
        for tap in 0..<taps {
            let distance = Double(tap - half + 1) - 0.5
            let ratio = distance / Double(half)
            let clamped = max(-1.0, min(1.0, ratio))
            let window = denominator > 0
                ? besselI0(solution.kaiserBeta * sqrt(max(0.0, 1.0 - clamped * clamped))) / denominator
                : 1.0
            let sinc = abs(distance) < 1e-14
                ? 1.0
                : sin(Double.pi * distance) / (Double.pi * distance)
            let coefficient = sinc * window
            table[taps + tap] = coefficient
            sum += coefficient
        }
        if abs(sum) > 1e-30 {
            for tap in 0..<taps { table[taps + tap] /= sum }
        }

        let info = FilterKernelInfo(
            filter: .halfband,
            inputRate: inRate,
            outputRate: outRate,
            phaseCount: 2,
            tapsPerPhase: taps,
            coefficientCount: table.count,
            apodizing: apodizing
        )
        return FilterKernel(info: info, coefficients: table, upFactor: 2, downFactor: 1)
    }

    public static func verifiedHalfbandKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec
    ) -> (kernel: FilterKernel?, measurement: FilterResponseMeasurement?) {
        var taps = solveHalfband(spec: spec, inputRate: inputRate).tapsPerPhase
        let stopEdge = max(1, inputRate) - min(spec.passbandEdgeHz, inputRate / 2 - 500)
        var lastResult: (FilterKernel, FilterResponseMeasurement)?
        for _ in 0..<6 {
            guard let kernel = makeHalfbandKernel(
                inputRate: inputRate,
                outputRate: outputRate,
                spec: spec,
                tapsOverride: taps
            ) else { break }
            let measurement = measure(
                kernel: kernel,
                spec: spec,
                stopbandEdgeHz: stopEdge
            )
            lastResult = (kernel, measurement)
            if measurement.meets(spec) {
                return (kernel, measurement)
            }
            let grown = oddTapCount(Int(Double(taps) * 1.3) + 2)
            if grown <= taps { break }
            taps = grown
        }
        return (lastResult?.0, lastResult?.1)
    }

    /// Measures the real polyphase coefficients in coefficient order (the
    /// time-reverse of the renderer impulse), normalized by the phase count.
    /// This describes the interpolation kernel, not device/pipeline latency.
    public static func measure(
        kernel: FilterKernel,
        spec: FilterDesignSpec,
        points: Int = 512,
        stopbandEdgeHz: Double? = nil
    ) -> FilterResponseMeasurement {
        let taps = kernel.info.tapsPerPhase
        let phases = kernel.info.phaseCount
        let outputRate = Double(kernel.info.outputRate)
        let inputRate = Double(kernel.info.inputRate)
        let length = taps * phases
        var impulse = [Double](repeating: 0, count: length)
        // The renderer advances inputIndex at each full phase cycle. For
        // an impulse the tap index decreases by one per cycle. Reverse that
        // sequence to retain coefficient order, including all boundary taps.
        for phase in 0..<phases {
            for tap in 0..<taps {
                let index = tap * phases + (phases - 1 - phase)
                impulse[index] = kernel.coefficients[phase * taps + tap]
            }
        }

        let count = max(64, points)
        var frequencies = [Double](repeating: 0, count: count)
        var magnitudes = [Double](repeating: -320, count: count)
        var phasesUnwrapped = [Double](repeating: 0, count: count)
        var previousPhase = 0.0
        var unwrapped = 0.0

        for k in 0..<count {
            let fOut = Double(k) / Double(count - 1) * 0.5
            let omega = 2 * Double.pi * fOut
            let stepReal = cos(omega)
            let stepImag = -sin(omega)
            var zReal = 1.0
            var zImag = 0.0
            var real = 0.0
            var imaginary = 0.0
            for j in 0..<length {
                let h = impulse[j]
                real += h * zReal
                imaginary += h * zImag
                let nextReal = zReal * stepReal - zImag * stepImag
                zImag = zReal * stepImag + zImag * stepReal
                zReal = nextReal
            }
            let magnitude = hypot(real, imaginary) / Double(max(1, phases))
            frequencies[k] = fOut * outputRate
            magnitudes[k] = 20 * log10(max(1e-160, magnitude))
            let phase = atan2(imaginary, real)
            if k > 0 {
                var delta = phase - previousPhase
                if delta > Double.pi { delta -= 2 * Double.pi }
                if delta < -Double.pi { delta += 2 * Double.pi }
                unwrapped += delta
            }
            phasesUnwrapped[k] = unwrapped
            previousPhase = phase
        }

        // Group delay = -dφ/dω, converted to milliseconds. Phase is unreliable
        // deep in the stopband, so only the passband / transition region is used.
        let deltaOmega = 2 * Double.pi * 0.5 / Double(count - 1)
        var groupDelay = [Double](repeating: 0, count: count)
        let nominalDelayMs = (Double(length - 1) / 2) / outputRate * 1000
        for k in 0..<count {
            if k == 0 {
                groupDelay[k] = nominalDelayMs
            } else {
                let derivative = (phasesUnwrapped[k] - phasesUnwrapped[k - 1]) / deltaOmega
                groupDelay[k] = frequencies[k] <= spec.passbandEdgeHz * 1.05
                    ? max(0, -derivative) / outputRate * 1000
                    : nominalDelayMs
            }
        }

        let passEdge = min(spec.passbandEdgeHz, inputRate / 2 - 1_000)
        let stopEdge = stopbandEdgeHz ?? inputRate / 2
        var maxDeviation = 0.0
        var minimumDb = 320.0
        var maximumDb = -320.0
        var worstStopband = -320.0
        for k in 0..<count {
            if frequencies[k] <= passEdge {
                // Report the maximum absolute deviation from 0 dB and the
                // peak-to-peak ripple as separate, clearly named numbers.
                maxDeviation = max(maxDeviation, abs(magnitudes[k]))
                minimumDb = min(minimumDb, magnitudes[k])
                maximumDb = max(maximumDb, magnitudes[k])
            }
            if frequencies[k] >= stopEdge {
                worstStopband = max(worstStopband, magnitudes[k])
            }
        }
        let peakToPeak = maximumDb >= minimumDb ? maximumDb - minimumDb : 0

        let peak = impulse.reduce(0.0) { max($0, abs($1)) }
        let normalizedImpulse = peak > 0 ? impulse.map { $0 / peak } : impulse

        return FilterResponseMeasurement(
            frequenciesHz: frequencies,
            magnitudeDb: magnitudes,
            groupDelayMs: groupDelay,
            impulse: normalizedImpulse,
            passbandMaxDeviationDb: maxDeviation,
            passbandPeakToPeakDb: peakToPeak,
            worstStopbandDb: worstStopband,
            passbandEdgeHz: passEdge,
            stopbandEdgeHz: stopEdge,
            tapsPerPhase: taps
        )
    }

    private static func besselI0(_ value: Double) -> Double {
        let half = value * 0.5
        var term = 1.0
        var sum = 1.0
        for order in 1...24 {
            term *= (half * half) / Double(order * order)
            sum += term
            if term < 1e-18 * max(1.0, sum) { break }
        }
        return sum
    }

    private static func greatestCommonDivisor(_ lhs: Int, _ rhs: Int) -> Int {
        var a = abs(lhs)
        var b = abs(rhs)
        while b != 0 {
            let remainder = a % b
            a = b
            b = remainder
        }
        return max(1, a)
    }
}
