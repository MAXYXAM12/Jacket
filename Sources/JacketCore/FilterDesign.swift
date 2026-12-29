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
        self.passbandEdgeHz = passbandEdgeHz
        self.stopbandAttenuationDb = stopbandAttenuationDb
        self.passbandRippleDb = passbandRippleDb
        self.designMethod = designMethod
        self.phaseResponse = phaseResponse
        self.interpolation = interpolation
        normalize()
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
        normalize()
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
            (designMethod == .kaiser || designMethod == .gaussian || designMethod == .apodizing))
    }

    public func effectiveUpsamplingFactor(_ requested: Int) -> Int {
        requested == 4 && supportsFourTimes ? 4 : 2
    }

    /// A hardware-imposed non-2× conversion must not silently claim an
    /// unsupported two-phase algorithm. Use a linear Kaiser general SRC.
    public func compatibleWithConversion(inputRate: Double, outputRate: Double) -> FilterDesignSpec {
        var copy = normalized()
        if copy.interpolation != .polyphaseSinc &&
            (outputRate < inputRate || abs(outputRate / inputRate - (outputRate / inputRate).rounded()) > 1e-8) {
            copy.interpolation = .polyphaseSinc
            copy.designMethod = .kaiser
            copy.phaseResponse = .linear
        }
        if copy.interpolation == .polyphaseSinc && !copy.supportsFourTimes &&
            abs(outputRate - inputRate * 2) > 0.5 {
            copy.designMethod = .kaiser
            copy.phaseResponse = .linear
        }
        return copy
    }

    /// Match the design and the settings preview, including each stage of a cascade.
    public var prototype: FilterDesignSpec {
        var stage = self
        stage.phaseResponse = .linear
        if phaseResponse == .intermediate {
            stage.stopbandAttenuationDb = stopbandAttenuationDb / 2 + 4
            stage.passbandRippleDb = passbandRippleDb / 2
        }
        return stage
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
            return max(1, inputRate) - min(passbandEdgeHz, inputRate / 2 - min(500, inputRate / 8))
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

public struct FilterResponseMeasurement: Sendable, Equatable {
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
    public let maxTransitionDb: Double
    public let passbandEdgeHz: Double
    public let stopbandEdgeHz: Double
    public let tapsPerPhase: Int

    /// Kept for existing call sites; equals the maximum absolute deviation.
    public var passbandRippleDb: Double { passbandMaxDeviationDb }

    /// Worst-case numbers are taken over the whole band, not a single tone.
    public func meets(_ spec: FilterDesignSpec, toleranceDb: Double = 0) -> Bool {
        let limit = spec.designMethod.locksPassbandRipple ? FilterDesignSpec.standard.passbandRippleDb : spec.passbandRippleDb
        return passbandMaxDeviationDb <= limit + 1e-10
            && maxTransitionDb <= limit + 1e-10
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
        let passEdge = min(spec.passbandEdgeHz, stopEdge - min(1_000, stopEdge * 0.25))
        let transition = max(1, stopEdge - passEdge)

        let deltaStop = pow(10.0, -spec.stopbandAttenuationDb / 20.0)
        let deltaPass = pow(10.0, spec.passbandRippleDb / 20.0) - 1.0
        let delta = min(deltaStop, deltaPass)
        let effectiveA = -20.0 * log10(max(delta, 1e-300))
        let beta = kaiserBeta(attenuationDb: effectiveA + 7)

        let deltaOmega = 2.0 * Double.pi * transition / rate
        var estimated = tapsOverride ?? Int(ceil((effectiveA - 8.0) / (2.285 * deltaOmega))) + 1
        // Equiripple designs reach the same tolerance with fewer taps.
        if tapsOverride == nil, spec.designMethod == .equiripple {
            estimated = Int((Double(estimated) * 0.82).rounded())
        }
        let taps = oddTapCount(estimated, minimum: spec.designMethod == .equiripple ? 9 : 65)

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

    public static func oddTapCount(_ value: Int, minimum: Int = 65) -> Int {
        var taps = max(minimum, min(4095, value))
        if taps % 2 == 0 { taps += 1 }
        return taps
    }

    /// Build a chronological impulse before packing for the dot product. The
    /// choices are Kaiser (reference), Gaussian-Sinc (different time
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
        guard up <= 2048, spec.supportsFourTimes || (up == 2 && down == 1) else { return nil }
        let mixed = spec.phaseResponse == .intermediate
        let stage = spec.prototype
        let clock = Double(min(inRate, outRate))
        let solution = solve(spec: stage, inputRate: clock, tapsOverride: tapsOverride)
        let taps = solution.tapsPerPhase
        let half = taps / 2
        let beta = solution.kaiserBeta
        let cutoff = solution.cutoffHz / Double(inRate)
        let denominator = besselI0(beta)
        let sigma = gaussianSigma ?? Double(half) / sqrt(2 * log(10) * (stage.stopbandAttenuationDb + 20) / 20)
        let center = up * half
        guard taps * up <= 1 << 19 else { return nil }
        var h: [Double]
        if spec.designMethod == .equiripple {
            guard let designed = EquirippleDesign.design(
                taps: taps - 1,
                passbandEdgeHz: solution.passbandEdgeHz,
                stopbandEdgeHz: solution.stopbandEdgeHz,
                outputRate: Double(outRate),
                passbandRippleDb: stage.passbandRippleDb,
                stopbandAttenuationDb: stage.stopbandAttenuationDb
            ) else { return nil }
            h = designed
        } else {
            h = [Double](repeating: 0, count: 2 * center + 1)
            for j in 0...center {
                let distance = Double(j) / Double(up)
                let ratio = distance / Double(half)
                let window = spec.designMethod == .gaussian
                    ? exp(-0.5 * pow(distance / sigma, 2))
                    : besselI0(beta * sqrt(max(0, 1 - ratio * ratio))) / denominator
                let sinc = j == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * distance) / (.pi * distance)
                // Raised-cosine bandwidth B = half the available transition.
                // The remaining guard on each side absorbs Kaiser broadening.
                var taper = 1.0
                if spec.designMethod == .apodizing {
                    let x = solution.transitionWidthHz * 0.5 * distance / Double(inRate)
                    taper = abs(x - 0.5) < 1e-8 ? .pi / 4 : cos(.pi * x) / (1 - 4*x*x)
                }
                h[center + j] = sinc * window * taper
                h[center - j] = h[center + j]
            }
        }
        h = PhaseShaper.shape(h, mix: spec.phaseResponse.mixFactor, attenuation: stage.stopbandAttenuationDb)
        guard !h.isEmpty else { return nil }
        let stride = mixed ? 2 * taps - 1 : taps
        var table = [Double](repeating: 0, count: up * stride)
        for n in h.indices {
            table[(n % up) * stride + (stride - 1 - n / up)] = h[n]
        }
        for phase in 0..<up {
            let range = (phase * stride)..<((phase + 1) * stride)
            let sum = table[range].reduce(0, +)
            guard sum.isFinite, abs(sum) > 1e-12 else { return nil }
            for index in range { table[index] /= sum }
        }
        let info = FilterKernelInfo(filter: .parametricKaiser, inputRate: inRate, outputRate: outRate,
            phaseCount: up, tapsPerPhase: stride, coefficientCount: table.count, apodizing: spec.designMethod == .apodizing,
            designLabel: spec.designMethod.shortName + " · " + spec.phaseResponse.rawValue)
        return FilterKernel(info: info, coefficients: table, upFactor: up, downFactor: down,
                            lookahead: spec.phaseResponse == .minimum ? 0 : half)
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
            apodizing: false, designLabel: algorithm.rawValue
        )
        return FilterKernel(info: info, coefficients: table, upFactor: up, downFactor: down)
    }

    private struct Entry: Sendable {
        let input: Double
        let output: Double
        let spec: FilterDesignSpec
        let kernel: FilterKernel
        let measurement: FilterResponseMeasurement
    }
    // Four immutable FIRs shared across Settings and track loads. Design and
    // FFT work run outside the lock. Invalid or unverified designs never enter.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Entry] = []
        func find(_ input: Double, _ output: Double, _ spec: FilterDesignSpec) -> Entry? {
            lock.lock()
            defer { lock.unlock() }
            return entries.first { $0.input == input && $0.output == output && $0.spec == spec }
        }
        func insert(_ entry: Entry) {
            lock.lock()
            defer { lock.unlock() }
            entries.removeAll { $0.input == entry.input && $0.output == entry.output && $0.spec == entry.spec }
            if entries.count >= 4 { entries.removeFirst() }
            entries.append(entry)
        }
    }
    private static let cache = Cache()

    /// Increase the prototype length until the measured passband and stopband meet the spec.
    public static func verifiedKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec
    ) -> (kernel: FilterKernel?, measurement: FilterResponseMeasurement?) {
        if let hit = cache.find(inputRate, outputRate, spec) { return (hit.kernel, hit.measurement) }
        let result = designAndVerify(inputRate: inputRate, outputRate: outputRate, spec: spec)
        if let kernel = result.kernel, let measurement = result.measurement {
            cache.insert(Entry(input: inputRate, output: outputRate, spec: spec, kernel: kernel, measurement: measurement))
        }
        return result
    }

    private static func designAndVerify(inputRate: Double, outputRate: Double, spec: FilterDesignSpec)
        -> (kernel: FilterKernel?, measurement: FilterResponseMeasurement?) {
        guard inputRate.isFinite, outputRate.isFinite,
              (1000...1_536_000).contains(inputRate), (1000...1_536_000).contains(outputRate) else { return (nil, nil) }
        var spec = spec.compatibleWithConversion(inputRate: inputRate, outputRate: outputRate)
        // A disabled ripple field must not leak a previous method's preference.
        if spec.designMethod.locksPassbandRipple { spec.passbandRippleDb = FilterDesignSpec.standard.passbandRippleDb }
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
        let clock = min(inputRate, outputRate)
        let initial = solve(spec: spec.prototype, inputRate: clock).tapsPerPhase
        // Over-fitting a wide transition gives the unconstrained cosine basis
        // room to oscillate. Start at the estimated order, even below 65 taps.
        let minimum = spec.designMethod == .equiripple ? 9 : 65
        let scale = spec.designMethod == .apodizing ? 2.12 : (spec.designMethod == .gaussian ? 1.99 : (spec.designMethod == .kaiser ? 1.055 : 1))
        var taps = oddTapCount(Int(ceil(Double(initial) * scale * inputRate / clock)), minimum: minimum)
        var last: FilterResponseMeasurement?
        for _ in 0..<8 {
            guard let kernel = makeKernel(inputRate: inputRate, outputRate: outputRate,
                                          spec: spec, tapsOverride: taps) else { break }
            let measured = measure(kernel: kernel, spec: spec)
            if measured.meets(spec) { return (kernel, measured) }
            last = measured
            let grown = oddTapCount(Int(Double(taps) * 1.12) + 2, minimum: minimum)
            if grown <= taps { break }
            taps = grown
        }
        // Preserve the diagnostic for the UI, never publish a failed kernel.
        return (nil, last)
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
        let passEdge = min(spec.passbandEdgeHz, rate / 2 - min(500, rate / 8))
        let stopEdge = rate - passEdge
        let transition = max(1, stopEdge - passEdge)

        let deltaStop = pow(10.0, -spec.stopbandAttenuationDb / 20.0)
        let deltaPass = pow(10.0, spec.passbandRippleDb / 20.0) - 1.0
        let effectiveA = -20.0 * log10(max(min(deltaStop, deltaPass), 1e-300))
        let beta = kaiserBeta(attenuationDb: effectiveA + 7)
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
        table[half] = 1.0

        var sum = 0.0
        for tap in 0..<taps {
            let distance = Double(tap - half) - 0.5
            if abs(distance) > Double(half) { continue }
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
            apodizing: apodizing, designLabel: "Halfband"
        )
        return FilterKernel(info: info, coefficients: table, upFactor: 2, downFactor: 1, lookahead: half)
    }

    public static func verifiedHalfbandKernel(
        inputRate: Double,
        outputRate: Double,
        spec: FilterDesignSpec
    ) -> (kernel: FilterKernel?, measurement: FilterResponseMeasurement?) {
        var taps = solveHalfband(spec: spec, inputRate: inputRate).tapsPerPhase
        let stopEdge = max(1, inputRate) - min(spec.passbandEdgeHz, inputRate / 2 - min(500, inputRate / 8))
        var last: FilterResponseMeasurement?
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
            last = measurement
            if measurement.meets(spec) {
                return (kernel, measurement)
            }
            let grown = oddTapCount(Int(Double(taps) * 1.3) + 2)
            if grown <= taps { break }
            taps = grown
        }
        return (nil, last)
    }

    /// Measure the same chronological impulse as playback. The prototype
    /// clock is Fin * up (before any decimation). Verify on a dense grid plus
    /// both exact band edges, independently of the plot resolution.
    public static func measure(
        kernel: FilterKernel,
        spec: FilterDesignSpec,
        points: Int = 512,
        stopbandEdgeHz: Double? = nil
    ) -> FilterResponseMeasurement {
        let taps = kernel.info.tapsPerPhase
        let phases = kernel.upFactor
        let rate = Double(kernel.info.inputRate) * Double(phases)
        let clock = Double(min(kernel.info.inputRate, kernel.info.outputRate))
        let halfband = kernel.info.filter == .halfband
        let passEdge = min(spec.passbandEdgeHz, clock / 2 - min(halfband ? 500 : 1000, clock / 8))
        let stopEdge = stopbandEdgeHz ?? (halfband ? clock - passEdge : clock / 2)
        let impulse = kernel.chronologicalImpulse
        let count = min(8192, max(64, points))
        let fftSize = max(16384, 2 * count, min(1 << 21, 64 * impulse.count))
        guard let fft = FilterFFT(minimum: fftSize), fft.size >= impulse.count else {
            return FilterResponseMeasurement(frequenciesHz: [], magnitudeDb: [], groupDelayMs: [],
                impulse: [], passbandMaxDeviationDb: .infinity, passbandPeakToPeakDb: .infinity,
                worstStopbandDb: 0, maxTransitionDb: .infinity, passbandEdgeHz: passEdge, stopbandEdgeHz: stopEdge, tapsPerPhase: taps)
        }
        var r = impulse + [Double](repeating: 0, count: fft.size - impulse.count)
        var i = [Double](repeating: 0, count: fft.size)
        fft.transform(&r, &i)
        let step = rate / Double(fft.size)
        func db(_ re: Double, _ im: Double) -> Double {
            20 * log10(max(1e-16, hypot(re, im) / Double(phases)))
        }
        func response(_ f: Double) -> Double {
            let omega = -2 * .pi * f / rate
            var x = 0.0, y = 0.0
            for k in impulse.indices {
                x += impulse[k] * cos(Double(k) * omega)
                y += impulse[k] * sin(Double(k) * omega)
            }
            return db(x, y)
        }
        var minimumDb = response(passEdge)
        var maximumDb = minimumDb
        var worstStopband = response(stopEdge)
        for k in 0...Int(floor(passEdge / step)) {
            let value = db(r[k], i[k])
            minimumDb = min(minimumDb, value)
            maximumDb = max(maximumDb, value)
        }
        var maxTransition = -320.0
        let transitionStart = Int(floor(passEdge / step)) + 1
        let start = Int(ceil(stopEdge / step))
        let transitionEnd = min(start, fft.size / 2 + 1)
        for k in transitionStart..<max(transitionStart, transitionEnd) {
            maxTransition = max(maxTransition, db(r[k], i[k]))
        }
        if start <= fft.size / 2 {
            for k in start...fft.size / 2 {
                worstStopband = max(worstStopband, db(r[k], i[k]))
            }
        }
        let peakToPeak = maximumDb - minimumDb
        let maxDeviation = max(abs(minimumDb), abs(maximumDb))
        var frequencies = [Double](), magnitudes = [Double](), groupDelay = [Double]()
        // Verify the full prototype above, display only the output band.
        let nyquist = Double(kernel.info.outputRate) / 2
        for j in 0..<count {
            let f = Double(j) * nyquist / Double(count - 1)
            let k = min(fft.size / 2, Int((f / step).rounded()))
            // Label every sampled FFT bin with its actual frequency. The
            // rational output Nyquist may fall between bins, evaluate it directly.
            let atEdge = j == count - 1
            frequencies.append(atEdge ? nyquist : Double(k) * step)
            magnitudes.append(atEdge && kernel.downFactor > 1 ? response(nyquist) : db(r[k], i[k]))
            // Adjacent dense bins avoid phase wrapping on long prototypes.
            let l = max(0, k - 1), u = min(fft.size / 2, k + 1)
            let phase = atan2(i[u] * r[l] - r[u] * i[l], r[u] * r[l] + i[u] * i[l])
            let delay = -phase * 1000 / (2 * .pi * Double(u - l) * step)
            groupDelay.append(Double(k) * step <= passEdge * 1.05 ? delay : 0)
        }

        // Choose the phase for an input impulse aligned with the output clock.
        let down = kernel.downFactor
        let offset = (kernel.lookahead * phases) % down
        let displayed = down == 1 ? impulse : stride(from: offset, to: impulse.count, by: down).map { impulse[$0] }
        let peak = displayed.reduce(0.0) { max($0, abs($1)) }
        let normalizedImpulse = peak > 0 ? displayed.map { $0 / peak } : displayed

        return FilterResponseMeasurement(
            frequenciesHz: frequencies,
            magnitudeDb: magnitudes,
            groupDelayMs: groupDelay,
            impulse: normalizedImpulse,
            passbandMaxDeviationDb: maxDeviation,
            passbandPeakToPeakDb: peakToPeak,
            worstStopbandDb: worstStopband,
            maxTransitionDb: maxTransition,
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
