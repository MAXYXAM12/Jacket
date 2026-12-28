import Foundation

/// E4 (`pa-posterior-v2`): unified five-class spatial posterior Wiener model.
///
/// Classes: `L`, `C`, `R`, `A_near` (coherent side/nearby ambient reflections),
/// `A_diff` (isotropic diffuse field). Spatial templates start from directional
/// vectors and the learned low-coherence ambient prior `B(f)`, then are refined
/// once by posterior-weighted covariance statistics with a data-support adaptive
/// anchor (more support -> weaker anchor). Per-bin class powers come from
/// non-negative convex covariance EM; class power shares are then shrunk with
/// Dirichlet pseudo-counts toward a wide-window temporal prior modulated by bass,
/// attack and center protections. Matrix Wiener gain yields primary and ambient
/// is `input - primary`, so complementarity holds per bin and per sample.
public final class PosteriorPrimaryAmbientProcessor {
    public static let classCount = 5
    public static let leftIndex = 0, centerIndex = 1, rightIndex = 2, nearIndex = 3, diffuseIndex = 4

    private let rate: Double
    private let transientProtection: Double
    private let bassProtection: Double
    private let imagePreservation: Double
    private let statisticalShrinkage: Double
    private let stabilizeCenter: Bool
    private let ambientLearning: Double
    private let priorBlend: Double
    private let externalAmbientPrior: [StereoCovariance]?
    private let stateSpacePrior: Bool
    private let longEffectiveCount: Double
    private let shortEffectiveCount: Double

    var auditEvidence: SpatialAudit.Evidence? = nil

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, ambientLearning: Double = 0.9,
                 imagePreservation: Double = 0.35, statisticalShrinkage: Double = 0.65,
                 stabilizeCenter: Bool = false, stateSpacePrior: Bool = false,
                 externalAmbientPrior: [StereoCovariance]? = nil, priorBlend: Double = 0) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.rate = sampleRate
        self.transientProtection = transientProtection.isFinite ? min(1, max(0, transientProtection)) : 0
        self.bassProtection = bassProtection.isFinite ? min(1, max(0, bassProtection)) : 0
        self.ambientLearning = ambientLearning.isFinite ? min(1, max(0, ambientLearning)) : 0.9
        self.imagePreservation = imagePreservation.isFinite ? min(1, max(0, imagePreservation)) : 0.35
        self.statisticalShrinkage = statisticalShrinkage.isFinite ? min(1, max(0, statisticalShrinkage)) : 0.65
        self.stabilizeCenter = stabilizeCenter
        self.stateSpacePrior = stateSpacePrior
        self.externalAmbientPrior = externalAmbientPrior
        self.priorBlend = externalAmbientPrior != nil && priorBlend.isFinite ? min(1, max(0, priorBlend)) : 0
        let n = ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate), h = n/4
        let r = max(2, min(12, Int((0.08*sampleRate/Double(h)).rounded())))
        let win = (0..<n).map { sqrt(0.5 - 0.5*cos(2 * .pi * Double($0)/Double(n))) }
        longEffectiveCount = SpatialMatrixMath.effectiveCount(weights: (-r...r).map { Double(r + 1 - abs($0)) }, n: n, h: h, window: win)
        let sr = min(r, 3)
        shortEffectiveCount = SpatialMatrixMath.effectiveCount(weights: (-sr...sr).map { Double(sr + 1 - abs($0)) }, n: n, h: h, window: win)
    }

    public static func initialPointTemplates() -> [StereoCovariance] {
        func dir(_ l: Double, _ r: Double, floor: Double) -> StereoCovariance {
            StereoCovariance(ll: l*l, rr: r*r, crossReal: l*r).regularizedTemplate(trace: 2, eigenFloor: floor)
        }
        return [
            dir(0.96, 0.28, floor: 0.14),  // L
            dir(1, 1, floor: 0.18),        // C
            dir(0.28, 0.96, floor: 0.14),  // R
            StereoCovariance(ll: 1, rr: 1), // near placeholder replaced per bin
            StereoCovariance(ll: 1, rr: 1)  // diffuse
        ]
    }

    public static func nearTemplate(from b: StereoCovariance) -> StereoCovariance {
        let baseMag = hypot(b.crossReal, b.crossImag)
        let targetMag = min(0.5*sqrt(max(1e-12, b.ll*b.rr)), baseMag*1.45)
        let scale = baseMag > 1e-12 ? targetMag/baseMag : 0
        return StereoCovariance(ll: b.ll, rr: b.rr,
                                crossReal: b.crossReal*scale, crossImag: b.crossImag*scale)
            .regularizedTemplate(trace: 2, eigenFloor: 0.32)
    }

    /// Non-negative convex variance fit for `X ≈ Σ v_j R_j` via multiplicative
    /// KL covariance updates (`v_j >= 0`, all matrices Hermitian PSD).
    public static func fitVariances(_ x: StereoCovariance, templates: [StereoCovariance],
                                    iterations: Int) -> [Double] {
        let count = templates.count
        let t = max(1e-20, x.trace)
        let xm = ComplexMatrix2(x)
        let rm = templates.map { ComplexMatrix2($0) }
        var v = [Double](repeating: t/(2*Double(count)), count: count)
        let load = max(1e-20, 1e-4*t)
        for _ in 0..<max(1, iterations) {
            var sm = ComplexMatrix2(Cplx(load), Cplx.zero, Cplx.zero, Cplx(load))
            for j in 0..<count where v[j] > 0 { sm = sm.plus(rm[j].scaled(v[j])) }
            guard let sinv = sm.inverted() else { break }
            let g = sinv.times(xm).times(sinv)
            for j in 0..<count {
                let num = SpatialMatrixMath.traceProduct(rm[j], g)
                let den = SpatialMatrixMath.traceProduct(rm[j], sinv)
                if den > 1e-20 && num.isFinite {
                    v[j] = min(t*2, max(0, v[j]*max(0, num/den)))
                }
            }
        }
        return v
    }

    /// Blend short and long local covariances using directional-locality
    /// heuristic (same role as v1's locality mix).
    static func localMixture(long: StereoCovariance, short: StereoCovariance) -> (mix: StereoCovariance, locality: Double) {
        let ln = long.normalized(), sn = short.normalized()
        let rise = max(0, sn.contrast - ln.contrast)
        let stability = StereoCovariance.smoothstep((sn.contrast - 0.72)/0.25)
        let locality = 0.65*stability*StereoCovariance.smoothstep((rise - 0.10)/0.35)
        return (ln.mixed(with: sn, amount: locality), locality)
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
        let bins = refCore.fftSize/2 + 1
        let initial = Self.initialPointTemplates()

        // Pass 1: posterior-weighted M-step covariance accumulation on every 3rd frame.
        var sumCov = [[StereoCovariance]](repeating: Array(repeating: StereoCovariance(ll: 0, rr: 0), count: bins), count: 5)
        var dominantCount = [Int](repeating: 0, count: 5)
        var frameCountUsed = 0
        var shareAcc = [Double](repeating: 0, count: 5)
        let refWs = refCore.makeWorkspace()
        var scratchP = [Float](repeating: 0, count: frameCount), scratchA = [Float](repeating: 0, count: frameCount)
        // Accumulate with four distinct scratch buffers (no aliasing).
        var scratchPR = [Float](repeating: 0, count: frameCount), scratchAR = [Float](repeating: 0, count: frameCount)
        scratchP.withUnsafeMutableBufferPointer { pl in
            scratchPR.withUnsafeMutableBufferPointer { pr in
                scratchA.withUnsafeMutableBufferPointer { al in
                    scratchAR.withUnsafeMutableBufferPointer { ar in
                        _ = refCore.process(left: left, right: right,
                            primaryLeft: pl.baseAddress!, primaryRight: pr.baseAddress!,
                            ambientLeft: al.baseAddress!, ambientRight: ar.baseAddress!,
                            frameCount: frameCount, workspace: refWs, isCancelled: isCancelled) { m, _, w in
                            guard m % 3 == 0 else { return true }
                            frameCountUsed += 1
                            for j in 0..<5 { shareAcc[j] = 0 }
                            for k in stride(from: 1, to: bins - 1, by: 3) {
                                var tm = initial
                                tm[3] = Self.nearTemplate(from: shapes[k])
                                let (mix, _) = Self.localMixture(long: w.longCov[k], short: w.shortCov[k])
                                guard mix.trace > 1e-16 else { continue }
                                let v = Self.fitVariances(mix, templates: tm, iterations: 2)
                                var sumV = 0.0; for j in 0..<5 { sumV += v[j] }
                                guard sumV > 1e-20 else { continue }
                                for j in 0..<5 {
                                    let g = v[j]/sumV
                                    shareAcc[j] += g
                                    // Posterior expected class covariance share: gamma_j * X
                                    sumCov[j][k] = sumCov[j][k] + mix*g
                                }
                            }
                            if let best = shareAcc.indices.max(by: { shareAcc[$0] < shareAcc[$1] }), shareAcc[best] > 0 {
                                dominantCount[best] += 1
                            }
                            return true
                        }
                    }
                }
            }
        }
        _ = frameCountUsed

        var perBinTemplates = [[StereoCovariance]](repeating: initial, count: bins)
        for k in 0..<bins {
            var t = initial
            for j in 0..<5 {
                let prior = j == 3 ? Self.nearTemplate(from: shapes[k]) : (j == 4 ? StereoCovariance(ll: 1, rr: 1) : initial[j])
                let floorE = j >= 3 ? 0.32 : 0.14
                let c = sumCov[j][k]
                if c.trace > 1e-18 {
                    // Data support: fraction of frames dominated by class j.
                    let supportRatio = Double(dominantCount[j])/Double(max(1, dominantCount.reduce(0, +)))
                    let anchor = min(0.8, max(0.05, 0.6*exp(-4*supportRatio) + 0.05))
                    let refined = c.normalized(trace: 2).regularizedTemplate(trace: 2, eigenFloor: floorE)
                    t[j] = prior.mixed(with: refined, amount: 1 - anchor).regularizedTemplate(trace: 2, eigenFloor: floorE)
                } else { t[j] = prior }
            }
            t[4] = StereoCovariance(ll: 1, rr: 1)
            perBinTemplates[k] = t
        }

        // Optional E7 state-space prior on broadband ambient share trajectory.
        let ssShare: [Double]? = stateSpacePrior ? buildStateSpaceShare(left: left, right: right, frameCount: frameCount) : nil

        let lanes = min(parallel && auditEvidence == nil ? 12 : 1,
                        max(1, ProcessInfo.processInfo.activeProcessorCount - 2),
                        max(1, frameCount/(refCore.hopSize*160)))
        let h = refCore.hopSize
        let laneStride = ((frameCount + h*lanes - 1)/(h*lanes))*h
        let failed = PrepareCancellation()
        let imgPres = imagePreservation, bassP = bassProtection, transP = transientProtection
        let shrink = statisticalShrinkage, stab = stabilizeCenter
        let lEff = longEffectiveCount, sEff = shortEffectiveCount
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
                        var templateCache = [StereoCovariance](repeating: StereoCovariance(ll: 1, rr: 1), count: 5)
                        for k in 1..<bins - 1 {
                            let (mix, locality) = Self.localMixture(long: w.longCov[k], short: w.shortCov[k])
                            guard mix.trace > 1e-18 else { continue }
                            let tm = perBinTemplates[k]
                            for j in 0..<5 { templateCache[j] = tm[j] }
                            let v = Self.fitVariances(mix, templates: templateCache, iterations: 3)
                            var sumV = 0.0; for j in 0..<5 { sumV += v[j] }
                            guard sumV > 1e-20 else { continue }
                            var gamma = [Double](repeating: 0, count: 5)
                            for j in 0..<5 { gamma[j] = v[j]/sumV }

                            // Wide-window temporal prior pi from long covariance.
                            var pv = Self.fitVariances(w.longCov[k], templates: templateCache, iterations: 2)
                            var pvSum = 0.0; for j in 0..<5 { pvSum += pv[j] }
                            if pvSum > 1e-20 { for j in 0..<5 { pv[j] /= pvSum } } else { pv = gamma }

                            // Modulate prior pi by bass / attack / center protections.
                            let freq = Double(k)*rate/Double(core.fftSize)
                            let bass = bassP*(1 - StereoCovariance.smoothstep((freq - 80)/140))
                            let attack = transP*onset
                            let ambFactor = max(0.05, (1 - bass)*(1 - 0.75*attack))
                            let pvAmb0 = max(1e-6, pv[3] + pv[4])
                            let nearFrac = min(1, max(0, pv[3]/pvAmb0))
                            let ambShare = min(0.995, max(0.005, pvAmb0*ambFactor))
                            let primScale = (1 - ambShare)/max(1e-6, pv[0] + pv[1] + pv[2])
                            for j in 0..<3 { pv[j] *= primScale }
                            pv[3] = ambShare*nearFrac; pv[4] = ambShare*(1 - nearFrac)
                            if stab {
                                pv[1] += 0.55*mix.centerWeight
                            }
                            if let ss = ssShare, !ss.isEmpty {
                                let idx = min(ss.count - 1, max(0, m))
                                let targetAmb = min(0.98, max(0.02, 0.75*(pv[3] + pv[4]) + 0.25*ss[idx]))
                                let curAmb = max(1e-6, pv[3] + pv[4])
                                pv[3] *= targetAmb/curAmb; pv[4] *= targetAmb/curAmb
                            }
                            let pSum = max(1e-12, pv[0] + pv[1] + pv[2] + pv[3] + pv[4])
                            for j in 0..<5 { pv[j] /= pSum }

                            // Dirichlet pseudo-count shrinkage.
                            let nEff = (1 - locality)*lEff + locality*sEff
                            let alpha = 0.8 + 6.0*shrink
                            var gt = [Double](repeating: 0, count: 5)
                            var gSum = 0.0
                            for j in 0..<5 {
                                gt[j] = (nEff*gamma[j] + alpha*pv[j])/(nEff + alpha)
                                gSum += gt[j]
                            }
                            let zeroMat = ComplexMatrix2(Cplx.zero, Cplx.zero, Cplx.zero, Cplx.zero)
                            var bMat = zeroMat, pMat = zeroMat
                            let totPower = max(1e-20, mix.trace)
                            for j in 0..<5 {
                                let wCov = totPower*gt[j]/(max(1e-12, gSum)*2)
                                if j >= 3 { bMat = bMat.plus(ComplexMatrix2(templateCache[j]).scaled(wCov)) }
                                else { pMat = pMat.plus(ComplexMatrix2(templateCache[j]).scaled(wCov)) }
                            }
                            guard let sInv = bMat.plus(pMat).inverted(load: totPower*1e-4) else { continue }
                            let gainP = pMat.times(sInv)
                            var (plr, pli, prr, pri) = gainP.apply(w.inLr[k], w.inLi[k], w.inRr[k], w.inRi[k])
                            if imgPres > 0 {
                                let inLp = w.inLr[k]*w.inLr[k] + w.inLi[k]*w.inLi[k]
                                let inRp = w.inRr[k]*w.inRr[k] + w.inRi[k]*w.inRi[k]
                                let outLp = plr*plr + pli*pli, outRp = prr*prr + pri*pri
                                if inLp + inRp > 1e-18 && outLp + outRp > 1e-20 {
                                    let rIn = sqrt(inLp/max(inRp, 1e-30)), rOut = sqrt(outLp/max(outRp, 1e-30))
                                    let adjust = pow(min(4, max(0.25, rIn/max(rOut, 1e-6))), 0.25*imgPres)
                                    let gL = min(1.25, max(0.8, sqrt(adjust))), gR = min(1.25, max(0.8, 1/sqrt(adjust)))
                                    plr *= gL; pli *= gL; prr *= gR; pri *= gR
                                }
                            }
                            w.outLr[k] = plr; w.outLi[k] = pli; w.outRr[k] = prr; w.outRi[k] = pri
                        }
                        w.outLr[0] = w.inLr[0]; w.outLi[0] = 0; w.outRr[0] = w.inRr[0]; w.outRi[0] = 0
                        w.outLr[core.fftSize/2] = w.inLr[core.fftSize/2]; w.outLi[core.fftSize/2] = 0
                        w.outRr[core.fftSize/2] = w.inRr[core.fftSize/2]; w.outRi[core.fftSize/2] = 0
                        return true
                    }
                    if !ok { failed.cancel() }
                }
            }
            return !failed.isCancelled && !cancelled()
        }
    }

    private func buildStateSpaceShare(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                      frameCount: Int) -> [Double]? {
        guard let core = SpatialSTFTCore(sampleRate: rate) else { return nil }
        let model = SpatialStateSpaceModel()
        var bands = [(lo: Double, hi: Double)]()
        for b in 0..<32 {
            bands.append((50*pow(18000/50, Double(b)/32), 50*pow(18000/50, Double(b + 1)/32)))
        }
        var hz = [Double](repeating: 0, count: core.fftSize/2 + 1)
        for k in hz.indices { hz[k] = Double(k)*rate/Double(core.fftSize) }
        var series = [[SpatialStateSpaceModel.Observation]](repeating: [], count: 32)
        let ws = core.makeWorkspace()
        var pL = [Float](repeating: 0, count: frameCount), pR = [Float](repeating: 0, count: frameCount)
        var aL = [Float](repeating: 0, count: frameCount), aR = [Float](repeating: 0, count: frameCount)
        pL.withUnsafeMutableBufferPointer { pl in
            pR.withUnsafeMutableBufferPointer { pr in
                aL.withUnsafeMutableBufferPointer { al in
                    aR.withUnsafeMutableBufferPointer { ar in
                        _ = core.process(left: left, right: right, primaryLeft: pl.baseAddress!, primaryRight: pr.baseAddress!,
                                         ambientLeft: al.baseAddress!, ambientRight: ar.baseAddress!,
                                         frameCount: frameCount, workspace: ws) { m, onset, w in
                            let obs = SpatialStateSpaceModel.observationsFrom(long: w.longCov, short: w.shortCov, hz: hz, bands: bands)
                            for b in 0..<32 {
                                series[b].append(SpatialStateSpaceModel.Observation(
                                    balance: obs[b].balance, coherence: obs[b].coherence,
                                    ambientShare: obs[b].ambientShare, onset: onset))
                            }
                            return true
                        }
                    }
                }
            }
        }
        guard let firstObs = series.first, !firstObs.isEmpty else { return nil }
        var trajectories = [SpatialStateSpaceModel.Trajectory]()
        for b in 0..<32 { trajectories.append(model.offlineSmooth(observations: series[b])) }
        return (0..<firstObs.count).map { t in
            var s = 0.0
            for b in 0..<32 { s += trajectories[b].estimates[t].ambientShare }
            return s/32
        }
    }
}

extension SpatialStateSpaceModel {
    static func observationsFrom(long: [StereoCovariance], short: [StereoCovariance],
                                 hz: [Double], bands: [(lo: Double, hi: Double)]) -> [Observation] {
        bands.map { band in
            var aL = 0.0, aR = 0.0, cr = 0.0, ci = 0.0
            for k in long.indices where hz[k] >= band.lo && hz[k] < band.hi {
                aL += short[k].ll; aR += short[k].rr
                cr += short[k].crossReal; ci += short[k].crossImag
            }
            let tr = aL + aR
            guard tr > 1e-15 else { return Observation(balance: 0, coherence: 0, ambientShare: 0.3) }
            let rho = min(1, hypot(cr, ci)/sqrt(max(1e-20, aL*aR)))
            return Observation(balance: (aL - aR)/tr, coherence: rho, ambientShare: min(1, max(0, (1 - rho)/0.85)))
        }
    }
}
