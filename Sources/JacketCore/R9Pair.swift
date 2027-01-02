import Foundation

extension R9 {
    static func cross(_ a:Q,_ b:Q)->Q {
        Q(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
    }
    struct Pencil {
        var a = Q.zero, b = Q.zero, c = Q.zero, v = 0.0
        mutating func add(_ x:H) {
            let u = Q(x.x,x.y,x.z)
            a += u*x.x; b += u*x.y; c += u*x.z; v += x.w*x.w
        }
        func solve(_ floor:Double)->H {
            // Eigenvalues of diag(-1,1,1) times the real moment Gram matrix.
            let x = -a, y = b, z = c
            let mean = (x.x+y.y+z.z)/3
            let xx = x-Q(mean,0,0), yy = y-Q(0,mean,0), zz = z-Q(0,0,mean)
            var s = xx.x*xx.x+yy.y*yy.y+zz.z*zz.z
            s += 2*(xx.y*yy.x+xx.z*zz.x+yy.z*zz.y)
            let scale = sqrt(max(1e-60,s/6))
            let theta = acos(clip(dot(xx,cross(yy,zz))/(2*scale*scale*scale),-1,1))/3
            let top = mean+2*scale*cos(theta)
            let mid = mean+2*scale*cos(theta-2*Double.pi/3)
            let i = x-Q(mid,0,0), j = y-Q(0,mid,0), k = z-Q(0,0,mid)
            let candidates = [cross(i,j),cross(i,k),cross(j,k)]
            var e = candidates.max{dot($0,$0)<dot($1,$1)}!
            e /= max(1e-70,hypot(e.y,e.z))
            if e.z<0 { e = -e }
            let center = atan2(e.y,e.z)/rad, delta = acos(clip(-e.x,-1,1))/rad
            return H(center-delta,center+delta,mid/max(floor,v),top/max(floor,v))
        }
    }
    static func smoothPair(_ y:[Double],_ weights:[Double])->[Double] {
        // Banded Cholesky of diag(w) + 42 D2' D2.
        let n = y.count
        var a = weights.map{$0+1e-8}, b = [Double](repeating:0,count:n), c = b, x = y
        for i in 2..<n {
            a[i-2] += 42; a[i-1] += 168; a[i] += 42
            b[i] -= 84; b[i-1] -= 84; c[i] += 42
        }
        for i in y.indices {
            x[i] *= weights[i]
            if i>=2 { c[i] /= a[i-2]; b[i] -= c[i]*b[i-1]; x[i] -= c[i]*x[i-2] }
            if i>=1 { b[i] /= a[i-1]; x[i] -= b[i]*x[i-1] }
            a[i] = sqrt(a[i]-b[i]*b[i]-c[i]*c[i])
            x[i] /= a[i]
        }
        for i in y.indices.reversed() {
            if i+1<n { x[i] -= b[i+1]*x[i+1] }
            if i+2<n { x[i] -= c[i+2]*x[i+2] }
            x[i] /= a[i]
        }
        return x
    }
    static func completePair(_ g:Grid,_ d:Detection)->Tracks? {
        guard d.quad<=0.075,g.n<=0.1,d.purity>=0.1 else { return nil }
        let n = g.nt
        var pencil = [Pencil](repeating:Pencil(),count:n)
        var avg = [Double](), spread = avg, energy = avg
        for t in 0..<n {
            var sum = Q.zero
            for i in 0..<bins {
                let h = g.c[t*bins+i], p = h.x+h.y
                let x = H(p-2*g.n,h.y-h.x,2*h.z,2*h.w)
                if p>7*g.n { sum += Q(x.x,x.y,x.z) }
                if x.x>8*g.n { pencil[t].add(x) }
            }
            energy.append(sum.x)
            avg.append(atan2(sum.y,sum.z)/rad)
            spread.append(acos(clip(hypot(sum.y,sum.z)/(sum.x+1e-10)))/rad)
        }
        for key in [\Pencil.a,\Pencil.b,\Pencil.c] {
            for i in 0..<3 {
                let a = gaussian(pencil.map{$0[keyPath:key][i]},0.85)
                for t in 0..<n { pencil[t][keyPath:key][i] = a[t] }
            }
        }
        let im = gaussian(pencil.map{$0.v},0.85)
        for t in 0..<n { pencil[t].v = im[t] }
        let cand = pencil.map{$0.solve(1e-14)}
        var center:[Double], gap:[Double], valid = [Bool](repeating:true,count:n)
        let sparse = d.purity>0.31
        if sparse {
            var lo = [Double](repeating:.nan,count:n), hi = lo
            for t in 0..<n {
                let f = d.frames[t], h = cand[t]
                if f.count>=2,abs(f[0].pos-f[1].pos)>0.15,f[1].mass>0.085*f[0].mass {
                    lo[t] = min(f[0].pos,f[1].pos); hi[t] = max(f[0].pos,f[1].pos)
                } else if h.w>10 && h.z<3.5 && max(abs(h.x),abs(h.y))<1 && h.y-h.x>0.24 {
                    lo[t] = h.x; hi[t] = h.y
                } else { valid[t] = false }
            }
            guard Double(valid.filter{$0}.count)>=max(6,0.16*Double(n)) else { return nil }
            lo = fill(lo); hi = fill(hi)
            center = gaussian((0..<n).map{(lo[$0]+hi[$0])*0.5},3.5)
            gap = gaussian((0..<n).map{(hi[$0]-lo[$0])*0.5},1.6)
        } else {
            guard quant(cand.map{$0.w})<=3,quant(energy,0.1)>=0.14*energy.reduce(0,+)/Double(n) else { return nil }
            center = gaussian(avg,4); gap = gaussian(spread,1.25)
        }
        let w = gaussian(spread,1.6)
        let range = (0..<n).filter{ Double($0)>0.14*Double(n) && Double($0)<0.86*Double(n) }
        guard let j = range.min(by:{w[$0]+0.35*gap[$0]<w[$1]+0.35*gap[$1]}),
              w[j]<=0.15,gap[j]<=0.265,quant(Array(gap[..<j]),0.8)>=0.36,quant(Array(gap[j...]),0.8)>=0.36,
              valid[..<j].filter({$0}).count>=3,valid[j...].filter({$0}).count>=3 else { return nil }
        var paths = [[Double]]()
        for sign in [1.0,-1.0] {
            let x = (0..<n).map{center[$0]+($0<=j ? -sign : sign)*gap[$0]}
            var y = smoothPair(x,(0..<n).map{valid[$0] && gap[$0]>0.17 ? 1.0 : 0.035})
            if sparse {
                for _ in 0..<4 {
                    var target = y, weight = [Double](repeating:0.035,count:n)
                    for t in 0..<n {
                        if let v = d.frames[t].map({$0.pos}).min(by:{abs($0-y[t])<abs($1-y[t])}),abs(v-y[t])<0.135 {
                            target[t] = v
                            let h = (v-y[t])/0.062
                            weight[t] = 1/(1+h*h)
                        }
                    }
                    y = smoothPair(target,weight)
                }
            }
            if y.contains(where:{abs($0)>1.08}) { return nil }
            paths.append(y.map{clip($0,-1,1)})
        }
        let s = vote(g,paths)
        if sparse && s < -0.028 {
            for t in 0..<n where paths[0][t]>paths[1][t] {
                let a = paths[0][t]; paths[0][t] = paths[1][t]; paths[1][t] = a
            }
        }
        var out = Tracks(paths,sparse ? "sparse" : "span")
        out.uncertain = !sparse || abs(s)<0.028
        return out
    }
    static func track(_ g:Grid,motion:Bool=false)->(Tracks?,Detection) {
        let d = Detection(g)
        var tr = follow(d.frames)
        if d.purity>0.62 { tr = reunite(d.frames,tr) }
        if d.purity<0.68,let pair = completePair(g,d) { tr = pair }
        else {
            if let t = tr {
                let moves = t.paths.contains { ($0.max() ?? 0)-($0.min() ?? 0)>0.11 }
                if (!moves && t.paths.count<3) || t.support<=0.79 || d.purity<=0.59 ||
                    d.quad>=0.086 || visibility(t)<=0.48 || g.n>=0.15 { tr = nil }
            }
            if tr == nil || d.purity<0.69 {
                var bands = d.purity<0.76 && d.quad<=0.2 ? cluster(g,centered:false) : nil
                if bands == nil && tr == nil && d.quad>0.055 && d.quad<0.19 { bands = cluster(g,centered:true) }
                if let bands { tr = bands }
            }
        }
        return (encounter(g,d,tr,motion:motion) ?? tr,d)
    }
}
