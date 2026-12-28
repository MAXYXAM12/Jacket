import Accelerate
import Foundation

/// Offline two-pass generalized covariance/Wiener P/A prototype:
/// learn a regularized full-rank ambient shape, then estimate a local
/// rank-one primary covariance and complementary residual; retain the
/// previous algorithm unchanged for A/B testing.
public final class ModelPrimaryAmbientProcessor {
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
    private let ambientLearning: Double
    private let imagePreservation: Double
    private let focus: Double
    private let multiResolution: Bool
    private let covarianceStrength: Double
    var auditEvidence: SpatialAudit.Evidence?
    private let confidenceProtection: Bool
    private let stabilizeCenter: Bool
    private let statisticalShrinkage: Double
    private let longEffectiveCount: Double
    private let shortEffectiveCount: Double
    private let externalAmbientPrior: [StereoCovariance]?
    private let priorBlend: Double
    private let stateSpacePrior: Bool

    /// Choose a power of two closest to 42.67 ms, capped at 32768.
    public static func analysisSize(sampleRate: Double) -> Int {
        guard sampleRate.isFinite, sampleRate > 0 else { return 2048 }
        let exponent = min(15.0, max(8.0, (log2(sampleRate * (2048.0 / 48000))).rounded()))
        return 1 << Int(exponent)
    }

    public init?(sampleRate: Double, transientProtection: Double = 0.65,
                 bassProtection: Double = 0.6, ambientLearning: Double = 0.9, imagePreservation: Double = 0.35, focus: Double = 0, statisticalShrinkage: Double = 0.65, stabilizeCenter: Bool = false,
                 multiResolution: Bool = false, covarianceStrength: Double = 0, confidenceProtection: Bool = false,
                 externalAmbientPrior: [StereoCovariance]? = nil, priorBlend: Double = 0,
                 stateSpacePrior: Bool = false) {
        self.multiResolution=multiResolution
        self.covarianceStrength=covarianceStrength
        self.confidenceProtection=confidenceProtection
        self.externalAmbientPrior = externalAmbientPrior
        self.priorBlend = externalAmbientPrior != nil && priorBlend.isFinite ? min(1, max(0, priorBlend)) : 0
        self.stateSpacePrior = stateSpacePrior
        self.focus = focus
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
        self.ambientLearning = ambientLearning.isFinite ? min(1, max(0, ambientLearning)) : 0.9
        self.imagePreservation = imagePreservation.isFinite ? min(1, max(0, imagePreservation)) : 0.35
        let win = (0..<n).map { sqrt(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))) }
        window = win
        self.statisticalShrinkage = statisticalShrinkage.isFinite ? min(1,max(0,statisticalShrinkage)) : 0.65
        // Approximate effective independent snapshots for overlapping STFT
        // covariance estimates of stationary white Gaussian input. Windowed
        // spectra at different hops have correlation |rho|; outer products
        // have correlation |rho|². Music need not satisfy this null model.
        func effectiveCount(_ weights: [Double]) -> Double {
            let total = weights.reduce(0,+)
            let winPower = win.reduce(0) { $0+$1*$1 }
            var denominator = weights.reduce(0) { $0+$1*$1 }
            let maxLag = min(weights.count-1,n/h-1)
            if maxLag > 0 {
                for lag in 1...maxLag {
                    let offset = lag*h
                    let correlation = (0..<(n-offset)).reduce(0.0) { $0+win[$1]*win[$1+offset] } / winPower
                    let products = (0..<(weights.count-lag)).reduce(0.0) { $0+weights[$1]*weights[$1+lag] }
                    denominator += 2*correlation*correlation*products
                }
            }
            return total*total/max(1e-12,denominator)
        }
        longEffectiveCount = effectiveCount((-radius...radius).map { Double(radius+1-abs($0)) })
        let shortR = min(radius,3)
        shortEffectiveCount = effectiveCount((-shortR...shortR).map { Double(shortR+1-abs($0)) })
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

    /// Estimate bounded full-rank ambient shapes from low-coherence
    /// observations. An entire-track prior is not an oracle: a low-coherence
    /// patch can also contain multiple unrelated direct sources.
    private func estimateAmbient(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                 count: Int, cancelled: () -> Bool) -> [StereoCovariance]? {
        let n = fftSize, bins = n/2+1
        let identity = StereoCovariance(ll:1,rr:1)
        guard ambientLearning > 0 else { return Array(repeating:identity,count:bins) }
        let f = Frame(n)
        let h = n/2 // half overlap for the prior pass
        let alpha = exp(-Double(h)/(rate*0.125))
        var a = [Double](repeating:0,count:bins), b = a, c = a, d = a
        var sal = a, sar = a, scr = a, sci = a, support = a
        var index = 0
        for start in stride(from:0,to:count,by:h) {
            if cancelled() { return nil }
            // Do not learn from the partial tail or initialization transients.
            guard start+n <= count else { break }
            fill(f,start:start,left:left,right:right,count:count,valid:true)
            index += 1
            for k in 0..<bins {
                a[k] = alpha*a[k]+(1-alpha)*f.a[k]
                b[k] = alpha*b[k]+(1-alpha)*f.b[k]
                c[k] = alpha*c[k]+(1-alpha)*f.cr[k]
                d[k] = alpha*d[k]+(1-alpha)*f.ci[k]
                let trace = a[k]+b[k]
                guard index >= 5, trace > 1e-12, min(a[k],b[k]) > 0.045*trace else { continue }
                let rho = min(1,hypot(c[k],d[k])/sqrt(a[k]*b[k]))
                guard rho < 0.65 else { continue }
                let reliability = pow(1-rho/0.65,2)
                let scale = reliability*2/trace
                sal[k] += scale*a[k]; sar[k] += scale*b[k]
                scr[k] += scale*c[k]; sci[k] += scale*d[k]
                support[k] += reliability
            }
        }
        return (0..<bins).map { k in
            // Smooth diagonal powers across nearby bands, not complex phase.
            // A low-support prior shrinks toward an isotropic field.
            var l = 0.0, r = 0.0, w = 0.0
            for j in max(0,k-4)...min(bins-1,k+4) {
                let f = Double(5-abs(k-j))/5
                l += f*sal[j]; r += f*sar[j]; w += f*support[j]
            }
            let dl = (l+3)/(w+3), dr = (r+3)/(w+3)
            var shape = StereoCovariance(ll:dl,rr:dr,
                crossReal:scr[k]/(support[k]+6),crossImag:sci[k]/(support[k]+6))
            shape = identity.mixed(with:shape.normalized(trace:2),amount:ambientLearning)
            return shape.regularizedAmbient()
        }
    }

    @discardableResult
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, parallel: Bool = true, isCancelled: () -> Bool = { false }) -> Bool {
        guard frameCount > 0 else { return true }
        primaryLeft.update(repeating: 0, count: frameCount)
        primaryRight.update(repeating: 0, count: frameCount)
        let h = hopSize
        guard var shapes = estimateAmbient(left:left,right:right,count:frameCount,cancelled:isCancelled) else { return false }
        if let ext = externalAmbientPrior, ext.count == shapes.count, priorBlend > 0 {
            for k in 0..<shapes.count {
                shapes[k] = shapes[k].mixed(with: ext[k].normalized(trace: 2), amount: priorBlend).regularizedAmbient()
            }
        }
        // Optional E7 subband state-space coherence prior (default OFF: zero extra pass).
        var stateCoherence: [[Double]]? = nil
        if stateSpacePrior {
            stateCoherence = computeStateSpaceCoherence(left: left, right: right, frameCount: frameCount, cancelled: isCancelled)
        }
        // Learn the prior once. Each lane reads the same global STFT grid,
        // including neighboring frames, and owns a disjoint output range.
        let lanes = min(parallel && auditEvidence == nil ? 12 : 1, max(1, ProcessInfo.processInfo.activeProcessorCount-2),
                        max(1, frameCount/(h*160)))
        let stride = ((frameCount+h*lanes-1)/(h*lanes))*h
        let failed = PrepareCancellation()
        func run(_ lane:Int, _ cancelled: () -> Bool) {
            let start = lane*stride, end = min(frameCount, start+stride)
            guard start < end else { return }
            let worker = ModelPrimaryAmbientProcessor(sampleRate:self.rate,
                transientProtection:self.transientProtection,bassProtection:self.bassProtection,
                ambientLearning:self.ambientLearning,imagePreservation:self.imagePreservation,
                focus:self.focus, statisticalShrinkage:self.statisticalShrinkage,stabilizeCenter:self.stabilizeCenter, multiResolution:self.multiResolution,covarianceStrength:self.covarianceStrength, confidenceProtection:self.confidenceProtection)
            worker?.auditEvidence = self.auditEvidence
            guard let worker, worker.render(left:left,right:right,primaryLeft:primaryLeft,
                primaryRight:primaryRight,ambientLeft:ambientLeft,ambientRight:ambientRight,
                frameCount:frameCount, shapes:shapes, span:start..<end, stateCoherence:stateCoherence,
                isCancelled:{ failed.isCancelled || cancelled() }) else { failed.cancel(); return }
        }
        return withoutActuallyEscaping(isCancelled) { cancelled in
            DispatchQueue.concurrentPerform(iterations:lanes) { lane in
                if cancelled() { failed.cancel() } else { run(lane, cancelled) }
            }
            return !failed.isCancelled && !cancelled()
        }
    }

    /// Public accessor for the learned low-coherence ambient prior `B(f)`
    /// (used by E3 cross-window prior sharing and E4/E5 priors).
    public func learnedAmbientShapes(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                     frameCount: Int, isCancelled: () -> Bool = { false }) -> [StereoCovariance]? {
        estimateAmbient(left: left, right: right, count: frameCount, cancelled: isCancelled)
    }

    private func computeStateSpaceCoherence(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                            frameCount: Int, cancelled: () -> Bool) -> [[Double]]? {
        let bandCount = 8
        var bands = [(lo: Double, hi: Double)]()
        for b in 0..<bandCount { bands.append((60*pow(16000/60, Double(b)/Double(bandCount)), 60*pow(16000/60, Double(b+1)/Double(bandCount)))) }
        guard let core = SpatialSTFTCore(sampleRate: rate) else { return nil }
        var hz = [Double](repeating: 0, count: fftSize/2 + 1)
        for k in hz.indices { hz[k] = Double(k)*rate/Double(fftSize) }
        var series = [[SpatialStateSpaceModel.Observation]](repeating: [], count: bandCount)
        let ws = core.makeWorkspace()
        var pL = [Float](repeating: 0, count: frameCount), pR = [Float](repeating: 0, count: frameCount)
        var aL = [Float](repeating: 0, count: frameCount), aR = [Float](repeating: 0, count: frameCount)
        pL.withUnsafeMutableBufferPointer { pl in
            pR.withUnsafeMutableBufferPointer { pr in
                aL.withUnsafeMutableBufferPointer { al in
                    aR.withUnsafeMutableBufferPointer { ar in
                        _ = core.process(left: left, right: right, primaryLeft: pl.baseAddress!, primaryRight: pr.baseAddress!,
                                         ambientLeft: al.baseAddress!, ambientRight: ar.baseAddress!,
                                         frameCount: frameCount, workspace: ws, isCancelled: cancelled) { _, onset, w in
                            let obs = SpatialStateSpaceModel.observationsFrom(long: w.longCov, short: w.shortCov, hz: hz, bands: bands)
                            for b in 0..<bandCount {
                                series[b].append(SpatialStateSpaceModel.Observation(balance: obs[b].balance, coherence: obs[b].coherence, ambientShare: obs[b].ambientShare, onset: onset))
                            }
                            return true
                        }
                    }
                }
            }
        }
        let model = SpatialStateSpaceModel()
        var smoothed = [[Double]]()
        for b in 0..<bandCount {
            let t = model.offlineSmooth(observations: series[b]).estimates.map(\.coherence)
            if t.isEmpty { return nil }
            smoothed.append(t)
        }
        return smoothed
    }

    private func render(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                        primaryLeft: UnsafeMutablePointer<Float>, primaryRight: UnsafeMutablePointer<Float>,
                        ambientLeft: UnsafeMutablePointer<Float>, ambientRight: UnsafeMutablePointer<Float>,
                        frameCount: Int, shapes: [StereoCovariance], span: Range<Int>, stateCoherence: [[Double]]? = nil,
                        isCancelled: () -> Bool) -> Bool {
        let n = fftSize, h = hopSize, bins = n/2+1
        let extra = multiResolution ? MultiResolutionAnalysis(rate:rate,n:n) : nil
        if multiResolution && extra == nil { return false }
        let radius = covarianceRadius, ringCount = 2 * radius + 1
        let firstStart = -n + h
        let total = (frameCount - firstStart + h - 1) / h
        let ring = (0..<ringCount).map { _ in Frame(n) }
        // The ring holds only neighboring spectra, not a full-track matrix.
        for j in 0..<ringCount {
            let index = span.lowerBound/h + j - radius
            fill(ring[j], start: firstStart + index*h, left: left, right: right,
                 count: frameCount, valid: index >= 0 && index < total)
        }
        var head = 0
        var lr = [Double](repeating: 0, count: n), li = lr, rr = lr, ri = lr
        var a = [Double](repeating: 0, count: bins), b = a, cr = a, ci = a
        var sa = a, sb = a, sc = a, sd = a, past = a
        let shortRadius = min(radius,3)
        for m in (span.lowerBound/h)..<min(total,(span.upperBound-firstStart+h-1)/h) {
            if isCancelled() { return false }
            let frame = ring[(head + radius) % ringCount]
            let start = firstStart + m*h
            extra?.read(center:start+n/2,left:left,right:right,count:frameCount)
            // Centered covariance avoids the directional lag of one-sided
            // exponential averaging. Each outer product is PSD.
            for k in 0..<bins {
                a[k] = 0; b[k] = 0; cr[k] = 0; ci[k] = 0
                sa[k] = 0; sb[k] = 0; sc[k] = 0; sd[k] = 0; past[k] = 0
            }
            var pastWeight = 0.0
            for j in 0..<ringCount {
                let f = ring[(head+j) % ringCount]
                guard f.valid else { continue }
                let w = temporalWeights[j]
                for k in 0..<bins {
                    a[k] += w*f.a[k]; b[k] += w*f.b[k]
                    cr[k] += w*f.cr[k]; ci[k] += w*f.ci[k]
                }
                let distance = abs(j-radius)
                if distance <= shortRadius {
                    let sw = Double(shortRadius+1-distance)
                    for k in 0..<bins {
                        sa[k] += sw*f.a[k]; sb[k] += sw*f.b[k]
                        sc[k] += sw*f.cr[k]; sd[k] += sw*f.ci[k]
                    }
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
                let current = sqrt(max(0, frame.a[k] + frame.b[k]))
                let previous = sqrt(max(0, pastWeight > 0 ? past[k]/pastWeight : 0))
                past[k] = previous
                amplitude += current
                flux += max(0, current - previous)
            }
            let onset = smoothstep(((amplitude > 1e-15 ? flux/amplitude : 0)-0.16)/0.46)
            for k in 0..<bins {
                let long = StereoCovariance(ll:a[k],rr:b[k],crossReal:cr[k],crossImag:ci[k])
                let short = StereoCovariance(ll:sa[k],rr:sb[k],crossReal:sc[k],crossImag:sd[k])
                let ln = long.normalized(), sn = short.normalized()
                // If a short neighborhood is substantially more directional
                // than a longer one, adapt partially rather than smearing two
                // sequential directions into a diffuse rank-two covariance.
                // Finite-sample fluctuation can also cause this: cap the mix.
                let directionalRise = max(0,sn.contrast-ln.contrast)
                let stability = smoothstep((sn.contrast-0.72)/0.25)
                let locality = 0.65*stability*smoothstep((directionalRise-0.10)/0.35)
                let base = ln.mixed(with:sn,amount:locality)
                var mix = extra?.blend(base,k:k,hz:Double(k)*rate/Double(n),onset:onset) ?? base
                if let stateCoherence {
                    let hz = Double(k)*rate/Double(n)
                    let b = min(stateCoherence.count - 1, max(0, Int(log(max(60, hz)/60)/log(16000/60)*Double(stateCoherence.count))))
                    let row = stateCoherence[b]
                    if !row.isEmpty {
                        // Map m back to coarse pass frame index (same hop grid).
                        let coarseIdx = min(row.count - 1, max(0, m))
                        let target = row[coarseIdx]
                        let curCoh = mix.coherence
                        if curCoh > 1e-9 {
                            let scale = 1 + 0.25*(target/curCoh - 1)
                            mix = StereoCovariance(ll: mix.ll, rr: mix.rr,
                                                   crossReal: mix.crossReal*scale, crossImag: mix.crossImag*scale)
                                .regularizedTemplate(trace: mix.trace, eigenFloor: 1e-6)
                        }
                    }
                }
                let filter = PrimaryAmbientCovarianceFilter(mixture: mix, ambient: shapes[k],
                                                            imagePreservation:imagePreservation)
                let frequency = Double(k)*rate/Double(n)
                let bass = bassProtection*(1-smoothstep((frequency-80)/140))
                let current = sqrt(max(0, frame.a[k]+frame.b[k]))
                let localFlux = current > 1e-15 ? max(0, 1-past[k]/current) : 0
                let attack = transientProtection*onset*smoothstep((localFlux-0.15)/0.65)
                let keep = 1-(1-bass)*(1-attack)*(1-(stabilizeCenter ? mix.centerWeight : 0))
                let effective = (1-locality)*longEffectiveCount + locality*shortEffectiveCount
                let confidence = filter.foregroundConfidence(effectiveSamples:effective,strength:statisticalShrinkage)
                let values = mix.allocateSpatially(filter:filter,input:SIMD4(frame.lr[k],frame.li[k],frame.rr[k],frame.ri[k]),
                    keep:keep,confidence:confidence,hz:frequency,attack:attack,focus:focus,amount:covarianceStrength)
                var protected = SIMD4(values.0,values.1,values.2,values.3)
                if confidenceProtection && frequency > 90 && frequency < 1050 {
                    func neighbor(_ j: Int) -> StereoCovariance {
                        StereoCovariance(ll:sa[j],rr:sb[j],crossReal:sc[j],crossImag:sd[j])
                    }
                    let proposed = PrimaryAmbientConfidence.residualSend(hz:frequency,long:long,short:short,
                        lower:neighbor(max(0,k-1)),upper:neighbor(min(bins-1,k+1)),onset:attack,
                        foregroundConfidence:confidence)
                    let send = PrimaryAmbientConfidence.incrementalSend(proposed,kept:keep)
                    auditEvidence?.add(frequency,SIMD4(frame.lr[k],frame.li[k],frame.rr[k],frame.ri[k])-protected,send)
                    protected = PrimaryAmbientConfidence.preserve(
                        input:SIMD4(frame.lr[k],frame.li[k],frame.rr[k],frame.ri[k]),primary:protected,send:send)
                }
                lr[k] = protected[0]; li[k] = protected[1]; rr[k] = protected[2]; ri[k] = protected[3]
                if k == 0 || k == n/2 { li[k] = 0; ri[k] = 0 }
                else {
                    lr[n-k] = lr[k]; li[n-k] = -li[k]
                    rr[n-k] = rr[k]; ri[n-k] = -ri[k]
                }
            }
            fft(&lr, &li, inverse: true); fft(&rr, &ri, inverse: true)
            for i in 0..<n {
                let index = start+i
                if span.contains(index) {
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
        for i in span {
            ambientLeft[i] = left[i]-primaryLeft[i]
            ambientRight[i] = right[i]-primaryRight[i]
        }
        return true
    }
}
