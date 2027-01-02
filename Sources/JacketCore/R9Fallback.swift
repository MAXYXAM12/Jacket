import Foundation

extension R9 {
    static func ramp(_ x:Double)->Double { let a = clip(x); return a*a*(3-2*a) }
    static func cues(_ x:PCM,_ nt:Int,_ cancel:()->Bool)throws->([Double],[Double]) {
        func mags(_ n:Int)throws->[[Double]] {
            let fft = try FFT(n), w = hann(n).map{$0*2/Double(n)}, hop = n/4
            var frames = [[Double]]()
            for t in 0...((x.count+hop-1)/hop) {
                if t%64 == 0 && cancel() { throw Failure.cancelled }
                let z = fft.forward(x,t*hop-n/2,w)
                frames.append(z.map{sqrt(norm($0.l)+norm($0.r))})
            }
            return frames
        }
        let sm = try mags(512)
        var flux = [0.0]
        for t in 1..<sm.count {
            var diff = 0.0
            for f in sm[t].indices { diff += max(0,sm[t][f]-sm[t-1][f]) }
            flux.append(ramp((diff/(sm[t].reduce(0,+)+epsilon)-0.26)/0.47))
        }
        let attack = (0..<nt).map {i -> Double in
            let j = min(2*i,flux.count-1)
            return max(flux[j],flux[min(j+1,flux.count-1)])
        }
        let lm = try mags(4096)
        var masks = [[Double]]()
        for t in lm.indices {
            if cancel() { throw Failure.cancelled }
            var row = [Double]()
            for f in lm[t].indices {
                let a = (-3...3).map{lm[reflect(t+$0,lm.count)][f]}.sorted()[3]
                let b = (-8...8).map{lm[t][reflect(f+$0,2049)]}.sorted()[8]
                row.append(a*a/(a*a+b*b+epsilon))
            }
            var mask = [Double]()
            for i in 0...512 {
                var y = 0.0
                for j in -2...2 { y += row[reflect(4*i+j,2049)] }
                mask.append(y/5)
            }
            masks.append(mask)
        }
        var tonal = [Double]()
        for t in 0..<nt {
            let i = t/4, j = min(i+1,masks.count-1)
            for f in 0...512 { tonal.append(masks[i][f]+(masks[j][f]-masks[i][f])*Double(t%4)/4) }
        }
        return (attack,tonal)
    }

    // Regularized complex lag prediction, two inputs and eight taps, delayed three hops.
    static func predictLate(_ z:[Z],_ cancel:()->Bool)throws->[Z] {
        let nt = z.count/513
        var result = [Z](repeating:Z(),count:z.count)
        for f in 0...512 {
            if f%16==0 && cancel() { throw Failure.cancelled }
            var power = [Double](), history = [V](repeating:.zero,count:nt*16)
            for t in 0..<nt {
                let h = z[t*513+f]
                power.append(norm(h.l)+norm(h.r))
                for j in 0..<8 where t+j>=10 {
                    let p = z[(t+j-10)*513+f]
                    history[t*16+j] = p.l; history[t*16+j+8] = p.r
                }
            }
            let floor = power.reduce(0,+)/Double(nt)*0.07+1e-16
            var a = [V](repeating:.zero,count:16*18)
            for t in 0..<nt {
                var avg = 0.0
                for j in -3...3 { avg += power[reflect(t+j,nt)] }
                let den = max(floor,avg/7), y = z[t*513+f]
                for i in 0..<16 {
                    let h = conj(history[16*t+i])/den
                    for j in 0..<16 { a[i*18+j] += mul(h,history[t*16+j]) }
                    a[i*18+16] += mul(h,y.l); a[i*18+17] += mul(h,y.r)
                }
            }
            var ridge = 1e-6
            for i in 0..<16 { ridge += a[19*i].x*0.12/16 }
            for i in 0..<16 { a[19*i].x += ridge }
            for i in 0..<16 {
                let pivot = a[19*i]
                let inverse = conj(pivot)/max(1e-30,norm(pivot))
                for j in i..<18 { a[18*i+j] = mul(a[18*i+j],inverse) }
                for j in 0..<16 where i != j {
                    let scale = a[j*18+i]
                    for k in i..<18 { let v = mul(scale,a[i*18+k]); a[j*18+k] -= v }
                }
            }
            for t in 0..<nt {
                var y = Z()
                for i in 0..<16 {
                    let x = history[t*16+i]
                    y.l += mul(x,a[i*18+16]); y.r += mul(x,a[i*18+17])
                }
                result[t*513+f] = y
            }
        }
        return result
    }

    static func fallback(_ x:PCM,_ g:Grid,_ cancel:()->Bool)throws->PCM {
        let nt = g.z.count
        let (attack,tonal) = try cues(x,nt,cancel)
        var z = g.z.flatMap{$0}
        var freq = [H](repeating:.zero,count:513)
        for i in g.raw.indices { freq[i%513] += g.raw[i] }
        func rotation(_ lag:Int,_ f:Int)->V {
            let a = Double(lag*f)*Double.pi/512
            return V(cos(a),sin(a))
        }
        var scores = [Double]()
        for lag in -36...36 {
            var sum = 0.0, den = epsilon
            for f in 4..<190 {
                let h = freq[f], p = h.x+h.y, w = sqrt(p)
                let u = rotation(lag,f)
                sum += 2*(h.z*u.x+h.w*u.y)*w/(p+epsilon); den += w
            }
            scores.append(sum/den)
        }
        let idx = scores.indices.max{scores[$0]<scores[$1]}!
        let lag = scores[idx]>0.53 && scores[idx]-scores[36]>0.08 ? idx-36 : 0
        let rot = (0...512).map{rotation(lag,$0)}
        for i in z.indices { z[i].r = mul(z[i].r,rot[i%513]) }
        func covariance(_ z:[Z],_ a:Int,_ b:Int)->[H] {
            box(z.map{$0.cov},513,a,b).map{ v in
                let p = max(0,v.x), q = max(0,v.y)
                let s = min(1,sqrt(p*q)/(hypot(v.z,v.w)+epsilon))
                return H(p,q,v.z*s,v.w*s)
            }
        }
        var c = covariance(z,4,2)
        var total = epsilon, diffuse = 0.0, nonreal = 0.0, tones = 0.0, sum = H.zero
        for i in c.indices {
            let v = c[i], e = g.raw[i].x+g.raw[i].y, q = shape(v)
            total += e; sum += v; tones += e*tonal[i]; nonreal += abs(v.w)
            diffuse += e*clip(1-sqrt(dot(q,q))/(v.x+v.y+epsilon))
        }
        diffuse /= total; nonreal /= sum.x+sum.y+epsilon
        let rank = 1-hypot(sum.x-sum.y,2*sum.z)/(sum.x+sum.y+epsilon)
        if nt>=150 && diffuse>0.025 && tones/total<0.78 {
            let pred = try predictLate(z,cancel)
            let r = sqrt(pred.reduce(0.0){$0+norm($1.l)+norm($1.r)}/total)
            let base = 0.195*sqrt(257/Double(nt))
            let adapt = 0.86*ramp((r-base-0.024)/0.08)*ramp((0.72-r)/0.25)
            for i in z.indices {
                let s = adapt*(1-attack[i/513])*ramp((0.94-tonal[i])/0.33)
                z[i].l -= pred[i].l*s; z[i].r -= pred[i].r*s
            }
            c = covariance(z,4,2)
        }
        var hist = Array(repeating:[Double](repeating:0,count:81),count:nt)
        var pan = [Double](), quality = pan, contrast = pan
        for (i,h) in c.enumerated() {
            let e = h.x+h.y+epsilon, a = hypot(h.x-h.y,2*h.z)/e
            let q = ramp((a-0.4)/0.55)*ramp((h.z/e+0.12)/0.15)
            let p = 2*atan2(sqrt(h.y),sqrt(h.x))/rad-1
            pan.append(p); quality.append(q); contrast.append(a)
            hist[i/513][Int(clip((40*(p+1)).rounded(.toNearestOrEven),0,80))] += sqrt(e)*q
        }
        for j in 0...80 {
            let v = gaussian(hist.map{$0[j]},2)
            for t in 0..<nt { hist[t][j] = v[t] }
        }
        hist = hist.map{gaussian($0,1.65)}
        let bound = hist.map{$0.max() ?? 0}.max() ?? 0
        var direct = z
        for t in 0..<nt {
            let row = hist[t], local = row.max() ?? 0
            let peaks = row.indices.filter{ j in
                row[j]>max(0.13*local,0.002*bound) && (j==0 || row[j]>=row[j-1]) && (j==80 || row[j]>row[j+1])
            }.sorted{row[$0]>row[$1]}.prefix(6)
            var modes = [(Double,Double,H)]()
            for j in peaks {
                var d = 0.0, s = epsilon
                for off in -3...3 {
                    let i = reflect(j+off,81); d += row[i]*(Double(i)/40-1); s += row[i]
                }
                modes.append((d/s,sqrt(row[j]/(local+epsilon)),proj(d/s)))
            }
            for f in 0...512 {
                let i = t*513+f, v = c[i], q = quality[i]
                var weight = epsilon, prior = H.zero
                for (p,s,h) in modes {
                    let r = (pan[i]-p)/(0.073+0.24*(1-q))
                    let w = s*exp(-0.5*r*r)
                    weight += w; prior += h*w
                }
                let alpha = 0.68*ramp(weight/0.28)*q
                let noise = 0.08*min(0.55,clip(1-contrast[i]))+0.28*ramp((0.22-contrast[i])/0.2)
                let reg = noise+0.0005
                var m = prior*(alpha/weight)+v*((1-alpha)/(v.x+v.y+epsilon))
                m.x += reg; m.y += reg; m.w = 0
                let y = apply(inv(m,1e-10),z[i])
                var gate = ramp((nonreal-0.011)/0.018)*ramp((diffuse-0.0002)/0.008)
                gate *= (1-0.85*attack[t])*(1-0.72*ramp((tonal[i]-0.68)/0.27))
                direct[i].l -= y.l*(gate*noise); direct[i].r -= y.r*(gate*noise)
            }
        }
        let stable = lag != 0 && scores[idx]>0.54 ? ramp((0.15-rank)/0.055) : 0
        if stable>0 {
            let h = c.reduce(H.zero,+), theta = 0.5*atan2(2*h.z,h.x-h.y)
            let l = cos(theta), r = sin(theta)
            let mono = z.map{$0.l*l+$0.r*r}
            let ps = box(mono.map{H(norm($0),0,0,0)},513,8,2)
            let pn = box(z.map{H(norm($0.l*r-$0.r*l),0,0,0)},513,17,3)
            for i in direct.indices {
                let y = mono[i]*clip(1-0.85*pn[i].x/(ps[i].x+epsilon))
                direct[i].l = direct[i].l*(1-stable)+y*(l*stable)
                direct[i].r = direct[i].r*(1-stable)+y*(r*stable)
            }
        }
        if diffuse>0.035 && x.count>24000 {
            let sc = covariance(z,9,3), all = sc.reduce(H.zero,+), mass = all.x+all.y+epsilon
            let minor = sc.map{ h -> Double in
                let u = shape(h)
                return max(0,h.x+h.y-sqrt(dot(u,u)))
            }
            let low = (0...512).map{ f in quant((0..<nt).map{minor[$0*513+f]},0.25) }
            let energy = minor.reduce(0,+)
            let persist = low.reduce(0,+)*Double(nt)/(energy+epsilon)
            let curl = sc.reduce(0.0){$0+abs($1.w)}/mass
            let mix = ramp((persist-0.66)/0.16)*ramp((energy/mass-0.085)/0.105)*ramp((0.087-curl)/0.03)
            if mix>0 {
                let pn = box(low.map{H($0,0,0,0)},513,0,2)
                var axes = [V](), projection = [V]()
                for t in 0..<nt {
                    let h = sc[t*513..<(t+1)*513].reduce(H.zero,+)
                    let theta = 0.5*atan2(2*h.z,h.x-h.y), a = V(cos(theta),sin(theta))
                    axes.append(a)
                    for y in z[t*513..<(t+1)*513] { projection.append(y.l*a.x+y.r*a.y) }
                }
                let obs = box(projection.map{H(norm($0),0,0,0)},513,5,2)
                for i in direct.indices {
                    let v = projection[i]*(clip(1-0.565*pn[i%513].x/(obs[i].x+epsilon))*mix)
                    direct[i].l = direct[i].l*(1-mix)+v*axes[i/513].x
                    direct[i].r = direct[i].r*(1-mix)+v*axes[i/513].y
                }
            }
        }
        let fft = try FFT(1024), win = hann(1024).map{$0*512/1.5}
        var out = PCM(repeating:.zero,count:x.count)
        for t in 0..<nt {
            var row = Array(direct[t*513..<(t+1)*513])
            for f in row.indices { row[f].r = mul(row[f].r,conj(rot[f])) }
            fft.add(row,t*256-512,win,&out)
        }
        restoreEdges(&out,nt)
        return out
    }
    static func infer(_ x:PCM,online:Bool=false,motion:Bool=false,cancel:()->Bool = {false})throws->Block {
        guard !x.isEmpty,x.allSatisfy({$0.x.isFinite && $0.y.isFinite}) else { throw Failure.invalid }
        if cancel() { throw Failure.cancelled }
        if !x.contains(where:{$0 != .zero}) {
            return Block(tracks:Tracks([],"R4"),images:[],solver:"R4",aggregate:x)
        }
        if x.count<4096 {
            // As in engine.estimate, fix the long HPSS window and trim after synthesis.
            let padded = x+PCM(repeating:.zero,count:4096-x.count)
            let direct = try fallback(padded,Grid(padded),cancel)
            return Block(tracks:Tracks([],"R4"),images:[],solver:"R4",aggregate:Array(direct.prefix(x.count)))
        }
        let g = try Grid(x)
        if x.count>=48000 {
            let (tr,d) = track(g,motion:motion)
            if let tr {
                var block = try moving(g,tr,d,online,cancel)
                if tr.method=="span" { block.aggregate = try fixed(g,cancel)?.images.reduce(PCM(repeating:.zero,count:x.count)){sum,v in zip(sum,v).map{$0+$1}} ?? fallback(x,g,cancel) }
                else if g.n<=0.00016 && d.purity>0.43 && d.quad<0.025 { block.aggregate = x }
                return block
            }
            if var b = try fixed(g,cancel) {
                if b.tracks.uncertain { b.aggregate = try fallback(x,g,cancel) }
                return b
            }
        }
        return Block(tracks:Tracks([],"R4"),images:[],solver:"R4",aggregate:try fallback(x,g,cancel))
    }
}
