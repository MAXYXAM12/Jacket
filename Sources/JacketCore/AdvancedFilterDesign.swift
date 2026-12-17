import Foundation

// MARK: - Design method / phase response options

public enum DesignMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case kaiser = "Kaiser Windowed-Sinc"
    case equiripple = "Parks–McClellan Equiripple"
    case gaussian = "Gaussian Windowed-Sinc"
    case halfband = "Halfband 2× 结构"

    public var id: String { rawValue }
    public var shortName: String {
        switch self {
        case .kaiser: return "Kaiser"
        case .equiripple: return "Equiripple"
        case .gaussian: return "Gaussian"
        case .halfband: return "Halfband"
        }
    }

    /// Gaussian-Sinc is a prototype family, not a minimax optimiser, so the
    /// tap estimate needs the same start as Kaiser and is verified afterwards.
    public var usesWindow: Bool { self != .equiripple }

    /// A halfband filter is symmetric by construction: phase 0 is a single
    /// delay tap, so a non-linear phase would destroy the zero-coefficient
    /// structure the renderer relies on. The phase choice is therefore fixed.
    public var locksPhase: Bool { self == .halfband }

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
            return "Kaiser 窗窗化 sinc：给定阻带衰减自动求 β 与抽头数，是最稳妥的参考原型。"
        case .equiripple:
            return "等波纹（Chebyshev）设计：同一容差下抽头最少，但通带与阻带的纹波被强制相等。"
        case .gaussian:
            return "高斯窗 sinc：时域包络平滑、旁瓣衰减快；通带偏差由窗形决定，因此不可单独指定。"
        case .halfband:
            return "半带结构：fp + fs = Fin，偶数输出为纯延迟、无需乘加，同指标下计算量约为通用 FIR 的一半，但过渡带更宽。"
        }
    }
}

public enum PhaseResponse: String, CaseIterable, Codable, Identifiable, Sendable {
    case linear = "Linear Phase"
    case intermediate = "Intermediate (Mixed)"
    case minimum = "Minimum Phase"

    public var id: String { rawValue }
    /// 0 = symmetric linear phase, 1 = minimum phase (homomorphic mix factor).
    public var mixFactor: Double {
        switch self {
        case .linear: return 0
        case .intermediate: return 0.5
        case .minimum: return 1
        }
    }
}

// MARK: - Equiripple (minimax) design

/// Type-I (odd length, symmetric) linear-phase low-pass FIR with controlled
/// equiripple error in pass- and stopband. The minimax problem is solved with
/// Lawson's iteratively reweighted least squares, which converges to the same
/// Chebyshev solution as the Parks–McClellan exchange but stays numerically
/// stable when pass/stop tolerances differ by several orders of magnitude.
/// Passband target gain is 2 (interpolation of a 2x zero-stuffed stream).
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
        let length = 2 * order + 1
        let fp = min(0.49, max(0.001, passbandEdgeHz / outputRate))
        let fs = min(0.5, max(fp + 0.001, stopbandEdgeHz / outputRate))
        let deltaP = max(pow(10.0, passbandRippleDb / 20.0) - 1.0, 1e-12)
        let deltaS = max(pow(10.0, -stopbandAttenuationDb / 20.0), 1e-15)
        // Relative tolerance weights: the tighter band gets the larger weight.
        let weightPass = 1.0
        let weightStop = min(deltaP / deltaS, 1e6)
        let desiredPass = 2.0

        // Dense frequency grid over the two design bands.
        let perBand = 256
        var frequencies = [Double]()
        var desired = [Double]()
        var baseWeights = [Double]()
        for band in [(0.0, fp, true), (fs, 0.5, false)] {
            let lower = band.0
            let upper = band.1
            let inPass = band.2
            for index in 0..<perBand {
                let frequency = lower + (upper - lower) * Double(index) / Double(perBand - 1)
                frequencies.append(frequency)
                desired.append(inPass ? desiredPass : 0)
                baseWeights.append(inPass ? weightPass : weightStop)
            }
        }
        let points = frequencies.count

        // cos(2π f k) table via a twiddle recurrence (no per-entry trig).
        var cosTable = [[Double]]()
        cosTable.reserveCapacity(points)
        for frequency in frequencies {
            let omega = 2 * Double.pi * frequency
            let stepReal = cos(omega)
            let stepImaginary = sin(omega)
            var twiddleReal = 1.0
            var twiddleImaginary = 0.0
            var row = [Double](repeating: 0, count: order + 1)
            for k in 0...order {
                row[k] = twiddleReal
                let nextReal = twiddleReal * stepReal - twiddleImaginary * stepImaginary
                twiddleImaginary = twiddleReal * stepImaginary + twiddleImaginary * stepReal
                twiddleReal = nextReal
            }
            cosTable.append(row)
        }

        var weights = baseWeights
        var coefficients = [Double](repeating: 0, count: order + 1)
        for _ in 0..<16 {
            // Normal equations (Aᵀ W A) a = Aᵀ W d, symmetric.
            var normal = [[Double]](
                repeating: [Double](repeating: 0, count: order + 1),
                count: order + 1
            )
            var rhs = [Double](repeating: 0, count: order + 1)
            for point in 0..<points {
                let w = weights[point]
                let row = cosTable[point]
                let d = desired[point]
                for k in 0...order {
                    rhs[k] += w * row[k] * d
                    var normalRow = normal[k]
                    for l in k...order {
                        normalRow[l] += w * row[k] * row[l]
                    }
                    normal[k] = normalRow
                }
            }
            for k in 0...order {
                normal[k][k] += 1e-9
                for l in 0..<k {
                    normal[k][l] = normal[l][k]
                }
            }
            guard let solved = solveLinear(normal, rhs) else { return nil }
            coefficients = solved

            var errors = [Double](repeating: 0, count: points)
            var maximum = 0.0
            for point in 0..<points {
                var response = 0.0
                let row = cosTable[point]
                for k in 0...order { response += coefficients[k] * row[k] }
                let error = abs(baseWeights[point] * (response - desired[point]))
                errors[point] = error
                maximum = max(maximum, error)
            }
            guard maximum > 0, maximum.isFinite else { break }
            // Lawson update: concentrate weight on the largest errors.
            for point in 0..<points {
                weights[point] = baseWeights[point] * (0.02 + errors[point] / maximum)
            }
        }

        var impulse = [Double](repeating: 0, count: length)
        impulse[order] = coefficients[0]
        for k in 1...order {
            impulse[order + k] = coefficients[k] / 2
            impulse[order - k] = coefficients[k] / 2
        }
        return impulse
    }

    /// Gaussian elimination with partial pivoting for a symmetric system.
    private static func solveLinear(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        let count = rhs.count
        guard matrix.count == count else { return nil }
        var a = matrix
        var b = rhs
        for column in 0..<count {
            var pivot = column
            for row in (column + 1)..<count where abs(a[row][column]) > abs(a[pivot][column]) {
                pivot = row
            }
            guard abs(a[pivot][column]) > 1e-300 else { return nil }
            if pivot != column {
                a.swapAt(pivot, column)
                b.swapAt(pivot, column)
            }
            let divisor = a[column][column]
            let pivotRow = a[column]
            for row in (column + 1)..<count {
                let factor = a[row][column] / divisor
                guard factor.isFinite else { return nil }
                var updated = a[row]
                for col in column..<count {
                    updated[col] -= factor * pivotRow[col]
                }
                a[row] = updated
                b[row] -= factor * b[column]
            }
        }
        var solution = [Double](repeating: 0, count: count)
        for row in stride(from: count - 1, through: 0, by: -1) {
            var value = b[row]
            for col in (row + 1)..<count { value -= a[row][col] * solution[col] }
            solution[row] = value / a[row][row]
        }
        return solution.allSatisfy(\.isFinite) ? solution : nil
    }
}

// MARK: - Homomorphic phase shaping

/// Converts a linear-phase interpolation kernel to mixed / minimum phase via
/// the real cepstrum. Magnitude response is preserved; energy moves towards
/// the start of the impulse response (pre-ringing is reduced).
public enum PhaseShaper {
    public static func shape(_ impulse: [Double], mix: Double) -> [Double] {
        guard mix > 0.0001, !impulse.isEmpty else { return impulse }
        // Real-cepstrum minimum-phase conversion on the same L-point grid.
        // |H| is preserved exactly on that grid; no truncation or folding.
        let N = impulse.count
        var real = [Double](repeating: 0, count: N)
        let zeros = [Double](repeating: 0, count: N)
        for index in impulse.indices { real[index] = impulse[index] }

        let spectrum = dft(real: real, imaginary: zeros, inverse: false)
        var magnitudes = [Double](repeating: 0, count: N)
        var spectralPeak = 0.0
        for k in 0..<N {
            magnitudes[k] = hypot(spectrum.real[k], spectrum.imaginary[k])
            spectralPeak = max(spectralPeak, magnitudes[k])
        }
        // The floor must sit far below the designed stopband (-160 dB ≈ 1e-8),
        // otherwise spectral zeros are clamped and the reconstructed |H| is
        // distorted. A relative floor of -280 dB keeps them intact.
        let floor = max(spectralPeak * 1e-14, Double.leastNonzeroMagnitude)
        var logMagnitude = [Double](repeating: 0, count: N)
        for k in 0..<N {
            logMagnitude[k] = log(max(magnitudes[k], floor))
        }

        // Real cepstrum = IDFT of the even log-magnitude spectrum.
        let cepstrum = dft(real: logMagnitude, imaginary: zeros, inverse: true)
        var shaped = [Double](repeating: 0, count: N)
        let half = N / 2
        for m in 0..<N {
            if m == 0 || m == half {
                shaped[m] = cepstrum.real[m]
            } else if m < half {
                shaped[m] = (1 + mix) * cepstrum.real[m]
            } else {
                shaped[m] = (1 - mix) * cepstrum.real[m]
            }
        }

        let complexLog = dft(real: shaped, imaginary: zeros, inverse: false)
        var shapedReal = [Double](repeating: 0, count: N)
        var shapedImaginary = [Double](repeating: 0, count: N)
        for k in 0..<N {
            let scale = exp(min(50, max(-50, complexLog.real[k])))
            shapedReal[k] = scale * cos(complexLog.imaginary[k])
            shapedImaginary[k] = scale * sin(complexLog.imaginary[k])
        }
        let recovered = dft(real: shapedReal, imaginary: shapedImaginary, inverse: true)
        let peak = impulse.reduce(0.0) { max($0, abs($1)) }
        let recoveredPeak = recovered.real.reduce(0.0) { max($0, abs($1)) }
        let scale = recoveredPeak > 0 ? peak / recoveredPeak : 1
        return recovered.real.map { $0 * scale }
    }

    /// Twiddle-recurrence DFT (avoids millions of trig calls).
    private static func dft(
        real inputReal: [Double],
        imaginary inputImaginary: [Double],
        inverse: Bool
    ) -> (real: [Double], imaginary: [Double]) {
        let N = inputReal.count
        var outputReal = [Double](repeating: 0, count: N)
        var outputImaginary = [Double](repeating: 0, count: N)
        let direction = inverse ? 1.0 : -1.0
        let scale = inverse ? 1 / Double(N) : 1.0
        for k in 0..<N {
            let angle = direction * 2 * Double.pi * Double(k) / Double(N)
            let stepReal = cos(angle)
            let stepImaginary = sin(angle)
            var twiddleReal = 1.0
            var twiddleImaginary = 0.0
            var sumReal = 0.0
            var sumImaginary = 0.0
            for n in 0..<N {
                let xr = inputReal[n]
                let xi = inputImaginary[n]
                sumReal += xr * twiddleReal - xi * twiddleImaginary
                sumImaginary += xr * twiddleImaginary + xi * twiddleReal
                let nextReal = twiddleReal * stepReal - twiddleImaginary * stepImaginary
                twiddleImaginary = twiddleReal * stepImaginary + twiddleImaginary * stepReal
                twiddleReal = nextReal
            }
            outputReal[k] = sumReal * scale
            outputImaginary[k] = sumImaginary * scale
        }
        return (outputReal, outputImaginary)
    }
}
