import Foundation

extension R9 {
    // H[t,k] and W[f,k] each contain two nonnegative bases. Static R5 uses one.
    struct Factors {
        let nt:Int, k:Int
        var a:[V], w:[V]
        init(_ raw:[Double],_ n:Int,_ count:Int,single:Bool=false) {
            nt = n; k = count
            a = .init(repeating:.zero,count:n*count)
            w = .init(repeating:.zero,count:bins*count)
            for j in 0..<count {
                var mean = [Double](repeating:0,count:n), avg = [Double](repeating:0,count:bins)
                for t in 0..<n { for f in 0..<bins {
                    let x = raw[(t*bins+f)*count+j]
                    mean[t] += x/Double(bins); avg[f] += x/Double(n)
                } }
                let level = avg.reduce(0,+)/Double(bins)
                if single {
                    for t in 0..<n { a[t*count+j].x = (mean[t]+0.003)/(level+0.003) }
                    for f in 0..<bins { w[f*count+j].x = avg[f]+0.003 }
                    continue
                }
                let ref = avg.map{sqrt($0/(level+epsilon))}
                var shape = [[Double]]()
                for t in 0..<n {
                    let d = mean[t]+epsilon
                    shape.append((0..<bins).map{sqrt(raw[(t*bins+$0)*count+j]/d)})
                }
                func far(_ base:[Double])->[Double] {
                    var best = -1.0, row = 0
                    for t in 0..<n {
                        let score = distance(shape[t],base)*sqrt(mean[t])
                        if score>best { best = score; row = t }
                    }
                    return shape[row]
                }
                let first = far(ref), diff = zip(far(first),first).map{$0-$1}
                let norm = inner(diff,diff)+epsilon
                for t in 0..<n {
                    let coef = clip(inner(zip(shape[t],first).map{$0-$1},diff)/norm)
                    let mix = V(coef,1-coef)*0.96+0.02
                    a[t*count+j] = mix*mean[t]+0.00001
                    for f in 0..<bins { w[f*count+j] += mix*raw[(t*bins+f)*count+j] }
                }
                var m = V.zero
                for f in 0..<bins { m += w[f*count+j] }
                m = m/Double(bins)+epsilon
                for f in 0..<bins { w[f*count+j] = w[f*count+j]/m+0.0001 }
            }
        }
        func powers()->[Double] {
            var p = [Double](repeating:0,count:nt*bins*k)
            for t in 0..<nt { for f in 0..<bins { for j in 0..<k {
                p[(t*bins+f)*k+j] = (a[t*k+j]*w[f*k+j]).sum()
            } } }
            return p
        }
        func update(_ c:[H],_ n:Double,_ design:[H],_ temporal:Bool,_ single:Bool)->[V] {
            var num = temporal ? a : w
            for i in num.indices { num[i] = .zero }
            var den = num
            for t in 0..<nt { for f in 0..<bins {
                let i = t*bins+f
                var h = H(n,n,0,0)
                for j in 0..<k {
                    let ta = t*k+j, fw = f*k+j
                    let weight:Double = (a[ta]*w[fw]).sum()
                    h += design[ta]*weight
                }
                let u = inv(h)
                for j in 0..<k {
                    let d = design[t*k+j]
                    let plus = trace(c[i],sandwich(u,d))
                    let minus = trace(u,d)
                    let y = temporal ? w[f*k+j] : a[t*k+j]
                    let idx = (temporal ? t : f)*k+j
                    num[idx] += y*max(0,plus); den[idx] += y*max(0,minus)
                }
            } }
            var result = temporal ? a : w
            let limit = single ? 10.0 : 25.0
            for i in result.indices {
                let r = num[i]/(den[i]+epsilon)
                result[i] *= V(sqrt(clip(r.x,1/limit,limit)),sqrt(clip(r.y,1/limit,limit)))
            }
            return result
        }
        mutating func iterate(_ c:[H],_ n:Double,_ d:[H],single:Bool=false) {
            w = update(c,n,d,false,single)
            a = update(c,n,d,true,single)
            for j in 0..<k {
                var avg = V.zero
                if single {
                    for t in 0..<nt { avg += a[t*k+j] }
                    avg = V(max(0.001,avg.x/Double(nt)),1)
                    for t in 0..<nt { a[t*k+j] /= avg }
                    for f in 0..<bins { w[f*k+j] *= avg }
                } else {
                    for f in 0..<bins { avg += w[f*k+j] }
                    avg = V(max(epsilon,avg.x/Double(bins)),max(epsilon,avg.y/Double(bins)))
                    for f in 0..<bins { w[f*k+j] /= avg }
                    for t in 0..<nt { a[t*k+j] *= avg }
                }
            }
        }
        func lift(_ t:Int,_ f:Int,_ j:Int,_ stride:Int)->Double {
            let i = min(t/stride,nt-1), b = f/2
            let x = a[i*k+j], y = w[b*k+j]
            let h = x+(a[min(i+1,nt-1)*k+j]-x)*(Double(t%stride)/Double(stride))
            let v = f%2 == 0 ? y : (y+w[(b+1)*k+j])*0.5
            return (h*v).sum()
        }
    }
    // A B A for 2x2 Hermitian matrices. Cayley-Hamilton removes complex temporaries.
    static func sandwich(_ a:H,_ b:H)->H {
        a*trace(a,b)-H(b.y,b.x,-b.z,-b.w)*det(a)
    }
    static func directions(_ tracks:Tracks)->[H] {
        var d = [H]()
        for t in tracks.paths[0].indices { for p in tracks.paths { d.append(proj(p[t])) } }
        return d
    }
    static func fit(_ g:Grid,_ d:[H],_ k:Int,_ cancel:()->Bool)throws->Factors {
        var raw = [Double](repeating:0,count:g.c.count*k)
        for (i,h) in g.c.enumerated() {
            let power = h.x+h.y
            var sum = epsilon
            for j in 0..<k {
                let p = d[(i/bins)*k+j]
                let dev = h.x*p.y+h.y*p.x-2*h.z*p.z
                let v = pow(0.022+max(0,dev)/(power+epsilon),-2.5)
                raw[i*k+j] = v; sum += v
            }
            for j in 0..<k { raw[i*k+j] *= max(0,power-2*g.n)/sum }
        }
        var state = Factors(raw,g.nt,k)
        for _ in 0..<10 {
            if cancel() { throw Failure.cancelled }
            state.iterate(g.c,g.n,d)
        }
        return state
    }
    // Per-bin, sample-causal update for R9-online and the explicit-direction live kernel.
    struct Online {
        let count:Int, k:Int, decay:Double
        var w:[V], h:[V], top:[V], bottom:[V], fresh = true
        init(_ f:Int,_ k:Int,_ decay:Double=0.95) {
            count = f; self.k = k; self.decay = decay
            w = .init(repeating:.zero,count:f*k); top = w; bottom = w
            h = .init(repeating:.zero,count:k)
        }
        mutating func step(_ c:ArraySlice<H>,_ p:[Double],_ n:Double)->[Double] {
            let d = p.map(proj)
            let y = c.map{max(0,$0.x+$0.y-2*n)}
            let level = y.reduce(0,+)/Double(count)
            if fresh {
                var scale = V.zero
                for f in 0..<count {
                    let r = 0.17+0.66*Double(f)/Double(count-1)
                    let b = V(r,1-r)*(y[f]+n)
                    scale += b
                    for j in 0..<k { w[f*k+j] = b }
                }
                for i in w.indices { w[i] /= scale/Double(count) }
                for j in 0..<k { h[j] = V(repeating:(level+n)/Double(2*k)) }
                fresh = false
            }
            let gain = max(n,level)/max(1e-15,h.reduce(0.0){$0+$1.sum()})
            for j in 0..<k { h[j] *= gain }
            for pass in 0...6 {
                var num = [V](repeating:.zero,count:k), den = num
                for f in 0..<count {
                    var m = H(n,n,0,0)
                    for j in 0..<k {
                        let power:Double = (w[f*k+j]*h[j]).sum()
                        m += d[j]*power
                    }
                    let u = inv(m), a = sandwich(u,c[c.startIndex+f])
                    for j in 0..<k {
                        let i = f*k+j, plus = max(0,trace(a,d[j])), minus = max(0,trace(u,d[j]))
                        if pass<6 { num[j] += w[i]*plus; den[j] += w[i]*minus }
                        else {
                            top[i] = top[i]*decay+w[i]*w[i]*h[j]*plus
                            bottom[i] = bottom[i]*decay+h[j]*minus
                            let v = top[i]/(bottom[i]+1e-20)
                            w[i] = V(max(1e-7,sqrt(v.x)),max(1e-7,sqrt(v.y)))
                        }
                    }
                }
                for j in 0..<k {
                    if pass<6 {
                        let r = num[j]/(den[j]+1e-20)
                        for b in 0...1 { h[j][b] = max(1e-10,h[j][b]*sqrt(clip(r[b],0.04,25))) }
                    } else {
                        var m = V.zero
                        for f in 0..<count { m += w[f*k+j] }
                        m /= Double(count); h[j] *= m
                        for f in 0..<count {
                            let i = f*k+j
                            w[i] /= m; top[i] /= m; bottom[i] *= m
                        }
                    }
                }
            }
            return w.indices.map{(w[$0]*h[$0%k]).sum()}
        }
    }
}
