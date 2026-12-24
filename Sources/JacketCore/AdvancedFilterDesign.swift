import Foundation
import Accelerate
import JacketResearch

// MARK: - Design method / phase response options

public enum DesignMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case kaiser = "Kaiser Windowed-Sinc"
    case equiripple = "Parks–McClellan Equiripple"
    case gaussian = "Gaussian Windowed-Sinc"
    case apodizing = "Raised-Cosine Apodizing"
    case halfband = "Halfband 2× 结构"

    public var id: String { rawValue }
    public var shortName: String {
        switch self {
        case .kaiser: return "Kaiser"
        case .equiripple: return "Equiripple"
        case .gaussian: return "Gaussian"
        case .apodizing: return "Apodizing"
        case .halfband: return "Halfband"
        }
    }

    /// Gaussian-Sinc is a prototype family, not a minimax optimiser, so the
    /// tap estimate needs the same start as Kaiser and is verified afterwards.
    public var usesWindow: Bool { self != .equiripple }

    /// A halfband filter is symmetric by construction: phase 0 is a single
    /// delay tap, so a non-linear phase would destroy the zero-coefficient
    /// structure the renderer relies on. The phase choice is therefore fixed.
    public var locksPhase: Bool { self == .halfband || self == .apodizing }

    /// A Gaussian window has no independent ripple control — its passband
    /// deviation follows from the window shape and the tap count. Showing a
    /// ripple picker here would promise a target the design cannot honour.
    public var locksPassbandRipple: Bool { self == .gaussian }

    /// Halfband requires f_pass + f_stop = F_in, so the stopband edge is not a
    /// free value: it is derived from the passband edge.
    public var derivesSymmetricStopband: Bool { self == .halfband }

    /// One-line description shown under the picker.
    public var summary: String {
        switch self {
        case .kaiser:
            return "Kaiser 窗 sinc。根据过渡带和衰减目标求解窗形与抽头数。"
        case .equiripple:
            return "Lawson 加权最小二乘近似等波纹响应，分别约束通带偏差和阻带。求解比窗函数耗时。"
        case .gaussian:
            return "高斯窗 sinc。时域包络平滑，通带偏差由窗形决定。"
        case .apodizing:
            return "升余弦过渡带与 Kaiser 窗组合。平滑高频滚降，计算量增加，不能消除录音中已有的全部振铃。"
        case .halfband:
            return "半带结构保留原采样点。过渡带跨越输入奈奎斯特频率，缩短振铃，牺牲部分高频镜像抑制。"
        }
    }
}

public enum PhaseResponse: String, CaseIterable, Codable, Identifiable, Sendable {
    case linear = "Linear Phase"
    case intermediate = "Intermediate (Mixed)"
    case minimum = "Minimum Phase"

    public var id: String { rawValue }
    /// 0 = linear, 0.5 = two-stage mixed, 1 = minimum phase.
    public var mixFactor: Double {
        switch self {
        case .linear: return 0
        case .intermediate: return 0.5
        case .minimum: return 1
        }
    }
}

// MARK: - Equiripple (minimax) design

/// Type-I symmetric FIR. Lawson IRLS approximates the minimax solution.
/// Use weighted QR rather than forming AᵀWA, which squares the condition
/// number and can destroy a deep stopband. The historical raw value of
/// DesignMethod.equiripple is retained only for decoding saved preferences.
public enum EquirippleDesign {
    public static func design(
        taps: Int,
        passbandEdgeHz: Double,
        stopbandEdgeHz: Double,
        outputRate: Double,
        passbandRippleDb: Double,
        stopbandAttenuationDb: Double
    ) -> [Double]? {
        let order = max(8, taps)
        guard order <= 768 else { return nil }
        let fp = passbandEdgeHz / outputRate
        let fs = stopbandEdgeHz / outputRate
        guard 0 < fp, fp < fs, fs < 0.5 else { return nil }
        let dp = 1 - pow(10, -passbandRippleDb / 20)
        let ds = pow(10, -stopbandAttenuationDb / 20)
        let ratio = min(dp / ds, 1e6)
        let columns = order + 1
        let perBand = max(256, 3 * columns)
        let rows = 2 * perBand
        // Cosine columns in LAPACK order. Include both edges in every solve.
        var basis = [Double](repeating: 0, count: rows * columns)
        for j in 0..<rows {
            let t = Double(j % perBand) / Double(perBand - 1)
            let omega = 2 * Double.pi * (j < perBand ? t * fp : fs + t * (0.5 - fs))
            let x = 2 * cos(omega)
            basis[j] = 1
            basis[rows + j] = x / 2
            for k in 2...order {
                basis[k * rows + j] = x * basis[(k - 1) * rows + j] - basis[(k - 2) * rows + j]
            }
        }
        var a = basis
        var b = [Double](repeating: 0, count: rows)
        var weights = [Double](repeating: 1, count: rows)
        var prediction = b
        var best = [Double]()
        var score = Double.infinity
        var workspace = [Double](repeating: 0, count: 128 * columns)
        for _ in 0..<10 {
            for j in 0..<rows {
                let w = sqrt(weights[j]) * (j < perBand ? 1 : ratio)
                b[j] = j < perBand ? 2 * w : 0
                prediction[j] = w
            }
            for k in 0...order {
                for j in 0..<rows { a[k * rows + j] = prediction[j] * basis[k * rows + j] }
            }
            let capacity = Int32(workspace.count)
            guard jacketSolveFIR(&a, &b, Int32(rows), Int32(columns), &workspace, capacity) == 1,
                  b.prefix(columns).allSatisfy(\.isFinite) else { break }
            for j in 0..<rows { prediction[j] = b[0] }
            for k in 1...order {
                for j in 0..<rows { prediction[j] += b[k] * basis[k * rows + j] }
            }
            var maxError = 0.0
            for j in 0..<rows {
                let err = j < perBand ? abs(prediction[j] - 2) / dp : abs(prediction[j]) / ds
                prediction[j] = err
                maxError = max(maxError, err)
            }
            if maxError < score {
                best = Array(b.prefix(columns))
                score = maxError
            }
            if maxError < 0.5 || !maxError.isFinite { break }
            for j in 0..<rows {
                weights[j] = max(1e-6, weights[j] * sqrt(prediction[j] / maxError))
            }
            let peak = weights.max()!
            for j in 0..<rows { weights[j] /= peak }
        }
        guard !best.isEmpty else { return nil }
        var impulse = [Double](repeating: 0, count: 2 * order + 1)
        impulse[order] = best[0]
        for k in 1...order {
            impulse[order - k] = best[k] / 2
            impulse[order + k] = best[k] / 2
        }
        return impulse
    }
}

// One local vDSP plan per design or measurement. No shared FFT scratch buffers.
final class FilterFFT {
    let size: Int
    private let order: vDSP_Length
    private let plan: FFTSetupD

    init?(minimum: Int) {
        guard minimum > 0, minimum <= 1 << 21 else { return nil }
        order = vDSP_Length(Int.bitWidth - (minimum - 1).leadingZeroBitCount)
        size = 1 << order
        guard let setup = vDSP_create_fftsetupD(order, FFTRadix(kFFTRadix2)) else { return nil }
        plan = setup
    }

    deinit { vDSP_destroy_fftsetupD(plan) }

    func transform(_ real: inout [Double], _ imag: inout [Double], inverse: Bool = false) {
        precondition(real.count == size && imag.count == size)
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(plan, &split, 1, order, FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
        if inverse {
            let scale = 1 / Double(size)
            for k in real.indices { real[k] *= scale; imag[k] *= scale }
        }
    }
}

/// Input and output are chronological, including both end taps.
/// For mixed phase, cascade a symmetric prototype with its minimum-phase
/// counterpart. Each stage gets half the stopband attenuation in dB.
/// This avoids the circular, two-sided tail of fractional cepstral liftering.
public enum PhaseShaper {
    public static func shape(_ impulse: [Double], mix: Double, attenuation: Double = 150) -> [Double] {
        guard mix > 0, !impulse.isEmpty else { return impulse }
        guard let fft = FilterFFT(minimum: 128 * impulse.count) else { return [] }
        var r = impulse + [Double](repeating: 0, count: fft.size - impulse.count)
        var i = [Double](repeating: 0, count: fft.size)
        fft.transform(&r, &i)
        let mixed = mix < 1
        let originalR = mixed ? r : []
        let originalI = mixed ? i : []
        // Regularize spectral zeros below the design floor before computing
        // the real cepstrum. Zero padding separates positive/negative quefrencies.
        let floor = abs(r[0]) * pow(10, -(attenuation + 12) / 20)
        for k in r.indices {
            r[k] = log(max(1e-30, hypot(hypot(r[k], i[k]), floor)))
            i[k] = 0
        }
        fft.transform(&r, &i, inverse: true)
        for k in r.indices {
            if k > fft.size / 2 { r[k] = 0 }
            else if k > 0 && k < fft.size / 2 { r[k] *= 2 }
            i[k] = 0
        }
        fft.transform(&r, &i)
        for k in r.indices {
            let a = exp(r[k])
            let re = a * cos(i[k]), im = a * sin(i[k])
            if mixed {
                r[k] = (re * originalR[k] - im * originalI[k]) / 2
                i[k] = (re * originalI[k] + im * originalR[k]) / 2
            } else {
                r[k] = re
                i[k] = im
            }
        }
        fft.transform(&r, &i, inverse: true)
        return Array(r.prefix(mixed ? 2 * impulse.count - 1 : impulse.count))
    }
}
