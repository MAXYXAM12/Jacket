import Foundation
import Accelerate

// R9 uses one 48 kHz clock. PCM and trajectories are always frame-major.
enum R9 {
    typealias V = SIMD2<Double>
    typealias H = SIMD4<Double> // Hermitian [LL, RR, Re(LR*), Im(LR*)]
    typealias Q = SIMD3<Double>
    typealias PCM = [SIMD2<Float>]
    static let step = 2560, bins = 257, rad = Double.pi/2
    static let epsilon = 1e-18
    enum Failure: Error { case invalid, fft, cancelled, hq, reconstruction, placement }
    struct Z {
        var l = V.zero, r = V.zero
        var cov: H {
            let s = mul(l,conj(r))
            return H(norm(l),norm(r),s.x,s.y)
        }
    }
    static func mul(_ a:V,_ b:V)->V { V(a.x*b.x-a.y*b.y,a.x*b.y+a.y*b.x) }
    static func conj(_ a:V)->V { V(a.x,-a.y) }
    static func norm(_ a:V)->Double { a.x*a.x+a.y*a.y }
    static func dot(_ a:Q,_ b:Q)->Double { (a*b).sum() }
    static func clip(_ x:Double,_ a:Double=0,_ b:Double=1)->Double { min(b,max(a,x)) }
    static func gain(_ p:Double)->V {
        let a = (p+1)*Double.pi/4
        return V(cos(a),sin(a))
    }
    static func proj(_ p:Double)->H {
        let g = gain(p)
        return H(g.x*g.x,g.y*g.y,g.x*g.y,0)
    }
    static func shape(_ m:H)->Q { Q(m.x-m.y,2*m.z,2*m.w) }
    static func unpack(_ q:Q)->H { H(1+q.x,1-q.x,q.y,q.z)*0.5 }
    static func bounded(_ q:Q)->Q { q * min(1,0.9998/max(1e-15,sqrt(dot(q,q)))) }
    static func trace(_ a:H,_ b:H)->Double {
        let v = a*b
        return v.x+v.y+2*(v.z+v.w)
    }
    static func det(_ a:H)->Double { a.x*a.y-a.z*a.z-a.w*a.w }
    static func inv(_ a:H,_ minimum:Double=1e-25)->H {
        H(a.y,a.x,-a.z,-a.w)/max(minimum,det(a))
    }
    static func apply(_ m:H,_ z:Z)->Z {
        let c = V(m.z,m.w)
        return Z(l:z.l*m.x+mul(c,z.r),r:z.r*m.y+mul(conj(c),z.l))
    }
    static func quant(_ x:[Double],_ f:Double=0.5)->Double {
        if x.isEmpty { return 0 }
        let a = x.sorted()
        return at(a,Double(a.count-1)*f)
    }
    static func at(_ a:[Double],_ t:Double)->Double {
        let u = clip(t,0,Double(a.count-1)), j = Int(u)
        return a[j]+(a[min(j+1,a.count-1)]-a[j])*(u-Double(j))
    }
    static func reflect(_ x:Int,_ n:Int)->Int {
        let k = (x % (2*n)+2*n) % (2*n)
        return k < n ? k : 2*n-1-k
    }
    static func gaussian(_ a:[Double],_ sigma:Double,_ edge:Int=0)->[Double] {
        let r = Int(4*sigma+0.5)
        let w = (-r...r).map { exp(-0.5*Double($0*$0)/(sigma*sigma)) }
        let s = w.reduce(0,+)
        return a.indices.map { i in
            var y = 0.0
            for j in -r...r {
                let k = i+j
                if edge == 2 && !a.indices.contains(k) { continue }
                y += w[j+r]*a[edge == 1 ? min(a.count-1,max(0,k)) : reflect(k,a.count)]
            }
            return y/s
        }
    }
    static func fill(_ y:[Double])->[Double] {
        let good = y.indices.filter { y[$0].isFinite }
        guard var last = good.first else { return y }
        var out = y
        for i in 0..<last { out[i] = y[last] }
        for i in good.dropFirst() {
            for j in last..<i { out[j] = y[last]+(y[i]-y[last])*Double(j-last)/Double(i-last) }
            last = i
        }
        for j in last..<y.count { out[j] = y[last] }
        return out
    }
    static func box(_ a:[H],_ f:Int,_ dt:Int,_ df:Int)->[H] {
        let nt = a.count/f
        var tmp = a, result = a
        for j in 0..<f {
            var s = H.zero
            for u in -dt...dt { s += a[reflect(u,nt)*f+j] }
            for t in 0..<nt {
                tmp[t*f+j] = s/Double(2*dt+1)
                s += a[reflect(t+dt+1,nt)*f+j]-a[reflect(t-dt,nt)*f+j]
            }
        }
        for t in 0..<nt {
            let i = t*f
            var s = H.zero
            for u in -df...df { s += tmp[i+reflect(u,f)] }
            for j in 0..<f {
                result[i+j] = s/Double(2*df+1)
                s += tmp[i+reflect(j+df+1,f)]-tmp[i+reflect(j-df,f)]
            }
        }
        return result
    }

    final class FFT {
        let n:Int, plan:FFTSetupD, bits:vDSP_Length
        var a:[Double], b:[Double]
        init(_ n:Int) throws {
            self.n = n
            bits = vDSP_Length(n.trailingZeroBitCount)
            guard let p = vDSP_create_fftsetupD(bits, FFTRadix(kFFTRadix2)) else { throw Failure.fft }
            plan = p
            a = .init(repeating:0,count:n)
            b = a
        }
        deinit { vDSP_destroy_fftsetupD(plan) }
        func run(_ inverse:Bool) {
            a.withUnsafeMutableBufferPointer { x in
                b.withUnsafeMutableBufferPointer { y in
                    var z = DSPDoubleSplitComplex(realp:x.baseAddress!,imagp:y.baseAddress!)
                    vDSP_fft_zipD(plan,&z,1,bits,FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
                }
            }
        }
        func forward(_ x:PCM,_ start:Int,_ window:[Double])->[Z] {
            var z = [Z](repeating:Z(),count:n/2+1)
            for c in 0..<2 {
                for i in 0..<n {
                    a[i] = x.indices.contains(i+start) ? Double(x[i+start][c])*window[i] : 0
                    b[i] = 0
                }
                run(false)
                for f in z.indices {
                    if c == 0 { z[f].l = V(a[f],b[f]) }
                    else { z[f].r = V(a[f],b[f]) }
                }
            }
            return z
        }
        func add(_ z:[Z],_ start:Int,_ window:[Double],_ out:inout PCM) {
            for c in 0..<2 {
                for f in 0...n/2 {
                    let v = c == 0 ? z[f].l : z[f].r
                    a[f] = v.x
                    b[f] = v.y
                    if f > 0 && f < n/2 { a[n-f] = v.x; b[n-f] = -v.y }
                }
                run(true)
                for i in max(0,-start)..<min(n,out.count-start) {
                    out[start+i][c] += Float(a[i]*window[i]/Double(n))
                }
            }
        }
    }
    static func hann(_ n:Int)->[Double] {
        (0..<n).map { 0.5-0.5*cos(2*Double.pi*Double($0)/Double(n)) }
    }
    // scipy.istft divides by the actual squared-window sum. Near finite
    // record boundaries there are fewer than four overlapping Hann windows.
    static func restoreEdges(_ x:inout PCM,_ frames:Int) {
        let w = hann(1024)
        let end = (frames-1)*256
        for i in 0..<min(256,x.count) {
            let missing = w[768+i]
            x[i] *= Float(1.5/(1.5-missing*missing))
        }
        for i in max(0,end-255)..<x.count {
            let missing = w[i-end+256]
            x[i] *= Float(1.5/(1.5-missing*missing))
        }
    }
    struct Grid {
        let z:[[Z]], raw:[H], c:[H], n:Double, nt:Int, level:[Double], size:Int
        init(_ x:PCM) throws {
            let fft = try FFT(1024), win = hann(1024).map{$0/512}
            var frames = [[Z]]()
            for i in 0...((x.count+255)/256) { frames.append(fft.forward(x,i*256-512,win)) }
            let v = frames.flatMap { $0.map { $0.cov } }
            let avg = box(v,513,5,1)
            var obs = [H](), levels = [Double](repeating:0,count:bins)
            let count = (x.count+step-1)/step
            for i in 0..<count {
                for f in 0..<bins {
                    var h = avg[i*5130+2*f]
                    h.x = max(0,h.x); h.y = max(0,h.y)
                    levels[f] += (h.x+h.y)/Double(count)
                    obs.append(h)
                }
            }
            let scale = max(1e-18,levels.reduce(0,+)/Double(bins))
            level = levels.map{$0/scale}
            n = max(0.00015,quant(level,0.1)*0.5)
            nt = count; size = x.count; z = frames; raw = v; c = obs.map{$0/scale}
        }
    }
}
