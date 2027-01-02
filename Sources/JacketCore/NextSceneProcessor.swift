import Foundation
import Accelerate

/// Stereo input -> identity-independent L/C/R feeds. The three existing mono
/// players are ordered C,L,R. HRTF HQ is applied later in SpatialRenderer.
final class NextSceneProcessor {
    private let fftSize: Int
    private let rate: Double
    private let setup: FFTSetupD
    private let logSize: vDSP_Length
    private let window: [Double]
    private let bins: Int
    private let period: Int

    init?(rate: Double) {
        guard rate.isFinite, rate >= 8000, rate <= 768000, SceneWeights.values.count == 9081 else { return nil }
        let n = 1 << min(14,max(8,Int(log2(rate * 1024 / 48000).rounded())))
        let logN = vDSP_Length(n.trailingZeroBitCount)
        guard let plan = vDSP_create_fftsetupD(logN, FFTRadix(kFFTRadix2)) else { return nil }
        fftSize = n
        self.rate = rate
        setup = plan
        logSize = logN
        bins = min(n/4, Int(9900 * Double(n) / (2*rate)) + 1)
        period = max(1, Int((rate * (2560.0/48000.0) / Double(n/4)).rounded()))
        window = (0..<n).map { sin(Double.pi*Double($0)/Double(n)) }
    }
    deinit { vDSP_destroy_fftsetupD(setup) }

    private func fft(_ real: inout [Double], _ imag: inout [Double], inverse: Bool = false) {
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, logSize, FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
    }

    private func read(_ src: UnsafePointer<Float>, _ start: Int, _ count: Int,
                      _ re: inout [Double], _ im: inout [Double]) {
        for i in 0..<fftSize {
            let j = start+i
            re[i] = j >= 0 && j < count ? Double(src[j])*window[i] : 0
            im[i] = 0
        }
        fft(&re,&im)
    }

    private struct Guide {
        var reliability = 1.0
        var correction = 0.0
        var swap = false
    }

    // Look ahead only during file preparation. A low-confidence association can
    // reduce center send, but never relocates the left or right residual.
    private func guides(_ m: [SceneMoment]) -> [Guide] {
        var g = Array(repeating: Guide(),count:m.count)
        guard m.count >= 37 else { return g }
        var last = -37
        var swap = false
        for i in 18..<(m.count-18) {
            guard i-last >= 19, m[i].width < 0.09, abs(m[i].angle) < 0.7,
                  m[i].width <= m[i-1].width, m[i].width < m[i+1].width else { continue }
            let w = Array(m[(i-18)...(i+18)])
            let energy = w.map { $0.energy }
            guard w.prefix(10).map({ $0.width }).reduce(0,+) > 1.8,
                  w.suffix(10).map({ $0.width }).reduce(0,+) > 1.8,
                  (energy.min() ?? 0) > 0.12*energy.reduce(0,+)/37,
                  let score = SceneEncounter.predict(w),
                  let lo = SceneEncounter.predict(w, drift: -0.009),
                  let hi = SceneEncounter.predict(w, drift: 0.009) else { continue }
            let cross = score.turn < 0.1 && max(lo.turn,hi.turn) < 0.28
            let turn = score.turn > 0.9 && min(lo.turn,hi.turn) > 0.72
            let certainty = cross || turn ? 1.0 : 0.42
            for offset in -9...9 {
                let t = i+offset
                let weight = 1-abs(Double(offset))/10
                let idx = offset < 0 ? 1 : 4
                let bias = score.contrast[idx] * m[t].width
                g[t].correction = -min(0.075,max(-0.075,bias))*weight
                g[t].reliability = 1 - (1-certainty)*weight
            }
            if cross {
                for j in (last < 0 ? 0 : last)..<i { g[j].swap = swap }
                swap.toggle()
            } else if last >= 0 {
                for j in last..<i { g[j].swap = swap }
            }
            last = i
        }
        if last >= 0 { for j in last..<m.count { g[j].swap = swap } }
        return g
    }

    private func masks(_ frames: [[SceneCov]], _ cancel: () -> Bool) -> [[Double]]? {
        var moments = [SceneMoment]()
        var floors = [Double]()
        for row in frames {
            let power = row.map { $0.trace }.sorted()
            let noise = max(1e-12,0.35*power[bins/10])
            var sum = SceneCov()
            for v in row where v.trace > 6*noise { sum.add(v.a-noise,v.b-noise,v.c) }
            let mag = hypot(sum.b-sum.a,2*sum.c)
            let coherence = min(1,mag/max(1e-12,sum.trace))
            moments.append(SceneMoment(angle: atan2(sum.b-sum.a,2*sum.c)*2/Double.pi,
                                       width: acos(coherence)*2/Double.pi, energy: sum.trace))
            floors.append(noise)
        }
        let guide = guides(moments)
        var model = SceneFactorizer(bins: bins)
        var result = [[Double]]()
        for t in frames.indices {
            if t%16 == 0 && cancel() { return nil }
            let row = frames[t], m = moments[t], hint = guide[t], floor = floors[t]
            var mask = [Double](repeating:0,count:bins)
            if m.energy < 1e-11 {
                model = SceneFactorizer(bins: bins)
                result.append(mask)
                continue
            }
            let mid = m.angle+hint.correction
            let gap = min(0.92,max(0.015,m.width))
            var pans = [max(-1,min(1,mid-gap)),max(-1,min(1,mid+gap))]
            if hint.swap { pans.reverse() }
            let p = model.step(row,pans:pans,noise:floor)
            let center = pans.map { max(0,1-abs($0)) }
            for f in 1..<(bins-1) {
                let hz = Double(f*2)*rate/Double(fftSize)
                let band = min(1,max(0,(hz-570)/380))*min(1,max(0,(8300-hz)/1350))
                if band == 0 { continue }
                let v = row[f]
                let direct = max(0,min(1,2*v.c / max(1e-12,v.trace)))
                let noiseGate = max(0,1-2*floor/max(1e-12,v.trace))
                let p0 = p[f*2], p1 = p[f*2+1]
                let shared = (p0*center[0] + p1*center[1]) / max(1e-12,p0+p1+floor)
                // Sum over both directions: invariant under a simultaneous
                // permutation of the source estimates and their steering vectors.
                let amount = band * direct * direct * noiseGate
                mask[f] = amount * (0.4+0.6*shared) * hint.reliability
                if !mask[f].isFinite { return nil }
            }
            result.append(mask)
        }
        return result
    }

    @discardableResult
    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                 center: UnsafeMutablePointer<Float>, outL: UnsafeMutablePointer<Float>,
                 outR: UnsafeMutablePointer<Float>, count: Int, amount: Double,
                 cancelled: () -> Bool) -> Bool {
        guard count > 0, amount.isFinite else { return false }
        let n = fftSize, hop = n/4
        let steps = (count+hop-1)/hop + 3
        let blocks = (steps+period-1)/period
        let zero = [Double](repeating:0,count:n)
        var x = zero, u = zero, y = zero, v = zero
        var cov = [[SceneCov]]()
        var frame = [SceneCov](repeating:SceneCov(),count:bins)
        let scale = 1 / (Double(n)*Double(n)*Double(2*period))
        for t in 0..<steps {
            if t%16 == 0 && cancelled() { return false }
            let start = (t-3)*hop
            read(left,start,count,&x,&u)
            read(right,start,count,&y,&v)
            for k in 0..<(bins*2) {
                let aa = (x[k]*x[k]+u[k]*u[k])*scale
                let bb = (y[k]*y[k]+v[k]*v[k])*scale
                frame[k/2].add(aa,bb,(x[k]*y[k]+u[k]*v[k])*scale)
            }
            if (t+1)%period == 0 || t+1 == steps {
                cov.append(frame)
                frame = [SceneCov](repeating:SceneCov(),count:bins)
            }
        }
        guard let gains = masks(cov,cancelled), gains.count == blocks else { return false }
        center.update(repeating:0,count:count)
        let strength = min(1,max(0,amount))
        for t in 0..<steps {
            if t%16 == 0 && cancelled() { return false }
            let start = (t-3)*hop
            for i in 0..<n {
                let j = start+i
                let mid = j >= 0 && j < count ? (Double(left[j])+Double(right[j]))*0.5 : 0
                x[i] = mid*window[i]
                u[i] = 0
            }
            fft(&x,&u)
            let pos = max(0,(Double(t)+0.5)/Double(period)-0.5)
            let a = Int(pos), b = min(a+1,blocks-1)
            let f = pos-Double(a)
            for k in 0...n/2 {
                let index = k/2
                let value = index < bins ? (1-f)*gains[a][index]+f*gains[b][index] : 0
                x[k] *= value
                u[k] *= value
                if k > 0 && k < n/2 { x[n-k] = x[k]; u[n-k] = -u[k] }
            }
            fft(&x,&u,inverse:true)
            // The four overlapping sine windows sum to two in squared amplitude.
            let factor = strength * sqrt(2.0) / (2*Double(n))
            for i in max(0,-start)..<min(n,count-start) {
                center[start+i] += Float(x[i]*window[i]*factor)
            }
        }
        for i in 0..<count {
            if i%16384 == 0 && cancelled() { return false }
            let share = center[i] * Float(1/sqrt(2.0))
            outL[i] = left[i]-share
            outR[i] = right[i]-share
            if !outL[i].isFinite || !outR[i].isFinite { return false }
        }
        return true
    }
}
