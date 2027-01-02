import Foundation

extension R9 {
    struct Peak { var pos:Double, fp:[Double], mass:Double }
    struct Tracks {
        var paths:[[Double]] // one normalized trajectory per object
        var seen:[[Bool]]
        var method:String
        var uncertain = false
        var support = 1.0
        var probability:Double?
        var driftScores = [Double]()
        var motion:PairMotion? = nil
        init(_ pos:[[Double]],_ kind:String,_ active:[[Bool]]? = nil) {
            paths = pos; method = kind
            seen = active ?? pos.map { Array(repeating:true,count:$0.count) }
        }
    }
    static func inner(_ a:[Double],_ b:[Double])->Double {
        var sum = 0.0
        for i in a.indices { sum += a[i]*b[i] }
        return sum
    }
    static func unit(_ x:[Double])->[Double] {
        let d = sqrt(inner(x,x))+1e-18
        return x.map{$0/d}
    }
    static func variability(_ x:[Double])->Double {
        let m = x.reduce(0,+)/Double(x.count)
        return sqrt(max(0,inner(x,x)/Double(x.count)-m*m))
    }
    // Rectangular minimum-cost assignment, with optional miss penalty.
    static func assign(_ a:[[Double]],miss:Double? = nil)->[(Int,Int)] {
        guard let cols = a.first?.count, cols > 0 else { return [] }
        let rows = a.count
        if miss == nil && rows > cols {
            let b = (0..<cols).map { j in a.map{$0[j]} }
            return assign(b).map{($1,$0)}
        }
        let m = cols+(miss == nil ? 0 : rows)
        var u = [Double](repeating:0,count:rows+1), v = [Double](repeating:0,count:m+1)
        var p = [Int](repeating:0,count:m+1), way = p
        for i in 1...rows {
            p[0] = i
            var j = 0, used = [Bool](repeating:false,count:m+1)
            var best = [Double](repeating:.infinity,count:m+1)
            repeat {
                used[j] = true
                let r = p[j]
                var delta = Double.infinity, next = 0
                for k in 1...m where !used[k] {
                    let c = (k <= cols ? a[r-1][k-1] : (miss ?? 0))-u[r]-v[k]
                    if c < best[k] { best[k] = c; way[k] = j }
                    if best[k] < delta { delta = best[k]; next = k }
                }
                guard next > 0 else { return [] }
                for k in 0...m {
                    if used[k] { u[p[k]] += delta; v[k] -= delta }
                    else { best[k] -= delta }
                }
                j = next
            } while p[j] != 0
            repeat { let k = way[j]; p[j] = p[k]; j = k } while j != 0
        }
        return (1...cols).filter {p[$0]>0}.map{(p[$0]-1,$0-1)}
    }
    struct Detection {
        let frames:[[Peak]], purity:Double, quad:Double
        init(_ grid:Grid) {
            var num = 0.0, den = 0.0, im = 0.0, sum = 0.0, maximum = 0.0
            var weights = [Double](), angles = [Double](), smooth = [[Double]]()
            for t in 0..<grid.nt {
                var hist = [Double](repeating:0,count:121)
                for j in 0..<bins {
                    let h = grid.c[t*bins+j], p = h.x+h.y
                    let strength = max(0,p-2*grid.n)
                    let dir = atan2(h.y-h.x,2*h.z)/rad
                    let coherence = hypot(h.y-h.x,2*h.z)/(p+epsilon)
                    let quality = clip((coherence-0.86)/0.12)*clip(1-abs(h.w)*6/(p+epsilon))
                    let keep = abs(dir)<1.025 && p>max(7*grid.n,0.003)
                    let w = keep ? pow(strength,0.8)*quality : 0
                    if keep { num += quality*strength }
                    den += strength; im += abs(h.w); sum += p
                    weights.append(w); angles.append(dir)
                    hist[Int(clip((60*(dir+1)).rounded(.toNearestOrEven),0,120))] += w
                }
                let row = gaussian(hist,2,2)
                maximum = max(maximum,row.max() ?? 0)
                smooth.append(row)
            }
            purity = num/(den+epsilon); quad = im/(sum+epsilon)
            var frames = [[Peak]]()
            for t in 0..<grid.nt {
                let row = smooth[t], base = t*bins
                let bound = max(0.055*(row.max() ?? 0),0.0015*maximum)
                let ks = row.indices.filter { j in
                    row[j]>bound && (j == 0 || row[j]>row[j-1]) && (j == 120 || row[j]>=row[j+1])
                }.sorted {row[$0]>row[$1]}
                var fr = [Peak]()
                let total = weights[base..<(base+bins)].reduce(0,+)
                for k in ks.prefix(6) {
                    var w = [Double](), loc = 0.0, mass = 0.0
                    for i in base..<(base+bins) {
                        let d = (angles[i]-Double(k)/60+1)/0.055
                        let x = weights[i]*exp(-0.5*d*d)
                        w.append(x); mass += x; loc += x*angles[i]
                    }
                    if mass < max(epsilon,0.035*total) { continue }
                    loc = clip(loc/mass,-1,1)
                    if fr.contains(where:{ abs($0.pos-loc)<0.11 }) { continue }
                    fr.append(Peak(pos:loc,fp:gaussian(w,1.3).map{sqrt($0/mass)},mass:mass))
                }
                frames.append(fr)
            }
            self.frames = frames
        }
    }
    struct Track {
        var ts = [Int](), ys = [Double](), fp = [Double]()
        var velocity = 0.0, mass = 0.0
        mutating func append(_ t:Int,_ y:Peak) {
            if !ts.isEmpty {
                let j = max(0,ts.count-3)
                let v = (y.pos-ys[j])/Double(t-ts[j])
                velocity = clip(0.36*velocity+0.64*v,-0.095,0.095)
                for f in fp.indices { fp[f] = 0.82*fp[f]+0.18*y.fp[f] }
            } else { fp = y.fp }
            fp = unit(fp); mass += y.mass; ys.append(y.pos); ts.append(t)
        }
        func cost(_ t:Int,_ y:Peak)->Double {
            let gap = Double(t-ts.last!)
            let d = abs(y.pos-(ys.last!+velocity*min(gap,7)))
            if d>0.17+0.078*gap { return 10 }
            let base = d/(0.145+0.05*min(gap,8))+0.018*(gap-1)
            return base+0.93*(1-inner(fp,y.fp))*min(1,0.64+4.5*d)
        }
    }
    static func follow(_ frames:[[Peak]])->Tracks? {
        var tracks = [Track]()
        for (t,fr) in frames.enumerated() where !fr.isEmpty {
            let live = tracks.indices.filter {t-tracks[$0].ts.last! <= 13}
            let costs = live.map{ i in fr.map{tracks[i].cost(t,$0)} }
            var used = Set<Int>()
            for (i,j) in assign(costs,miss:1.06) { tracks[live[i]].append(t,fr[j]); used.insert(j) }
            for j in fr.indices where !used.contains(j) {
                var tr = Track(); tr.append(t,fr[j]); tracks.append(tr)
            }
        }
        let mass = tracks.reduce(0){$0+$1.mass}
        let valid = tracks.filter{ Double($0.ts.count)>=max(5,0.16*Double(frames.count)) && $0.mass>0.035*mass }
            .sorted{ ($0.ts[0],$0.ys[0]) < ($1.ts[0],$1.ys[0]) }
        guard (1...5).contains(valid.count) else { return nil }
        var paths = [[Double]](), seen = [[Bool]]()
        for tr in valid {
            var x = [Double](repeating:.nan,count:frames.count)
            for i in tr.ts.indices { x[tr.ts[i]] = tr.ys[i] }
            seen.append(x.map{$0.isFinite})
            x = fill(x)
            if variability(x)<0.018 { x = .init(repeating:quant(tr.ys),count:x.count) }
            paths.append(gaussian(x,0.73,1))
        }
        var y = Tracks(paths,"R6",seen)
        y.support = valid.reduce(0){$0+$1.mass}/(mass+epsilon)
        return y
    }
    static func visibility(_ x:Tracks)->Double {
        Double(x.seen.reduce(0){$0+$1.filter{$0}.count})/Double(x.paths.count*x.paths[0].count)
    }
    static func reunite(_ frames:[[Peak]],_ old:Tracks?)->Tracks? {
        let k = Int(quant(frames.map{Double($0.count)},0.7))
        guard k>=2 && k<=5 else { return old }
        if let old, old.paths.count == k && visibility(old)>0.905 { return old }
        let seeds = frames.filter { fr in
            guard fr.count == k else { return false }
            let p = fr.map{$0.pos}.sorted()
            return (1..<k).allSatisfy{p[$0]-p[$0-1]>0.18}
        }
        guard Double(seeds.count)>=0.22*Double(frames.count) else { return old }
        var centers = seeds[0].sorted{$0.pos<$1.pos}.map{$0.fp}
        for _ in 0..<4 {
            var total = Array(repeating:[Double](repeating:0,count:bins),count:k)
            for fr in seeds {
                let cost = centers.map { a in fr.map{-inner(a,$0.fp)} }
                for (i,j) in assign(cost) {
                    for b in 0..<bins { total[i][b] += fr[j].fp[b] }
                }
            }
            centers = total.map(unit)
        }
        for i in 0..<k { for j in 0..<i where inner(centers[i],centers[j])>0.46 { return old } }
        var p = Array(repeating:[Double](repeating:.nan,count:frames.count),count:k)
        var mass = 0.0, matched = 0.0
        for (t,fr) in frames.enumerated() where !fr.isEmpty {
            mass += fr.reduce(0){$0+$1.mass}
            let d = centers.map { a in fr.map{-inner(a,$0.fp)} }
            for (i,j) in assign(d) where d[i][j] < -0.66 {
                if (0..<k).allSatisfy({$0==i || d[$0][j]-d[i][j]>0.19}) {
                    p[i][t] = fr[j].pos; matched += fr[j].mass
                }
            }
        }
        let seen = p.map{$0.map{$0.isFinite}}
        guard matched>=0.74*mass else { return old }
        for i in 0..<k {
            if Double(seen[i].filter{$0}.count)<0.54*Double(frames.count) { return old }
            let v = fill(p[i])
            if quant((1..<v.count).map{abs(v[$0]-v[$0-1])},0.98)>0.135 { return old }
            p[i] = gaussian(v,0.73,1)
        }
        var y = Tracks(p,"R6",seen); y.support = matched/max(mass,epsilon)
        return y
    }
}
