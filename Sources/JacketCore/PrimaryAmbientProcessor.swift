import Accelerate
import Foundation

/// Experimental complex-covariance primary/ambient extraction. The dominant
/// eigenprojector of a smoothed 2x2 Hermitian covariance is softly weighted by
/// eigenvalue separation. This is an estimate, not recovery of recording stems.
///
/// Offline overlap-add reference: window length 1024, hop 256 by default.
/// Input is zero-padded at both boundaries. Ambient is defined as the exact
/// residual in the time domain, so separation alone preserves the input.
public final class PrimaryAmbientProcessor {
    private let size: Int
    private let hop: Int
    private let log2Size: vDSP_Length
    private let setup: FFTSetupD
    private let window: [Double]
    private let normalization: [Double]
    private let stabilizeCenter: Bool
    private let smoothing: Double

    public init?(sampleRate: Double, fftSize: Int = 1024, hopSize: Int = 256,
                 covarianceSeconds: Double = 0.04, stabilizeCenter: Bool = false) {
        self.stabilizeCenter = stabilizeCenter
        guard sampleRate.isFinite, sampleRate > 0, covarianceSeconds > 0,
              fftSize >= 16, fftSize <= 8192, fftSize.nonzeroBitCount == 1,
              hopSize > 0, hopSize <= fftSize / 2, fftSize % hopSize == 0 else { return nil }
        let log2Size = vDSP_Length(fftSize.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetupD(log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        self.log2Size = log2Size
        self.setup = setup
        size = fftSize
        hop = hopSize
        smoothing = exp(-Double(hopSize) / (sampleRate * covarianceSeconds))
        let win = (0..<fftSize).map { sqrt(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(fftSize))) }
        window = win
        normalization = (0..<hopSize).map { residue in
            stride(from: residue, to: fftSize, by: hopSize).reduce(0) { $0 + win[$1] * win[$1] }
        }
    }

    deinit { vDSP_destroy_fftsetupD(setup) }

    private func fft(_ real: inout [Double], _ imag: inout [Double], inverse: Bool) {
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2Size,
                              FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
    }

    /// The output pointers must refer to separate initialized buffers of
    /// frameCount floats; no writes occur after frameCount.
    @discardableResult
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: () -> Bool = { false }) -> Bool {
        guard frameCount > 0 else { return true }
        primaryLeft.update(repeating: 0, count: frameCount)
        primaryRight.update(repeating: 0, count: frameCount)
        var lr = [Double](repeating: 0, count: size), li = lr, rr = lr, ri = lr
        var a = lr, b = lr, cr = lr, ci = lr
        let half = size / 2
        let mix = 1 - smoothing
        for start in stride(from: -size + hop, to: frameCount, by: hop) {
            if isCancelled() { return false }
            for i in 0..<size {
                let position = start + i
                if position >= 0 && position < frameCount {
                    lr[i] = Double(left[position]) * window[i]
                    rr[i] = Double(right[position]) * window[i]
                } else { lr[i] = 0; rr[i] = 0 }
                li[i] = 0; ri[i] = 0
            }
            fft(&lr, &li, inverse: false)
            fft(&rr, &ri, inverse: false)
            for k in 0...half {
                let x = lr[k], y = li[k], u = rr[k], v = ri[k]
                a[k] = smoothing * a[k] + mix * (x*x + y*y)
                b[k] = smoothing * b[k] + mix * (u*u + v*v)
                cr[k] = smoothing * cr[k] + mix * (x*u + y*v)
                ci[k] = smoothing * ci[k] + mix * (y*u - x*v)
                let trace = a[k] + b[k]
                let delta = hypot(a[k] - b[k], 2 * hypot(cr[k], ci[k]))
                if trace <= 1e-20 || delta <= trace * 1e-8 {
                    lr[k] = 0; li[k] = 0; rr[k] = 0; ri[k] = 0
                } else {
                    let smallerEigenvalue = max(0, (trace - delta) * 0.5)
                    // Projector denominator delta cancels with confidence delta/trace.
                    let p = (a[k] - smallerEigenvalue) / trace
                    let q = (b[k] - smallerEigenvalue) / trace
                    let c = cr[k] / trace, d = ci[k] / trace
                    lr[k] = p*x + c*u - d*v
                    li[k] = p*y + c*v + d*u
                    rr[k] = c*x + d*y + q*u
                    ri[k] = c*y - d*x + q*v
                }
                if stabilizeCenter {
                    let keep = StereoCovariance(ll:a[k],rr:b[k],crossReal:cr[k]).centerWeight
                    lr[k] += keep*(x-lr[k]); li[k] += keep*(y-li[k])
                    rr[k] += keep*(u-rr[k]); ri[k] += keep*(v-ri[k])
                }
                if k == 0 || k == half {
                    li[k] = 0; ri[k] = 0
                } else {
                    lr[size-k] = lr[k]; li[size-k] = -li[k]
                    rr[size-k] = rr[k]; ri[size-k] = -ri[k]
                }
            }
            fft(&lr, &li, inverse: true); fft(&rr, &ri, inverse: true)
            for i in 0..<size {
                let position = start + i
                if position >= 0 && position < frameCount {
                    let scale = window[i] / (Double(size) * normalization[position % hop])
                    primaryLeft[position] += Float(lr[i] * scale)
                    primaryRight[position] += Float(rr[i] * scale)
                }
            }
        }
        for i in 0..<frameCount {
            ambientLeft[i] = left[i] - primaryLeft[i]
            ambientRight[i] = right[i] - primaryRight[i]
        }
        return true
    }
}
