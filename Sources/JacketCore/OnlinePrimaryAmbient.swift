import Foundation
import Accelerate

/// Causal STFT P/A for an unbounded PCM source. No whole-track prior or
/// future covariance: exponential PSD covariance and learned diffuse shape
/// persist across hops. Output is delayed by N-H samples; residual is exactly
/// complementary to the delayed dry input after the M/S send controls.
public final class OnlinePrimaryAmbient {
    public let fftSize: Int
    public let hopSize: Int
    public var delayFrames: Int { fftSize - hopSize }
    private let rate: Double, logN: vDSP_Length, setup: FFTSetupD
    private let config: SpatialPrepConfig
    private let window: [Double], norm: [Double]
    private let slowAlpha: Double, fastAlpha: Double, learnAlpha: Double
    private var historyL: [Float], historyR: [Float]
    private var overlapL: [Double], overlapR: [Double]
    private var lr: [Double], li: [Double], rr: [Double], ri: [Double]
    private var slow: [StereoCovariance], fast: [StereoCovariance], shapes: [StereoCovariance]
    private var snapshots = 0

    public init?(sampleRate: Double, config: SpatialPrepConfig) {
        guard sampleRate.isFinite, sampleRate >= 8000, sampleRate <= 192000 else { return nil }
        self.config = config
        rate = sampleRate
        let n = ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate), h = n/4
        fftSize = n; hopSize = h
        logN = vDSP_Length(n.trailingZeroBitCount)
        guard let plan = vDSP_create_fftsetupD(logN, FFTRadix(kFFTRadix2)) else { return nil }
        setup = plan
        let win = (0..<n).map { sqrt(0.5-0.5*cos(2*Double.pi*Double($0)/Double(n))) }
        window = win
        norm = (0..<h).map { r in stride(from:r,to:n,by:h).reduce(0) { $0+win[$1]*win[$1] } }
        slowAlpha = exp(-Double(h)/(sampleRate*0.12))
        fastAlpha = exp(-Double(h)/(sampleRate*0.035))
        learnAlpha = exp(-Double(h)/(sampleRate*1.5))
        historyL = .init(repeating:0,count:n); historyR = historyL
        overlapL = .init(repeating:0,count:n); overlapR = overlapL
        lr = overlapL; li = overlapL; rr = overlapL; ri = overlapL
        slow = .init(repeating:.init(ll:0,rr:0),count:n/2+1); fast = slow
        shapes = .init(repeating:.init(ll:1,rr:1),count:n/2+1)
    }
    deinit { vDSP_destroy_fftsetupD(setup) }
    private func fft(_ r: inout [Double], _ i: inout [Double], inverse: Bool) {
        r.withUnsafeMutableBufferPointer { re in i.withUnsafeMutableBufferPointer { im in
            var x = DSPDoubleSplitComplex(realp:re.baseAddress!,imagp:im.baseAddress!)
            vDSP_fft_zipD(setup,&x,1,logN,FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
        } }
    }
    private func smooth(_ x: Double) -> Double {
        let t = min(1,max(0,x)); return t*t*(3-2*t)
    }
    private func ema(_ a: StereoCovariance, _ b: StereoCovariance, _ alpha: Double) -> StereoCovariance {
        let w = 1-alpha
        return .init(ll:alpha*a.ll+w*b.ll,rr:alpha*a.rr+w*b.rr,
                     crossReal:alpha*a.crossReal+w*b.crossReal,crossImag:alpha*a.crossImag+w*b.crossImag)
    }

    /// PCA uses the covariance eigengap; robust Wiener debiases the eigengap
    /// before allocation. The covariance is updated from current/past hops,
    /// unlike the symmetric offline estimators.
    private func project(_ c: StereoCovariance, input v: SIMD4<Double>,
                         classic: Bool, keep: Double) -> SIMD4<Double> {
        let trace = c.trace
        let cross = hypot(c.crossReal,c.crossImag)
        let delta = min(trace,hypot(c.ll-c.rr,2*cross))
        guard trace > 1e-20, delta > trace*1e-8 else { return keep*v }
        let lambda2 = max(0,(trace-delta)*0.5)
        let gain: Double
        if classic {
            gain = delta/trace
        } else {
            let imbalance = abs(c.ll-c.rr)/trace
            let coherence = c.coherence
            let coherent = coherence*coherence
            let evidence = coherent+(1-coherent)*pow(imbalance,6)
            let diagonal = imbalance*(1-config.primaryImbalanceConstraint*(1-evidence))
            let contrast = min(1,hypot(diagonal,2*cross/trace))
            let bias = 0.18-0.16*coherent
            let debiased = max(0,(contrast-bias)/(1-bias))
            gain = min(1,2*debiased/(1+debiased))
        }
        let scale = (1-keep)*gain/delta
        let p = keep+scale*(c.ll-lambda2), q = keep+scale*(c.rr-lambda2)
        let r = scale*c.crossReal, i = scale*c.crossImag
        return SIMD4(p*v[0]+r*v[2]-i*v[3], p*v[1]+r*v[3]+i*v[2],
                     q*v[2]+r*v[0]+i*v[1], q*v[3]+r*v[1]-i*v[0])
    }

    /// Input lengths must be a positive multiple of hopSize. Output arrays
    /// have exactly the input length, including the initial delayed silence.
    public func process(left: [Float], right: [Float]) -> [[Float]]? {
        let n = fftSize, h = hopSize, count = left.count
        guard count > 0, count == right.count, count % h == 0 else { return nil }
        var pL = [Float](repeating:0,count:count), pR = pL, aL = pL, aR = pL
        let amount = Float(config.adaptiveAmbientBlend)
        let mSend = Float(config.midSend)*amount, sSend = Float(config.sideSend)*amount
        for start in stride(from:0,to:count,by:h) {
            // Shift old samples, then append exactly one chronological hop.
            for i in 0..<(n-h) { historyL[i]=historyL[i+h]; historyR[i]=historyR[i+h] }
            for i in 0..<h {
                historyL[n-h+i]=left[start+i].isFinite ? left[start+i] : 0
                historyR[n-h+i]=right[start+i].isFinite ? right[start+i] : 0
            }
            for i in 0..<n {
                lr[i]=Double(historyL[i])*window[i]; rr[i]=Double(historyR[i])*window[i]
                li[i]=0; ri[i]=0
            }
            fft(&lr,&li,inverse:false); fft(&rr,&ri,inverse:false)
            snapshots = min(snapshots+1,1000000)
            for k in 0...n/2 {
                let x=lr[k], y=li[k], u=rr[k], v=ri[k]
                let frame = StereoCovariance(ll:x*x+y*y,rr:u*u+v*v,crossReal:x*u+y*v,crossImag:y*u-x*v)
                let previous = fast[k].trace
                slow[k]=ema(slow[k],frame,slowAlpha)
                fast[k]=ema(fast[k],frame,fastAlpha)
                let long=slow[k].normalized()
                let protected: SIMD4<Double>
                if config.primaryAmbientAlgorithm == .covarianceModel {
                    let short=fast[k].normalized()
                    let locality = 0.65*smooth((short.contrast-0.72)/0.25)*smooth((short.contrast-long.contrast-0.10)/0.35)
                    let mixture=long.mixed(with:short,amount:locality)
                    // Only slowly learn an ambient shape from low directional
                    // evidence; retain a regularized isotropic prior by default.
                    if frame.trace > 1e-18 && slow[k].contrast < 0.7 {
                        let weight=(1-learnAlpha)*config.primaryAmbientLearning*smooth((0.7-slow[k].contrast)/0.5)
                        shapes[k]=shapes[k].mixed(with:long.normalized(trace:2).regularizedAmbient(),amount:weight).regularizedAmbient()
                    }
                    let filter=PrimaryAmbientCovarianceFilter(mixture:mixture,ambient:shapes[k],imagePreservation:config.primaryImagePreservation)
                    let hz=Double(k)*rate/Double(n)
                    let bass=config.primaryBassProtection*(1-smooth((hz-80)/140))
                    let onset=frame.trace > 1e-20 ? smooth((1-sqrt(max(0,previous)/frame.trace)-0.15)/0.65) : 0
                    let attack=config.primaryTransientProtection*onset
                    let center=config.stabilizeCenter ? max(mixture.centerWeight, frame.normalized().centerWeight) : 0
                    let keep=1-(1-bass)*(1-attack)*(1-center)
                    let effective=min(Double(snapshots),max(1,(1+slowAlpha)/(1-slowAlpha)/3.2))
                    let confidence=filter.foregroundConfidence(effectiveSamples:effective,strength:config.primaryStatisticalShrinkage)
                    let q=mixture.allocateSpatially(filter:filter,input:SIMD4(x,y,u,v),keep:keep,
                        confidence:confidence,hz:hz,attack:attack,focus:config.effectiveFocus,amount:config.covarianceStrength)
                    var candidate = SIMD4(q.0,q.1,q.2,q.3)
                    if config.confidenceProtection && hz > 90 && hz < 1050 {
                        // The lower bin is current; the upper bin is one hop old.
                        let proposed = PrimaryAmbientConfidence.residualSend(hz:hz,long:slow[k],short:fast[k],
                            lower:fast[max(0,k-1)],upper:fast[min(n/2,k+1)],onset:attack,
                            foregroundConfidence:confidence)
                        let send = PrimaryAmbientConfidence.incrementalSend(proposed,kept:keep)
                        candidate = PrimaryAmbientConfidence.preserve(input:SIMD4(x,y,u,v),primary:candidate,send:send)
                    }
                    protected = candidate
                } else {
                    let center = config.stabilizeCenter ? long.centerWeight : 0
                    let hz = Double(k)*rate/Double(n)
                    let bass = config.primaryBassProtection*(1-smooth((hz-80)/140))
                    let flux = frame.trace > 1e-20 ? max(0, 1-sqrt(max(0,previous)/frame.trace)) : 0
                    let attack = config.primaryTransientProtection*smooth((flux-0.15)/0.65)
                    let classic = config.primaryAmbientAlgorithm == .classic
                    let keep = classic ? center : 1-(1-center)*(1-bass)*(1-attack)
                    protected = project(long, input: SIMD4(x,y,u,v), classic: classic, keep: keep)
                }
                lr[k]=protected[0]; li[k]=protected[1]; rr[k]=protected[2]; ri[k]=protected[3]
                if k==0 || k==n/2 { li[k]=0; ri[k]=0 }
                else { lr[n-k]=lr[k]; li[n-k] = -li[k]; rr[n-k]=rr[k]; ri[n-k] = -ri[k] }
            }
            fft(&lr,&li,inverse:true); fft(&rr,&ri,inverse:true)
            for i in 0..<n {
                let scale=window[i]/(Double(n)*norm[i%h])
                overlapL[i]+=lr[i]*scale; overlapR[i]+=rr[i]*scale
            }
            for i in 0..<h {
                let dl=historyL[i], dr=historyR[i]
                let l=dl-Float(overlapL[i]), r=dr-Float(overlapR[i])
                let m=(l+r)*0.5*mSend, s=(l-r)*0.5*sSend
                aL[start+i]=m+s; aR[start+i]=m-s
                pL[start+i]=dl-aL[start+i]; pR[start+i]=dr-aR[start+i]
            }
            for i in 0..<(n-h) { overlapL[i]=overlapL[i+h]; overlapR[i]=overlapR[i+h] }
            for i in (n-h)..<n { overlapL[i]=0; overlapR[i]=0 }
        }
        return [pL,pR,aL,aR]
    }
}
