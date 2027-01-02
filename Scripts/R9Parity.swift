import Foundation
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
    static func main() throws {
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
        if errors>0 { exit(1) }
    }
}
