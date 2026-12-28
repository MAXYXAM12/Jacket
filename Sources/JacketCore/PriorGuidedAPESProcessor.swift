import Foundation

/// E5 (`pa-ase-prior-v1`): prior-relaxed analytic APES ambient extraction with
/// smooth covariance-Wiener fallback.
///
/// For ambient steering vector `u(q) = [1, q]^T`, `q = k e^{iθ}` and
/// `M = R_x^-1` (Hermitian, `cross = E[L conj(R)]` convention):
///   `D(k, θ) = u^H M u = m00 + m11 k² + 2 Re(m01 q)`
///            = `m00 + m11 k² + 2 k (m01.re cosθ - m01.im sinθ)`.
/// For fixed `k`, minimizing over `θ` gives `m01 q` negative real, i.e.
///   `q*(k) = -k * conj(m01) / |m01|`  (real part contribution `-2 k |m01|`),
/// and substituting back yields the convex parabola
///   `D_min(k) = m00.re + m11.re k² - 2 k |m01|`.
/// Its minimizer on the prior-relaxed interval `[k_lo, k_hi]` is therefore the
/// exact closed form `k* = clamp(|m01| / m11.re, k_lo, k_hi)` — no grid search.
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
    private let statisticalShrinkage: Double
    private let stabilizeCenter: Bool
    private let priorTrust: Double
    private let priorBlend: Double
    private let externalAmbientPrior: [StereoCovariance]?
    private let stateSpacePrior: Bool

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, ambientLearning: Double = 0.9,
                 statisticalShrinkage: Double = 0.65, stabilizeCenter: Bool = false,
                 priorTrust: Double = 0.65, stateSpacePrior: Bool = false,
                 externalAmbientPrior: [StereoCovariance]? = nil, priorBlend: Double = 0) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.rate = sampleRate
        self.transientProtection = transientProtection.isFinite ? min(1, max(0, transientProtection)) : 0
        self.bassProtection = bassProtection.isFinite ? min(1, max(0, bassProtection)) : 0
        self.ambientLearning = ambientLearning.isFinite ? min(1, max(0, ambientLearning)) : 0.9
        self.statisticalShrinkage = statisticalShrinkage.isFinite ? min(1, max(0, statisticalShrinkage)) : 0.65
        self.stabilizeCenter = stabilizeCenter
        self.priorTrust = priorTrust.isFinite ? min(1, max(0, priorTrust)) : 0.65
        self.stateSpacePrior = stateSpacePrior
        self.externalAmbientPrior = externalAmbientPrior
        self.priorBlend = externalAmbientPrior != nil && priorBlend.isFinite ? min(1, max(0, priorBlend)) : 0
    }

    /// Exact analytic minimizer of `u^H M u` over `q = k e^{iθ}` with
    /// `k ∈ [kLo, kHi]`, `0 < kLo <= kHi`. Also evaluates `D` directly from the
    /// matrix to guarantee self-consistency.
    public static func analyticMinimum(rx: StereoCovariance, kLo: Double, kHi: Double) -> MinimumResult? {
        guard rx.trace > 1e-20 else { return nil }
        let xn = rx.normalized(trace: 2)
        guard let m = ComplexMatrix2.hermitianInverse(xn, load: max(1e-6, xn.trace*1e-4)) else { return nil }
        let m00 = m.m00.re, m11 = m.m11.re, absM01 = m.m01.abs
        let lo = max(1e-4, min(kLo, kHi)), hi = max(lo, max(kLo, kHi))
        let unconstrained = m11 > 1e-20 ? absM01/m11 : lo
        let k = min(hi, max(lo, unconstrained))
        let q: Cplx = absM01 > 1e-20 ? m.m01.conj*(-k/absM01) : Cplx(k)
        let theta = atan2(q.im, q.re)
        // Direct quadratic form u^H M u with u = [1, q].
        let mu = m.apply(1, 0, q.re, q.im)
        let quad = (Cplx(1).conj*Cplx(mu.0, mu.1) + q.conj*Cplx(mu.2, mu.3)).re
        _ = m00; _ = m11
        return MinimumResult(k: k, theta: theta, q: q, value: quad)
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

    private func learnedShapes(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                               frameCount: Int, isCancelled: () -> Bool) -> [StereoCovariance]? {
        guard let base = ModelPrimaryAmbientProcessor(sampleRate: rate,
                transientProtection: transientProtection, bassProtection: bassProtection,
                ambientLearning: ambientLearning, imagePreservation: 0.35) else { return nil }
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
        var ssScale: [Double]? = nil
        if stateSpacePrior {
            ssScale = buildStateSpaceScale(left: left, right: right, frameCount: frameCount)
        }

        let lanes = min(parallel ? 12 : 1, max(1, ProcessInfo.processInfo.activeProcessorCount - 2),
                        max(1, frameCount/(h*160)))
        let laneStride = ((frameCount + h*lanes - 1)/(h*lanes))*h
        let failed = PrepareCancellation()
        let transP = transientProtection, bassP = bassProtection, stab = stabilizeCenter
        let shrink = statisticalShrinkage, pTrust = priorTrust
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
                        for k in 1..<bins - 1 {
                            let xSpecL = w.inLr[k], xSpecLI = w.inLi[k], xSpecR = w.inRr[k], xSpecRI = w.inRi[k]
                            let (mix, locality) = PosteriorPrimaryAmbientProcessor.localMixture(long: w.longCov[k], short: w.shortCov[k])
                            let shape = shapes[k]
                            let filter = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shape, imagePreservation: 0)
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
                            if keep < 0.985, freq > 60, freq < 18000 {
                                let interval = Self.relaxedInterval(ambient: shape, priorTrust: pTrust)
                                if let best = Self.analyticMinimum(rx: mix, kLo: interval.lo, kHi: interval.hi) {
                                    // MVDR/APES distortionless weights `w = M u / (u^H M u)`.
                                    let xn = mix.normalized(trace: 2)
                                    if let mInv = ComplexMatrix2.hermitianInverse(xn, load: max(1e-6, xn.trace*1e-4)) {
                                        let u = (Cplx(1), best.q)
                                        let mu = mInv.apply(1, 0, best.q.re, best.q.im)
                                        let denom = (Cplx(1)*Cplx(mu.0, mu.1) + u.1.conj*Cplx(mu.2, mu.3)).re
                                        if denom > 1e-12 {
                                            // w^H x = (u^H M x) / denom; ambient stereo = u * (w^H x).
                                            let vx = mInv.apply(xSpecL, xSpecLI, xSpecR, xSpecRI)
                                            let num = Cplx(vx.0, vx.1) + u.1.conj*Cplx(vx.2, vx.3)
                                            let sEnv = num*(1/denom)
                                            let aA = (u.0*sEnv, u.1*sEnv)
                                            // Primary steering from dominant eigenvector of mixture covariance.
                                            let (v0, v1) = SpatialMatrixMath.dominantEigenvector(mix)
                                            // Complex division v1 / v0: (v1 * v0.conj) / |v0|².
                                            let qPrim = v0.norm > 1e-20 ? (v1*v0.conj)*(1/v0.norm) : Cplx.zero
                                            let uNorm = sqrt(1 + best.q.norm)
                                            let pNorm = sqrt(1 + qPrim.norm)
                                            // sin(angle between steering vectors) in C^2.
                                            let detAB = (u.1 - qPrim).abs
                                            let sinAngle = min(1, detAB/(uNorm*pNorm))
                                            let separability = StereoCovariance.smoothstep((sinAngle - 0.14)/0.28)
                                            // APES concentration gain relative to unsteered vector [1, kPrior]:
                                            let qRef = interval.kPrior
                                            let muRef = mInv.apply(1, 0, qRef, 0)
                                            let refVal = max(1e-12, (Cplx(muRef.0, muRef.1) + Cplx(qRef)*Cplx(muRef.2, muRef.3)).re)
                                            let concentration = min(2, max(0.5, refVal/max(denom, 1e-12)))
                                            let concentrationScore = StereoCovariance.smoothstep((concentration - 0.98)/0.35)
                                            let trustGate = (0.35 + 0.65*interval.trust)*separability*(0.4 + 0.6*concentrationScore)*(1 - keep)
                                            let wApes = min(1, max(0, trustGate))
                                            amb = (acL*(1 - wApes) + aA.0*wApes, acR*(1 - wApes) + aA.1*wApes)
                                        }
                                    }
                                }
                            }
                            if let scale = ssScale, !scale.isEmpty {
                                // E7 smoothed state nudges ambient trust on uncertain bins.
                                let idx = min(scale.count - 1, max(0, m))
                                let s = scale[idx]
                                amb.0 = amb.0*s + acL*(1 - s)
                                amb.1 = amb.1*s + acR*(1 - s)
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
                                      frameCount: Int) -> [Double] {
        guard let core = SpatialSTFTCore(sampleRate: rate) else { return [] }
        let model = SpatialStateSpaceModel()
        let ws = core.makeWorkspace()
        var obs = [SpatialStateSpaceModel.Observation]()
        var pL = [Float](repeating: 0, count: frameCount), pR = [Float](repeating: 0, count: frameCount)
        var aL = [Float](repeating: 0, count: frameCount), aR = [Float](repeating: 0, count: frameCount)
        pL.withUnsafeMutableBufferPointer { pl in
            pR.withUnsafeMutableBufferPointer { pr in
                aL.withUnsafeMutableBufferPointer { al in
                    aR.withUnsafeMutableBufferPointer { ar in
                        _ = core.process(left: left, right: right, primaryLeft: pl.baseAddress!, primaryRight: pr.baseAddress!,
                                         ambientLeft: al.baseAddress!, ambientRight: ar.baseAddress!,
                                         frameCount: frameCount, workspace: ws) { _, onset, w in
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
                    }
                }
            }
        }
        guard !obs.isEmpty else { return [] }
        let smooth = model.offlineSmooth(observations: obs).estimates
        // Map coherence to a blend factor near 1 when smoothed coherence matches mean.
        let meanCoh = smooth.map(\.coherence).reduce(0, +)/Double(max(1, smooth.count))
        return smooth.map { e in min(1.15, max(0.85, 1 + 0.5*(e.coherence - meanCoh))) }
    }
}
