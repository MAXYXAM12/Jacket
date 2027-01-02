import Foundation

extension R9 {
    static func prior(_ x:[Double])->Double {
        let w = R9PriorWeights.values
        var input = x.indices.map{clip((x[$0]-w[$0])/w[14+$0],-6,6)}, off = 28
        for size in [24,12,1] {
            let start = off+input.count*size
            var out = Array(w[start..<(start+size)])
            for i in input.indices {
                for j in 0..<size { out[j] += input[i]*w[off+i*size+j] }
            }
            if size>1 { for j in out.indices { out[j] = tanh(out[j]) } }
            input = out; off = start+size
        }
        return input[0]
    }
    static func revise(_ g:Grid,_ d:[H],_ p:[Double],_ k:Int)->[Double] {
        let n = g.n
        var share = p, total = [Double](), maximum = total, base = [H]()
        for i in g.c.indices {
            var b = H.zero, peak = 0.0, sum = 2*n
            for j in 0..<k {
                let val = p[i*k+j]
                sum += val; peak = max(peak,val); b += d[(i/bins)*k+j]*val
            }
            total.append(sum); maximum.append(peak); base.append(b)
            for j in 0..<k { share[i*k+j] /= sum }
        }
        let sm = box(g.c,bins,1,1)
        var updated = p
        for i in g.c.indices {
            let h = g.c[i], energy = h.x+h.y, t = i/bins, f = i%bins
            for j in 0..<k {
                let idx = i*k+j, b = d[t*k+j], v = p[idx]
                let orth = H(b.y,b.x,-b.z,0)
                let along = max(0,trace(h,b)), across = max(0,trace(h,orth))
                let product = b.z*(h.y-h.x)+(b.x-b.y)*h.z
                let error = across-n-trace(base[i],orth)
                var local = 0.0
                for dt in -1...1 { for df in -2...2 {
                    local += share[(reflect(t+dt,g.nt)*bins+reflect(f+df,bins))*k+j]
                } }
                let features:[Double] = [
                    log1p(v/n),log1p(energy/n),log1p(total[i]/n),share[idx],local/15,
                    log1p(along/n),log1p(across/n),abs(product)/(energy+n),abs(h.w)/(energy+n),
                    log((energy+n)/total[i]),error/(total[i]+energy),log1p((sm[i].x+sm[i].y)/n),
                    v/(maximum[i]+n),sqrt(max(0,energy-2*n)/(energy+n))]
                let gain = exp(clip(prior(features),-3,3))
                updated[idx] = 0.12*v+0.88*max(0,(v+0.15*n)*gain-0.15*n)
            }
        }
        return updated
    }
    static func spatial(_ g:Grid,_ d:[H],_ p:[Double],_ k:Int,_ full:Bool)->[Q] {
        var out = [Q](repeating:.zero,count:p.count)
        let center = d.map(shape)
        for i in g.c.indices {
            let h = g.c[i], energy = h.x+h.y, off = (i/bins)*k
            var sum = 0.0, base = Q.zero
            for j in 0..<k {
                let v = p[i*k+j]
                base += center[off+j]*v; sum += v
            }
            let diff = (shape(h)*(sum/max(energy-2*g.n,g.n))-base)/(sum+2*g.n)
            for j in 0..<k {
                let v = center[off+j], idx = i*k+j
                if !full { out[idx] = v; continue }
                var y = v+diff
                y /= max(1,sqrt(dot(y,y)))
                let amount = sqrt(clip((1-dot(y,v)-0.002)*16))
                let share = p[idx]/(sum+2*g.n)
                let conf = share*share*clip((energy-2*g.n)/(energy+4*g.n))
                out[idx] = bounded(v+(y-v)*(0.94*conf*amount))
            }
        }
        return out
    }
    struct Field {
        var p:[Double], q:[Q], history = [Double]()
    }
    static func refine(_ g:Grid,_ state:Factors,_ initial:Field,_ cancel:()->Bool)throws->Field {
        let k = state.k, n = g.n, bias = H(n,n,0,0)
        let gain = zip(initial.p,state.powers()).map{$0/max($1,1e-25)}
        func evaluate(_ factors:Factors,_ q:[Q])->(Double,[Double]) {
            var loss = 0.0, p = factors.powers()
            for i in g.c.indices {
                var m = bias
                for j in 0..<k {
                    let id = i*k+j
                    p[id] *= gain[id]; m += unpack(q[id])*p[id]
                }
                loss += log(max(1e-25,det(m)))+trace(inv(m),g.c[i])
            }
            return (loss/Double(g.c.count),p)
        }
        var factors = state, field = initial
        var loss = evaluate(factors,field.q).0
        field.history.append(loss)
        for _ in 0..<4 {
            if cancel() { throw Failure.cancelled }
            var proposal = field.q, target = field.p
            for i in g.c.indices {
                var m = bias
                for j in 0..<k { m += unpack(field.q[i*k+j])*field.p[i*k+j] }
                let correction = sandwich(inv(m),g.c[i]-m)
                for j in 0..<k {
                    let id = i*k+j, p = field.p[id], q = field.q[id]
                    let v = unpack(q)*p
                    let s = v+sandwich(v,correction)
                    let pack = bounded(shape(s)/max(1e-25,s.x+s.y))
                    let alpha = 0.8*sqrt(p/(m.x+m.y))
                    let update = q+(pack-q)*alpha
                    proposal[id] = update*0.94+initial.q[id]*0.06
                    target[id] = 0.5*trace(inv(unpack(proposal[id])),s)/max(1e-20,gain[id])
                }
            }
            var next = factors
            for temporal in [true,false] {
                var up = [V](repeating:.zero,count:temporal ? next.a.count : next.w.count), down = up
                for i in g.c.indices { for j in 0..<k {
                    let t = (i/bins)*k+j, f = (i%bins)*k+j
                    let v = max(1e-18,(next.a[t]*next.w[f]).sum())
                    let other = temporal ? next.w[f] : next.a[t]
                    let idx = temporal ? t : f
                    up[idx] += other*(target[i*k+j]/(v*v)); down[idx] += other/v
                } }
                for i in up.indices {
                    let v = up[i]/(down[i]+1e-20)
                    let ratio = V(sqrt(clip(v.x,0.4,2.5)),sqrt(clip(v.y,0.4,2.5)))
                    if temporal { next.a[i] *= ratio } else { next.w[i] *= ratio }
                }
            }
            var accepted = false
            for alpha in [1.0,0.5,0.25,0.125] {
                var trial = factors
                for i in trial.a.indices { trial.a[i] += (next.a[i]-factors.a[i])*alpha }
                for i in trial.w.indices { trial.w[i] += (next.w[i]-factors.w[i])*alpha }
                var q = field.q
                for i in q.indices { q[i] += (proposal[i]-field.q[i])*alpha }
                let (value,p) = evaluate(trial,q)
                if value.isFinite && value<loss-1e-10 {
                    field.p = p; field.q = q; field.history.append(value)
                    factors = trial; loss = value; accepted = true; break
                }
            }
            if !accepted { break }
        }
        return field
    }

    static func decode(_ g:Grid,_ field:Field,_ k:Int,_ n:Double,_ factors:Factors? = nil,
                       _ stride:Int,_ cancel:()->Bool,rankPaths:[[Double]]? = nil)throws->[PCM] {
        let fft = try FFT(1024), win = hann(1024).map{$0*512/1.5}
        var out = Array(repeating:PCM(repeating:.zero,count:g.size),count:k)
        var frame = Array(repeating:[Z](repeating:Z(),count:513),count:k)
        var m = [H](repeating:.zero,count:k)
        let nt = field.q.count/(k*bins)
        for t in g.z.indices {
            if t%32 == 0 && cancel() { throw Failure.cancelled }
            let a = min(nt-1,t/stride), b = min(nt-1,a+1)
            let u = Double(t%stride)/Double(stride)
            let perFrame = rankPaths?.map {proj(at($0,Double(t)/Double(stride)))}
            for f in 0..<513 {
                let l = f/2, r = l+f%2
                var total = H(n,n,0,0)
                for j in 0..<k {
                    let x = (a*bins+l)*k+j, y = (b*bins+l)*k+j
                    let dx = (r-l)*k
                    let q1 = field.q[x]+field.q[x+dx]
                    let q2 = field.q[y]+field.q[y+dx]
                    let q = (q1+(q2-q1)*u)*0.5
                    let power:Double
                    if let factors { power = factors.lift(t,f,j,stride) }
                    else {
                        let p1 = field.p[x]+field.p[x+dx], p2 = field.p[y]+field.p[y+dx]
                        power = (p1+(p2-p1)*u)*0.5
                    }
                    m[j] = (perFrame?[j] ?? unpack(q))*power
                    total += m[j]
                }
                let mix = apply(inv(total,n*n),g.z[t][f])
                for j in 0..<k { frame[j][f] = apply(m[j],mix) }
            }
            for j in 0..<k { fft.add(frame[j],t*256-512,win,&out[j]) }
        }
        for j in 0..<k { restoreEdges(&out[j],g.z.count) }
        return out
    }
    struct Block {
        var tracks:Tracks, images:[PCM], solver:String
        var loss = [Double]()
        var aggregate:PCM? = nil
    }
    static func moving(_ g:Grid,_ tr:Tracks,_ d:Detection,_ online:Bool,_ cancel:()->Bool)throws->Block {
        let k = tr.paths.count, dirs = directions(tr)
        let pair = tr.method == "moment" || tr.method == "spectral"
        let simple = tr.method == "span" || tr.method == "sparse" || k==1 || g.n<=0.00016
        let em = !pair && !simple && (tr.method == "bands" || d.purity<0.8 || d.quad>0.023)
        let learned = em || (!simple && !pair && k>=3)
        var factors:Factors?, power = [Double]()
        if online && pair {
            var state = Online(bins,k)
            for t in 0..<g.nt {
                if cancel() { throw Failure.cancelled }
                power += state.step(g.c[t*bins..<(t+1)*bins],tr.paths.map{$0[t]},g.n)
            }
        } else {
            let fitResult = try fit(g,dirs,k,cancel)
            factors = fitResult; power = fitResult.powers()
        }
        if learned { power = revise(g,dirs,power,k) }
        var field = Field(p:power,q:spatial(g,dirs,power,k,em))
        if em,let factors { field = try refine(g,factors,field,cancel) }
        let r6 = !learned && !pair
        let parts = try decode(g,field,k,g.n,r6 ? factors : nil,10,cancel,rankPaths:r6 ? tr.paths : nil)
        let name = pair ? (online ? "R9-online" : "R9") : (em ? "EM" : (learned ? "neural" : "R6"))
        return Block(tracks:tr,images:parts,solver:name,loss:field.history)
    }
}
