import Accelerate
import Foundation

/// Offline, centered-window PA prototype. A local rank-one-plus-diffuse
/// covariance model is only a heuristic, not a physical sound-field inverse.
/// Compared with the original PCA, it uses constant-duration STFT windows,
/// symmetric temporal covariance, coherence-conditioned Wiener weights,
/// orientation-aware frequency smoothing, and optional protection of
/// onsets and low frequencies. Complementary residual is formed in time.
public final class EnhancedPrimaryAmbientProcessor {
    public let fftSize: Int
    public let hopSize: Int
    public let covarianceRadius: Int
    private let rate: Double
    private let setup: FFTSetupD
    private let log2Size: vDSP_Length
    private let window: [Double]
    private let normalization: [Double]
    private let temporalWeights: [Double]
    private let transientProtection: Double
    private let bassProtection: Double
    private let stabilizeCenter: Bool
    private let imbalanceConstraint: Double

    /// Choose a power of two closest to 42.67 ms, capped at 32768.
    public static func analysisSize(sampleRate: Double) -> Int {
        guard sampleRate.isFinite, sampleRate > 0 else { return 2048 }
        let exponent = min(15.0, max(8.0, (log2(sampleRate * (2048.0 / 48000))).rounded()))
        return 1 << Int(exponent)
    }

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, imbalanceConstraint: Double = 0.85, stabilizeCenter: Bool = false) {
        self.stabilizeCenter = stabilizeCenter
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        rate = sampleRate
        let n = Self.analysisSize(sampleRate: sampleRate)
        fftSize = n
        let h = n / 4
        hopSize = h
        log2Size = vDSP_Length(n.trailingZeroBitCount)
        guard let plan = vDSP_create_fftsetupD(log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        setup = plan
        let radius = max(2, min(12, Int((0.08 * sampleRate / Double(h)).rounded())))
        covarianceRadius = radius
        temporalWeights = (-radius...radius).map { offset in
            // Triangular kernel, about +/-80 ms; tapered at the edges.
            Double(radius + 1 - abs(offset))
        }
        self.transientProtection = transientProtection.isFinite ? min(1, max(0, transientProtection)) : 0
        self.bassProtection = bassProtection.isFinite ? min(1, max(0, bassProtection)) : 0
        self.imbalanceConstraint = imbalanceConstraint.isFinite ? min(1, max(0, imbalanceConstraint)) : 0.85
        let win = (0..<n).map { sqrt(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))) }
        window = win
        normalization = (0..<h).map { residue in
            stride(from: residue, to: n, by: h).reduce(0) { $0 + win[$1] * win[$1] }
        }
    }

    deinit { vDSP_destroy_fftsetupD(setup) }

    private final class Frame {
        var valid = false
        var lr: [Double], li: [Double], rr: [Double], ri: [Double]
        var a: [Double], b: [Double], cr: [Double], ci: [Double]
        init(_ size: Int) {
            lr = Array(repeating: 0, count: size); li = lr; rr = lr; ri = lr
            a = Array(repeating: 0, count: size / 2 + 1); b = a; cr = a; ci = a
        }
    }

    private func fft(_ real: inout [Double], _ imag: inout [Double], inverse: Bool) {
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2Size,
                    FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
    }

    private func fill(_ frame: Frame, start: Int, left: UnsafePointer<Float>,
                      right: UnsafePointer<Float>, count: Int, valid: Bool) {
        frame.valid = valid
        guard valid else { return }
        let n = fftSize
        for i in 0..<n {
            let index = start + i
            if index >= 0 && index < count {
                frame.lr[i] = Double(left[index]) * window[i]
                frame.rr[i] = Double(right[index]) * window[i]
            } else { frame.lr[i] = 0; frame.rr[i] = 0 }
            frame.li[i] = 0; frame.ri[i] = 0
        }
        fft(&frame.lr, &frame.li, inverse: false)
        fft(&frame.rr, &frame.ri, inverse: false)
        for k in 0...n/2 {
            let x = frame.lr[k], y = frame.li[k], u = frame.rr[k], v = frame.ri[k]
            frame.a[k] = x*x + y*y
            frame.b[k] = u*u + v*v
            frame.cr[k] = x*u + y*v
            frame.ci[k] = y*u - x*v
        }
    }

    private func smoothstep(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v*v*(3 - 2*v)
    }

    @discardableResult
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: () -> Bool = { false }) -> Bool {
        guard frameCount > 0 else { return true }
        primaryLeft.update(repeating: 0, count: frameCount)
        primaryRight.update(repeating: 0, count: frameCount)
        let n = fftSize, h = hopSize, bins = n/2 + 1
        let radius = covarianceRadius, ringCount = 2 * radius + 1
        let firstStart = -n + h
        let total = (frameCount - firstStart + h - 1) / h
        let ring = (0..<ringCount).map { _ in Frame(n) }
        // The ring holds only neighboring spectra, not a full-track matrix.
        for j in 0..<ringCount {
            let index = j - radius
            fill(ring[j], start: firstStart + index*h, left: left, right: right,
                 count: frameCount, valid: index >= 0 && index < total)
        }
        var head = 0
        var lr = [Double](repeating: 0, count: n), li = lr, rr = lr, ri = lr
        var a = [Double](repeating: 0, count: bins), b = a, cr = a, ci = a
        var p = a, q = a, c = a, d = a, gain = a, power = a, past = a
        for m in 0..<total {
            if isCancelled() { return false }
            let frame = ring[(head + radius) % ringCount]
            let start = firstStart + m*h
            // Centered covariance avoids the directional lag of one-sided
            // exponential averaging. Each outer product is PSD.
            for k in 0..<bins { a[k] = 0; b[k] = 0; cr[k] = 0; ci[k] = 0; past[k] = 0 }
            var pastWeight = 0.0
            for j in 0..<ringCount {
                let f = ring[(head+j) % ringCount]
                guard f.valid else { continue }
                let w = temporalWeights[j]
                for k in 0..<bins {
                    a[k] += w*f.a[k]; b[k] += w*f.b[k]
                    cr[k] += w*f.cr[k]; ci[k] += w*f.ci[k]
                }
                // Onset estimation uses only earlier frames, separately from
                // the symmetric covariance used for classification.
                if j < radius && j >= radius - 3 {
                    let pw = Double(j - radius + 4)
                    pastWeight += pw
                    for k in 0..<bins { past[k] += pw*(f.a[k] + f.b[k]) }
                }
            }
            var flux = 0.0, amplitude = 0.0
            for k in 0..<bins {
                let trace = a[k] + b[k]
                power[k] = trace
                p[k] = 0; q[k] = 0; c[k] = 0; d[k] = 0; gain[k] = 0
                let current = sqrt(max(0, frame.a[k] + frame.b[k]))
                let previous = sqrt(max(0, pastWeight > 0 ? past[k]/pastWeight : 0))
                past[k] = previous
                amplitude += current
                flux += max(0, current - previous)
                guard trace > 1e-20 else { continue }
                let cross = hypot(cr[k], ci[k])
                let delta = min(trace, hypot(a[k]-b[k], 2*cross))
                guard delta > trace*1e-9 else { continue }
                let lambda2 = max(0, (trace-delta)*0.5)
                p[k] = min(1, max(0, (a[k]-lambda2)/delta))
                q[k] = 1-p[k]
                c[k] = cr[k]/delta; d[k] = ci[k]/delta

                let imbalance = abs(a[k]-b[k])/trace
                let denominator = sqrt(max(0, a[k]*b[k]))
                let coherence = denominator > trace*1e-12 ? min(1, cross/denominator) : 0
                // Unequal incoherent channel powers can also give a large
                // eigengap. Discount (not discard) that ambiguous evidence;
                // exact rank-one/hard-panned material retains unity gain.
                let coherentEvidence = coherence*coherence
                let evidence = coherentEvidence + (1-coherentEvidence)*pow(imbalance, 6)
                // Restrict the *diagonal imbalance* evidence, not the
                // measured coherent cross-spectrum. Otherwise a coherent
                // direct signal in diffuse noise would be over-suppressed.
                let diagonalEvidence = imbalance*(1-imbalanceConstraint*(1-evidence))
                let crossEvidence = 2*cross/trace
                let robustContrast = min(1, hypot(diagonalEvidence, crossEvidence))
                let bias = 0.18 - 0.16*coherentEvidence
                let debiased = max(0, (robustContrast-bias)/(1-bias))
                // For isotropic residual, the rank-one Wiener scalar is
                // (lambda1-lambda2)/lambda1. Use corrected contrast here.
                gain[k] = min(1, 2*debiased/(1+debiased))
            }
            // Diffuse stationary spectra exhibit local fluctuations too; only
            // use transient protection when broadband positive flux supports it.
            let onset = smoothstep(((amplitude > 1e-15 ? flux/amplitude : 0)-0.16)/0.46)
            for k in 0..<bins {
                var g = gain[k]
                // Smooth only scalar confidence between reliable neighbors
                // with similar projectors AND comparable energy; never average
                // raw complex cross spectra (would cancel delayed-source phase).
                if g < 0.9999 && power[k] > 1e-20 {
                    var weighted = g, weights = 1.0
                    for j in [k-1, k+1] where j >= 0 && j < bins && power[j] > 1e-20 {
                        let alignment = min(1, max(0, p[k]*p[j] + q[k]*q[j] + 2*(c[k]*c[j]+d[k]*d[j])))
                        let energyMatch = min(power[k],power[j])/max(power[k],power[j])
                        let w = 0.25*pow(alignment,4)*sqrt(energyMatch)
                        weighted += w*gain[j]; weights += w
                    }
                    g = weighted/weights
                }
                let frequency = Double(k)*rate/Double(n)
                let bass = bassProtection*(1-smoothstep((frequency-80)/140))
                let current = sqrt(max(0, frame.a[k]+frame.b[k]))
                let localFlux = current > 1e-15 ? max(0, 1-past[k]/current) : 0
                let attack = transientProtection*onset*smoothstep((localFlux-0.15)/0.65)
                // Blend identity to retain transients/bass in front sources;
                // this is not a mono bass filter and introduces no added energy.
                let center = stabilizeCenter ? StereoCovariance(ll:a[k],rr:b[k],crossReal:cr[k]).centerWeight : 0
                let protect = 1-(1-bass)*(1-attack)*(1-center)
                let scale = g*(1-protect)
                let pp = protect + scale*p[k], qq = protect + scale*q[k]
                let cc = scale*c[k], dd = scale*d[k]
                let x = frame.lr[k], y = frame.li[k], u = frame.rr[k], v = frame.ri[k]
                lr[k] = pp*x + cc*u - dd*v; li[k] = pp*y + cc*v + dd*u
                rr[k] = cc*x + dd*y + qq*u; ri[k] = cc*y - dd*x + qq*v
                if k == 0 || k == n/2 { li[k] = 0; ri[k] = 0 }
                else {
                    lr[n-k] = lr[k]; li[n-k] = -li[k]
                    rr[n-k] = rr[k]; ri[n-k] = -ri[k]
                }
            }
            fft(&lr, &li, inverse: true); fft(&rr, &ri, inverse: true)
            for i in 0..<n {
                let index = start+i
                if index >= 0 && index < frameCount {
                    let scale = window[i]/(Double(n)*normalization[index % h])
                    primaryLeft[index] += Float(lr[i]*scale)
                    primaryRight[index] += Float(rr[i]*scale)
                }
            }
            let next = m+radius+1
            fill(ring[head], start: firstStart+next*h, left: left, right: right,
                 count: frameCount, valid: next < total)
            head = (head+1) % ringCount
        }
        for i in 0..<frameCount {
            ambientLeft[i] = left[i]-primaryLeft[i]
            ambientRight[i] = right[i]-primaryRight[i]
        }
        return true
    }
}
