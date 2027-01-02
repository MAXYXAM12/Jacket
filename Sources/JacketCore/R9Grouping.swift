import Foundation
extension R9 {
    static func distance(_ a:[Double],_ b:[Double])->Double {
        var s = 0.0
        for i in a.indices { let d = a[i]-b[i]; s += d*d }
        return s/Double(a.count)
    }
    // Cluster disjoint bands using the complete trajectory, only de-biasing for assignment.
    static func cluster(_ g:Grid,centered:Bool)->Tracks? {
        let threshold = max(9*g.n,0.085*(g.level.max() ?? 0))
        let valid = g.level.indices.filter{g.level[$0]>threshold}
        guard valid.count>=14 else { return nil }
        let sm = box(g.c,bins,2,1)
        let w = valid.map{pow(g.level[$0],0.6)}
        var curves = [[Double]](), bad = 0
        for f in valid {
            var curve = [Double]()
            for t in 0..<g.nt {
                let h = sm[t*bins+f], a = atan2(h.y-h.x,2*h.z)/rad
                if abs(a)>1.09 { bad += 1 }
                curve.append(clip(a,-1,1))
            }
            let avg = centered ? 0.94*curve.reduce(0,+)/Double(g.nt) : 0
            curves.append(curve.map{$0-avg})
        }
        guard Double(bad)<=0.05*Double(valid.count*g.nt),quant(curves.map(variability),0.7)>=0.105 else { return nil }
        func center(_ ids:[Int])->[Double] {
            var y = [Double](repeating:0,count:g.nt), mass = 0.0
            for j in ids {
                for t in y.indices { y[t] += curves[j][t]*w[j] }
                mass += w[j]
            }
            return y.map{$0/mass}
        }
        let all = Array(valid.indices), total = w.reduce(0,+)
        func far(_ centers:[[Double]])->[Double] {
            var maxD = -1.0, index = 0
            for j in all {
                let d = (centers.map{distance(curves[j],$0)}.min() ?? 0)*w[j]
                if d>maxD { index = j; maxD = d }
            }
            return curves[index]
        }
        var seeds = [far([center(all)])]
        for count in 2...5 {
            seeds.append(far(seeds))
            var centers = seeds, groups = [[Int]](), error = 0.0
            for _ in 0..<10 {
                groups = .init(repeating:[],count:count); error = 0
                for i in all {
                    let d = centers.map{distance(curves[i],$0)}
                    let best = d.indices.min {d[$0]<d[$1]}!
                    groups[best].append(i); error += w[i]*d[best]
                }
                if groups.contains(where:{$0.count<3}) { return nil }
                centers = groups.map(center)
            }
            let err = sqrt(error/total)
            var sep = 1.0
            for j in 0..<count { for i in 0..<j { sep = min(sep,sqrt(distance(centers[i],centers[j]))) } }
            if err>0.135 || sep<max(0.32,err*3.4) { continue }
            var paths = [[Double]]()
            for group in groups {
                if group.reduce(0.0,{$0+w[$1]}) < 0.075*total { return nil }
                var v = [H](repeating:.zero,count:g.nt)
                for t in v.indices { for j in group { v[t] += g.c[t*bins+valid[j]] } }
                let p = box(v,1,1,0).map{clip(atan2($0.y-$0.x,2*$0.z)/rad,-1,1)}
                if (1..<g.nt).contains(where:{abs(p[$0]-p[$0-1])>0.28}) { return nil }
                paths.append(p)
            }
            return Tracks(paths.sorted{$0[0]<$1[0]},"bands")
        }
        return nil
    }
    static func vote(_ g:Grid,_ p:[[Double]])->Double {
        func profile(_ sign:Double)->[Double]? {
            var a = Array(repeating:[Double](repeating:0,count:bins),count:2), count = 0
            for t in 0..<g.nt where sign*(p[0][t]-p[1][t])>0.37 {
                count += 1
                for j in 0..<2 {
                    let v = gain(p[1-j][t])
                    let q = H(v.y*v.y,v.x*v.x,-v.x*v.y,0)
                    var y = (0..<bins).map {max(0,trace(q,g.c[t*bins+$0]))}
                    let m = y[120...].reduce(0,+)/Double(bins-120)
                    for f in y.indices { y[f] = max(0,y[f]-m) }
                    let sum = y.reduce(0,+), scale = sqrt((sum+1e-10)/(sum+1e-9))
                    for f in y.indices { a[j][f] += sqrt(y[f])*scale }
                }
            }
            guard count>=4 else { return nil }
            return zip(unit(a[0]),unit(a[1])).map{$0-$1}
        }
        guard let l = profile(-1), let r = profile(1) else { return 0 }
        return inner(l,r)
    }

    static func encounter(_ g:Grid,_ d:Detection,_ old:Tracks?,motion:Bool=false)->Tracks? {
        guard g.nt>=37, g.n>0.00016, g.n<0.08, d.quad<=0.075 else { return nil }
        let threshold = max(9*g.n,0.035*(g.level.max() ?? 0))
        let active = g.level.indices.filter{g.level[$0]>threshold}
        guard active.count>=16 else { return nil }
        var m = [SceneMoment](), q = [V]()
        for t in 0..<g.nt {
            var h = H.zero
            for f in active { h += g.c[t*bins+f] }
            let e = h.x+h.y-2*g.n*Double(active.count)
            guard e>0 else { return nil }
            let v = V(2*h.z,h.y-h.x)/e
            q.append(v)
            m.append(SceneMoment(angle:atan2(v.y,v.x)/rad,width:acos(clip(sqrt(norm(v))))/rad,energy:e))
        }
        let w = m.map{$0.width}, k = w.indices.min{w[$0]<w[$1]}!
        let avg = m.reduce(0.0){$0+$1.energy}/Double(g.nt)
        guard !m.contains(where:{$0.energy<0.12*avg}), k>=14,k+14<g.nt,w[k]<=0.068, abs(m[k].angle)<=0.7,
              !w.indices.contains(where:{abs($0-k)>10 && w[$0]<0.114}),
              quant(Array(w[..<(k-6)]))>=0.24,quant(Array(w[(k+7)...]))>=0.24 else { return nil }
        let mid = 0.6*m[k].angle+0.2*(m[k-1].angle+m[k+1].angle)
        let trial = w.indices.map{$0<k ? mid-w[$0] : mid+w[$0]}
        let id = vote(g,[trial,trial.map{2*mid-$0}])
        if d.purity>0.58 {
            guard abs(id)>=0.22, let old, !old.uncertain, old.paths.count==2 else { return nil }
            let diff = zip(old.paths[0],old.paths[1]).map{$0-$1}
            let signs = diff.map{$0 == 0 ? 0.0 : ($0>0 ? 1.0 : -1.0)}
            let pre = quant(Array(signs[..<(k-5)])), post = quant(Array(signs[(k+6)...]))
            guard pre*post != 0,(pre==post) != (id<0),diff[k-3...k+3].contains(where:{abs($0)<=0.15}) else { return nil }
            var p = old.paths
            for t in diff.indices where (diff[t]>0) != (id>=0 && t>=k) {
                p[0][t] = old.paths[1][t]; p[1][t] = old.paths[0][t]
            }
            return Tracks(p,"spectral")
        }
        guard abs(id)<=0.16 else { return nil }
        // Shift real frames before endpoint replication. At k = 14...17 a
        // repeated endpoint must receive the same shift as the original.
        func slice(_ speed:Double)->[SceneMoment] {
            (-18...18).map { offset in
                let j = min(g.nt-1,max(0,k+offset))
                var v = m[j]; v.angle += speed*Double(j-k)
                return v
            }
        }
        guard let y = SceneEncounter.predict(slice(0)),
              let lo = SceneEncounter.predict(slice(-0.009)),
              let hi = SceneEncounter.predict(slice(0.009)) else { return nil }
        var offsets = [Double]()
        for (j,t) in [k-5,k-3,k-2,k+2,k+3,k+5].enumerated() {
            let v = y.contrast[j]
            let a = tan(rad*w[t])*v/sqrt(max(0.05,1-v*v))
            offsets.append(m[t].angle-asin(clip(a,-1,1))/rad-mid)
        }
        let l = clip(quant(Array(offsets.prefix(3))),-0.025,0.025)
        let r = clip(quant(Array(offsets.suffix(3))),-0.025,0.025)
        var centers = [Double](), gaps = [Double]()
        for t in w.indices {
            let c = mid+l*clip(Double(k-t)/5)+r*clip(Double(t-k)/5)
            centers.append(c)
            let projection = q[t].x*cos(rad*c)+q[t].y*sin(rad*c)
            gaps.append(acos(clip(projection,-1,1))/rad)
        }
        gaps = gaussian(gaps,1.35); gaps[k] = 0.01
        var p = [centers,centers]
        for t in w.indices {
            let s = y.turn<0.5 && t>=k ? -gaps[t] : gaps[t]
            p[0][t] = clip(centers[t]-s,-1,1); p[1][t] = clip(centers[t]+s,-1,1)
        }
        var result = Tracks(p,"moment")
        result.probability = y.turn; result.driftScores = [lo.turn,hi.turn]
        let robust = y.turn>=0.5 ? min(lo.turn,hi.turn)>0.72 : max(lo.turn,hi.turn)<0.28
        result.uncertain = abs(y.turn-0.5)<0.4 || !robust
        if motion && result.uncertain {
            result.motion = chordMotion(g,active,m,q,centers,gaps,k)
        }
        return result
    }
}
