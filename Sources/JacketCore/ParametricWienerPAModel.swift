import Foundation

/// Experimental parametric matrix-Wiener P/A model ("P2 fidelity-constrained",
/// modelVersion `pa-param-wiener-v1`). Pure offline spatial decomposition only;
/// not enabled by default (default stays `spatial-stack-v1`).
///
/// Uses the same learned low-coherence prior B(f), locality mix, localFlux
/// attack protection, center/bass keep and snapshot-confidence semantics as
/// ModelPrimaryAmbientProcessor. Only the spatial gain differs:
/// - ambient covariance C_B = B(f)·aShare with aShare = min(0.97, 1.6·aV1),
/// - primary covariance C_P = PSD(X - C_B),
/// - matrix Wiener G_P = C_P(C_P + C_B)⁻¹ blended with scalar mask (1-aShare)I
///   at coherence-adaptive image preservation ip = min(1, 0.55 + 0.45·(1-coh)).
///
/// The frozen ratios 1.6 / 0.55 / 0.45 come from dev-only selection with
/// held-out fidelity constraints; user primaryImagePreservation is NOT mapped
/// onto base ip so slider defaults cannot silently shift the frozen point.
public final class ParametricWienerPAModel {
    public static let frozenAmbientShareScale: Double = 1.6
    public static let frozenBaseImagePreservation: Double = 0.55
    public static let frozenCoherenceImageAdapt: Double = 0.45
    public static let ambientShareCap: Double = 0.97

    private let rate: Double
    private let transientProtection: Double
    private let bassProtection: Double
    private let ambientLearning: Double
    private let statisticalShrinkage: Double
    private let stabilizeCenter: Bool
    private let externalAmbientPrior: [StereoCovariance]?
    private let priorBlend: Double
    private let stateSpacePrior: Bool

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, ambientLearning: Double = 0.9,
                 statisticalShrinkage: Double = 0.65, stabilizeCenter: Bool = true,
                 externalAmbientPrior: [StereoCovariance]? = nil, priorBlend: Double = 0,
                 stateSpacePrior: Bool = false) {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        self.rate = sampleRate
        self.transientProtection = transientProtection.isFinite ? min(1, max(0, transientProtection)) : 0
        self.bassProtection = bassProtection.isFinite ? min(1, max(0, bassProtection)) : 0
        self.ambientLearning = ambientLearning.isFinite ? min(1, max(0, ambientLearning)) : 0.9
        self.statisticalShrinkage = statisticalShrinkage.isFinite ? min(1, max(0, statisticalShrinkage)) : 0.65
        self.stabilizeCenter = stabilizeCenter
        self.externalAmbientPrior = externalAmbientPrior
        self.priorBlend = priorBlend.isFinite ? min(1, max(0, priorBlend)) : 0
        self.stateSpacePrior = stateSpacePrior
    }

    private func learnedShapes(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                               frameCount: Int, isCancelled: () -> Bool) -> [StereoCovariance]? {
        guard let base = ModelPrimaryAmbientProcessor(sampleRate: rate,
                transientProtection: transientProtection, bassProtection: bassProtection,
                ambientLearning: ambientLearning, imagePreservation: Self.frozenBaseImagePreservation) else { return nil }
        guard var shapes = base.learnedAmbientShapes(left: left, right: right,
                frameCount: frameCount, isCancelled: isCancelled) else { return nil }
        if let ext = externalAmbientPrior, ext.count == shapes.count, priorBlend > 0 {
            for k in 0..<shapes.count {
                shapes[k] = shapes[k].mixed(with: ext[k].normalized(trace: 2), amount: priorBlend).regularizedAmbient()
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
        let bands: [[Double]]?
        if stateSpacePrior {
            guard let model = ModelPrimaryAmbientProcessor(sampleRate: rate),
                  let prior = model.computeStateSpaceCoherence(left: left, right: right,
                      frameCount: frameCount, cancelled: isCancelled), !isCancelled() else { return false }
            bands = prior
        } else { bands = nil }
        guard let ref = SpatialSTFTCore(sampleRate: rate) else { return false }
        let n = ref.fftSize, h = ref.hopSize, bins = n/2 + 1
        let radius = ref.covarianceRadius, shortR = min(radius, 3)
        let effLong = PAProtoMath.effectiveCount((-radius...radius).map { Double(radius + 1 - abs($0)) },
                                                n: n, h: h, window: ref.window)
        let effShort = PAProtoMath.effectiveCount((-shortR...shortR).map { Double(shortR + 1 - abs($0)) },
                                                 n: n, h: h, window: ref.window)
        let rate = self.rate
        let transP = transientProtection, bassP = bassProtection, shrink = statisticalShrinkage, stab = stabilizeCenter
        let shareScale = Self.frozenAmbientShareScale
        let ipBase = Self.frozenBaseImagePreservation, ipAdapt = Self.frozenCoherenceImageAdapt
        let cap = Self.ambientShareCap

        let lanes = min(parallel ? 12 : 1, max(1, ProcessInfo.processInfo.activeProcessorCount - 2),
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
                            let ln = w.longCov[k].normalized(), sn = w.shortCov[k].normalized()
                            let directionalRise = max(0, sn.contrast - ln.contrast)
                            let stability = StereoCovariance.smoothstep((sn.contrast - 0.72)/0.25)
                            let locality = 0.65*stability*StereoCovariance.smoothstep((directionalRise - 0.10)/0.35)
                            var mix = ln.mixed(with: sn, amount: locality)

                            let freq = Double(k)*rate/Double(n)
                            if let bands {
                                mix = ModelPrimaryAmbientProcessor.applyingStatePrior(mix, bands: bands, hz: freq, frame: m)
                            }
                            let bass = bassP*(1 - StereoCovariance.smoothstep((freq - 80)/140))
                            let curAmp = sqrt(max(0, w.currentA[k] + w.currentB[k]))
                            let pastAmp = pastWeight > 0 ? sqrt(max(0, w.pastP[k]/pastWeight)) : 0
                            let localFlux = curAmp > 1e-15 ? max(0, 1 - pastAmp/curAmp) : 0
                            let attack = transP*onset*StereoCovariance.smoothstep((localFlux - 0.15)/0.65)
                            let centerW: Double = stab ? mix.centerWeight : 0.0
                            let keep = 1.0 - (1.0 - bass)*(1.0 - attack)*(1.0 - centerW)
                            let effN = (1 - locality)*effLong + locality*effShort

                            let mf = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapes[k], imagePreservation: 0)
                            let aV1 = mf.ambientAmount
                            let conf = mf.foregroundConfidence(effectiveSamples: effN, strength: shrink)
                            let aShare = min(cap, max(0.0, aV1*shareScale))
                            let ipUse = min(1.0, max(0.0, ipBase + ipAdapt*(1.0 - mix.coherence)))

                            let pw = PAProtoMath.parametricWiener(mix.normalized(trace: 1), bShape: shapes[k], aShare: aShare)
                            let sc = ipUse*(1 - aShare), ms = 1 - ipUse
                            let rawL = ms*(pw.llr*xr - pw.lli*xi + pw.lrr*yr - pw.lri*yi) + sc*xr
                            let rawI = ms*(pw.llr*xi + pw.lli*xr + pw.lrr*yi + pw.lri*yr) + sc*xi
                            let rawR = ms*(pw.rlr*xr - pw.rli*xi + pw.rrr*yr - pw.rri*yi) + sc*yr
                            let rawV = ms*(pw.rlr*xi + pw.rli*xr + pw.rrr*yi + pw.rri*yr) + sc*yi
                            let pScale = (1 - keep)*conf

                            w.outLr[k] = keep*xr + pScale*rawL
                            w.outLi[k] = keep*xi + pScale*rawI
                            w.outRr[k] = keep*yr + pScale*rawR
                            w.outRi[k] = keep*yi + pScale*rawV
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
