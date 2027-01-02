import Foundation
extension R9 {
    static func duals(_ a:[Q])->[Q] {
        if a.count == 1 { return [a[0]/max(epsilon,dot(a[0],a[0]))] }
        let c = cross(a[0],a[1]), z = a.count == 3 ? a[2] : c
        let det = dot(c,z)
        guard abs(det)>1e-16 else { return .init(repeating:.zero,count:a.count) }
        let result = [cross(a[1],z)/det,cross(z,a[0])/det,c/det]
        return Array(result.prefix(a.count))
    }
    static func angularSearch(_ patches:[H],_ seed:[Double])->[Double] {
        var sample = [Q]()
        for i in stride(from:0,to:patches.count,by:max(1,patches.count/400)) {
            let h = patches[i]
            sample.append(Q(1,h.y/h.x,h.z/h.x))
        }
        var best = Double.infinity, sum = Q.zero, count = 0
        for i in -4...4 { for j in -4...4 { for k in -4...4 {
            let p = [seed[0]+0.065*Double(i),seed[1]+0.065*Double(j),seed[2]+0.065*Double(k)]
            if p[0] < -1 || p[2]>1 || p[1]-p[0]<=0.2 || p[2]-p[1]<=0.2 { continue }
            let rows = duals(p.map{Q(1,sin(rad*$0),cos(rad*$0))})
            var penalty = 0.0
            for x in sample { for v in rows { let b = min(0,dot(v,x)); penalty += b*b } }
            let score = penalty/Double(3*sample.count)+0.01*distance(p,seed)
            if score < best-1e-12 { count = 0; sum = .zero; best = score }
            if score <= best+1e-12 { count += 1; sum += Q(p[0],p[1],p[2]) }
        } } }
        return count == 0 ? seed : (0..<3).map{sum[$0]/Double(count)}
    }
    static func peakPair(_ c:[H],_ n:Double,_ threshold:Double)->[Double]? {
        var hist = [Double](repeating:0,count:121), list = [V]()
        var total = 0.0, mass = 0.0
        for h in c {
            let p = max(0,h.x+h.y-2*n), dir = atan2(h.y-h.x,2*h.z)/rad
            total += p
            if p>n*12 && abs(dir)<=1.035 && hypot(h.x-h.y,2*h.z)>0.9*(p+epsilon) {
                hist[Int(clip(((1+dir)*60).rounded(.toNearestOrEven),0,120))] += p
                list.append(V(p,dir)); mass += p
            }
        }
        if mass==0 || mass<0.18*total { return nil }
        hist = gaussian(hist,1.8)
        let peaks = hist.indices.filter {i in
            (i==0 || hist[i]>=hist[i-1]) && (i==120 || hist[i]>hist[i+1])
        }.sorted{hist[$0]>hist[$1]}
        guard peaks.count>=2,abs(peaks[0]-peaks[1])>=15 else { return nil }
        var dirs = [Double](), covered = 0.0
        for i in peaks.prefix(2) {
            let dir = Double(i)/60-1
            var s = 0.0, weight = 0.0
            for x in list where abs(x.y-dir)<0.079 { weight += x.x; s += x.x*x.y }
            guard weight>=0.08*mass else { return nil }
            covered += weight; dirs.append(clip(s/weight,-1,1))
        }
        return covered>=threshold*mass ? dirs.sorted() : nil
    }
    static func fixed(_ g:Grid,_ cancel:()->Bool)throws->Block? {
        guard g.size>=48000 else { return nil }
        var avg = [Double](repeating:0,count:513)
        for (i,h) in g.raw.enumerated() { avg[i%513] += (h.x+h.y)/Double(g.z.count) }
        let noise = quant(avg,0.10)*0.5, energy = avg.reduce(0,+)
        let floor = noise*1026/(energy+epsilon)
        guard floor<0.36 else { return nil }
        let im = box(g.raw,513,7,3).reduce(0.0){$0+abs($1.w)}
        guard im<0.063*(energy*Double(g.z.count)+epsilon) else { return nil }
        let wide = box(g.raw,513,13,6)
        var patches = [H]()
        for t in stride(from:0,to:g.z.count,by:12) {
            for f in stride(from:6,to:513,by:6) {
                let h = wide[t*513+f]
                patches.append(H(h.x+h.y-2*noise,h.y-h.x,2*h.z,2*h.w))
            }
        }
        let cutoff = max(noise*8,quant(patches.map{$0.x},0.99)*0.045,1e-15)
        patches = patches.filter{$0.x>cutoff}
        guard patches.count>=12 else { return nil }
        var t = Pencil(), u = H.zero
        for p in patches { t.add(p); u += p }
        let eig = t.solve(epsilon)
        let width = clip(hypot(u.y,u.z)/(u.x+epsilon)), center = atan2(u.y,u.z)
        var pan:[Double]
        if width>0.977 { pan = [center/rad] }
        else if eig.w<2.6 || width<0.15 { return nil }
        else if eig.z<1.42 { pan = [eig.x,eig.y] }
        else {
            let theta = acos(clip((3*width-1)/2,-1,1))
            pan = angularSearch(patches,[-1.0,0,1].map{clip((center+theta*$0)/rad,-1,1)})
        }
        guard !pan.contains(where:{abs($0)>1.07}),
              !(1..<pan.count).contains(where:{pan[$0]-pan[$0-1]<0.185}) else { return nil }
        pan = pan.map{clip($0,-1,1)}
        let smooth = box(g.raw,513,6,1)
        var pool = [H]()
        for i in stride(from:0,to:g.z.count,by:12) {
            for f in 0..<bins {
                let h = smooth[i*513+2*f]
                pool.append(H(max(0,h.x),max(0,h.y),h.z,0))
            }
        }
        let nt = pool.count/bins, scale = max(epsilon,pool.reduce(0.0){$0+$1.x+$1.y}/Double(pool.count))
        let c = pool.map{$0/scale}, n = max(noise/scale,0.0008), bias = H(n,n,0,0)
        for pass in 0...1 {
            let k = pan.count
            var d = pan.map(proj)
            let rows = duals(d.map{Q($0.x,$0.y,$0.z)})
            var raw = [Double]()
            for v in c {
                let x = v-bias
                for a in rows { raw.append(max(0,dot(a,Q(x.x,x.y,x.z)))) }
            }
            var state = Factors(raw,nt,k,single:true)
            for iteration in 0..<18 {
                if cancel() { throw Failure.cancelled }
                state.iterate(c,n,Array(repeating:d,count:nt).flatMap{$0},single:true)
                if k==3 && iteration%4==3 {
                    let p = state.powers()
                    var y = [H](repeating:.zero,count:3), peak = [Double](repeating:0,count:3)
                    for i in c.indices {
                        let sum = p[i*3]+p[i*3+1]+p[i*3+2]+2*n
                        for j in 0..<3 {
                            let r = p[i*3+j]/sum
                            y[j] += c[i]*pow(r,6); peak[j] = max(peak[j],r)
                        }
                    }
                    var trial = pan
                    for j in 0..<3 {
                        let th = atan2(2*y[j].z,y[j].x-y[j].y)/rad-1
                        trial[j] += 0.45*clip((peak[j]-0.75)*4)*clip(th-pan[j],-0.12,0.12)
                    }
                    if trial[1]-trial[0]>0.12 && trial[2]-trial[1]>0.12 {
                        pan = trial.map{clip($0,-1,1)}; d = pan.map(proj)
                    }
                }
            }
            let power = state.powers()
            var error = 0.0, total = 0.0
            for i in c.indices {
                var v = bias-c[i]
                for j in 0..<k { v += d[j]*power[i*k+j] }
                error += (v*v).sum(); total += (c[i]*c[i]).sum()
            }
            if pass==0 && error>=0.68*0.68*total {
                guard let pair = peakPair(pool,noise,0.63) ?? peakPair(g.raw,noise,0.48) else { return nil }
                pan = pair; continue
            }
            let paths = pan.map{Array(repeating:$0,count:g.nt)}
            let field = Field(p:power,q:Array(repeating:d.map(shape),count:c.count).flatMap{$0})
            let images = try decode(g,field,k,n,state,12,cancel)
            var tr = Tracks(paths,"factor")
            tr.uncertain = floor<=0.001
            return Block(tracks:tr,images:images,solver:"factor")
        }
        return nil
    }
}
