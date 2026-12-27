import Foundation

/// Four directions, L/R at each of two angles. The fold of each side is
/// exactly the original residual. Direct sources and the room tail never
/// enter this processor. Persistent state is shared by offline and live DSP.
public final class AdaptiveDiffusion {
    private struct Split {
        var bass1: Float = 0, bass2: Float = 0, mid: Float = 0, high: Float = 0
        // Two cascaded DC-blocking sections protect the sub-bass. The low
        // component is the exact complement of their output. Gentle overlap
        // at the other two crossovers avoids long FIR latency.
        mutating func bands(_ x: Float, _ a: Float, _ b: Float, _ c: Float) -> SIMD3<Float> {
            bass1 += a * (x - bass1)
            let h1 = x - bass1
            bass2 += a * (h1 - bass2)
            let h2 = h1 - bass2
            mid += b * (h2 - mid)
            let upper = h2 - mid
            high += c * (upper - high)
            return SIMD3(mid, high, upper - high)
        }
    }

    private struct Allpass {
        var memory: Float = 0
        let gain: Float
        init(rate: Double, frequency: Double) {
            // First-order bilinear all-pass. Smooth phase slope rather than
            // a periodic delay-line phase response with repeated nulls.
            let t=tan(Double.pi*min(frequency,rate*0.45)/rate)
            gain=Float((t-1)/(t+1))
        }
        mutating func tick(_ x: Float) -> Float {
            let y = memory + gain*x
            memory = x - gain*y
            return y
        }
    }

    private struct Band {
        var la, ra: Allpass
        let maximum: Float
        let fastA, slowA, calibrationA, releaseA, ramp: Float
        let tickFrames: Int
        let adaptive: Bool
        let guardAmount: Float
        var counter = 0
        var pL: Float = 0, pR: Float = 0, pLR: Float = 0
        var wetPower: Float = 0, cov: Float = 0
        var fast: Float = 0, slow: Float = 0, duck: Float = 1
        var fraction: Float = 0, beta: Float = 0, projection: Float = 0
        var targetFraction: Float = 0, targetBeta: Float = 0, targetProjection: Float = 0

        init(rate: Double, frequency: Double, maximum: Float, adaptive: Bool, guardAmount: Float) {
            la=Allpass(rate:rate,frequency:frequency)
            ra=la
            self.maximum=maximum; self.adaptive=adaptive; self.guardAmount=guardAmount
            func coefficient(_ seconds:Double)->Float { Float(1-exp(-1/(seconds*rate))) }
            fastA=coefficient(0.002); slowA=coefficient(0.06); calibrationA=coefficient(0.075)
            releaseA=coefficient(0.045); ramp=coefficient(0.012)
            tickFrames=max(1,Int((rate*0.001).rounded()))
        }

        mutating func tick(_ l: Float,_ r: Float) -> SIMD2<Float> {
            let pl = la.tick(l), pr = ra.tick(r)
            let el=l*l, er=r*r, e=el+er
            fast += fastA*(e-fast); slow += slowA*(e-slow)
            pL += calibrationA*(el-pL); pR += calibrationA*(er-pR)
            pLR += calibrationA*(l*r-pLR)
            wetPower += calibrationA*(pl*pl+pr*pr-wetPower)
            cov += calibrationA*(l*pl+r*pr-cov)
            if adaptive && guardAmount > 0 {
                // Inspect energy before the filter tail arrives. A common
                // stereo gate suppresses new and old diffusion at sharp onsets.
                let spike = max(fast/(slow+1e-10),e/(slow*8+1e-10))
                let desired = 1 - guardAmount * min(1,max(0,(spike-1.6)/3.4))
                duck = desired < duck ? desired : duck+releaseA*(desired-duck)
            }
            counter += 1
            if counter >= tickFrames {
                counter=0
                let power = pL+pR
                if power < 1e-14 {
                    targetFraction=0; targetBeta=0; targetProjection=0
                } else {
                    let coherence = min(1,abs(pLR)/sqrt(max(1e-24,pL*pR)))
                    // If the stereo residual is already decorrelated, retain
                    // most of it at its original directions.
                    let need: Float = adaptive ? 0.18+0.82*coherence : 1
                    let c = 0.5 * maximum * need
                    let proj = min(2,max(-2,cov/power))
                    let residualPower = max(0,wetPower - 2*proj*cov+proj*proj*power)
                    // yB = c*x - beta*(AP(x)-proj*x), yA=x-yB.
                    // With stationary statistics, the residual is orthogonal
                    // and beta²*E(residual) = c*(1-c)*E(x), so directional
                    // pair power is preserved. Reduce allocation if the AP
                    // has too little independent energy; never amplify it
                    // without bound. One calibration serves both sides.
                    let maxVariance = min(0.25,0.81*residualPower/power)
                    let cap = 0.5*(1-sqrt(max(0,1-4*maxVariance)))
                    targetFraction=min(c,cap)
                    targetProjection=proj
                    targetBeta = min(0.9,sqrt(targetFraction*(1-targetFraction)*power/max(1e-24,residualPower)))
                }
            }
            fraction += ramp*(targetFraction-fraction)
            beta += ramp*(targetBeta-beta)
            projection += ramp*(targetProjection-projection)
            return duck * (fraction * SIMD2(l,r) - beta * (SIMD2(pl,pr)-projection*SIMD2(l,r)))
        }
    }

    private var left = Split(), right = Split()
    private var bass, middle, treble: Band
    private let a,b,c: Float
    private let bypass: Bool
    private var directionalTarget: DirectionalSendCovariance?

    public init(rate: Double, amount: Double, lowMid: Double, adaptive: Bool, transientProtection: Double, sendCovariance: Double = 0) {
        func unit(_ v: Double)->Float { v.isFinite ? Float(min(1,max(0,v))) : 0 }
        let strength=unit(amount), lower=unit(lowMid)
        bypass=strength==0
        directionalTarget = sendCovariance > 0 ? .init(rate:rate,strength:sendCovariance) : nil
        func pole(_ f:Double)->Float { Float(1-exp(-2*Double.pi*f/rate)) }
        // Gentle overlapping splits. The nominal listening bands are
        // <120, 120–500, 500–2500 and above; actual poles are tuned to
        // limit aggregate pair-power error through the crossovers.
        a=pole(110); b=pole(420); c=pole(1850)
        let guardAmount=unit(transientProtection)
        bass=Band(rate:rate,frequency:650,maximum:strength*lower,adaptive:adaptive,guardAmount:guardAmount)
        middle=Band(rate:rate,frequency:2300,maximum:strength*0.53,adaptive:adaptive,guardAmount:guardAmount)
        treble=Band(rate:rate,frequency:3150,maximum:strength*0.44,adaptive:adaptive,guardAmount:guardAmount)
    }

    /// Sample order matches the existing four-direction renderer. No extra
    /// transport delay; filter state is advanced for each sample, once.
    public func process(_ l: Float, _ r: Float) -> SIMD4<Float> {
        if bypass { return SIMD4(l,r,0,0) }
        let x=left.bands(l,a,b,c), y=right.bands(r,a,b,c)
        let q=bass.tick(x[0],y[0])+middle.tick(x[1],y[1])+treble.tick(x[2],y[2])
        let sends = SIMD4(l-q[0],r-q[1],q[0],q[1])
        return directionalTarget?.process(sends) ?? sends
    }
}
