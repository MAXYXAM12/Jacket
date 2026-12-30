import Foundation
import AVFoundation

enum ResidualRouting {
    struct CenterState {
        var em = 0.0, es = 0.0
        var initialized = false
    }

    /// Pure-DSP coherent center extraction on the decomposed primary buses.
    /// Shared center d = mid * w is placed on the front-center bus and subtracted
    /// from L/R, so L' + C == L and R' + C == R hold exactly. Smooth gain (40 ms
    /// energy envelope, squared coherence) avoids phase coloration and keeps
    /// streaming span-to-span state continuous.
    static func allocate(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>,
                         _ center: UnsafeMutablePointer<Float>?, _ span: Range<Int>,
                         _ amount: Double, _ rate: Double,
                         _ state: inout CenterState, _ cancelled: () -> Bool) -> Bool {
        guard let center, amount > 0, span.upperBound > span.lowerBound else { return true }
        let a = min(1.0, max(0.0, amount))
        let env = 1.0 - exp(-1.0 / (max(1000.0, rate) * 0.04))
        for i in span {
            if i % 16384 == 0 && cancelled() { return false }
            let lv = Double(l[i]), rv = Double(r[i])
            let m = 0.5 * (lv + rv), sd = 0.5 * (lv - rv)
            let msq = m * m, ssq = sd * sd
            if !state.initialized {
                state.em = msq; state.es = ssq; state.initialized = true
            } else {
                state.em += (msq - state.em) * env
                state.es += (ssq - state.es) * env
            }
            let denom = state.em + state.es
            let coh = denom > 1e-12 ? state.em / denom : 0.0
            let w = coh * coh
            let d = m * a * w
            let cf = Float(d)
            center[i] = cf
            l[i] = Float(lv - Double(cf))
            r[i] = Float(rv - Double(cf))
        }
        return !cancelled()
    }

    struct Sender {
        var mGain: Float, sGain: Float
        init(_ config: SpatialPrepConfig, _ amount: Float) {
            mGain = Float(config.midSend)*amount
            sGain = Float(config.sideSend)*amount
        }
    }
    static func route(_ x: UnsafePointer<UnsafeMutablePointer<Float>>,
                      _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>,
                      _ y: UnsafePointer<UnsafeMutablePointer<Float>>, amount: Float,
                      config: SpatialPrepConfig, rate: Double, span: Range<Int>,
                      state: inout Sender, cancelled: () -> Bool) -> Bool {
        let mGain = state.mGain, sGain = state.sGain
        for i in span {
            if i % 16384 == 0 && cancelled() { return false }
            let a = y[0][i], b = y[1][i]
            if mGain == sGain {
                y[0][i] = a*mGain; y[1][i] = b*mGain
            } else {
                let mid = (a+b)*0.5*mGain, side = (a-b)*0.5*sGain
                y[0][i] = mid+side; y[1][i] = mid-side
            }
            l[i] = x[0][i]-y[0][i]; r[i] = x[1][i]-y[1][i]
        }
        return true
    }
}
