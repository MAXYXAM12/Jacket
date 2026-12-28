import Accelerate
import Foundation

public struct Cplx: Sendable, Equatable {
    public var re: Double, im: Double
    public init(_ re: Double, _ im: Double = 0) { self.re = re; self.im = im }
    public static var zero: Cplx { Cplx(0, 0) }
    public var conj: Cplx { Cplx(re, -im) }
    public var norm: Double { re*re + im*im }
    public var abs: Double { hypot(re, im) }
    public static func + (a: Cplx, b: Cplx) -> Cplx { Cplx(a.re + b.re, a.im + b.im) }
    public static func - (a: Cplx, b: Cplx) -> Cplx { Cplx(a.re - b.re, a.im - b.im) }
    public static func * (a: Cplx, b: Cplx) -> Cplx { Cplx(a.re*b.re - a.im*b.im, a.re*b.im + a.im*b.re) }
    public static func * (a: Cplx, s: Double) -> Cplx { Cplx(a.re*s, a.im*s) }
}

/// General complex 2x2 matrix acting on column vector `[L, R]`.
/// Entry `(0,1)` is `m01`, `(1,0)` is `m10`; Hermitian matrices have `m10 = m01.conj`
/// and correspond to `StereoCovariance` via `cross = E[L * conj(R)] = m01`.
public struct ComplexMatrix2: Sendable, Equatable {
    public var m00: Cplx, m01: Cplx, m10: Cplx, m11: Cplx
    public init(_ m00: Cplx, _ m01: Cplx, _ m10: Cplx, _ m11: Cplx) {
        self.m00 = m00; self.m01 = m01; self.m10 = m10; self.m11 = m11
    }
    public static let identity = ComplexMatrix2(Cplx(1), Cplx.zero, Cplx.zero, Cplx(1))

    public init(_ c: StereoCovariance) {
        self.init(Cplx(c.ll), Cplx(c.crossReal, c.crossImag),
                  Cplx(c.crossReal, -c.crossImag), Cplx(c.rr))
    }

    public func plus(_ o: ComplexMatrix2) -> ComplexMatrix2 {
        ComplexMatrix2(m00 + o.m00, m01 + o.m01, m10 + o.m10, m11 + o.m11)
    }

    public func scaled(_ s: Double) -> ComplexMatrix2 {
        ComplexMatrix2(m00*s, m01*s, m10*s, m11*s)
    }

    public func times(_ o: ComplexMatrix2) -> ComplexMatrix2 {
        ComplexMatrix2(
            m00*o.m00 + m01*o.m10,
            m00*o.m01 + m01*o.m11,
            m10*o.m00 + m11*o.m10,
            m10*o.m01 + m11*o.m11
        )
    }

    public func apply(_ xl: Double, _ xli: Double, _ xr: Double, _ xri: Double)
        -> (Double, Double, Double, Double) {
        let l = Cplx(xl, xli), r = Cplx(xr, xri)
        let y0 = m00*l + m01*r, y1 = m10*l + m11*r
        return (y0.re, y0.im, y1.re, y1.im)
    }

    /// Complex 2x2 inverse of `[[a, z], [z.conj, b]]` is `1/det [[b, -z], [-z.conj, a]]`.
    public static func hermitianInverse(_ c: StereoCovariance, load: Double = 0) -> ComplexMatrix2? {
        let a = c.ll + load, d = c.rr + load, zr = c.crossReal, zi = c.crossImag
        let det = a*d - zr*zr - zi*zi
        guard det.isFinite, det > 1e-30, a > 0, d > 0 else { return nil }
        return ComplexMatrix2(Cplx(d/det), Cplx(-zr/det, -zi/det), Cplx(-zr/det, zi/det), Cplx(a/det))
    }

    /// General complex 2x2 inverse (also used for non-Hermitian Wiener gains).
    public func inverted(load: Double = 0) -> ComplexMatrix2? {
        let a = m00 + Cplx(load), d = m11 + Cplx(load)
        let det = a*d - m01*m10
        guard det.norm.isFinite, det.norm > 1e-30 else { return nil }
        let invDet = Cplx(det.re/det.norm, -det.im/det.norm)
        return ComplexMatrix2(d*invDet, (m01*(-1))*invDet, (m10*(-1))*invDet, a*invDet)
    }

    public var traceSum: Double { m00.re + m11.re }
}

/// Inner products and snapshot-count helpers for Hermitian 2x2 matrices.
public enum SpatialMatrixMath {
    /// Real part of `tr(A * B)`; exact real trace for Hermitian A and B.
    @inline(__always)
    public static func traceProduct(_ a: ComplexMatrix2, _ b: ComplexMatrix2) -> Double {
        let cross = a.m01 * b.m01.conj
        return a.m00.re*b.m00.re + a.m11.re*b.m11.re + 2*cross.re
    }

    /// Effective independent snapshots for overlapping STFT covariance
    /// estimates under a circular complex Gaussian null (same convention as
    /// `ModelPrimaryAmbientProcessor`).
    public static func effectiveCount(weights: [Double], n: Int, h: Int, window: [Double]) -> Double {
        let total = weights.reduce(0, +)
        guard total > 0, n > 0, h > 0 else { return 1 }
        let winPower = window.reduce(0) { $0 + $1*$1 }
        var denominator = weights.reduce(0) { $0 + $1*$1 }
        let maxLag = min(weights.count - 1, n/h - 1)
        if maxLag > 0 {
            for lag in 1...maxLag {
                let offset = lag*h
                let correlation = (0..<(n - offset)).reduce(0.0) { $0 + window[$1]*window[$1 + offset] } / winPower
                let products = (0..<(weights.count - lag)).reduce(0.0) { $0 + weights[$1]*weights[$1 + lag] }
                denominator += 2*correlation*correlation*products
            }
        }
        return total*total/max(1e-12, denominator)
    }

    /// Principal eigenvector `[l, r]` (complex unit vector) of Hermitian `c`.
    public static func dominantEigenvector(_ c: StereoCovariance) -> (Cplx, Cplx) {
        let mean = c.trace*0.5
        let diff = (c.ll - c.rr)*0.5
        let radius = hypot(diff, hypot(c.crossReal, c.crossImag))
        let lambda = mean + radius
        // Vector (z, lambda - a) or (lambda - b, z.conj) depending on norm.
        let cand1 = (Cplx(c.crossReal, c.crossImag), Cplx(lambda - c.ll)) // [cross, λ-ll]
        let cand2 = (Cplx(lambda - c.rr), Cplx(c.crossReal, -c.crossImag)) // [λ-rr, conj(cross)]
        let n1 = cand1.0.norm + cand1.1.norm, n2 = cand2.0.norm + cand2.1.norm
        let pair = n1 >= n2 ? cand1 : cand2
        let nrm = (pair.0.norm + pair.1.norm).squareRoot()
        if nrm < 1e-20 { return (Cplx(1), Cplx.zero) }
        return (pair.0 * (1/nrm), pair.1 * (1/nrm))
    }
}

public extension StereoCovariance {
    static func + (a: StereoCovariance, b: StereoCovariance) -> StereoCovariance {
        StereoCovariance(ll: a.ll + b.ll, rr: a.rr + b.rr,
                         crossReal: a.crossReal + b.crossReal, crossImag: a.crossImag + b.crossImag)
    }
    static func * (c: StereoCovariance, s: Double) -> StereoCovariance {
        StereoCovariance(ll: c.ll*s, rr: c.rr*s, crossReal: c.crossReal*s, crossImag: c.crossImag*s)
    }
    func covarianceToMatrix() -> ComplexMatrix2 { ComplexMatrix2(self) }

    /// PSD covariance matrix with trace `target` and minimum eigenvalue floor
    /// (for point-source templates, where cross coherence can approach 1).
    func regularizedTemplate(trace target: Double = 2, eigenFloor: Double = 0.08) -> StereoCovariance {
        let s = normalized(trace: target)
        let mean = s.trace * 0.5
        let radius = hypot((s.ll - s.rr) * 0.5, hypot(s.crossReal, s.crossImag))
        let low = mean - radius
        var out = s
        if low < eigenFloor {
            let shift = eigenFloor - low
            out.ll += shift; out.rr += shift
        }
        return out.normalized(trace: target)
    }

    static func smoothstep(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v*v*(3 - 2*v)
    }
}

/// Shared two-channel STFT streamer using the exact analysis grid of
/// `ModelPrimaryAmbientProcessor` (same FFT size, n/4 hop, sqrt-Hann window
/// and sine-squared overlap normalization), so alternative P/A models run on
/// an identical time grid. Every buffer is preallocated in `Workspace`; no heap
/// allocation happens inside the frame loop.
public final class SpatialSTFTCore {
    public let fftSize: Int
    public let hopSize: Int
    public let rate: Double
    public let window: [Double]
    public let covarianceRadius: Int
    private let normalization: [Double]
    private let setup: FFTSetupD
    private let log2Size: vDSP_Length

    private final class FrameCov {
        var valid = false
        var a: [Double], b: [Double], cr: [Double], ci: [Double]
        init(_ bins: Int) {
            a = Array(repeating: 0, count: bins)
            b = Array(repeating: 0, count: bins)
            cr = Array(repeating: 0, count: bins)
            ci = Array(repeating: 0, count: bins)
        }
    }

    public final class Workspace {
        public let size: Int
        public let bins: Int
        public var inLr: [Double], inLi: [Double], inRr: [Double], inRi: [Double]
        public var outLr: [Double], outLi: [Double], outRr: [Double], outRi: [Double]
        public var longCov: [StereoCovariance], shortCov: [StereoCovariance]
        public var currentA: [Double], currentB: [Double], currentCR: [Double], currentCI: [Double]
        var workLr: [Double], workLi: [Double], workRr: [Double], workRi: [Double]
        var sumA: [Double], sumB: [Double], sumCR: [Double], sumCI: [Double]
        var sumSA: [Double], sumSB: [Double], sumSCR: [Double], sumSCI: [Double], pastP: [Double]

        init(size: Int) {
            self.size = size; self.bins = size/2 + 1
            inLr = Array(repeating: 0, count: bins); inLi = Array(repeating: 0, count: bins)
            inRr = Array(repeating: 0, count: bins); inRi = Array(repeating: 0, count: bins)
            outLr = Array(repeating: 0, count: size); outLi = Array(repeating: 0, count: size)
            outRr = Array(repeating: 0, count: size); outRi = Array(repeating: 0, count: size)
            longCov = Array(repeating: StereoCovariance(ll: 1, rr: 1), count: bins)
            shortCov = Array(repeating: StereoCovariance(ll: 1, rr: 1), count: bins)
            currentA = Array(repeating: 0, count: bins); currentB = Array(repeating: 0, count: bins)
            currentCR = Array(repeating: 0, count: bins); currentCI = Array(repeating: 0, count: bins)
            workLr = Array(repeating: 0, count: size); workLi = Array(repeating: 0, count: size)
            workRr = Array(repeating: 0, count: size); workRi = Array(repeating: 0, count: size)
            sumA = Array(repeating: 0, count: bins); sumB = Array(repeating: 0, count: bins)
            sumCR = Array(repeating: 0, count: bins); sumCI = Array(repeating: 0, count: bins)
            sumSA = Array(repeating: 0, count: bins); sumSB = Array(repeating: 0, count: bins)
            sumSCR = Array(repeating: 0, count: bins); sumSCI = Array(repeating: 0, count: bins)
            pastP = Array(repeating: 0, count: bins)
        }
    }

    public init?(sampleRate: Double, hopDivisor: Int = 4) {
        guard sampleRate.isFinite, sampleRate > 0, hopDivisor >= 1 else { return nil }
        let n = ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate)
        fftSize = n; hopSize = max(1, n / hopDivisor); rate = sampleRate
        log2Size = vDSP_Length(n.trailingZeroBitCount)
        guard let plan = vDSP_create_fftsetupD(log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        setup = plan
        let win = (0..<n).map { sqrt(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))) }
        window = win
        let h = hopSize
        normalization = (0..<h).map { residue in
            stride(from: residue, to: n, by: h).reduce(0) { $0 + win[$1]*win[$1] }
        }
        covarianceRadius = max(2, min(12, Int((0.08*sampleRate/Double(h)).rounded())))
    }

    deinit { vDSP_destroy_fftsetupD(setup) }

    public func makeWorkspace() -> Workspace { Workspace(size: fftSize) }

    public func fft(_ real: inout [Double], _ imag: inout [Double], inverse: Bool) {
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2Size, FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
    }

    private func transform(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                           start: Int, count: Int, ws: Workspace, toIn: Bool) {
        let n = fftSize, bins = n/2 + 1
        for i in 0..<n {
            let idx = start + i
            if idx >= 0 && idx < count {
                ws.workLr[i] = Double(left[idx]) * window[i]
                ws.workRr[i] = Double(right[idx]) * window[i]
            } else {
                ws.workLr[i] = 0; ws.workRr[i] = 0
            }
            ws.workLi[i] = 0; ws.workRi[i] = 0
        }
        ws.workLr.withUnsafeMutableBufferPointer { r in
            ws.workLi.withUnsafeMutableBufferPointer { im in
                var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zipD(setup, &s, 1, log2Size, FFTDirection(FFT_FORWARD))
            }
        }
        ws.workRr.withUnsafeMutableBufferPointer { r in
            ws.workRi.withUnsafeMutableBufferPointer { im in
                var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zipD(setup, &s, 1, log2Size, FFTDirection(FFT_FORWARD))
            }
        }
        for k in 0..<bins {
            let x = ws.workLr[k], y = ws.workLi[k], u = ws.workRr[k], v = ws.workRi[k]
            if toIn {
                ws.inLr[k] = x; ws.inLi[k] = y; ws.inRr[k] = u; ws.inRi[k] = v
            }
            ws.currentA[k] = x*x + y*y; ws.currentB[k] = u*u + v*v
            ws.currentCR[k] = x*u + y*v; ws.currentCI[k] = y*u - x*v
        }
    }

    private func loadFrameCov(_ dst: FrameCov, start: Int, left: UnsafePointer<Float>,
                              right: UnsafePointer<Float>, count: Int, ws: Workspace) {
        transform(left: left, right: right, start: start, count: count, ws: ws, toIn: false)
        let bins = nBins
        for k in 0..<bins {
            dst.a[k] = ws.currentA[k]; dst.b[k] = ws.currentB[k]
            dst.cr[k] = ws.currentCR[k]; dst.ci[k] = ws.currentCI[k]
        }
        dst.valid = true
    }

    private var nBins: Int { fftSize/2 + 1 }

    private func slot(_ logical: Int, ringCount: Int) -> Int {
        let r = logical % ringCount
        return r >= 0 ? r : r + ringCount
    }

    /// Stream chronological frames with local triangular covariances and a
    /// 3-frame causal onset estimate. `body` receives `(logicalFrame, onset, ws)`
    /// and fills `ws.outLr/outLi/outRr/outRi` at `0...fftSize/2` with the primary
    /// complex spectrum (before entry these hold the input spectrum). The
    /// streamer performs IFFT and overlap-add only inside `span` (default full
    /// `0..<frameCount`), zeroing `primaryLeft/Right` in `span` on entry and then
    /// writing exact complementary `ambientLeft = left - primaryLeft` inside
    /// `span`. Adjacent lanes can process disjoint `span`s concurrently, each
    /// with its own `SpatialSTFTCore` and `Workspace`.
    @discardableResult
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, span: Range<Int>? = nil, radius: Int = -1, workspace ws: Workspace,
                        isCancelled: () -> Bool = { false },
                        body: (Int, Double, Workspace) -> Bool) -> Bool {
        walk(left: left, right: right, frameCount: frameCount, span: span, radius: radius,
             output: (primaryLeft, primaryRight, ambientLeft, ambientRight),
             workspace: ws, isCancelled: isCancelled, body: body)
    }

    /// E7 needs covariance observations only. No full-length dummy PCM or inverse FFT.
    func observe(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int,
                 workspace: Workspace, isCancelled: () -> Bool,
                 body: (Int, Double, Workspace) -> Bool) -> Bool {
        walk(left: left, right: right, frameCount: frameCount, span: nil, radius: -1,
             output: nil, workspace: workspace, isCancelled: isCancelled, body: body)
    }

    private typealias Outputs = (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>,
                                 UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>)

    private func walk(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int,
                      span: Range<Int>?, radius: Int, output: Outputs?, workspace ws: Workspace,
                      isCancelled: () -> Bool, body: (Int, Double, Workspace) -> Bool) -> Bool {
        guard frameCount > 0 else { return true }
        let outSpan = (span ?? (0..<frameCount)).clamped(to: 0..<frameCount)
        if let (primaryLeft, primaryRight, _, _) = output {
            for i in outSpan { primaryLeft[i] = 0; primaryRight[i] = 0 }
        }
        guard !outSpan.isEmpty else { return true }
        let n = fftSize, h = hopSize, bins = nBins
        let r = radius >= 0 ? radius : covarianceRadius
        let shortR = min(r, 3)
        let firstStart = -n + h
        let total = (frameCount - firstStart + h - 1) / h
        let ringCount = 2*r + 1
        let ring = (0..<ringCount).map { _ in FrameCov(bins) }
        // Invariant before iteration m: ring[slot(j)] holds logical frame j for
        // every valid j in [m-r, m+r]. Slots are unique because 2r < ringCount.
        let startM = max(0, (outSpan.lowerBound - n - firstStart)/h - 1)
        let endM = min(total - 1, (outSpan.upperBound - 1 - firstStart)/h + 1)
        guard startM <= endM else { return true }
        for j in max(0, startM - r)...min(total - 1, startM + r) {
            loadFrameCov(ring[slot(j, ringCount: ringCount)], start: firstStart + j*h,
                         left: left, right: right, count: frameCount, ws: ws)
        }

        for m in startM...endM {
            if isCancelled() { return false }
            let start = firstStart + m*h
            transform(left: left, right: right, start: start, count: frameCount, ws: ws, toIn: true)
            for k in 0..<bins {
                ws.sumA[k] = 0; ws.sumB[k] = 0; ws.sumCR[k] = 0; ws.sumCI[k] = 0
                ws.sumSA[k] = 0; ws.sumSB[k] = 0; ws.sumSCR[k] = 0; ws.sumSCI[k] = 0
                ws.pastP[k] = 0
            }
            var pastWeight = 0.0
            for j in max(0, m-r)...min(total-1, m+r) {
                let f = ring[slot(j, ringCount: ringCount)]
                guard f.valid else { continue }
                let w = Double(r + 1 - abs(j - m))
                for k in 0..<bins {
                    ws.sumA[k] += w*f.a[k]; ws.sumB[k] += w*f.b[k]
                    ws.sumCR[k] += w*f.cr[k]; ws.sumCI[k] += w*f.ci[k]
                }
                let dist = abs(j - m)
                if dist <= shortR {
                    let sw = Double(shortR + 1 - dist)
                    for k in 0..<bins {
                        ws.sumSA[k] += sw*f.a[k]; ws.sumSB[k] += sw*f.b[k]
                        ws.sumSCR[k] += sw*f.cr[k]; ws.sumSCI[k] += sw*f.ci[k]
                    }
                }
            }
            if m > 0 {
                for j in max(0, m-3)..<m {
                    let f = ring[slot(j, ringCount: ringCount)]
                    guard f.valid else { continue }
                    let pw = Double(4 - (m - j))
                    pastWeight += pw
                    for k in 0..<bins { ws.pastP[k] += pw*(f.a[k] + f.b[k]) }
                }
            }
            var flux = 0.0, amplitude = 0.0
            for k in 0..<bins {
                ws.longCov[k] = StereoCovariance(ll: ws.sumA[k], rr: ws.sumB[k],
                                                 crossReal: ws.sumCR[k], crossImag: ws.sumCI[k])
                ws.shortCov[k] = StereoCovariance(ll: ws.sumSA[k], rr: ws.sumSB[k],
                                                  crossReal: ws.sumSCR[k], crossImag: ws.sumSCI[k])
                let current = (ws.currentA[k] + ws.currentB[k]).squareRoot()
                let prev = pastWeight > 0 ? (ws.pastP[k]/pastWeight).squareRoot() : 0
                amplitude += current
                flux += max(0, current - prev)
                ws.outLr[k] = ws.inLr[k]; ws.outLi[k] = ws.inLi[k]
                ws.outRr[k] = ws.inRr[k]; ws.outRi[k] = ws.inRi[k]
            }
            let ratio = amplitude > 1e-15 ? flux/amplitude : 0
            let t = min(1, max(0, (ratio - 0.16)/0.46))
            let onset = t*t*(3 - 2*t)
            guard body(m, onset, ws) else { return false }

            if let (primaryLeft, primaryRight, _, _) = output {
                for k in 1..<(n/2) {
                    ws.outLr[n-k] = ws.outLr[k]; ws.outLi[n-k] = -ws.outLi[k]
                    ws.outRr[n-k] = ws.outRr[k]; ws.outRi[n-k] = -ws.outRi[k]
                }
                ws.outLi[0] = 0; ws.outRi[0] = 0; ws.outLi[n/2] = 0; ws.outRi[n/2] = 0
                ws.outLr.withUnsafeMutableBufferPointer { r in
                    ws.outLi.withUnsafeMutableBufferPointer { im in
                        var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                        vDSP_fft_zipD(setup, &s, 1, log2Size, FFTDirection(FFT_INVERSE))
                    }
                }
                ws.outRr.withUnsafeMutableBufferPointer { r in
                    ws.outRi.withUnsafeMutableBufferPointer { im in
                        var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                        vDSP_fft_zipD(setup, &s, 1, log2Size, FFTDirection(FFT_INVERSE))
                    }
                }
                for i in 0..<n {
                    let idx = start + i
                    if outSpan.contains(idx) {
                        let scale = window[i] / (Double(n) * normalization[idx % h])
                        primaryLeft[idx] += Float(ws.outLr[i] * scale)
                        primaryRight[idx] += Float(ws.outRr[i] * scale)
                    }
                }
            }
            let next = m + r + 1
            if next < total {
                loadFrameCov(ring[slot(next, ringCount: ringCount)],
                             start: firstStart + next*h, left: left, right: right,
                             count: frameCount, ws: ws)
            }
        }
        guard let (primaryLeft, primaryRight, ambientLeft, ambientRight) = output else { return true }
        for i in outSpan {
            if !primaryLeft[i].isFinite { primaryLeft[i] = 0 }
            if !primaryRight[i].isFinite { primaryRight[i] = 0 }
            ambientLeft[i] = left[i] - primaryLeft[i]
            ambientRight[i] = right[i] - primaryRight[i]
        }
        return true
    }
}

private extension Range where Bound == Int {
    func clamped(to bounds: Range<Int>) -> Range<Int> {
        let lo = Swift.max(lowerBound, bounds.lowerBound)
        let hi = Swift.min(upperBound, bounds.upperBound)
        return lo < hi ? lo..<hi : bounds.lowerBound..<bounds.lowerBound
    }
}
