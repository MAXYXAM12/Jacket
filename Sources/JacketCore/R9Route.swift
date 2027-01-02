import Foundation

extension R9 {
    struct Options: Codable, Equatable, Sendable {
        var send = 0.85, spread = 1.0, width = 45.0, yaw = 0.0
        var online = false
        var anonymous = false
        var followMotion = false, handoff = false
        var placements = [Int:Move]()
        struct Move: Codable, Equatable, Sendable {
            var azimuth:Double, elevation:Double
        }
    }
    struct Lane {
        var id:Int, group:Int, part:String, pan:[Double], audio:[Float]
        func panAt(_ frame:Double,_ rate:Int)->Double { at(pan,frame*48000/(Double(rate)*Double(step))) }
        func project(_ bed:inout PCM,_ rate:Int,_ sign:Float) {
            for i in audio.indices {
                let v = SIMD2<Float>(gain(panAt(Double(i),rate)))
                bed[i] += v*(sign*audio[i])
            }
        }
    }
    struct Scene {
        var rate:Int, bed:PCM, lanes:[Lane], peak:Double, blocks:[String]
        var controls:[Int] { Array(Set(lanes.map{$0.group}.filter{$0>0})).sorted() }
        func remix()->PCM {
            var y = bed
            for lane in lanes { lane.project(&y,rate,1) }
            return y
        }
    }
    static func bessel(_ x:Double)->Double {
        var y = 1.0, a = 1.0
        for i in 1...28 { a *= 0.25*x*x/Double(i*i); y += a }
        return y
    }
    static func sinc(_ x:Double)->Double {
        if x==0 { return 1 }
        return sin(Double.pi*x)/(Double.pi*x)
    }
    static func kaiser(_ i:Int,_ half:Int,_ beta:Double)->Double {
        let t = Double(i)/Double(half)
        return bessel(beta*sqrt(max(0,1-t*t)))/bessel(beta)
    }
    static let filter:[Double] = {
        var w = [Double](), sum = 0.0
        for i in -1536...1536 {
            let f = Double(i)/48000
            let v = (16600*sinc(16600*f)-1140*sinc(1140*f))/48000
            let h = v*kaiser(i,1536,9)
            w.append(h); sum += h*cos(2*Double.pi*4435*f)
        }
        return w.map{$0/sum}
    }()
    // Zero-phase polyphase rate conversion (same cutoff, beta and support as resample_poly).
    static func convert(_ x:PCM,_ from:Int,_ to:Int,_ length:Int? = nil)->PCM {
        if from==to { return x }
        var a = from, b = to
        while b != 0 { let r = a%b; a = b; b = r }
        let up = to/a, down = from/a, m = max(up,down), h = 10*m
        var kernel = (-h...h).map{sinc(Double($0)/Double(m))*kaiser($0,h,5)}
        let scale = Double(up)/kernel.reduce(0,+)
        for i in kernel.indices { kernel[i] *= scale }
        let count = length ?? ((x.count*up+down-1)/down)
        var out = PCM(repeating:.zero,count:count)
        for i in 0..<count {
            let u = i*down, lo = max(0,(u-h+up-1)/up), hi = min(x.count-1,(u+h)/up)
            var v = V.zero
            if lo<=hi { for j in lo...hi { v += V(x[j])*kernel[h+u-j*up] } }
            out[i] = SIMD2<Float>(v)
        }
        return out
    }
    static func filterBand(_ x:PCM,_ cancel:()->Bool)throws->PCM {
        let fft = try FFT(8192), n = fft.n, chunk = n-filter.count+1
        for i in filter.indices { fft.a[i] = filter[i] }
        fft.run(false)
        let a = fft.a, b = fft.b
        var out = PCM(repeating:.zero,count:x.count)
        for start in stride(from:0,to:x.count,by:chunk) {
            if cancel() { throw Failure.cancelled }
            let len = min(chunk,x.count-start)
            for i in 0..<n {
                fft.a[i] = i<len ? Double(x[start+i].x) : 0
                fft.b[i] = i<len ? Double(x[start+i].y) : 0
            }
            fft.run(false)
            for i in 0..<n {
                let v = mul(V(fft.a[i],fft.b[i]),V(a[i],b[i]))
                fft.a[i] = v.x; fft.b[i] = v.y
            }
            fft.run(true)
            for i in 0..<(len+filter.count-1) {
                let j = start+i-1536
                if out.indices.contains(j) { out[j] += SIMD2<Float>(V(fft.a[i],fft.b[i])/Double(n)) }
            }
        }
        return out
    }

    static func split(_ image:PCM,_ path:[Double],_ rate:Int,_ count:Int,_ id:Int,_ group:Int,
                      _ options:Options,_ cancel:()->Bool)throws->[Lane] {
        let pan = fill(path)
        var local = image
        for i in image.indices {
            let g = SIMD2<Float>(gain(at(pan,Double(i)/Double(step))))
            local[i] = SIMD2<Float>((g*image[i]).sum(),g.x*image[i].y-g.y*image[i].x)
        }
        local = try filterBand(local,cancel)
        var energy = [V](repeating:.zero,count:path.count)
        for i in local.indices {
            local[i] *= Float(options.send)
            let v = V(local[i]); energy[i/step] += v*v
        }
        let m = gaussian(energy.map{$0.x},1.4,1), s = gaussian(energy.map{$0.y},1.4,1)
        let floor = max(1e-18,(m.max() ?? 0)*0.0001)
        var d = [Double](repeating:.nan,count:pan.count), beta = d, fraction = d
        for i in path.indices where path[i].isFinite {
            let ratio = sqrt(s[i]/(m[i]+floor))
            d[i] = min(max(0,1-abs(pan[i])),min(0.46,0.13+1.32*ratio))
            let strength = ramp((ratio-0.035)/0.09)*options.spread*clip((d[i]-0.04)/0.09)
            fraction[i] = 0.65*strength
            beta[i] = min(0.93*strength,fraction[i]*tan(d[i]*rad/2)/max(ratio,0.04))
        }
        d = fill(d); fraction = fill(fraction); beta = fill(beta)
        let edges = (beta.max() ?? 0)>0.01
        local = convert(local,48000,rate,count)
        var center = [Float](repeating:0,count:count)
        var left = edges ? center : [], right = left
        for i in 0..<count {
            let u = Double(i)*48000/Double(rate*step)
            let f = edges ? at(fraction,u) : 0, v = V(local[i])
            center[i] = Float(v.x*(1-f))
            if edges {
                let theta = at(d,u)*rad/2
                let same = 0.5*f*v.x/cos(theta)
                let diff = 0.5*v.y*min(4,at(beta,u)/max(sin(theta),0.000001))
                left[i] = Float(same-diff); right[i] = Float(same+diff)
            }
        }
        var lanes = [Lane(id:id,group:group,part:"C",pan:pan,audio:center)]
        if edges {
            lanes.append(Lane(id:id,group:group,part:"L",pan:zip(pan,d).map{$0-$1},audio:left))
            lanes.append(Lane(id:id,group:group,part:"R",pan:zip(pan,d).map{$0+$1},audio:right))
        }
        return lanes
    }
    static let window = 150*step, overlap = 18*step
    struct Link {
        var ids:[Int], paths:[[Double]], tails:[PCM]
        init(_ b:Block,_ ids:[Int]) {
            self.ids = ids
            paths = b.tracks.paths.map{Array($0.suffix(18))}
            tails = b.images.map{Array($0.suffix(overlap))}
        }
        func match(_ b:Block)->[Int] {
            var idsOut = [Int](repeating:0,count:b.images.count)
            guard !b.tracks.uncertain else { return idsOut }
            var costs = [[Double]]()
            for i in ids.indices {
                var row = [Double]()
                for j in b.images.indices {
                    var dot = 0.0, a = 0.0, c = 0.0
                    for t in 0..<min(tails[i].count,b.images[j].count) {
                        let x = V(tails[i][t]), y = V(b.images[j][t])
                        dot += (x*y).sum(); a += norm(x); c += norm(y)
                    }
                    let corr = dot/max(1e-16,sqrt(a*c))
                    let dist = quant(zip(paths[i],b.tracks.paths[j]).map{abs($0-$1)})
                    row.append(corr>0.68 && dist<0.16 ? 1-corr+0.8*dist : 10)
                }
                costs.append(row)
            }
            for (i,j) in assign(costs) where costs[i][j]<=0.42 {
                let bound = costs[i][j]+0.09
                if costs.indices.contains(where:{$0 != i && costs[$0][j]<bound}) { continue }
                if costs[i].indices.contains(where:{$0 != j && costs[i][$0]<bound}) { continue }
                idsOut[j] = ids[i]
            }
            return idsOut
        }
    }
    static func analyze(_ input:PCM,rate:Int,options:Options = Options(),
                        continuity:Continuity? = nil,cancel:()->Bool = {false}, inspect:((Int,Block,[Int])->Void)? = nil)throws->Scene {
        guard [44100,48000,88200,96000,176400,192000].contains(rate),
              !input.isEmpty,input.count<=24*rate,input.allSatisfy({$0.x.isFinite && $0.y.isFinite}),
              (0...1).contains(options.send),(0...1).contains(options.spread),
              SceneWeights.values.count==9081,R9PriorWeights.values.count==701 else { throw Failure.invalid }
        let x = convert(input,rate,48000), nt = (x.count+step-1)/step
        var incoming = [Int]()
        var lockedPairs = [[Int]]()
        var prev:Link?, start = 0, groups = [Int:Int](), excluded = Set<Int>()
        var paths = [[Double]](), images = [PCM](), methods = [String]()
        while true {
            let end = min(x.count,start+window)
            let b = try infer(Array(x[start..<end]),online:options.online,motion:options.anonymous && options.followMotion,cancel:cancel)
            if start==0,let continuity {incoming = continuity.candidates(b)}
            methods.append(b.solver)
            var ids = prev?.match(b) ?? Array(repeating:0,count:b.images.count)
            for j in ids.indices where ids[j]==0 {
                paths.append(.init(repeating:.nan,count:nt)); images.append(.init(repeating:.zero,count:x.count))
                ids[j] = paths.count; groups[ids[j]] = ids[j]
            }
            inspect?(start,b,ids)
            prev = b.tracks.uncertain ? nil : Link(b,ids)
            if b.tracks.uncertain {
                excluded.formUnion(ids)
                if options.anonymous && b.tracks.method=="moment" && ids.count==2 {
                    lockedPairs.append(ids)
                }
            }
            if b.tracks.method=="moment", let leader = ids.compactMap({groups[$0]}).min() {
                let pair = Set(ids.compactMap{groups[$0]})
                for (id,v) in groups where pair.contains(v) { groups[id] = leader }
            }
            func weight(_ i:Int)->Double {
                let j = start>0 && i<overlap ? i : (end<x.count ? end-start-i-1 : overlap)
                if j>=overlap { return 1 }
                let v = sin((Double(j)+0.5)*rad/Double(overlap))
                return v*v
            }
            // Motion adjusts anonymous rendering only. Keep all original
            // image estimates, scores and named controls untouched.
            let renderPaths = b.tracks.motion?.paths ?? b.tracks.paths
            for j in ids.indices {
                let id = ids[j]-1
                for i in b.images[j].indices { images[id][start+i] += b.images[j][i]*Float(weight(i)) }
                for t in renderPaths[j].indices {
                    let i = start/step+t, old = paths[id][i], p = renderPaths[j][t]
                    paths[id][i] = old.isFinite ? old+(p-old)*weight(t*step) : p
                }
            }
            if end==x.count { break }
            start = end-overlap
        }
        var scene = Scene(rate:rate,bed:input,lanes:[],peak:0,blocks:methods)
        let power = input.reduce(0.0){$0+norm(V($1))}
        for j in paths.indices where !excluded.contains(j+1) && options.send>0 {
            if cancel() { throw Failure.cancelled }
            let lanes = try split(images[j],paths[j],rate,input.count,j+1,groups[j+1]!,options,cancel)
            let sent = lanes[0].audio.reduce(0.0){$0+Double($1)*Double($1)}
            if sent<1e-12*max(power,1e-18) { continue }
            for lane in lanes { lane.project(&scene.bed,rate,-1) }
            scene.lanes += lanes
        }
        for ids in lockedPairs where options.send>0 {
            let a = ids[0]-1, b = ids[1]-1
            let lanes = try anonymousPair(images[a],images[b],paths[a],paths[b],ids,rate,input.count,options.send,cancel)
            for lane in lanes { lane.project(&scene.bed,rate,-1) }
            scene.lanes += lanes
        }
        continuity?.join(&scene,incoming,prev,groups)
        let restored = scene.remix()
        var sum = 0.0
        for i in input.indices {
            let d = V(input[i]-restored[i])
            sum += norm(d); scene.peak = max(scene.peak,abs(d.x),abs(d.y))
        }
        guard sum.isFinite, sqrt(sum/max(1e-36,power))<=2e-6 else { throw Failure.reconstruction }
        return scene
    }
}
