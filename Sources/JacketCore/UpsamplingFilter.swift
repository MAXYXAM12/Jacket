// SPDX-FileCopyrightText: 2026 MAXYXAM12
// SPDX-FileCopyrightText: 2026 rainlain <https://github.com/okhuoyanyan>
// SPDX-FileCopyrightText: 2026 BH2VOQ <https://github.com/BH2VOQ>
// SPDX-License-Identifier: GPL-3.0-or-later
//
// FIR family parameters and apodizing design were developed with reference
// to RLPlayer-Mac. See NOTICE and THIRD_PARTY_NOTICES.md.

import Accelerate
import AVFoundation
import Foundation

public enum UpsamplingFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case polySincGauss = "poly-sinc-gauss"
    case polySincGaussApod = "poly-sinc-gauss-apod"
    case polySincExt2 = "poly-sinc-ext2"
    case polySincExt2Apod = "poly-sinc-ext2-apod"
    case closedFormFast = "closed-form-fast"
    case closedForm = "closed-form"
    case halfband = "halfband"
    case parametricKaiser = "parametric-kaiser"

    public var id: String { rawValue }
    public var displayName: String { rawValue }

    /// Apodizing is a property of the filter itself (a "-apod" variant),
    /// not a global option, matching HQPlayer's filter lineup.
    public var isApodizing: Bool {
        switch self {
        case .polySincGaussApod, .polySincExt2Apod: return true
        default: return false
        }
    }

    /// Only the two poly-sinc families ship an apod variant.
    public var supportsApodVariant: Bool {
        switch self {
        case .polySincGauss, .polySincGaussApod,
             .polySincExt2, .polySincExt2Apod: return true
        default: return false
        }
    }

    public var subtitle: String {
        switch self {
        case .polySincGauss:
            return "Gaussian · 目标阻带 -160 dB · 256 taps/phase"
        case .polySincGaussApod:
            return "Gaussian · -160 dB · 256 taps/phase · apod 余弦滚降"
        case .polySincExt2:
            return "2× 闭式 sinc · Kaiser -160 dB · 512 taps/phase"
        case .polySincExt2Apod:
            return "2× 闭式 sinc · Kaiser -160 dB · 512 taps/phase · apod"
        case .closedFormFast:
            return "Blackman-Harris · 144 dB · 1024 taps/phase"
        case .closedForm:
            return "Blackman-Harris · 150 dB · 2048 taps/phase"
        case .halfband:
            return "Halfband · 对称过渡带 18–26.1/30 kHz · 零系数优化"
        case .parametricKaiser:
            return "按用户参数自动求解 · 设计方法 / 相位类型可选"
        }
    }

    public var transition: Double {
        switch self {
        case .polySincGauss, .polySincGaussApod: return 0.12
        case .polySincExt2, .polySincExt2Apod: return 0.06
        case .closedFormFast: return 0.10
        case .closedForm, .parametricKaiser: return 0.06
        case .halfband: return 0.18
        }
    }

    public var attenuationDb: Double {
        switch self {
        case .polySincGauss, .polySincGaussApod: return 160
        case .polySincExt2, .polySincExt2Apod: return 160
        case .closedFormFast: return 144
        case .closedForm: return 150
        case .halfband: return FilterDesignSpec.standard.stopbandAttenuationDb
        case .parametricKaiser: return FilterDesignSpec.standard.stopbandAttenuationDb
        }
    }

    public var tapsPerPhase: Int {
        switch self {
        case .polySincGauss, .polySincGaussApod: return 256
        case .polySincExt2, .polySincExt2Apod: return 512
        case .closedFormFast: return 1024
        case .closedForm: return 2048
        case .halfband:
            return FilterDesign.solveHalfband(spec: .standard, inputRate: 44_100).tapsPerPhase
        case .parametricKaiser:
            return FilterDesign.solve(spec: .standard, inputRate: 44_100).tapsPerPhase
        }
    }

    public var window: PolyphaseWindow {
        switch self {
        case .polySincGauss, .polySincGaussApod: return .gaussian
        case .polySincExt2, .polySincExt2Apod, .parametricKaiser, .halfband: return .kaiser
        case .closedFormFast, .closedForm: return .blackmanHarris
        }
    }

    /// Recover a filter from a preference written by an older build.
    public init?(storedRawValue: String) {
        switch storedRawValue {
        case "poly-sinc", "poly-sinc-ext2-xl": self = .polySincExt2
        case "poly-sinc-ext2-xla": self = .polySincExt2Apod
        case "poly-sinc-gauss-xla", "poly-sinc-gauss-xl": self = .polySincGaussApod
        default:
            self.init(rawValue: storedRawValue)
        }
    }
}

public enum PolyphaseWindow: String, Sendable {
    case kaiser
    case gaussian
    case blackmanHarris
}

public struct FilterKernelInfo: Sendable {
    public let filter: UpsamplingFilter
    public let inputRate: Int
    public let outputRate: Int
    public let phaseCount: Int
    public let tapsPerPhase: Int
    public let coefficientCount: Int
    public let apodizing: Bool
    public internal(set) var designLabel: String? = nil
    public var displayName: String { designLabel ?? filter.displayName }

    public var summary: String {
        "\(displayName) · \(phaseCount) phases × \(tapsPerPhase) taps\(apodizing && designLabel == nil ? " · apod" : "")"
    }
}

public struct FilterKernel: Sendable {
    public let info: FilterKernelInfo
    public let coefficients: [Double]
    public let upFactor: Int
    public let downFactor: Int
    /// Future input frames required by the chronological prototype. Older
    /// presets use their original centering, minimum phase is causal.
    public let lookahead: Int
    public var history: Int { info.tapsPerPhase - 1 - lookahead }

    init(info: FilterKernelInfo, coefficients: [Double], upFactor: Int, downFactor: Int,
         lookahead: Int? = nil) {
        self.info = info
        self.coefficients = coefficients
        self.upFactor = upFactor
        self.downFactor = downFactor
        self.lookahead = lookahead ?? (info.tapsPerPhase - info.tapsPerPhase / 2)
    }

    public var chronologicalImpulse: [Double] {
        let taps = info.tapsPerPhase
        return coefficients.indices.map { coefficients[($0 % upFactor) * taps + taps - 1 - $0 / upFactor] }
    }

    public func magnitudeDb(freqHz: Double, phase: Int = 0) -> Double {
        guard info.phaseCount > 0, info.tapsPerPhase > 0 else { return -.infinity }
        let offset = max(0, min(info.phaseCount - 1, phase)) * info.tapsPerPhase
        let omega = 2 * Double.pi * freqHz / Double(info.inputRate)
        var real = 0.0
        var imaginary = 0.0
        for tap in 0..<info.tapsPerPhase {
            let coefficient = coefficients[offset + tap]
            let angle = omega * Double(tap)
            real += coefficient * cos(angle)
            imaginary -= coefficient * sin(angle)
        }
        let magnitude = max(1e-300, hypot(real, imaginary))
        return 20 * log10(magnitude)
    }
}

public enum PolyphaseResampler {
    public static func makeKernel(
        inputRate: Double,
        outputRate: Double,
        filter: UpsamplingFilter,
        apodizing: Bool? = nil,
        designSpec: FilterDesignSpec? = nil
    ) -> FilterKernel? {
        // nil → follow the filter's own apod variant; explicit values allow
        // building an apodized version of any kernel for comparison.
        let useApod = apodizing ?? filter.isApodizing
        let inRate = max(1, Int(inputRate.rounded()))
        let outRate = max(1, Int(outputRate.rounded()))
        guard inRate > 0, outRate > 0 else { return nil }

        if filter == .parametricKaiser || filter == .halfband || designSpec != nil {
            var spec = designSpec ?? .standard
            if filter == .halfband { spec.designMethod = .halfband }
            return FilterDesign.verifiedKernel(inputRate: inputRate, outputRate: outputRate, spec: spec).kernel
        }

        let divisor = greatestCommonDivisor(inRate, outRate)
        let up = outRate / divisor
        let down = inRate / divisor
        let taps = max(32, filter.tapsPerPhase)
        let half = taps / 2

        // Windowed-sinc polyphase kernel in the input-sample domain.
        let cutoff = 0.5 * (1.0 - filter.transition) * min(1.0, Double(outRate) / Double(inRate))
        // Apodizing variants use a raised-cosine transition around the cutoff
        // instead of a hard sinc edge. Keep the passband intact: the sinc
        // cutoff is the midpoint of the transition, not a fraction of it.
        let apodF1 = cutoff * 0.86
        let apodF2 = min(0.5 * min(1.0, Double(outRate) / Double(inRate)), cutoff * 1.06)
        let sincCutoff = useApod ? (apodF1 + apodF2) * 0.5 : cutoff
        let apodWidth = useApod ? (apodF2 - apodF1) * 0.25 : 0.0
        var table = [Double](repeating: 0, count: up * taps)
        for phase in 0..<up {
            let fraction = Double(phase) / Double(up)
            var sum = 0.0
            for tap in 0..<taps {
                let offset = tap - half + 1
                let distance = Double(offset) - fraction
                let ratio = distance / Double(half)
                let window = windowValue(filter.window, ratio: ratio, attenuationDb: filter.attenuationDb)
                let sinc: Double
                if abs(distance) < 1e-14 {
                    sinc = 2 * sincCutoff
                } else {
                    sinc = sin(2 * Double.pi * sincCutoff * distance) / (Double.pi * distance)
                }

                var apodFactor = 1.0
                if useApod {
                    let denominator = 1.0 - 16.0 * apodWidth * apodWidth * distance * distance
                    apodFactor = abs(denominator) < 1e-7
                        ? Double.pi / 4.0
                        : cos(2.0 * Double.pi * apodWidth * distance) / denominator
                }
                let coefficient = sinc * apodFactor * window
                table[phase * taps + tap] = coefficient
                sum += coefficient
            }
            if abs(sum) > 1e-30 {
                for tap in 0..<taps {
                    table[phase * taps + tap] /= sum
                }
            }
        }

        let info = FilterKernelInfo(
            filter: filter,
            inputRate: inRate,
            outputRate: outRate,
            phaseCount: up,
            tapsPerPhase: taps,
            coefficientCount: table.count,
            apodizing: useApod
        )
        return FilterKernel(
            info: info,
            coefficients: table,
            upFactor: up,
            downFactor: down
        )
    }

    /// Float64 render path. No Float32 conversion happens here: peak analysis
    /// and the optional final gain run on these samples, and only then is a
    /// single Float32 buffer created (recommended chain steps 2→6).
    public static func renderFloat64(
        channels: [[Double]],
        inputRate: Double,
        outputRate: Double,
        filter: UpsamplingFilter,
        apodizing: Bool? = nil,
        designSpec: FilterDesignSpec? = nil
    ) throws -> (samples: [[Double]], kernel: FilterKernel?) {
        guard !channels.isEmpty else {
            throw AudioPipelineError.invalidSource
        }
        let inputFrames = channels[0].count
        guard inputFrames > 0, channels.allSatisfy({ $0.count == inputFrames }) else {
            throw AudioPipelineError.invalidSource
        }

        // Native-rate passthrough: keep the decoded Float64 samples untouched.
        if abs(inputRate - outputRate) < 0.5 {
            return (channels, nil)
        }

        guard let kernel = makeKernel(
            inputRate: inputRate,
            outputRate: outputRate,
            filter: filter,
            apodizing: apodizing,
            designSpec: designSpec
        ) else {
            throw AudioPipelineError.conversionFailed("无法生成多相滤波器")
        }
        let outputFrames = max(
            1,
            inputFrames * kernel.upFactor / kernel.downFactor
        )
        guard outputFrames < Int(AVAudioFrameCount.max) else {
            throw AudioPipelineError.trackTooLong
        }

        let phaseCount = kernel.upFactor
        let taps = kernel.info.tapsPerPhase
        let down = kernel.downFactor
        let history = kernel.history
        let totalSamples = channels.count * outputFrames
        let flat = UnsafeMutablePointer<Double>.allocate(capacity: totalSamples)
        flat.initialize(repeating: 0, count: totalSamples)
        defer { flat.deinitialize(count: totalSamples); flat.deallocate() }

        kernel.coefficients.withUnsafeBufferPointer { coefficients in
            DispatchQueue.concurrentPerform(iterations: channels.count) { channel in
                let destination = flat.advanced(by: channel * outputFrames)
                let input = channels[channel]
                input.withUnsafeBufferPointer { source in
                    for frame in 0..<outputFrames {
                        let numerator = frame * down
                        let inputIndex = numerator / phaseCount
                        let phase = numerator % phaseCount
                        let coefficientOffset = phase * taps
                        let sourceStart = inputIndex - history
                        var value = 0.0

                        if sourceStart >= 0 && sourceStart + taps <= inputFrames {
                            vDSP_dotprD(
                                coefficients.baseAddress!.advanced(by: coefficientOffset),
                                1,
                                source.baseAddress!.advanced(by: sourceStart),
                                1,
                                &value,
                                vDSP_Length(taps)
                            )
                        } else {
                            for tap in 0..<taps {
                                let sourceIndex = sourceStart + tap
                                guard sourceIndex >= 0 && sourceIndex < inputFrames else { continue }
                                value += coefficients[coefficientOffset + tap] * source[sourceIndex]
                            }
                        }
                        destination[frame] = value
                    }
                }
            }
        }

        let result = (0..<channels.count).map { channel in
            Array(UnsafeBufferPointer(start: flat.advanced(by: channel * outputFrames), count: outputFrames))
        }
        return (result, kernel)
    }

    /// Streaming renderer: keeps only `taps - 1` samples of history per
    /// channel instead of the whole decoded track. Same phase alignment and
    /// Float64 accumulation as `renderFloat64`, so results are identical.
    public final class PolyphaseStreamRenderer {
        private let kernel: FilterKernel?
        public let channelCount: Int
        private let taps: Int
        private let phases: Int
        private let down: Int
        private let history: Int
        private var finished = false
        private var pending: [[Double]]
        private var inputFrames = 0
        private var outputFrames = 0

        public init(kernel: FilterKernel?, channelCount: Int = 2) {
            self.kernel = kernel
            self.channelCount = max(1, channelCount)
            self.taps = kernel?.info.tapsPerPhase ?? 1
            self.phases = kernel?.upFactor ?? 1
            self.down = kernel?.downFactor ?? 1
            self.history = kernel?.history ?? 0
            self.pending = Array(repeating: [], count: max(1, channelCount))
        }

        public var info: FilterKernelInfo? { kernel?.info }

        /// Output frames that will exist after `frames` input frames.
        public func outputFrameCount(forInputFrames frames: Int) -> Int {
            frames * phases / down
        }

        public func process(_ block: [[Double]]) -> [[Double]] {
            guard !finished, let first = block.first, !first.isEmpty else {
                return Array(repeating: [], count: channelCount)
            }
            guard block.allSatisfy({ $0.count == first.count }) else { return Array(repeating: [], count: channelCount) }
            guard let kernel else {
                inputFrames += block.first?.count ?? 0
                outputFrames = inputFrames
                return block
            }
            let frameCount = first.count
            let outputStart = outputFrames
            let totalInput = inputFrames + frameCount
            // Withhold exactly the lookahead, including zero for causal filters.
            let requiredFuture = kernel.lookahead
            let maxInputIndex = totalInput - 1 - requiredFuture
            let expectedTotal = totalInput * phases / down
            var producible = 0
            if maxInputIndex >= 0 {
                let maxOutputIndex = ((maxInputIndex + 1) * phases - 1) / down
                producible = maxOutputIndex + 1 - outputStart
            }
            let produced = max(0, min(producible, expectedTotal - outputStart))

            var result = [[Double]](repeating: [], count: channelCount)
            guard produced > 0 else {
                for channel in 0..<channelCount {
                    pending[channel] = Array((pending[channel] + (channel < block.count ? block[channel] : first)).suffix(max(0, taps - 1)))
                }
                inputFrames = totalInput
                return result
            }

            let isHalfband = kernel.info.filter == .halfband
            let totalSamples = produced * channelCount
            let flat = UnsafeMutablePointer<Double>.allocate(capacity: totalSamples)
            defer { flat.deallocate() }

            kernel.coefficients.withUnsafeBufferPointer { coefficients in
                for channel in 0..<channelCount {
                    let source = channel < block.count ? block[channel] : block[0]
                    let pendingCount = pending[channel].count
                    var combined = pending[channel]
                    combined.append(contentsOf: source)
                    let base = inputFrames - pendingCount
                    let destination = flat.advanced(by: channel * produced)

                    combined.withUnsafeBufferPointer { samples in
                        guard let sampleBase = samples.baseAddress,
                              let coefficientBase = coefficients.baseAddress else { return }
                        // Split the output range so the two halves write
                        // disjoint pointers; no shared state is mutated.
                        let midpoint = produced / 2
                        DispatchQueue.concurrentPerform(iterations: 2) { part in
                            let rangeStart = part == 0 ? 0 : midpoint
                            let rangeEnd = part == 0 ? midpoint : produced
                            for index in rangeStart..<rangeEnd {
                                let outputIndex = outputStart + index
                                let numerator = outputIndex * down
                                let inputIndex = numerator / phases
                                let phase = numerator % phases
                                // Halfband: phase 0 is a pure delay, so the
                                // even output samples need no multiply-add.
                                if isHalfband, phase == 0 {
                                    let local = inputIndex - base
                                    destination[index] = (local >= 0 && local < samples.count)
                                        ? samples[local]
                                        : 0
                                    continue
                                }
                                let coefficientOffset = phase * taps
                                let localStart = inputIndex - history - base
                                var value = 0.0
                                if localStart >= 0 && localStart + taps <= samples.count {
                                    vDSP_dotprD(
                                        coefficientBase.advanced(by: coefficientOffset),
                                        1,
                                        sampleBase.advanced(by: localStart),
                                        1,
                                        &value,
                                        vDSP_Length(taps)
                                    )
                                } else {
                                    for tap in 0..<taps {
                                        let tapIndex = localStart + tap
                                        guard tapIndex >= 0 && tapIndex < samples.count else { continue }
                                        value += coefficients[coefficientOffset + tap] * samples[tapIndex]
                                    }
                                }
                                destination[index] = value
                            }
                        }
                    }

                    let keep = max(0, taps - 1)
                    pending[channel] = combined.count > keep
                        ? Array(combined.suffix(keep))
                        : combined
                }
            }

            for channel in 0..<channelCount {
                result[channel] = Array(UnsafeBufferPointer(
                    start: flat.advanced(by: channel * produced),
                    count: produced
                ))
            }
            inputFrames = totalInput
            outputFrames = outputStart + produced
            return result
        }

        /// Flush withheld frames exactly once. For non-integer ratios,
        /// zero padding may generate one extra sample beyond the source duration.
        public func finish() -> [[Double]] {
            guard !finished, let kernel else { return [] }
            defer { finished = true }
            let padding = kernel.lookahead
            let remaining = outputFrameCount(forInputFrames: inputFrames) - outputFrames
            guard padding > 0, remaining > 0 else { return Array(repeating: [], count: channelCount) }
            let zeros = [[Double]](
                repeating: [Double](repeating: 0, count: padding),
                count: channelCount
            )
            return process(zeros).map { Array($0.prefix(remaining)) }
        }
    }

    /// Single Float32 conversion at the very end of the chain. No dither,
    /// no noise shaping.
    public static func makeBuffer(samples: [[Double]], sampleRate: Double) throws -> AVAudioPCMBuffer {
        let format = AudioPipeline.makeOutputFormat(targetSampleRate: sampleRate)
        let frames = samples.first?.count ?? 0
        guard frames > 0, frames < Int(AVAudioFrameCount.max),
              let output = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frames)
              ),
              let destination = output.floatChannelData else {
            throw AudioPipelineError.invalidSource
        }
        output.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<min(samples.count, Int(format.channelCount)) {
            let source = samples[channel]
            for frame in 0..<frames {
                destination[channel][frame] = Float(source[frame])
            }
        }
        return output
    }

    /// Compatibility wrapper used by the checks: renders in Float64, then
    /// performs the final Float32 conversion.
    public static func render(
        channels: [[Double]],
        inputRate: Double,
        outputRate: Double,
        filter: UpsamplingFilter,
        apodizing: Bool? = nil,
        designSpec: FilterDesignSpec? = nil
    ) throws -> (buffer: AVAudioPCMBuffer, kernel: FilterKernel?) {
        let rendered = try renderFloat64(
            channels: channels,
            inputRate: inputRate,
            outputRate: outputRate,
            filter: filter,
            apodizing: apodizing,
            designSpec: designSpec
        )
        let buffer = try makeBuffer(samples: rendered.samples, sampleRate: outputRate)
        return (buffer, rendered.kernel)
    }

    private static func windowValue(
        _ window: PolyphaseWindow,
        ratio: Double,
        attenuationDb: Double
    ) -> Double {
        switch window {
        case .kaiser:
            let beta = kaiserBeta(attenuationDb: attenuationDb)
            let clamped = max(-1.0, min(1.0, ratio))
            let denominator = besselI0(beta)
            guard denominator > 0 else { return 1.0 }
            let argument = beta * sqrt(max(0.0, 1.0 - clamped * clamped))
            return besselI0(argument) / denominator
        case .gaussian:
            // For a truncated Gaussian the edge step sets the sidelobe
            // floor: exp(-alpha^2 / 2) ≈ 10^(-A/20). So alpha ≈ sqrt(A/4.343).
            let alpha = sqrt(max(60, attenuationDb) / 4.343) * 1.06
            let argument = alpha * ratio
            return exp(-0.5 * argument * argument)
        case .blackmanHarris:
            let phase = (ratio + 1.0) * Double.pi
            return 0.35875
                - 0.48829 * cos(phase)
                + 0.14128 * cos(2 * phase)
                - 0.01168 * cos(3 * phase)
        }
    }

    private static func kaiserBeta(attenuationDb: Double) -> Double {
        if attenuationDb > 50 {
            return 0.1102 * (attenuationDb - 8.7)
        }
        if attenuationDb >= 21 {
            return 0.5842 * pow(attenuationDb - 21, 0.4)
                + 0.07886 * (attenuationDb - 21)
        }
        return 0.0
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
