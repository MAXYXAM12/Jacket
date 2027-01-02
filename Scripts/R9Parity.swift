import Foundation
import AVFAudio
// Reference values from Lab R9 collision9.infer and route8.analyze (48 kHz).
@main struct R9Parity {
    static func signal(_ kind:Int)->R9.PCM {
        var seed:UInt32 = 11
        func noise()->Double {
            seed = 1664525 &* seed &+ 1013904223
            return Double(seed)/2147483648-1
        }
        let length = 153600
        var x = R9.PCM(), s = [R9.V](), prev = R9.V.zero
        for i in 0..<length {
            let b = R9.V(noise(),noise())
            prev = b*0.045+prev*(kind<2 ? 0.9 : 0.92)
            var v = prev
            if kind>=2 && i%2==1 { v.y = -v.y }
            s.append(v)
            x.append(SIMD2<Float>(R9.V(noise(),noise())*0.007))
        }
        for i in x.indices {
            let t = Double(i)/Double(length)
            var p = R9.clip((t-0.5)*2.8,-1,1)*0.73
            if kind==1 { p = -abs(p) }
            if kind==2 { p = -0.71 }
            if kind==3 { p = sin(t*5)*0.5 }
            var y = R9.V(x[i])
            y += R9.gain(p)*s[i].x
            y += R9.gain(-p)*s[i].y
            if kind==3 { y += s[(i+length-7)%length]*0.13 }
            x[i] = SIMD2<Float>(y)
        }
        return x
    }
    struct Reference:Decodable {
        var name:String, seed:Int, solver:String, ids:[String], count:Int
        var turn:Double?, norms:[Double], samples:[Double], bedNorm:Double, dry:Double, parts:Double
    }
    // bench6.score specialized to two complete reference trajectories, using
    // position and visibility for assignment (never waveform similarity).
    static func pairedErrors(_ b:R9.Block,_ url:URL,_ n:Int)throws->(Double,Double) {
        let nt = (n+R9.step-1)/R9.step
        let data = try Data(contentsOf:url)
        var truth = R9.PCM(repeating:.zero,count:2*n+nt)
        guard data.count==truth.count*8,b.images.count==2 else { throw R9.Failure.invalid }
        _ = truth.withUnsafeMutableBytes{data.copyBytes(to:$0)}
        var cost = [[Double]](repeating:[0,0],count:2)
        for j in 0..<2 {
            var energy = [Double](repeating:0,count:nt)
            for i in 0..<n { energy[i/R9.step] += R9.norm(R9.V(truth[j*n+i])) }
            let threshold = (energy.max() ?? 0)*0.0025
            let active = (0..<nt).filter{energy[$0]>threshold}
            for k in 0..<2 {
                var hits = 0, diff = 0.0
                for i in active {
                    let d = abs(Double(truth[2*n+i][j])-b.tracks.paths[k][i])
                    if d<=0.15 && b.tracks.seen[k][i] { hits += 1 }
                    diff += min(d,1)
                }
                cost[j][k] = diff/Double(max(active.count,1))-Double(hits)/Double(nt)
            }
        }
        let a = cost[0][0]+cost[1][1]<=cost[1][0]+cost[0][1] ? 0 : 1
        var err = [Double](repeating:0,count:3), power = err
        for i in 0..<n {
            let l = truth[i], r = truth[n+i]
            let p = b.images[a][i], q = b.images[1-a][i]
            power[0] += R9.norm(R9.V(l)); power[1] += R9.norm(R9.V(r))
            power[2] += R9.norm(R9.V(l+r))
            err[0] += R9.norm(R9.V(p-l)); err[1] += R9.norm(R9.V(q-r))
            err[2] += R9.norm(R9.V((p+q)-(l+r)))
        }
        return ((sqrt(err[0]/power[0])+sqrt(err[1]/power[1]))/2,sqrt(err[2]/power[2]))
    }
    static func verify(_ directory:String)throws {
        let refs = try JSONDecoder().decode([Reference].self,from:Data(contentsOf:URL(fileURLWithPath:"Scripts/R9Reference.json")))
        var mismatch = 0, grouped = 0, rejected = 0, independent = 0
        var maxTurn = 0.0, maxSample = 0.0, maxNorm = 0.0, maxBed = 0.0, maxRemix = 0.0
        var parts = [Double](), dry = [Double](), largest = 0.0
        for r in refs {
            let url = URL(fileURLWithPath:directory).appendingPathComponent(r.name+"-"+String(r.seed)+".pcm")
            let data = try Data(contentsOf:url)
            var x = R9.PCM(repeating:.zero,count:data.count/8)
            _ = x.withUnsafeMutableBytes{data.copyBytes(to:$0)}
            var error = 0.0, sample = 0.0, score = 0.0, solver = ""
            var block:R9.Block?
            let scene = try R9.analyze(x,rate:48000,inspect:{ _, b, _ in
                block = b; solver = b.solver
                score = abs((b.tracks.probability ?? -1)-(r.turn ?? -1))
                if b.images.count != r.norms.count { error = 1; return }
                for (j,y) in b.images.enumerated() {
                    let energy = sqrt(y.reduce(0.0){$0+R9.norm(R9.V($1))})
                    error = max(error,abs(energy-r.norms[j]))
                    for t in 0..<19 {
                        let v = y[t*(y.count-1)/18]
                        for c in 0..<2 {
                            let diff = abs(Double(v[c])-r.samples[(19*j+t)*2+c])
                            sample = max(sample,diff)
                        }
                    }
                }
            })
            let bed = sqrt(scene.bed.reduce(0.0){$0+R9.norm(R9.V($1))})
            guard let block else {throw R9.Failure.invalid}
            let (individual,direct) = try pairedErrors(block,url.deletingPathExtension().appendingPathExtension("truth"),x.count)
            let delta = max(abs(individual-r.parts),abs(direct-r.dry))
            if !delta.isFinite || delta>0.0001 { print("R9CHECK score mismatch",r.name,r.seed,individual,direct); mismatch += 1 }
            parts.append(individual); dry.append(direct); largest = max(largest,delta)
            let diff = abs(bed-r.bedNorm)
            if r.solver != solver || scene.controls.map({String($0)}) != r.ids || scene.lanes.count != r.count ||
                error>0.003 || diff>0.003 || sample>0.0002 || score>0.0005 || scene.peak>1e-6 {
                print("R9CHECK mismatch",r.name,r.seed,solver,scene.controls,error,diff,sample,score)
                mismatch += 1
            }
            if scene.controls.isEmpty { rejected += 1 }
            else if scene.controls.count==1 { grouped += 1 }
            else { independent += 1 }
            maxTurn = max(maxTurn,score); maxSample = max(maxSample,sample)
            maxNorm = max(maxNorm,error); maxBed = max(maxBed,diff); maxRemix = max(maxRemix,scene.peak)
        }
        print("R9CHECK median object/direct errors and largest delta",R9.quant(parts),R9.quant(dry),largest)
        print("R9CHECK holdout",refs.count,"mismatches",mismatch,"bed/grouped/separate",rejected,grouped,independent)
        print("R9CHECK maxima turn/sample/norm/bed/remix",maxTurn,maxSample,maxNorm,maxBed,maxRemix)
        if refs.count != 96 || mismatch>0 { exit(1) }
    }
    static func main() throws {
        if CommandLine.arguments.count==2 { try verify(CommandLine.arguments[1]); return }
        var errors = 0
        func check(_ ok:Bool,_ label:String) {
            if !ok { print("R9CHECK failed",label); errors += 1 }
        }
        check(NextModelValidation.validate(),"legacy")
        let expected = [[21.72358,21.82800],[21.59042,21.96702],[24.78229,1.38194,24.97708],[26.34682,21.67887,7.64824],[24.87908,25.11253]]
        let ref = [-0.06850931,-0.06850825,-0.09936885,-0.04738431,-0.08354760]
        for i in 0..<5 {
            let x = signal(i)
            let b = try R9.infer(x)
            let norms = b.images.map {y in sqrt(y.reduce(0.0){$0+R9.norm(R9.V($1))})}
            print("R9CHECK",i,b.solver,b.tracks.method,b.tracks.probability ?? -1,norms,b.images.map{$0[50000].x},b.loss)
            check(b.solver==["R9","R9","factor","EM","R6"][i],"branch")
            check(norms.count==expected[i].count,"count")
            for (a,e) in zip(norms,expected[i]) { check(abs(a-e)<0.015,"image energy") }
            if let a = b.images.first { check(abs(Double(a[50000].x)-ref[i])<0.0005,"sample") }
            if i<2 {
                check(abs((b.tracks.probability ?? 0)-[0.62868106,0.6747188][i])<0.001 && b.tracks.uncertain,"identity")
            }
            if i==3 { check(b.loss.count==5 && abs((b.loss.last ?? 0)+3.30521896)<0.001,"EM loss") }
        }
        for i in [0,2,3,4] {
            let x = signal(i)
            let scene = try R9.analyze(x,rate:48000)
            let bed = sqrt(scene.bed.reduce(0.0){$0+R9.norm(R9.V($1))})
            print("R9CHECK route",i,scene.controls,scene.lanes.count,bed,scene.peak)
            check(scene.lanes.count==[0,0,3,5,2][i],"lane count")
            check(abs(bed-[33.24114,33.24046,32.48788,32.50172,32.44650][i])<0.035,"bed")
            check(scene.peak<1e-6,"projection")
            if i==0 { check(scene.bed==x,"uncertain bed") }
            if i==3 {
                let y = try R9.render(scene,R9.Options())
                check(y.count==x.count && y.contains(where:{$0 != .zero}),"HQ")
                var edit = R9.Options()
                if let id = scene.controls.first { edit.placements[id] = .init(azimuth:15,elevation:10) }
                let moved = try R9.render(scene,edit)
                check(y != moved,"object placement")
            }
        }
        let live = try R9.Live(count:2), x = signal(0)
        var err = 0.0
        for i in 0..<16 {
            let y = try live.push(Array(x[(256*i)..<(256*i+256)]),pan:[-0.7,0.7])
            for j in 0..<256 {
                let expected = i<3 ? SIMD2<Float>.zero : x[(i-3)*256+j]
                let delta = y[0][j]+y[1][j]+y[2][j]-expected
                err = max(err,Double(abs(delta.x)),Double(abs(delta.y)))
            }
        }
        print("R9CHECK live closure",err)
        check(err<1e-6,"live")
        let test = signal(4)
        for hz in [44100,48000,88200,96000,176400,192000] {
            let n = Int(Double(test.count)*Double(hz)/48000)
            let converted = R9.convert(test,48000,hz,n)
            let stereo = try R9.analyze(converted,rate:hz)
            check(stereo.bed.count==n && stereo.peak<1e-6 && !stereo.lanes.isEmpty,"resampled scene")
            let rendered = try R9.render(stereo,R9.Options())
            check(rendered.count==n && rendered.contains(where:{$0 != .zero}),"HQ rate")
            print("R9CHECK native rate",hz,"groups",stereo.controls,"remix",stereo.peak)
        }
        let short = Array(x.prefix(137))
        let tiny = try R9.analyze(short,rate:48000)
        check(tiny.bed==short && tiny.lanes.isEmpty,"short HPSS padding")
        var mute = R9.Options(); mute.send = 0
        let bedOnly = try R9.analyze(test,rate:48000,options:mute)
        check(bedOnly.bed==test && bedOnly.lanes.isEmpty,"send zero")
        do {
            _ = try R9.analyze(test,rate:48000,cancel:{true})
            check(false,"cancellation")
        } catch R9.Failure.cancelled {}
        let fixed = signal(2)
        var ids = [[Int]]()
        let longer = try R9.analyze(fixed+fixed+fixed+fixed,rate:48000,inspect:{ _,_,track in ids.append(track) })
        print("R9CHECK overlap",longer.blocks,ids,longer.peak)
        check(longer.blocks.count==2 && longer.peak<1e-6 && !Set(ids[0]).isDisjoint(with:ids[1]),"overlap linking")
        let frames = 25*48000+37
        guard let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2),
              let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(frames)),
              let p = buf.floatChannelData else {throw R9.Failure.invalid}
        buf.frameLength = buf.frameCapacity
        for i in 0..<frames {
            p[0][i] = fixed[i%fixed.count].x
            p[1][i] = fixed[i%fixed.count].y
        }
        let summary = try R9.prepare(buf,options:R9.Options(),ceiling:-1,cancel:{false},report:{_ in})
        let seam = (414*R9.step-R9.overlap)..<(414*R9.step)
        let power = seam.reduce(0.0){$0+Double(p[0][$1]*p[0][$1]+p[1][$1]*p[1][$1])}
        print("R9CHECK long playback",summary,"overlap energy",power)
        check(power>1e-6 && Int(buf.frameLength)==frames,"long crossfade")
        if errors>0 { exit(1) }
    }
}
