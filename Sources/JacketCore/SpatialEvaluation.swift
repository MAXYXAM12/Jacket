import Accelerate
import AVFoundation
import Foundation

// MARK: - Signal analysis primitives (shared by calibration, metrics and tests)

public enum SpatialSignalDSP {
    /// RBJ constant-skirt-gain band-pass biquad applied twice (forward only,
    /// zero-mean output power measured directly). Returns filtered copy.
    public static func bandpass(_ input: [Double], centerHz: Double, q: Double = 1.4,
                                sampleRate: Double) -> [Double] {
        guard !input.isEmpty, centerHz > 0, centerHz < sampleRate*0.48 else { return input }
        let w0 = 2*Double.pi*centerHz/sampleRate
        let alpha = sin(w0)/(2*max(0.05, q))
        let b0 = alpha, b2 = -alpha, a0 = 1 + alpha, a1 = -2*cos(w0), a2 = 1 - alpha
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        var out = [Double](repeating: 0, count: input.count)
        let invA0 = 1/a0
        for i in input.indices {
            let x0 = input[i]
            let y0 = (b0*x0 + b2*x2 - a1*y1 - a2*y2)*invA0
            x2 = x1; x1 = x0; y2 = y1; y1 = y0
            out[i] = y0
        }
        return out
    }

    public static func energy(_ x: [Double]) -> Double {
        guard !x.isEmpty else { return 0 }
        var s = 0.0
        vDSP_svesqD(x, 1, &s, vDSP_Length(x.count))
        return s
    }

    /// IACC = max normalized cross-correlation magnitude within ±maxLagSeconds.
    /// Input `lagMicrosecondsAtPeak` (optional out) positive = right delayed.
    public static func iacc(_ left: [Double], _ right: [Double], maxLagSeconds: Double,
                            sampleRate: Double, lagMicrosecondsAtPeak: UnsafeMutablePointer<Double>? = nil) -> Double {
        guard left.count == right.count, left.count > 1 else { return 0 }
        let el = energy(left), er = energy(right)
        guard el > 1e-24, er > 1e-24 else { return 0 }
        let norm = (el*er).squareRoot()
        let n = left.count
        let maxLag = min(n - 1, Int((maxLagSeconds*sampleRate).rounded()))
        var best = 0.0, bestLag = 0
        left.withUnsafeBufferPointer { lp in
            right.withUnsafeBufferPointer { rp in
                for lag in -maxLag...maxLag {
                    let lo = max(0, -lag), hi = min(n, n - lag)
                    guard hi > lo else { continue }
                    var dot = 0.0
                    vDSP_dotprD(lp.baseAddress! + lo, 1, rp.baseAddress! + lo + lag, 1, &dot, vDSP_Length(hi - lo))
                    let c = abs(dot)/norm
                    if c > best { best = c; bestLag = lag }
                }
            }
        }
        lagMicrosecondsAtPeak?.pointee = Double(bestLag)/sampleRate*1e6
        return min(1, max(0, best))
    }

    /// Cross-correlation ITD in microseconds (positive = right ear delayed),
    /// using the maximum *positive* (in-phase) cross-correlation peak.
    public static func itdMicroseconds(_ left: [Double], _ right: [Double], sampleRate: Double,
                                       maxLagSeconds: Double = 0.001) -> Double? {
        guard left.count == right.count, left.count > 1 else { return nil }
        let el = energy(left), er = energy(right)
        guard el > 1e-24, er > 1e-24 else { return nil }
        let norm = (el*er).squareRoot()
        let n = left.count
        let maxLag = min(n - 1, Int((maxLagSeconds*sampleRate).rounded()))
        var best = -1.0, bestLag = 0
        left.withUnsafeBufferPointer { lp in
            right.withUnsafeBufferPointer { rp in
                for lag in -maxLag...maxLag {
                    let lo = max(0, -lag), hi = min(n, n - lag)
                    guard hi > lo else { continue }
                    var dot = 0.0
                    vDSP_dotprD(lp.baseAddress! + lo, 1, rp.baseAddress! + lo + lag, 1, &dot, vDSP_Length(hi - lo))
                    let c = dot/norm
                    if c > best { best = c; bestLag = lag }
                }
            }
        }
        return best > 0.5 ? Double(bestLag)/sampleRate*1e6 : nil
    }

    /// Onset threshold ITD: time difference between left and right reaching
    /// `fraction` of their own maximum absolute value. Positive = right delayed.
    public static func thresholdITDMicroseconds(_ left: [Double], _ right: [Double],
                                                sampleRate: Double, fraction: Double = 0.15) -> Double? {
        guard let lp = left.max(by: { abs($0) < abs($1) }), let rp = right.max(by: { abs($0) < abs($1) }) else { return nil }
        let lTh = abs(lp)*fraction, rTh = abs(rp)*fraction
        guard lTh > 1e-9, rTh > 1e-9 else { return nil }
        guard let iL = left.firstIndex(where: { abs($0) >= lTh }),
              let iR = right.firstIndex(where: { abs($0) >= rTh }) else { return nil }
        return Double(iR - iL)/sampleRate*1e6
    }

    /// Power in Hz range [lo, hi) via Parseval on zero-padded FFT magnitude².
    public static func bandPower(_ signal: [Double], lo: Double, hi: Double, sampleRate: Double) -> Double {
        let n = signal.count
        guard n > 8 else { return 0 }
        let fftN = max(256, 1 << Int(ceil(log2(Double(n)))))
        var real = [Double](repeating: 0, count: fftN), imag = real
        // Apply Hann window to reduce leakage.
        for i in 0..<n { real[i] = signal[i]*(0.5 - 0.5*cos(2*Double.pi*Double(i)/Double(n))) }
        let log2N = vDSP_Length(fftN.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetupD(log2N, FFTRadix(kFFTRadix2)) else { return 0 }
        defer { vDSP_destroy_fftsetupD(setup) }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2N, FFTDirection(FFT_FORWARD))
            }
        }
        let kLo = max(1, Int(floor(lo*Double(fftN)/sampleRate)))
        let kHi = min(fftN/2 - 1, Int(ceil(hi*Double(fftN)/sampleRate)))
        guard kHi >= kLo else { return 0 }
        var sum = 0.0
        for k in kLo...kHi { sum += real[k]*real[k] + imag[k]*imag[k] }
        return sum
    }

    public static func totalPower(_ signal: [Double]) -> Double {
        energy(signal)
    }

    public static func ildDb(_ left: [Double], _ right: [Double]) -> Double {
        let el = energy(left), er = energy(right)
        guard el > 1e-24, er > 1e-24 else { return 0 }
        return 10*log10(el/er)
    }

    public static func rmsDb(_ x: [Double]) -> Double {
        guard !x.isEmpty else { return -120 }
        let e = energy(x)/Double(x.count)
        return 10*log10(max(1e-18, e))
    }
}

// MARK: - DSR / LSR / ISR orthogonal error decomposition (Chapter 6.2)

public struct PrimaryAmbientErrorReport: Equatable, Sendable {
    /// Least-squares coefficient on `pTrue` in projection `pHat ≈ u*pTrue + beta*aTrue + r` (1.0 for ideal).
    public var primaryTargetProjectionGain: Double
    public var primaryAmbientLeakProjectionGain: Double
    /// Energy ratios (linear, >= 0): target distortion residual / target energy.
    public var dsrDistortionRatio: Double
    /// Environment leaked into primary estimate relative to primary target energy (LSR_P).
    public var lsrAmbientIntoPrimaryRatio: Double
    /// Primary leaked into ambient estimate relative to ambient target energy (LSR_A).
    public var lsrPrimaryIntoAmbientRatio: Double
    /// Orthogonal residual interference ratio in ambient output (ISR_A).
    public var isrAmbientResidualRatio: Double
    /// Combined interference-to-signal energy ratio across both outputs.
    public var isrCombinedInterferenceRatio: Double
    /// Orthogonality + Pythagorean closure check error (< 1e-9 expected).
    public var closureRelativeError: Double

    public var dsrDb: Double { 10*log10(max(1e-30, dsrDistortionRatio)) }
    public var lsrAmbientIntoPrimaryDb: Double { 10*log10(max(1e-30, lsrAmbientIntoPrimaryRatio)) }
    public var lsrPrimaryIntoAmbientDb: Double { 10*log10(max(1e-30, lsrPrimaryIntoAmbientRatio)) }
    public var isrAmbientResidualDb: Double { 10*log10(max(1e-30, isrAmbientResidualRatio)) }
}

public enum PrimaryAmbientErrorDecomposition {
    /// Least-squares (Gram) projection of `est` onto `span(target, leak)` with
    /// explicit target/leak roles: `est = u*target + beta*leak + r`, `r ⟂ span(target, leak)`.
    /// For `est = u0*target + beta0*leak + r0` with `r0` orthogonal to the span,
    /// `(u, beta)` recovers `(u0, beta0)` exactly. `projE + resE == ||est||²` holds
    /// exactly; `targetE` and `leakE` are the respective component energies.
    private static func gramParts(est: [Double], target: [Double], leak: [Double],
                                  gTT: Double, gTL: Double, gLL: Double)
        -> (u: Double, beta: Double, targetE: Double, leakE: Double, resE: Double, closure: Double) {
        let det = max(1e-30, gTT*gLL - gTL*gTL)
        let bT = dot(est, target), bL = dot(est, leak)
        let u = (gLL*bT - gTL*bL)/det
        let beta = (gTT*bL - gTL*bT)/det
        var res = [Double](repeating: 0, count: est.count)
        var projE = 0.0
        for i in est.indices {
            let p = u*target[i] + beta*leak[i]
            projE += p*p
            res[i] = est[i] - p
        }
        let resE = dot(res, res)
        let totalE = dot(est, est)
        let closure = abs(projE + resE - totalE)/max(1e-30, totalE)
        return (u, beta, u*u*gTT, beta*beta*gLL, resE, closure)
    }

    /// Concatenated stereo vectors L and R projected jointly. Both estimates are
    /// evaluated with their own target/leak roles (never sharing coefficients):
    /// - `lsrAmbientIntoPrimaryRatio` = ambient leaked into primary / primary target energy (lower better).
    /// - `lsrPrimaryIntoAmbientRatio` = primary leaked into ambient / ambient target energy (lower better).
    /// - `dsrDistortionRatio` and `isrAmbientResidualRatio` = orthogonal residual / respective target energy.
    public static func measure(pTrueL: [Double], pTrueR: [Double],
                               aTrueL: [Double], aTrueR: [Double],
                               pHatL: [Double], pHatR: [Double],
                               aHatL: [Double], aHatR: [Double]) -> PrimaryAmbientErrorReport? {
        let n = pTrueL.count
        guard n > 0, pTrueR.count == n, aTrueL.count == n, aTrueR.count == n,
              pHatL.count == n, pHatR.count == n, aHatL.count == n, aHatR.count == n else { return nil }
        let pTrue = pTrueL + pTrueR, aTrue = aTrueL + aTrueR
        let pHat = pHatL + pHatR, aHat = aHatL + aHatR
        let g11 = dot(pTrue, pTrue), g12 = dot(pTrue, aTrue), g22 = dot(aTrue, aTrue)
        guard g11 > 1e-24, g22 > 1e-24 else { return nil }
        let pp = gramParts(est: pHat, target: pTrue, leak: aTrue, gTT: g11, gTL: g12, gLL: g22)
        let pa = gramParts(est: aHat, target: aTrue, leak: pTrue, gTT: g22, gTL: g12, gLL: g11)
        let closureWeightSum = (pp.targetE + pp.leakE + pp.resE) + (pa.targetE + pa.leakE + pa.resE)
        let closureSum = pp.closure*(pp.targetE + pp.leakE + pp.resE) + pa.closure*(pa.targetE + pa.leakE + pa.resE)
        return PrimaryAmbientErrorReport(
            primaryTargetProjectionGain: pp.u,
            primaryAmbientLeakProjectionGain: pp.beta,
            dsrDistortionRatio: pp.resE/max(pp.targetE, 1e-30),
            lsrAmbientIntoPrimaryRatio: pp.leakE/max(pp.targetE, 1e-30),
            lsrPrimaryIntoAmbientRatio: pa.leakE/max(pa.targetE, 1e-30),
            isrAmbientResidualRatio: pa.resE/max(pa.targetE, 1e-30),
            isrCombinedInterferenceRatio: (pp.resE + pa.resE)/max(1e-30, pp.targetE + pa.targetE),
            closureRelativeError: closureSum/max(1e-30, closureWeightSum)
        )
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var s = 0.0
        a.withUnsafeBufferPointer { ap in
            b.withUnsafeBufferPointer { bp in
                vDSP_dotprD(ap.baseAddress!, 1, bp.baseAddress!, 1, &s, vDSP_Length(a.count))
            }
        }
        return s
    }
}

// MARK: - Seam / continuity metrics (Chapter 6.3)

public struct SeamContinuitySummary: Equatable, Sendable {
    public var seamIndex: Int
    /// B-minus-A and second difference per frequency band in dB.
    public var firstDifferenceRmsDb: [Double]
    public var secondDifferenceRmsDb: [Double]
    public var ildFirstJumpDb: Double
    public var iaccFirstJump: Double
}

public enum SpatialContinuityMetrics {
    public static let bands: [(Double, Double)] = [(80, 250), (250, 1000), (1000, 4000), (4000, 12000)]

    public static func analyze(left: [Double], right: [Double], seamSamples: [Int],
                               sampleRate: Double, windowSeconds: Double = 0.08) -> [SeamContinuitySummary] {
        let w = max(64, Int((windowSeconds*sampleRate).rounded()))
        func windowStats(_ start: Int) -> (rms: [Double], ild: Double, iacc: Double)? {
            let s0 = max(0, start), s1 = min(left.count, start + w)
            guard s1 - s0 >= w/2 else { return nil }
            let l = Array(left[s0..<s1]), r = Array(right[s0..<s1])
            var bandRms: [Double] = []
            for (lo, hi) in bands {
                let fc = (lo*hi).squareRoot()
                bandRms.append(SpatialSignalDSP.rmsDb(SpatialSignalDSP.bandpass(l, centerHz: fc, sampleRate: sampleRate)))
            }
            let iacc = SpatialSignalDSP.iacc(l, r, maxLagSeconds: 0.001, sampleRate: sampleRate)
            return (bandRms, SpatialSignalDSP.ildDb(l, r), iacc)
        }
        var out: [SeamContinuitySummary] = []
        for s in seamSamples {
            guard let a = windowStats(s - w), let b = windowStats(s), let c = windowStats(s + w) else { continue }
            var d1 = [Double](), d2 = [Double]()
            for k in 0..<bands.count {
                d1.append(b.rms[k] - a.rms[k])
                d2.append(c.rms[k] - 2*b.rms[k] + a.rms[k])
            }
            out.append(SeamContinuitySummary(seamIndex: s, firstDifferenceRmsDb: d1,
                                             secondDifferenceRmsDb: d2,
                                             ildFirstJumpDb: b.ild - a.ild,
                                             iaccFirstJump: b.iacc - a.iacc))
        }
        return out
    }

    /// Compare seam jump magnitudes against non-seam control points.
    public static func seamJumpRatio(left: [Double], right: [Double], seamSamples: [Int],
                                     controlSamples: [Int], sampleRate: Double) -> Double? {
        let s = analyze(left: left, right: right, seamSamples: seamSamples, sampleRate: sampleRate)
        let c = analyze(left: left, right: right, seamSamples: controlSamples, sampleRate: sampleRate)
        guard !s.isEmpty, !c.isEmpty else { return nil }
        func meanJump(_ rows: [SeamContinuitySummary]) -> Double {
            var acc = 0.0
            for r in rows { acc += r.firstDifferenceRmsDb.map(abs).reduce(0, +)/Double(r.firstDifferenceRmsDb.count) + abs(r.ildFirstJumpDb) }
            return acc/Double(rows.count)
        }
        return meanJump(s)/max(1e-6, meanJump(c))
    }
}

// MARK: - Post-HRTF proxies (comb vs broadband slope, ASW / LEV proxies)

public struct PostHRTFProxyReport: Equatable, Sendable {
    public var combResidualDb: Double       // 1/6-oct vs 1-oct smoothed residual RMS, 1-12 kHz
    public var deepestNotchDb: Double       // max dip vs local 1/3-oct peak in 2-12 kHz
    public var broadbandSlopeDbPerOctave: Double // separate from narrowband comb
    public var earlyIacc80ms: Double        // ASW proxy: 0-80 ms interaural coherence
    public var lateIacc500To4k: Double      // LEV proxy: >80 ms mid/high IACC
    public var lateInterauralImbalanceDb: Double
}

public enum PostHRTFProxies {
    /// Compute 1/6-octave power-smoothed spectrum at grid `gridHz`.
    public static func smoothedSpectrumDb(_ signal: [Double], sampleRate: Double, gridHz: [Double]) -> [Double] {
        guard !signal.isEmpty else { return [Double](repeating: -120, count: gridHz.count) }
        let n = signal.count
        let fftN = max(4096, 1 << Int(ceil(log2(Double(n)))))
        var real = [Double](repeating: 0, count: fftN), imag = real
        for i in 0..<n { real[i] = signal[i]*(0.5 - 0.5*cos(2*Double.pi*Double(i)/Double(n))) }
        let log2N = vDSP_Length(fftN.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetupD(log2N, FFTRadix(kFFTRadix2)) else { return gridHz.map { _ in -120 } }
        defer { vDSP_destroy_fftsetupD(setup) }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2N, FFTDirection(FFT_FORWARD))
            }
        }
        return gridHz.map { f in
            let loF = f/pow(2, 1/12.0), hiF = f*pow(2, 1/12.0)
            let kLo = max(1, Int(floor(loF*Double(fftN)/sampleRate)))
            let kHi = min(fftN/2 - 1, max(kLo, Int(ceil(hiF*Double(fftN)/sampleRate))))
            var sum = 0.0
            for k in kLo...kHi { sum += real[k]*real[k] + imag[k]*imag[k] }
            return 10*log10(max(1e-24, sum))
        }
    }

    public static func analyze(left: [Double], right: [Double], sampleRate: Double,
                               impulseStartSample: Int? = nil) -> PostHRTFProxyReport {
        var grid: [Double] = []
        var f = 200.0
        while f <= 16_000 { grid.append(f); f *= pow(2, 1/24.0) } // 1/24-oct grid spacing
        // Per-ear spectra averaged (avoids mono-sum cancellation of anti-phase sources).
        func smoothOct(_ spec: [Double], octaveWidth: Double) -> [Double] {
            grid.indices.map { i in
                var p = 0.0, wsum = 0.0
                for j in grid.indices {
                    let octDist = abs(log2(grid[j]/grid[i]))
                    guard octDist <= octaveWidth*0.5 else { continue }
                    p += pow(10, spec[j]/10); wsum += 1
                }
                return 10*log10(max(1e-24, p/max(1, wsum)))
            }
        }
        func earComb(_ ear: [Double]) -> (comb: Double, notch: Double, trend: [Double], spec: [Double]) {
            let spec = smoothedSpectrumDb(ear, sampleRate: sampleRate, gridHz: grid)
            let trend = smoothOct(spec, octaveWidth: 1.0)
            let localThird = smoothOct(spec, octaveWidth: 1/3)
            var combSq = 0.0, combN = 0, notch = 0.0
            for i in grid.indices {
                let hz = grid[i]
                if hz >= 1000 && hz <= 12000 { let d = spec[i] - trend[i]; combSq += d*d; combN += 1 }
                if hz >= 2000 && hz <= 12000 { notch = max(notch, localThird[i] - spec[i]) }
            }
            return (combN > 0 ? sqrt(combSq/Double(combN)) : 0, notch, trend, spec)
        }
        let cl = earComb(left), cr = earComb(right)
        let combRms = (cl.comb + cr.comb)*0.5
        let deepest = max(cl.notch, cr.notch)
        let midTrend = zip(cl.trend, cr.trend).map { ($0 + $1)*0.5 }
        var slopeX = [Double](), slopeY = [Double]()
        for i in grid.indices where grid[i] >= 1000 && grid[i] <= 12000 {
            slopeX.append(log2(grid[i]/1000)); slopeY.append(midTrend[i])
        }
        let slope = linearSlope(slopeX, slopeY)

        let start = impulseStartSample ?? 0
        let e80 = min(left.count, start + Int(0.08*sampleRate))
        var earlyL = [Double](), earlyR = [Double](), lateL = [Double](), lateR = [Double]()
        if start >= 0, start < e80 {
            earlyL = Array(left[start..<e80]); earlyR = Array(right[start..<e80])
        }
        let lateStart = start >= 0 ? min(left.count, start + Int(0.08*sampleRate)) : 0
        let lateEnd = min(left.count, lateStart + Int(0.27*sampleRate))
        if lateEnd > lateStart {
            lateL = Array(left[lateStart..<lateEnd]); lateR = Array(right[lateStart..<lateEnd])
        }
        let earlyIacc = SpatialSignalDSP.iacc(earlyL, earlyR, maxLagSeconds: 0.001, sampleRate: sampleRate)
        var lateBandL = [Double](), lateBandR = [Double]()
        for fc in [500.0, 1000, 2000, 4000] {
            let fl = SpatialSignalDSP.bandpass(lateL, centerHz: fc, q: 1.2, sampleRate: sampleRate)
            let fr = SpatialSignalDSP.bandpass(lateR, centerHz: fc, q: 1.2, sampleRate: sampleRate)
            if lateBandL.isEmpty { lateBandL = fl; lateBandR = fr }
            else { for i in 0..<lateBandL.count { lateBandL[i] += fl[i]; lateBandR[i] += fr[i] } }
        }
        let lateIacc = SpatialSignalDSP.iacc(lateBandL, lateBandR, maxLagSeconds: 0.001, sampleRate: sampleRate)
        let imbalance = SpatialSignalDSP.ildDb(lateBandL, lateBandR)
        return PostHRTFProxyReport(combResidualDb: combRms, deepestNotchDb: deepest,
                                   broadbandSlopeDbPerOctave: slope,
                                   earlyIacc80ms: earlyIacc, lateIacc500To4k: lateIacc,
                                   lateInterauralImbalanceDb: imbalance)
    }

    private static func linearSlope(_ x: [Double], _ y: [Double]) -> Double {
        guard x.count > 2, x.count == y.count else { return 0 }
        let mx = x.reduce(0, +)/Double(x.count), my = y.reduce(0, +)/Double(y.count)
        var num = 0.0, den = 0.0
        for i in x.indices { num += (x[i] - mx)*(y[i] - my); den += (x[i] - mx)*(x[i] - mx) }
        return den > 1e-12 ? num/den : 0
    }
}

// MARK: - Float32 WAV writer and blind test toolkit

public enum Float32WAV {
    public static func write(channels: [[Double]], sampleRate: Double, to url: URL) throws {
        guard let first = channels.first, !first.isEmpty, channels.allSatisfy({ $0.count == first.count }) else {
            throw CheckErrorPublic("空或不等长声道，无法写入 WAV")
        }
        let ch = UInt16(channels.count), frames = first.count
        let bytesPerSample: UInt16 = 4
        let blockAlign = ch*bytesPerSample
        let dataBytes = UInt32(frames)*UInt32(blockAlign)
        var data = Data(capacity: 44 + Int(dataBytes))
        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        appendASCII("RIFF"); appendLE32(36 + dataBytes); appendASCII("WAVE")
        appendASCII("fmt "); appendLE32(16); appendLE16(3) // IEEE float
        appendLE16(ch); appendLE32(UInt32(sampleRate.rounded()))
        appendLE32(UInt32(sampleRate.rounded())*UInt32(blockAlign)); appendLE16(blockAlign); appendLE16(32)
        appendASCII("data"); appendLE32(dataBytes)
        data.reserveCapacity(44 + Int(dataBytes))
        for i in 0..<frames {
            for c in 0..<channels.count {
                var f = Float(channels[c][i])
                data.append(Data(bytes: &f, count: 4))
            }
        }
        try data.write(to: url, options: .atomic)
    }
}

public struct CheckErrorPublic: LocalizedError {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

public struct BlindTestManifest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case abPreference, referenceComparison }
    public var kind: Kind
    public var sampleRate: Double
    public var attributeName: String
    public var candidateLabels: [String]
    public var loudnessTargetLufs: Double
    public var loudnessToleranceDb: Double
    public var notes: [String]
}

public struct LoudnessMatchResult: Equatable, Sendable {
    public var matchedChannels: [[[Double]]]
    public var beforeLufs: [Double]
    public var afterLufs: [Double]
    public var peakLimitedIndices: [Int]
}

public struct BlindScoreSummary: Equatable, Sendable {
    public var validTrials: Int
    public var meanScoreA: Double
    public var meanScoreB: Double
    public var meanDifference: Double
    public var preferenceACount: Int
    public var preferenceBCount: Int
    public var tieCount: Int
    public var preferenceFractionB: Double
    public var differenceCI95Low: Double
    public var differenceCI95High: Double
    /// Exact two-sided binomial sign-test p-value (under p=0.5 null).
    public var signTestPValue: Double
}

public enum BlindTestKit {
    /// Loudness-match candidate stereo files to a shared target (median LUFS by
    /// default). Iterative K-weighted gain scaling (3 passes) followed by peak
    /// ceiling safety. Never silently clips: peak-limited candidates are reported.
    public static func loudnessMatch(candidates: [[[Double]]], sampleRate: Double,
                                     targetLufs: Double? = nil,
                                     peakCeilingDb: Double = -0.5) -> LoudnessMatchResult? {
        guard !candidates.isEmpty else { return nil }
        let before = candidates.map { LoudnessMeter.integratedLufs(channels: $0, sampleRate: sampleRate) }
        let validLufs = before.filter { $0.isFinite }.sorted()
        guard !validLufs.isEmpty else { return nil }
        let target = targetLufs ?? validLufs[validLufs.count/2]
        let ceiling = pow(10, peakCeilingDb/20)
        var limited: [Int] = []
        var out = candidates
        var after: [Double] = []
        for idx in candidates.indices {
            var ch = candidates[idx]
            var curLufs = before[idx]
            for _ in 0..<3 where curLufs.isFinite {
                let gain = pow(10, (target - curLufs)/20)
                for c in ch.indices { for i in ch[c].indices { ch[c][i] *= gain } }
                curLufs = LoudnessMeter.integratedLufs(channels: ch, sampleRate: sampleRate)
            }
            var peak = 0.0
            for c in ch { for v in c { peak = max(peak, abs(v)) } }
            if peak > ceiling {
                let g = ceiling/peak
                for c in ch.indices { for i in ch[c].indices { ch[c][i] *= g } }
                limited.append(idx)
            }
            after.append(LoudnessMeter.integratedLufs(channels: ch, sampleRate: sampleRate))
            out[idx] = ch
        }
        return LoudnessMatchResult(matchedChannels: out, beforeLufs: before, afterLufs: after, peakLimitedIndices: limited)
    }

    public struct BlindSessionFiles: Sendable {
        public var rootDirectory: URL
        public var csvTemplate: URL
        public var keysDirectory: URL
        public var trialCount: Int
    }

    /// Generate blind WAVs with hidden mapping keys stored in a separate
    /// directory (`keys/`), never in the audio filenames or `manifest.json`.
    /// Fixed seed for deterministic randomization when auditing.
    public static func generateSession(candidates: [[[Double]]],
                                       labels: [String],
                                       sampleRate: Double,
                                       attributeName: String,
                                       directory: URL,
                                       kind: BlindTestManifest.Kind = .abPreference,
                                       trialCount: Int? = nil,
                                       seed: UInt64 = 42) throws -> BlindSessionFiles {
        guard candidates.count >= 2, labels.count == candidates.count else {
            throw CheckErrorPublic("盲听候选数量与标签不一致")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keysDir = directory.appendingPathComponent("keys", isDirectory: true)
        try FileManager.default.createDirectory(at: keysDir, withIntermediateDirectories: true)
        var rng = SeededRNG(state: seed)
        // One shared global target loudness across all candidates and trials.
        let rawLufs = candidates.map { LoudnessMeter.integratedLufs(channels: $0, sampleRate: sampleRate) }.filter { $0.isFinite }.sorted()
        let target = rawLufs.isEmpty ? -18.0 : rawLufs[rawLufs.count/2]
        let trials = max(1, trialCount ?? candidates.count)
        var csv = "trial_id,listener_id,attribute_score_A,attribute_score_B,preference\n"
        for s in 0..<trials {
            let idxA = s % candidates.count, idxB = (s + 1) % candidates.count
            let pair = [candidates[idxA], candidates[idxB]]
            guard let matched = loudnessMatch(candidates: pair, sampleRate: sampleRate, targetLufs: target) else {
                throw CheckErrorPublic("盲听等响匹配失败")
            }
            let trialID = String(format: "T%02d", s + 1)
            let trialDir = directory.appendingPathComponent(trialID, isDirectory: true)
            try FileManager.default.createDirectory(at: trialDir, withIntermediateDirectories: true)
            let swap = rng.next() % 2 == 0
            let orderLabels = swap ? (labels[idxB], labels[idxA]) : (labels[idxA], labels[idxB])
            try Float32WAV.write(channels: matched.matchedChannels[swap ? 1 : 0], sampleRate: sampleRate,
                                 to: trialDir.appendingPathComponent("A.wav"))
            try Float32WAV.write(channels: matched.matchedChannels[swap ? 0 : 1], sampleRate: sampleRate,
                                 to: trialDir.appendingPathComponent("B.wav"))
            if kind == .referenceComparison {
                // Explicit reference (caller places reference in the last candidate slot).
                let refIdx = candidates.count - 1
                let refMatch = loudnessMatch(candidates: [candidates[refIdx]], sampleRate: sampleRate, targetLufs: target)
                if let ref = refMatch?.matchedChannels.first {
                    try Float32WAV.write(channels: ref, sampleRate: sampleRate, to: trialDir.appendingPathComponent("Reference.wav"))
                }
            }
            struct Key: Codable { let trialID: String; let labelA: String; let labelB: String }
            let key = Key(trialID: trialID, labelA: orderLabels.0, labelB: orderLabels.1)
            try JSONEncoder().encode(key).write(to: keysDir.appendingPathComponent("\(trialID).json"))
            csv += "\(trialID),,,\n"
        }
        let manifest = BlindTestManifest(
            kind: kind, sampleRate: sampleRate, attributeName: attributeName,
            candidateLabels: labels.indices.map { "候选 \($0 + 1)" }, loudnessTargetLufs: target,
            loudnessToleranceDb: 0.15,
            notes: [
                kind == .referenceComparison
                    ? "带显式 Reference 的参考比较（MUSHRA 式属性评分），Reference 为管线真实输出，非理想真值。"
                    : "AB 双盲偏好测试：文件名与 manifest 不含候选映射，映射仅存于独立 keys 目录。",
                "本工具只生成刺激与统计函数，不代表任何真人试听结论。"
            ])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        let template = directory.appendingPathComponent("scores_template.csv")
        try Data(csv.utf8).write(to: template)
        return BlindSessionFiles(rootDirectory: directory, csvTemplate: template, keysDirectory: keysDir, trialCount: trials)
    }

    /// Parse completed CSV (columns `trial_id`, `attribute_score_A`,
    /// `attribute_score_B`, optional `preference` containing `A`, `B` or `=`).
    public static func scoreSummary(csvText: String) -> BlindScoreSummary? {
        let lines = csvText.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2 else { return nil }
        let header = lines[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let ia = header.firstIndex(of: "attribute_score_A"),
              let ib = header.firstIndex(of: "attribute_score_B") else { return nil }
        let ip = header.firstIndex(of: "preference")
        var diffs: [Double] = [], aVals: [Double] = [], bVals: [Double] = []
        var cntA = 0, cntB = 0, cntTie = 0
        for line in lines.dropFirst() {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cols.count > max(ia, ib), let sa = Double(cols[ia].trimmingCharacters(in: .whitespaces)),
                  let sb = Double(cols[ib].trimmingCharacters(in: .whitespaces)),
                  sa.isFinite, sb.isFinite else { continue }
            aVals.append(sa); bVals.append(sb); diffs.append(sb - sa)
            if let ip, ip < cols.count {
                let p = cols[ip].trimmingCharacters(in: .whitespaces).uppercased()
                if p == "A" { cntA += 1 } else if p == "B" { cntB += 1 } else { cntTie += 1 }
            } else {
                if sa > sb { cntA += 1 } else if sb > sa { cntB += 1 } else { cntTie += 1 }
            }
        }
        let n = diffs.count
        guard n > 0 else { return nil }
        let meanA = aVals.reduce(0, +)/Double(n), meanB = bVals.reduce(0, +)/Double(n)
        let meanD = diffs.reduce(0, +)/Double(n)
        // Deterministic bootstrap (2000 resamples, fixed seed).
        var rng = SeededRNG(state: 0x5EED_1234_9876)
        var means: [Double] = []; means.reserveCapacity(2000)
        for _ in 0..<2000 {
            var s = 0.0
            for _ in 0..<n { s += diffs[Int(rng.next() % UInt64(n))] }
            means.append(s/Double(n))
        }
        means.sort()
        let lo = means[Int(Double(means.count)*0.025)]
        let hi = means[min(means.count - 1, Int(Double(means.count)*0.975))]
        let decided = cntA + cntB
        let extreme = min(cntA, cntB)
        var pTwo = 0.0
        // Sum binomial probabilities over outcomes with probability <= P(extreme)
        // (exact two-sided binomial test, well-defined even for asymmetric p).
        func binomP(_ k: Int, _ n: Int) -> Double {
            if k < 0 || k > n || n < 0 { return 0 }
            if k == 0 { return pow(0.5, Double(n)) }
            var c = 1.0
            for i in 1...k { c = c*Double(n - i + 1)/Double(i) }
            return c*pow(0.5, Double(n))
        }
        let pExtreme = binomP(extreme, decided)
        if decided > 0 {
            for k in 0...decided where binomP(k, decided) <= pExtreme*(1 + 1e-12) {
                pTwo += binomP(k, decided)
            }
        } else { pTwo = 1.0 }
        return BlindScoreSummary(validTrials: n, meanScoreA: meanA, meanScoreB: meanB,
                                 meanDifference: meanD, preferenceACount: cntA, preferenceBCount: cntB,
                                 tieCount: cntTie, preferenceFractionB: Double(cntB)/Double(max(1, decided)),
                                 differenceCI95Low: lo, differenceCI95High: hi, signTestPValue: min(1, pTwo))
    }

    private struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
