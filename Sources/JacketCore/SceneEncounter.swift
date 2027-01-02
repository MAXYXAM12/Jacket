import Foundation

struct SceneMoment {
    var angle: Double
    var width: Double
    var energy: Double
}

// Same feature order, mirror averaging and auxiliary head as Lab R9 link9.py.
enum SceneEncounter {
    struct Estimate {
        let turn: Double
        let contrast: [Double]
    }

    static func predict(_ window: [SceneMoment], drift: Double = 0) -> Estimate? {
        let params = SceneWeights.values
        guard window.count == 37, params.count == 9081 else { return nil }
        let base = 0.6 * window[18].angle + 0.2 * (window[17].angle + window[19].angle)
        let logs = window.map { log(max(1e-9, $0.energy)) }
        let mean = logs.reduce(0,+) / 37
        func side(_ sign: Double) -> [Double] {
            var x = [Double]()
            for (i,m) in window.enumerated() {
                let shift = drift * Double(i - 18)
                x.append(sign * (m.angle + shift - base) / (0.021 + m.width))
            }
            x.append(contentsOf: window.map { $0.width })
            x.append(contentsOf: logs.map { $0 - mean })
            for i in 1...18 { let p = x[18-i] * x[18+i]; x.append(p) }
            for i in x.indices {
                x[i] = min(5,max(-5,(x[i] - params[i]) / params[129+i]))
            }
            var offset = 258
            for size in [56,24,7] {
                let bias = offset + size * x.count
                var y = Array(params[bias..<(bias+size)])
                for i in x.indices {
                    let start = offset + size*i
                    for j in 0..<size { y[j] += x[i] * params[start+j] }
                }
                if size != 7 { for j in y.indices { y[j] = tanh(y[j]) } }
                offset = bias + size
                x = y
            }
            return x
        }
        let left = side(1), right = side(-1)
        let logit = max(-30,min(30,(left[0]+right[0])*0.5))
        let diff = (1...6).map { (left[$0]-right[$0])*0.5 }
        return Estimate(turn: 1/(1+exp(-logit)), contrast: diff)
    }
}

struct SceneCov {
    var a = 0.0, b = 0.0, c = 0.0
    var trace: Double { a+b }
    mutating func add(_ x: Double, _ y: Double, _ xy: Double) {
        a += x
        b += y
        c += xy
    }
}

// R9 online9.py restricted to two moving sources with two spectral bases each.
// No allocations on the device callback: this state lives in file preparation.
struct SceneFactorizer {
    let bins: Int
    private var w: [Double], h: [Double], top: [Double], bottom: [Double]
    private var fresh = true
    init(bins: Int) {
        self.bins = bins
        w = Array(repeating: 0, count: bins*4)
        h = Array(repeating: 0.25, count: 4)
        top = Array(repeating: 0, count: bins*4)
        bottom = Array(repeating: 0, count: bins*4)
    }

    private mutating func normalize() {
        for j in 0..<4 {
            var sum = 0.0
            for f in 0..<bins { sum += w[4*f+j] }
            let scale = max(1e-12,sum / Double(bins))
            h[j] *= scale
            for f in 0..<bins {
                let i = 4*f+j
                w[i] /= scale
                top[i] /= scale
                bottom[i] *= scale
            }
        }
    }

    mutating func step(_ frame: [SceneCov], pans: [Double], noise: Double) -> [Double] {
        precondition(frame.count == bins && bins > 1 && pans.count == 2 && noise > 0)
        let l = pans.map { cos(($0+1)*Double.pi/4) }
        let r = pans.map { sin(($0+1)*Double.pi/4) }
        let y = frame.map { max(0,$0.trace-2*noise) }
        if fresh {
            for f in 0..<bins {
                let mix = 0.17 + 0.66 * Double(f) / Double(bins-1)
                for j in 0..<4 { w[4*f+j] = (y[f]+noise) * (j%2 == 0 ? mix : 1-mix) }
            }
            normalize()
            h = Array(repeating: 0.25, count: 4)
            fresh = false
        }
        let level = max(noise,y.reduce(0,+)/Double(bins)) / max(1e-15,h.reduce(0,+))
        for j in 0..<4 { h[j] *= level }
        var powers = [Double](repeating: 0,count: bins*2)
        for pass in 0...7 {
            var numerator = [Double](repeating: 0,count: 4)
            var denominator = numerator
            for f in 0..<bins {
                let j = 4*f
                let p = w[j]*h[0]+w[j+1]*h[1]
                let q = w[j+2]*h[2]+w[j+3]*h[3]
                if pass == 7 {
                    powers[f*2] = p
                    powers[f*2+1] = q
                    continue
                }
                let aa = noise+p*l[0]*l[0]+q*l[1]*l[1]
                let bb = noise+p*r[0]*r[0]+q*r[1]*r[1]
                let cc = p*l[0]*r[0]+q*l[1]*r[1]
                let det = max(1e-25,aa*bb-cc*cc)
                let v = frame[f]
                for k in 0..<2 {
                    let x = (bb*l[k]-cc*r[k])/det
                    let z = (aa*r[k]-cc*l[k])/det
                    let plus = max(0,x*x*v.a + z*z*v.b + 2*x*z*v.c)
                    let minus = max(0,x*l[k]+z*r[k])
                    for idx in (2*k)...(2*k+1) {
                        let i = j+idx
                        if pass == 6 {
                            top[i] = 0.95*top[i]+w[i]*w[i]*h[idx]*plus
                            bottom[i] = 0.95*bottom[i]+h[idx]*minus
                            w[i] = max(1e-7,sqrt(top[i]/(bottom[i]+1e-20)))
                        } else {
                            numerator[idx] += plus*w[i]
                            denominator[idx] += minus*w[i]
                        }
                    }
                }
            }
            if pass == 6 { normalize() }
            if pass < 6 {
                for j in 0..<4 {
                    let mul = min(25,max(0.04,numerator[j]/(denominator[j]+1e-20)))
                    h[j] = max(1e-10,h[j]*sqrt(mul))
                }
            }
        }
        return powers
    }
}

@_spi(Validation) public enum NextModelValidation {
    public static func validate() -> Bool {
        var m: [SceneMoment] = []
        for i in -18...18 {
            let t = Double(i)
            m.append(SceneMoment(angle: sin(t*0.16)*0.13, width: abs(t)*0.034, energy: 1+0.25*cos(t*0.52)))
        }
        guard let r = SceneEncounter.predict(m), abs(r.turn - 0.0054668067) < 0.00002,
              abs(r.contrast[0] + 0.50108886) < 0.00002,
              abs(r.contrast[5] - 0.45989293) < 0.00002 else { return false }
        var model = SceneFactorizer(bins:8)
        var p = [Double]()
        for t in 0..<5 {
            var frame = [SceneCov]()
            for i in 0..<8 {
                let f = Double(i)
                frame.append(SceneCov(a: f*0.1+0.1+Double(t)*0.05,b: 0.9-0.08*f,c: 0.13+0.01*f))
            }
            p = model.step(frame,pans:[-0.4,0.65],noise:0.03)
        }
        return abs(p[6]-0.88071082) < 1e-5 && abs(p[11]-0.67919242) < 1e-5
    }
}
