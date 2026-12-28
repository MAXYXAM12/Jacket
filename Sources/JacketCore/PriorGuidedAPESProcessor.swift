import Foundation

/// Jacket's prior-constrained phase estimator with a covariance-Wiener fallback.
/// Minimize uᴴ R⁻¹ u / (uᴴ u), u = [1, k exp(iθ)]. Without the denominator,
/// swapping L/R changes the cost by 1/k². At the optimal phase this is a
/// constrained Rayleigh quotient. Clamp the dominant eigenvector's R/L ratio
/// to the learned interval. If that lies on the primary axis, use Wiener.
public final class PriorGuidedAPESProcessor {
    public struct MinimumResult: Equatable, Sendable {
        public var k: Double
        public var theta: Double
        public var q: Cplx
        public var value: Double
    }

    private let rate: Double
    private let transientProtection: Double
    private let bassProtection: Double
    private let ambientLearning: Double
    private let imagePreservation: Double
    private let statisticalShrinkage: Double
    private let stabilizeCenter: Bool
    private let priorTrust: Double
    private let priorBlend: Double
    private let externalAmbientPrior: [StereoCovariance]?
    private let stateSpacePrior: Bool

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, ambientLearning: Double = 0.9,
                 imagePreservation: Double = 0, statisticalShrinkage: Double = 0.65, stabilizeCenter: Bool = false,
                 priorTrust: Double = 0.65, stateSpacePrior: Bool = false,
                 externalAmbientPrior: [StereoCovariance]? = nil, priorBlend: Double = 0) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.rate = sampleRate
        self.transientProtection = transientProtection.isFinite ? min(1, max(0, transientProtection)) : 0
        self.bassProtection = bassProtection.isFinite ? min(1, max(0, bassProtection)) : 0
        self.ambientLearning = ambientLearning.isFinite ? min(1, max(0, ambientLearning)) : 0.9
        self.imagePreservation = imagePreservation.isFinite ? min(1, max(0, imagePreservation)) : 0
        self.statisticalShrinkage = statisticalShrinkage.isFinite ? min(1, max(0, statisticalShrinkage)) : 0.65
        self.stabilizeCenter = stabilizeCenter
        self.priorTrust = priorTrust.isFinite ? min(1, max(0, priorTrust)) : 0.65
        self.stateSpacePrior = stateSpacePrior
        self.externalAmbientPrior = externalAmbientPrior
        self.priorBlend = externalAmbientPrior != nil && priorBlend.isFinite ? min(1, max(0, priorBlend)) : 0
    }

    @inline(__always)
    private static func axisRatio(_ x: StereoCovariance, magnitude: Double) -> Double {
        let d = (x.ll - x.rr)*0.5
        if magnitude == 0 { return d > 0 ? 0 : (d < 0 ? .infinity : 1) }
        let radius = hypot(d, magnitude)
        // Select the form without catastrophic cancellation near hard pans.
        return d >= 0 ? magnitude/(radius + d) : (radius - d)/magnitude
    }

    /// Reference evaluation of the unit-norm objective used by the fast path.
    public static func analyticMinimum(rx: StereoCovariance, kLo: Double, kHi: Double) -> MinimumResult? {
        guard rx.trace > 1e-20, kLo.isFinite, kHi.isFinite, min(kLo,kHi) > 0 else { return nil }
        let xn = rx.normalized(trace: 2)
        guard let m = ComplexMatrix2.hermitianInverse(xn, load: xn.trace*1e-4) else { return nil }
        let mag = hypot(xn.crossReal, xn.crossImag)
        let k = min(max(kLo,kHi), max(min(kLo,kHi), axisRatio(xn, magnitude: mag)))
        let q = mag > 0 ? Cplx(xn.crossReal, -xn.crossImag)*(k/mag) : Cplx(k)
        let mu = m.apply(1, 0, q.re, q.im)
        let value = (mu.0 + (q.conj*Cplx(mu.2, mu.3)).re)/(1 + k*k)
        return MinimumResult(k: k, theta: atan2(q.im, q.re), q: q, value: value)
    }

    /// Relaxation interval for ambient R/L magnitude ratio `k_prior` given prior
    /// trust and local prior coherence.
    public static func relaxedInterval(ambient: StereoCovariance, priorTrust: Double)
        -> (kPrior: Double, lo: Double, hi: Double, trust: Double) {
        let kPrior = sqrt(max(1e-6, ambient.rr)/max(1e-6, ambient.ll))
        // Coherence of the learned prior itself increases confidence moderately.
        let coherenceBonus = 0.15*min(1, ambient.coherence/0.35)
        let trust = min(1, max(0.05, priorTrust + coherenceBonus))
        let tolDb = 5.5*(1 - trust) + 0.75 // ~±0.75..5.5 dB relaxation window
        let factor = pow(10, tolDb/20)
        return (kPrior, kPrior/factor, kPrior*factor, trust)
    }

    // Minimize the inverse-covariance quadratic for a UNIT vector. For the
    // optimal phase both components are real in the phase-aligned frame.
    // The positive optimum is the dominant eigenvector ratio clamped to
    // the prior interval. Swapping channels inverts both ratio and bounds.
    @inline(__always)
    private static func estimate(_ mix: StereoCovariance,
                                 prior: (kPrior: Double, lo: Double, hi: Double, trust: Double),
                                 left: Cplx, right: Cplx, fallback: (Cplx, Cplx),
                                 weight: Double) -> (Cplx, Cplx) {
        let mag = hypot(mix.crossReal, mix.crossImag)
        guard mag > 1e-10 else { return fallback }
        let ratio = axisRatio(mix, magnitude: mag)
        let k = min(prior.hi, max(prior.lo, ratio))
        let sinAngle = abs(k-ratio)/sqrt((1 + k*k)*(1 + ratio*ratio))
        guard sinAngle > 0.14 else { return fallback }
        let phase = Cplx(mix.crossReal/mag, -mix.crossImag/mag)
        // MVDR in this basis. The inverse determinant cancels in the quotient.
        let load = 1e-4*mix.trace
        let l = mix.rr + load - mag*k, r = (mix.ll + load)*k - mag
        let den = l + k*r
        guard den > 1e-12 else { return fallback }
        let a = (left*l + (phase.conj*right)*r)*(1/den)
        let b = (phase*a)*k
        let sep = StereoCovariance.smoothstep((sinAngle - 0.14)/0.28)
        let w = min(1, weight * sep * prior.trust * StereoCovariance.smoothstep(mix.coherence/0.12))
        return (fallback.0 + (a-fallback.0)*w, fallback.1 + (b-fallback.1)*w)
    }

    private func learnedShapes(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                               frameCount: Int, isCancelled: () -> Bool) -> [StereoCovariance]? {
        guard let base = ModelPrimaryAmbientProcessor(sampleRate: rate,
                transientProtection: transientProtection, bassProtection: bassProtection,
                ambientLearning: ambientLearning, imagePreservation: imagePreservation) else { return nil }
        guard var shapes = base.learnedAmbientShapes(left: left, right: right, frameCount: frameCount, isCancelled: isCancelled) else { return nil }
        if let ext = externalAmbientPrior, ext.count == shapes.count, priorBlend > 0 {
            shapes = (0..<shapes.count).map {
                shapes[$0].mixed(with: ext[$0].normalized(trace: 2), amount: priorBlend).regularizedAmbient()
            }
        }
        return shapes
    }

    @discardableResult
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, parallel: Bool = true, isCancelled: () -> Bool = { false }) -> Bool {
        guard frameCount > 0 else { return true }
        guard let shapes = learnedShapes(left: left, right: right, frameCount: frameCount, isCancelled: isCancelled) else { return false }
        guard let refCore = SpatialSTFTCore(sampleRate: rate) else { return false }
        let h = refCore.hopSize, bins = refCore.fftSize/2 + 1, n = refCore.fftSize

        // Optional state-space smoothed coherence multiplier per frame for fallback weight.
        let ssScale = stateSpacePrior ? buildStateSpaceScale(left: left, right: right, frameCount: frameCount, cancelled: isCancelled) : []
        guard !isCancelled() else { return false }

        let lanes = min(parallel ? 12 : 1, max(1, ProcessInfo.processInfo.activeProcessorCount - 2),
                        max(1, frameCount/(h*160)))
        let laneStride = ((frameCount + h*lanes - 1)/(h*lanes))*h
        let failed = PrepareCancellation()
        let transP = transientProtection, bassP = bassProtection, stab = stabilizeCenter
        let shrink = statisticalShrinkage, preserve = imagePreservation
        let intervals = shapes.map { Self.relaxedInterval(ambient: $0, priorTrust: priorTrust) }
        let rate = self.rate

        return withoutActuallyEscaping(isCancelled) { cancelled in
            DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                if cancelled() { failed.cancel(); return }
                let lo = lane*laneStride, hi = min(frameCount, lo + laneStride)
                guard lo < hi else { return }
                autoreleasepool {
                    guard let core = SpatialSTFTCore(sampleRate: rate) else { failed.cancel(); return }
                    let ws = core.makeWorkspace()
                    let ok = core.process(left: left, right: right,
                        primaryLeft: primaryLeft, primaryRight: primaryRight,
                        ambientLeft: ambientLeft, ambientRight: ambientRight,
                        frameCount: frameCount, span: lo..<hi, workspace: ws,
                        isCancelled: { failed.isCancelled || cancelled() }) { m, onset, w in
                        let scale = ssScale.isEmpty ? 1 : ssScale[min(ssScale.count - 1, max(0, m))]
                        for k in 1..<bins - 1 {
                            let xSpecL = w.inLr[k], xSpecLI = w.inLi[k], xSpecR = w.inRr[k], xSpecRI = w.inRi[k]
                            let (mix, locality) = PosteriorPrimaryAmbientProcessor.localMixture(long: w.longCov[k], short: w.shortCov[k])
                            let shape = shapes[k]
                            let filter = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shape, imagePreservation: preserve)
                            let freq = Double(k)*rate/Double(core.fftSize)
                            let bass = bassP*(1 - StereoCovariance.smoothstep((freq - 80)/140))
                            // Attack protection from local onset and directional contrast.
                            let attack = transP*onset*(1 - mix.contrast*0.5)
                            let keep = 1 - (1 - bass)*(1 - attack)*(1 - (stab ? mix.centerWeight : 0))
                            let effN = ((1 - locality)*9.0 + locality*4.0)
                            let confidence = filter.foregroundConfidence(effectiveSamples: effN, strength: shrink)
                            let pc = filter.apply(lr: xSpecL, li: xSpecLI, rr: xSpecR, ri: xSpecRI, preserve: keep, confidence: confidence)
                            // Covariance-filter ambient residual `a_cov = x - p_cov`.
                            let acL = Cplx(xSpecL - pc.0, xSpecLI - pc.1)
                            let acR = Cplx(xSpecR - pc.2, xSpecRI - pc.3)

                            var amb = (acL, acR)
                            if preserve < 1, keep < 0.985, freq > 60, freq < 18000 {
                                let prior = intervals[k]
                                amb = Self.estimate(mix, prior: prior, left: Cplx(xSpecL, xSpecLI), right: Cplx(xSpecR, xSpecRI),
                                                    fallback: amb, weight: (1 - keep)*(1 - preserve)*scale)
                            }
                            let pL = Cplx(xSpecL, xSpecLI) - amb.0, pR = Cplx(xSpecR, xSpecRI) - amb.1
                            w.outLr[k] = pL.re; w.outLi[k] = pL.im
                            w.outRr[k] = pR.re; w.outRi[k] = pR.im
                        }
                        w.outLr[0] = w.inLr[0]; w.outLi[0] = 0; w.outRr[0] = w.inRr[0]; w.outRi[0] = 0
                        w.outLr[n/2] = w.inLr[n/2]; w.outLi[n/2] = 0
                        w.outRr[n/2] = w.inRr[n/2]; w.outRi[n/2] = 0
                        return true
                    }
                    if !ok { failed.cancel() }
                }
            }
            return !failed.isCancelled && !cancelled()
        }
    }

    private func buildStateSpaceScale(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                      frameCount: Int, cancelled: () -> Bool) -> [Double] {
        guard let core = SpatialSTFTCore(sampleRate: rate) else { return [] }
        let model = SpatialStateSpaceModel()
        let ws = core.makeWorkspace()
        var obs = [SpatialStateSpaceModel.Observation]()
        let complete = core.observe(left: left, right: right, frameCount: frameCount,
                                    workspace: ws, isCancelled: cancelled) { _, onset, w in
            var lSum = 0.0, rSum = 0.0, cr = 0.0, ci = 0.0
            for k in 1..<(core.fftSize/4) {
                lSum += w.shortCov[k].ll; rSum += w.shortCov[k].rr
                cr += w.shortCov[k].crossReal; ci += w.shortCov[k].crossImag
            }
            let tr = lSum + rSum
            let rho = tr > 1e-15 ? min(1, hypot(cr, ci)/sqrt(max(1e-20, lSum*rSum))) : 0
            obs.append(SpatialStateSpaceModel.Observation(
                balance: tr > 1e-15 ? (lSum - rSum)/tr : 0, coherence: rho,
                ambientShare: min(1, max(0, (1 - rho)/0.85)), onset: onset))
            return true
        }
        guard complete, !cancelled() else { return [] }
        guard !obs.isEmpty else { return [] }
        let smooth = model.offlineSmooth(observations: obs).estimates
        // Map coherence to a blend factor near 1 when smoothed coherence matches mean.
        let meanCoh = smooth.map(\.coherence).reduce(0, +)/Double(max(1, smooth.count))
        return smooth.map { e in min(1.15, max(0.85, 1 + 0.5*(e.coherence - meanCoh))) }
    }
}
