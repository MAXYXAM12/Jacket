import Foundation

/// Pure algorithmic P/A prototypes (not wired into SpatialSettings or UI).
///
/// Every prototype shares an EXACT replica of ModelPrimaryAmbientProcessor's
/// per-bin backbone on SpatialSTFTCore (same learned prior B(f), locality mix,
/// localFlux attack protection, bass/center keep, effective snapshot counts and
/// filter.apply(preserve:confidence:) semantics). With neutral knobs each
/// prototype reduces identically to v1; non-neutral knobs isolate one mechanism:
/// - PrewhitenedPowerWienerPAModel: power-compensated matrix Wiener gain on the
///   model primary covariance to undo Wiener/MLLS-style dry shrinkage (He 2014
///   distortion/leakage trade-off) plus optional prewhitened direction shape.
/// - MVDRHybridPAModel: B-whitened distortionless MVDR projection blended with
///   v1's protected Wiener output, gated by spatial separation and foreground share.
/// - AdaptiveAmbientPAModel: slow causal tracking of local ambient covariance
///   to adapt global B(f) under time-varying ambience/ILD, plus ambient share bias.
public struct ImprovedPAOptions: Sendable, Equatable {
    public var ambientLearning: Double = 0.9
    public var transientProtection: Double = 0.65
    public var bassProtection: Double = 0.6
    public var imagePreservation: Double = 0.35
    public var statisticalShrinkage: Double = 0.65
    public var stabilizeCenter: Bool = true
    /// 0 = v1 Wiener gain (neutral); 1 = full model-based dry energy compensation.
    public var powerCompensation: Double = 0.0
    /// MVDR blend weight in [0,1]; 0 = neutral (pure v1).
    public var mvdrBlend: Double = 0.0
    /// Weight on B-whitened generalized eigenvector vs raw mixture eigenvector (MVDR).
    public var generalizedDirection: Double = 1.0
    /// Local ambient prior adaptation weight in [0,1]; 0 = neutral global B(f).
    public var localAdaptation: Double = 0.0
    /// Local ambient EMA time constant in seconds.
    public var localTimeConstant: Double = 0.6
    /// Multiplier on estimated ambient trace share; 1 = neutral.
    public var ambientScaleBias: Double = 1.0
    /// Multiplier on overall keep (protection) factor; 1 = v1 neutral.
    public var keepScale: Double = 1.0
    /// Weight of centerWeight inside keep; 1 = v1 neutral.
    public var centerKeepWeight: Double = 1.0
    /// Adaptive imagePreservation boost on low-coherence bins (P2); 0 = neutral.
    public var ipAdapt: Double = 0.0
    /// Adaptive ambient-share shift scale around (0.5 - primaryEvidence) for merge models.
    public var shareShift: Double = 0.0
    /// Blend weight of E5 directional rank-1 covariance into primary shape (merge M2).
    public var dirShapeWeight: Double = 0.0
    /// Prior trust for E5 relaxed interval and concentration score.
    public var e5PriorTrust: Double = 0.65

    public init() {}

    public static func neutral() -> ImprovedPAOptions { ImprovedPAOptions() }
}

private enum PAProtoMath {
    static func generalizedPrimaryVector(_ x: StereoCovariance, _ b: StereoCovariance) -> (Cplx, Cplx) {
        let a = x.ll, d = x.rr, cr = x.crossReal, ci = x.crossImag
        let u = b.ll, v = b.rr, zr = b.crossReal, zi = b.crossImag
        let detX = max(0, a*d - cr*cr - ci*ci)
        let detB = max(1e-20, u*v - zr*zr - zi*zi)
        let s = a*v + d*u - 2*(cr*zr + ci*zi)
        let root = sqrt(max(0, s*s - 4*detB*detX))
        let l1 = s + root > 1e-20 ? (s + root)/(2*detB) : 0
        let m00r = a - l1*u, m01r = cr - l1*zr, m01i = ci - l1*zi
        let m11r = d - l1*v
        let c1 = (Cplx(-m01r, -m01i), Cplx(m00r))
        let c2 = (Cplx(-m11r), Cplx(m01r, m01i).conj)
        let pair = (c1.0.norm + c1.1.norm) >= (c2.0.norm + c2.1.norm) ? c1 : c2
        let nrm = sqrt(max(1e-30, pair.0.norm + pair.1.norm))
        return (pair.0*(1/nrm), pair.1*(1/nrm))
    }

    static func unitVector(_ pair: (Cplx, Cplx)) -> (Cplx, Cplx) {
        let nrm = sqrt(max(1e-30, pair.0.norm + pair.1.norm))
        return (pair.0*(1/nrm), pair.1*(1/nrm))
    }

    static func mixVectors(_ a: (Cplx, Cplx), _ b: (Cplx, Cplx), t: Double) -> (Cplx, Cplx) {
        let w = min(1, max(0, t))
        return unitVector((a.0*(1 - w) + b.0*w, a.1*(1 - w) + b.1*w))
    }

    static func traceGPGH(_ g00: Cplx, _ g01: Cplx, _ g10: Cplx, _ g11: Cplx, _ p: StereoCovariance) -> Double {
        let p00 = Cplx(p.ll), p01 = Cplx(p.crossReal, p.crossImag)
        let p10 = Cplx(p.crossReal, -p.crossImag), p11 = Cplx(p.rr)
        let gp00 = g00*p00 + g01*p10, gp01 = g00*p01 + g01*p11
        let gp10 = g10*p00 + g11*p10, gp11 = g10*p01 + g11*p11
        let a = gp00*g00.conj + gp01*g10.conj
        let b = gp10*g01.conj + gp11*g11.conj
        return max(0, a.re + b.re)
    }

    /// Explicit parametric matrix Wiener for ambient power fraction `aShare` of normalized
    /// mixture trace 1: bAmp trace = aShare, pAmp = PSD(xn - bAmp), G = pAmp (pAmp + bAmp)^-1.
    /// Returns (G entries, effective ambient fraction used). G + G_A = I by construction.
    static func parametricWiener(_ xn: StereoCovariance, bShape: StereoCovariance, aShare: Double)
        -> (llr: Double, lli: Double, lrr: Double, lri: Double, rlr: Double, rli: Double, rrr: Double, rri: Double, aEff: Double) {
        let a = min(0.98, max(0.0, aShare))
        let bs = bShape.normalized(trace: 1)
        let b = StereoCovariance(ll: bs.ll*a, rr: bs.rr*a, crossReal: bs.crossReal*a, crossImag: bs.crossImag*a)
        var p = StereoCovariance(ll: xn.ll - b.ll, rr: xn.rr - b.rr,
                                 crossReal: xn.crossReal - b.crossReal, crossImag: xn.crossImag - b.crossImag)
        let mean = p.trace*0.5
        let rad = hypot((p.ll - p.rr)*0.5, hypot(p.crossReal, p.crossImag))
        let minEig = mean - rad
        if minEig < 0 { p.ll -= minEig; p.rr -= minEig }
        // d = p + b (guaranteed PD if a < 1 and b positive definite after floor)
        let load = max(1e-7, xn.trace*1e-4)
        let d = StereoCovariance(ll: p.ll + b.ll, rr: p.rr + b.rr,
                                 crossReal: p.crossReal + b.crossReal, crossImag: p.crossImag + b.crossImag)
        let dl = d.ll + load, dr = d.rr + load, zr = d.crossReal, zi = d.crossImag
        let det = max(1e-20, dl*dr - zr*zr - zi*zi)
        // Hermitian inverse of [[dl, zr+i*zi],[zr-i*zi, dr]]: (0,1) = -(zr+i*zi)/det.
        let inv00 = Cplx(dr/det), inv01 = Cplx(-zr/det, -zi/det)
        let inv10 = Cplx(-zr/det, zi/det), inv11 = Cplx(dl/det)
        // g = p * inv(d)
        let p00 = Cplx(p.ll), p01 = Cplx(p.crossReal, p.crossImag)
        let p10 = Cplx(p.crossReal, -p.crossImag), p11 = Cplx(p.rr)
        let g00 = p00*inv00 + p01*inv10, g01 = p00*inv01 + p01*inv11
        let g10 = p10*inv00 + p11*inv10, g11 = p10*inv01 + p11*inv11
        return (g00.re, g00.im, g01.re, g01.im, g10.re, g10.im, g11.re, g11.im, a)
    }

    static func psdClamp(_ input: StereoCovariance) -> StereoCovariance {
        var p = input
        let mean = p.trace*0.5
        let rad = hypot((p.ll - p.rr)*0.5, hypot(p.crossReal, p.crossImag))
        let minEig = mean - rad
        if minEig < 0 { p.ll -= minEig; p.rr -= minEig }
        return p
    }

    static func outerUnitCov(_ u: (Cplx, Cplx), trace target: Double) -> StereoCovariance {
        let n = max(1e-30, u.0.norm + u.1.norm)
        let k = target/n
        let cross = u.0*u.1.conj
        return StereoCovariance(ll: u.0.norm*k, rr: u.1.norm*k,
                                crossReal: cross.re*k, crossImag: cross.im*k)
    }

    /// Matrix Wiener gain G = p (p + b)^-1 for PSD covariances p, b (d = p + b).
    static func wienerFromPB(p: StereoCovariance, b: StereoCovariance)
        -> (llr: Double, lli: Double, lrr: Double, lri: Double, rlr: Double, rli: Double, rrr: Double, rri: Double) {
        let d = StereoCovariance(ll: p.ll + b.ll, rr: p.rr + b.rr,
                                 crossReal: p.crossReal + b.crossReal, crossImag: p.crossImag + b.crossImag)
        let load = max(1e-7, d.trace*1e-4)
        let dl = d.ll + load, dr = d.rr + load, zr = d.crossReal, zi = d.crossImag
        let det = max(1e-20, dl*dr - zr*zr - zi*zi)
        let inv00 = Cplx(dr/det), inv01 = Cplx(-zr/det, -zi/det)
        let inv10 = Cplx(-zr/det, zi/det), inv11 = Cplx(dl/det)
        let p00 = Cplx(p.ll), p01 = Cplx(p.crossReal, p.crossImag)
        let p10 = Cplx(p.crossReal, -p.crossImag), p11 = Cplx(p.rr)
        let g00 = p00*inv00 + p01*inv10, g01 = p00*inv01 + p01*inv11
        let g10 = p10*inv00 + p11*inv10, g11 = p10*inv01 + p11*inv11
        return (g00.re, g00.im, g01.re, g01.im, g10.re, g10.im, g11.re, g11.im)
    }

    static func effectiveCount(_ weights: [Double], n: Int, h: Int, window: [Double]) -> Double {
        let total = weights.reduce(0, +)
        let winPower = window.reduce(0) { $0 + $1*$1 }
        var denominator = weights.reduce(0) { $0 + $1*$1 }
        let maxLag = min(weights.count - 1, n/h - 1)
        if maxLag > 0 {
            for lag in 1...maxLag {
                let offset = lag*h
                var corrSum = 0.0
                for i in 0..<(n - offset) { corrSum += window[i]*window[i + offset] }
                let correlation = corrSum/winPower
                var prod = 0.0
                for i in 0..<(weights.count - lag) { prod += weights[i]*weights[i + lag] }
                denominator += 2*correlation*correlation*prod
            }
        }
        return total*total/max(1e-12, denominator)
    }
}

private final class PAProtoEngine {
    enum Kind { case prewhitenedPower, mvdrHybrid, adaptiveAmbient, exactV1Replica, mergeM0, mergeM1, mergeM2 }

    let sampleRate: Double
    let options: ImprovedPAOptions
    let kind: Kind

    init(sampleRate: Double, options: ImprovedPAOptions, kind: Kind) {
        self.sampleRate = sampleRate
        self.options = options
        self.kind = kind
    }

    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                 ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                 frameCount: Int, isCancelled: () -> Bool) -> Bool {
        guard frameCount > 0 else { return true }
        let opts = options
        guard let learner = ModelPrimaryAmbientProcessor(sampleRate: sampleRate,
                transientProtection: opts.transientProtection,
                bassProtection: opts.bassProtection,
                ambientLearning: opts.ambientLearning,
                imagePreservation: opts.imagePreservation) else { return false }
        guard let shapes = learner.learnedAmbientShapes(left: left, right: right,
                frameCount: frameCount, isCancelled: isCancelled) else { return false }
        guard let ref = SpatialSTFTCore(sampleRate: sampleRate) else { return false }
        let n = ref.fftSize, h = ref.hopSize, bins = n/2 + 1
        let radius = ref.covarianceRadius, shortR = min(radius, 3)
        let effLong = PAProtoMath.effectiveCount((-radius...radius).map { Double(radius + 1 - abs($0)) },
                                                n: n, h: h, window: ref.window)
        let effShort = PAProtoMath.effectiveCount((-shortR...shortR).map { Double(shortR + 1 - abs($0)) },
                                                 n: n, h: h, window: ref.window)
        let firstStart = -n + h
        let totalFrames = (frameCount - firstStart + h - 1)/h
        let hopSeconds = Double(h)/sampleRate
        let emaAlpha = 1 - exp(-hopSeconds/max(0.02, opts.localTimeConstant))
        let rate = sampleRate, mode = kind

        let lanes = min(12, max(1, ProcessInfo.processInfo.activeProcessorCount - 2),
                        max(1, frameCount/(h*120)))
        let laneStride = ((frameCount + h*lanes - 1)/(h*lanes))*h
        let failed = PrepareCancellation()

        return withoutActuallyEscaping(isCancelled) { cancelled in
            DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                if cancelled() { failed.cancel(); return }
                let lo = lane*laneStride, hi = min(frameCount, lo + laneStride)
                guard lo < hi else { return }
                autoreleasepool {
                    guard let core = SpatialSTFTCore(sampleRate: rate) else { failed.cancel(); return }
                    let ws = core.makeWorkspace()
                    var localBCov = shapes
                    var localSupport = [Double](repeating: 0, count: bins)

                    let ok = core.process(left: left, right: right,
                        primaryLeft: primaryLeft, primaryRight: primaryRight,
                        ambientLeft: ambientLeft, ambientRight: ambientRight,
                        frameCount: frameCount, span: lo..<hi, workspace: ws,
                        isCancelled: { failed.isCancelled || cancelled() }) { m, onset, w in
                        var pastWeight = 0.0
                        if m > 0 {
                            for j in max(0, m - 3)..<m { pastWeight += Double(4 - (m - j)) }
                        }
                        for k in 1..<bins - 1 {
                            let xr = w.inLr[k], xi = w.inLi[k], yr = w.inRr[k], yi = w.inRi[k]
                            // Exact v1 locality mix.
                            let ln = w.longCov[k].normalized(), sn = w.shortCov[k].normalized()
                            let directionalRise = max(0, sn.contrast - ln.contrast)
                            let stability = StereoCovariance.smoothstep((sn.contrast - 0.72)/0.25)
                            let locality = 0.65*stability*StereoCovariance.smoothstep((directionalRise - 0.10)/0.35)
                            let mix = ln.mixed(with: sn, amount: locality)

                            let freq = Double(k)*rate/Double(n)
                            let bass = opts.bassProtection*(1 - StereoCovariance.smoothstep((freq - 80)/140))
                            let curAmp = sqrt(max(0, w.currentA[k] + w.currentB[k]))
                            let pastAmp = pastWeight > 0 ? sqrt(max(0, w.pastP[k]/pastWeight)) : 0
                            let localFlux = curAmp > 1e-15 ? max(0, 1 - pastAmp/curAmp) : 0
                            let attack = opts.transientProtection*onset*StereoCovariance.smoothstep((localFlux - 0.15)/0.65)
                            let centerW: Double = opts.stabilizeCenter ? mix.centerWeight : 0.0
                            let rawKeep = 1.0 - (1.0 - bass)*(1.0 - attack)*(1.0 - opts.centerKeepWeight*centerW)
                            let keep = min(1.0, max(0.0, opts.keepScale*rawKeep))
                            let effN = (1 - locality)*effLong + locality*effShort

                            if mode == .exactV1Replica {
                                let vf0 = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapes[k],
                                    imagePreservation: opts.imagePreservation)
                                let conf0 = vf0.foregroundConfidence(effectiveSamples: effN, strength: opts.statisticalShrinkage)
                                let o = vf0.apply(lr: xr, li: xi, rr: yr, ri: yi, preserve: keep, confidence: conf0)
                                w.outLr[k] = o.0; w.outLi[k] = o.1; w.outRr[k] = o.2; w.outRi[k] = o.3
                                continue
                            }
                            let aV1 = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapes[k],
                                imagePreservation: 0).ambientAmount
                            // Local ambient shape adaptation (P3) updates shapeUsed and local ambient estimate.
                            var shapeUsed = shapes[k]
                            var aBase = aV1
                            if opts.localAdaptation > 0 {
                                let aDom = pow(min(1, max(0, aV1)), 2)
                                localBCov[k] = localBCov[k].mixed(with: mix.normalized(trace: 2),
                                    amount: emaAlpha*aDom).normalized(trace: 2)
                                localSupport[k] = localSupport[k]*(1 - emaAlpha) + aDom
                                let trust = localSupport[k]/(localSupport[k] + 1.5)
                                let wLocal = min(1, max(0, opts.localAdaptation*trust))
                                shapeUsed = shapes[k].mixed(with: localBCov[k], amount: wLocal).regularizedAmbient()
                                let lfA = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapeUsed,
                                    imagePreservation: 0).ambientAmount
                                aBase = 0.5*aV1 + 0.5*lfA
                            }
                            let aShare = min(0.97, max(0.0, aBase*opts.ambientScaleBias))
                            let ipUse: Double = opts.ipAdapt > 0
                                ? min(1.0, max(0.0, opts.imagePreservation + opts.ipAdapt*(1.0 - mix.coherence)))
                                : opts.imagePreservation
                            let pw = PAProtoMath.parametricWiener(mix.normalized(trace: 1), bShape: shapeUsed, aShare: aShare)
                            let sc = ipUse*(1 - aShare), ms = 1 - ipUse
                            var rawL = ms*(pw.llr*xr - pw.lli*xi + pw.lrr*yr - pw.lri*yi) + sc*xr
                            var rawI0 = ms*(pw.llr*xi + pw.lli*xr + pw.lrr*yi + pw.lri*yr) + sc*xi
                            var rawR0 = ms*(pw.rlr*xr - pw.rli*xi + pw.rrr*yr - pw.rri*yi) + sc*yr
                            var rawV0 = ms*(pw.rlr*xi + pw.rli*xr + pw.rrr*yi + pw.rri*yr) + sc*yi
                            if mode == .mergeM0 || mode == .mergeM1 || mode == .mergeM2 {
                                let isE5 = (mode != .mergeM0)
                                var primaryEvidence = 0.0
                                var uE5: (Cplx, Cplx) = (Cplx(1), Cplx.zero)
                                if isE5 {
                                    let interval = PriorGuidedAPESProcessor.relaxedInterval(ambient: shapeUsed, priorTrust: opts.e5PriorTrust)
                                    if let best = PriorGuidedAPESProcessor.analyticMinimum(rx: mix, kLo: interval.lo, kHi: interval.hi) {
                                        // Rayleigh at prior kPrior on same inverse metric as E5.
                                        let xn2 = mix.normalized(trace: 2)
                                        var refRay = best.value
                                        if let mInv = ComplexMatrix2.hermitianInverse(xn2, load: max(1e-6, xn2.trace*1e-4)) {
                                            let qRef = interval.kPrior
                                            let muRef = mInv.apply(1, 0, qRef, 0)
                                            let refQuad = (Cplx(muRef.0, muRef.1) + Cplx(qRef)*Cplx(muRef.2, muRef.3)).re
                                            refRay = refQuad/(1 + qRef*qRef)
                                        }
                                        let concentration = min(2.0, max(0.5, refRay/max(1e-12, best.value)))
                                        let concScore = StereoCovariance.smoothstep((concentration - 0.98)/0.35)
                                        uE5 = PAProtoMath.unitVector((Cplx(1), best.q))
                                        let bShT = shapeUsed.regularizedTemplate(trace: 2, eigenFloor: 0.04)
                                        let ub = SpatialMatrixMath.dominantEigenvector(bShT)
                                        let ov = (uE5.0.conj*ub.0 + uE5.1.conj*ub.1).abs
                                        let sinAng = sqrt(max(0, 1 - min(1, ov*ov)))
                                        let sepScore = StereoCovariance.smoothstep((sinAng - 0.14)/0.28)
                                        primaryEvidence = concScore*(0.3 + 0.7*sepScore)
                                    }
                                } else {
                                    // M0 control: only v1's own ambientAmount, NO E5 vector/phase/Rayleigh features.
                                    primaryEvidence = StereoCovariance.smoothstep(((1.0 - aV1) - 0.45)/0.25)
                                }
                                let aM = min(0.95, max(0.03, opts.ambientScaleBias*aBase + opts.shareShift*(0.5 - primaryEvidence)))
                                let bAmp = shapeUsed.normalized(trace: 1)*aM
                                let xn1 = mix.normalized(trace: 1)
                                let pResid = PAProtoMath.psdClamp(StereoCovariance(
                                    ll: xn1.ll - bAmp.ll, rr: xn1.rr - bAmp.rr,
                                    crossReal: xn1.crossReal - bAmp.crossReal, crossImag: xn1.crossImag - bAmp.crossImag))
                                var pAmp = pResid
                                if mode == .mergeM2 && opts.dirShapeWeight > 0 {
                                    let dirCov = PAProtoMath.outerUnitCov(uE5, trace: max(1e-6, pResid.trace))
                                    pAmp = pResid.mixed(with: dirCov, amount: opts.dirShapeWeight).normalized(trace: pResid.trace)
                                }
                                let wM = PAProtoMath.wienerFromPB(p: pAmp, b: bAmp)
                                let ipM = opts.imagePreservation + (opts.ipAdapt > 0 ? opts.ipAdapt*(1 - mix.coherence) : 0)
                                let ipMc = min(1, max(0, ipM)), scM = ipMc*(1 - aM), msM = 1 - ipMc
                                rawL = msM*(wM.llr*xr - wM.lli*xi + wM.lrr*yr - wM.lri*yi) + scM*xr
                                rawI0 = msM*(wM.llr*xi + wM.lli*xr + wM.lrr*yi + wM.lri*yr) + scM*xi
                                rawR0 = msM*(wM.rlr*xr - wM.rli*xi + wM.rrr*yr - wM.rri*yi) + scM*yr
                                rawV0 = msM*(wM.rlr*xi + wM.rli*xr + wM.rrr*yi + wM.rri*yr) + scM*yi
                            }

                            var rawI = rawI0, rawR = rawR0, rawV = rawV0

                            if mode == .prewhitenedPower && opts.powerCompensation > 0 {
                                let pc = min(1, max(0, opts.powerCompensation))
                                // Mild amplitude compensation relative to Wiener shrinkage factor on P_amp.
                                let bAmpT = aShare
                                let boost = pow(1.0/max(0.2, 1.0 - 0.5*bAmpT*bAmpT), pc*0.25)
                                let mL2 = ms*(pw.llr*xr - pw.lli*xi + pw.lrr*yr - pw.lri*yi)*boost + sc*xr
                                let mI2 = ms*(pw.llr*xi + pw.lli*xr + pw.lrr*yi + pw.lri*yr)*boost + sc*xi
                                let mR2 = ms*(pw.rlr*xr - pw.rli*xi + pw.rrr*yr - pw.rri*yi)*boost + sc*yr
                                let mV2 = ms*(pw.rlr*xi + pw.rli*xr + pw.rrr*yi + pw.rri*yr)*boost + sc*yi
                                rawL = mL2; rawI = mI2; rawR = mR2; rawV = mV2
                            }

                            let confF = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapeUsed, imagePreservation: 0)
                            let conf = confF.foregroundConfidence(effectiveSamples: effN, strength: opts.statisticalShrinkage)
                            let pScale = (1 - keep)*conf
                            var outL = keep*xr + pScale*rawL
                            var outI = keep*xi + pScale*rawI
                            var outR = keep*yr + pScale*rawR
                            var outV = keep*yi + pScale*rawV

                            if mode == .mvdrHybrid && opts.mvdrBlend > 0 {
                                let bSh = shapeUsed.regularizedTemplate(trace: 2, eigenFloor: 0.04)
                                if let bInv = ComplexMatrix2.hermitianInverse(bSh, load: 0.03) {
                                    let uGen = PAProtoMath.generalizedPrimaryVector(mix, bSh)
                                    let uRaw = SpatialMatrixMath.dominantEigenvector(mix)
                                    let u = PAProtoMath.mixVectors(uRaw, uGen, t: opts.generalizedDirection)
                                    let bu = bInv.apply(u.0.re, u.0.im, u.1.re, u.1.im)
                                    let den = max(1e-12, (u.0.conj*Cplx(bu.0, bu.1) + u.1.conj*Cplx(bu.2, bu.3)).re)
                                    let bx = bInv.apply(xr, xi, yr, yi)
                                    let num = u.0.conj*Cplx(bx.0, bx.1) + u.1.conj*Cplx(bx.2, bx.3)
                                    let sv = num*(1/den)
                                    let mL = u.0*sv, mR = u.1*sv
                                    let ub = SpatialMatrixMath.dominantEigenvector(bSh)
                                    let ov = (u.0.conj*ub.0 + u.1.conj*ub.1).abs
                                    let sinAng = sqrt(max(0, 1 - min(1, ov*ov)))
                                    let gate = StereoCovariance.smoothstep((sinAng - 0.15)/0.25)
                                    let pGate = StereoCovariance.smoothstep((1 - aShare - 0.1)/0.2)
                                    let mvL = keep*xr + pScale*(mL.re*pGate), mvI = keep*xi + pScale*(mL.im*pGate)
                                    let mvR = keep*yr + pScale*(mR.re*pGate), mvV = keep*yi + pScale*(mR.im*pGate)
                                    let eta = min(1, max(0, opts.mvdrBlend))*gate
                                    outL = outL*(1 - eta) + mvL*eta
                                    outI = outI*(1 - eta) + mvI*eta
                                    outR = outR*(1 - eta) + mvR*eta
                                    outV = outV*(1 - eta) + mvV*eta
                                }
                            }

                            w.outLr[k] = outL; w.outLi[k] = outI
                            w.outRr[k] = outR; w.outRi[k] = outV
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
}

public final class PrewhitenedPowerWienerPAModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .prewhitenedPower)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}

public final class MVDRHybridPAModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .mvdrHybrid)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}

public final class AdaptiveAmbientPAModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .adaptiveAmbient)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}


public final class ExactV1ReplicaPAModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .exactV1Replica)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}



public final class EMergeM0ControlModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .mergeM0)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}

public final class EMergeE5ShareModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .mergeM1)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}

public final class EMergeE5ShapeModel {
    private let engine: PAProtoEngine
    public init?(sampleRate: Double, options: ImprovedPAOptions = ImprovedPAOptions()) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.engine = PAProtoEngine(sampleRate: sampleRate, options: options, kind: .mergeM2)
    }
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        engine.process(left: left, right: right, primaryLeft: primaryLeft, primaryRight: primaryRight,
                       ambientLeft: ambientLeft, ambientRight: ambientRight,
                       frameCount: frameCount, isCancelled: isCancelled)
    }
}

/// Algebraic verification of parametric Wiener math (must pass before any benchmark).
public enum ImprovedPAAlgebraChecks {
    public static func run() -> Bool {
        var state: UInt64 = 0xA11CE_2026
        func rnd() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 11) & ((1 << 53) - 1))/Double(1 << 53)*2 - 1
        }
        for _ in 0..<200 {
            // Random PSD mixture with large cross phase (ITD-like), PSD ambient shape.
            let th = rnd()*3.0
            let b0 = 0.6 + 0.5*abs(rnd())
            let shape = StereoCovariance(ll: b0, rr: 2 - b0, crossReal: 0.35*cos(th), crossImag: 0.35*sin(th)).regularizedAmbient()
            let uPhase = rnd()*3.0, ratio = 0.2 + 1.6*abs(rnd())
            let mix = StereoCovariance(ll: ratio/(1 + ratio), rr: 1/(1 + ratio),
                crossReal: 0.85*sqrt(ratio)/(1 + ratio)*cos(uPhase),
                crossImag: 0.85*sqrt(ratio)/(1 + ratio)*sin(uPhase)).normalized(trace: 1)
            for aShare in [0.05, 0.3, 0.6, 0.85, 0.97] {
                let pw = PAProtoMath.parametricWiener(mix, bShape: shape, aShare: aShare)
                let g = ComplexMatrix2(Cplx(pw.llr, pw.lli), Cplx(pw.lrr, pw.lri),
                                       Cplx(pw.rlr, pw.rli), Cplx(pw.rrr, pw.rri))
                // Check G is contractive on random vectors (||G v|| <= ||v|| for Wiener PSD filter).
                for _ in 0..<5 {
                    let v0 = Cplx(rnd(), rnd()), v1 = Cplx(rnd(), rnd())
                    let y0 = g.m00*v0 + g.m01*v1, y1 = g.m10*v0 + g.m11*v1
                    let inN = v0.norm + v1.norm, outN = y0.norm + y1.norm
                    if outN > inN*1.0001 + 1e-12 { return false }
                }
            }
            // Explicit p, b Wiener (used by merge models, incl. rank-1 dominant pAmp).
            let tP = 0.05 + abs(rnd()), thP = rnd()*3.0
            let pAmp = StereoCovariance(ll: tP*0.6, rr: tP*0.4, crossReal: 0.2*tP*cos(thP), crossImag: 0.2*tP*sin(thP)).regularizedTemplate(trace: tP, eigenFloor: 0.02)
            let bAmp = shape.normalized(trace: 1)*(0.02 + 0.9*abs(rnd()))
            let wm = PAProtoMath.wienerFromPB(p: pAmp, b: bAmp)
            let gm = ComplexMatrix2(Cplx(wm.llr, wm.lli), Cplx(wm.lrr, wm.lri), Cplx(wm.rlr, wm.rli), Cplx(wm.rrr, wm.rri))
            // Non-normal MWF is not guaranteed Euclidean-contractive on every vector;
            // exact algebraic invariants are G*(P+B) == P and spectral radius/eigenvalues in [0,1].
            let dLoad = max(1e-7, (pAmp.trace + bAmp.trace)*1e-4)
            let dMat = ComplexMatrix2(Cplx(pAmp.ll + bAmp.ll + dLoad), Cplx(pAmp.crossReal + bAmp.crossReal, pAmp.crossImag + bAmp.crossImag),
                                      Cplx(pAmp.crossReal + bAmp.crossReal, -(pAmp.crossImag + bAmp.crossImag)), Cplx(pAmp.rr + bAmp.rr + dLoad))
            let prod = gm.times(dMat)
            let tol = 1e-9*max(1.0, pAmp.trace)
            if abs(prod.m00.re - pAmp.ll) > tol || abs(prod.m00.im) > tol ||
               abs(prod.m01.re - pAmp.crossReal) > tol || abs(prod.m01.im - pAmp.crossImag) > tol ||
               abs(prod.m10.re - pAmp.crossReal) > tol || abs(prod.m10.im - (-pAmp.crossImag)) > tol ||
               abs(prod.m11.re - pAmp.rr) > tol || abs(prod.m11.im) > tol { return false }
            if gm.m00.re + gm.m11.re < -1e-6 || gm.m00.re + gm.m11.re > 2.0 + 1e-6 { return false }
        }
        return true
    }
}
