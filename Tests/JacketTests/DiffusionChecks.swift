import Foundation
import JacketCore

private struct Power {
    var aa=0.0, bb=0.0, ab=0.0, xx=0.0
    mutating func add(_ x:Float,_ a:Float,_ b:Float) {
        let x=Double(x),a=Double(a),b=Double(b)
        aa+=a*a; bb+=b*b; ab+=a*b; xx+=x*x
    }
    var db:Double { 10*log10(max(1e-30,(aa+bb)/max(1e-30,xx))) }
    var share:Double { bb/max(1e-30,aa+bb) }
    var rho:Double { ab/sqrt(max(1e-30,aa*bb)) }
}
private struct OldDiffuser {
    var memory:[Float]
    var cursor=0
    let gain:Float
    mutating func tick(_ x:Float)->Float {
        let y=memory[cursor]-gain*x
        memory[cursor]=x+gain*y
        cursor=(cursor+1)%memory.count
        return y*0.70710678
    }
}
private func pseudo(_ i:Int,_ seed:UInt64)->Float {
    var v=UInt64(i)&+seed; v=(v^(v>>30))&*0xbf58476d1ce4e5b9; v=(v^(v>>27))&*0x94d049bb133111eb
    return Float(Double((v^(v>>31))&0xffff)/32768-1)
}

func checkDiffusion() throws {
    var s=SpatialSettings.adaptiveReference
    let legacy=try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
    try expect(legacy.next.diffusionAdaptive && legacy.next.diffusionAmount==0.8,"legacy defaults")
    var edit=s
    edit.next.diffusionAmount=0.6
    try expect(!edit.requiresPreparation(comparedTo:s),"inactive diffusion settings")
    s.next.ambient = .multiband
    edit=s; edit.next.diffusionLowMid=0.4
    try expect(edit.requiresPreparation(comparedTo:s),"new diffusion setting requires preparation")
    let rt=try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(edit))
    try expect(rt==edit,"diffusion round trip")
    edit.next.backend = .phase
    try expect(edit.effectiveAmbient == .points,"PHASE fallback")

    for i in 0...5 {
        let data=try Data(contentsOf:URL(fileURLWithPath:"Experiments/013d/Presets/K\(i).json"))
        let preset=try ListeningPreset.imported(data,existing:[])
        let opt=preset.spatial.next
        try expect(opt.ambient == (i==0 ? .diffuse : .multiband),"K preset route")
        try expect(opt.diffusionAdaptive == (i != 1),"K preset adaptation")
        if i==3 { try expect(opt.diffusionAmount==1 && opt.diffusionLowMid==1,"K3") }
        if i==4 { try expect(opt.diffusionTransient==0,"K4") }
        if i==5 { try expect(opt.diffusionAmount==0,"K5") }
    }

    for rate in [44100.0,48000.0,88200.0,96000.0] {
        let n=Int(rate*0.8)
        func make(_ adaptive:Bool=true,_ amount:Double=0.8)->AdaptiveDiffusion {
            AdaptiveDiffusion(rate:rate,amount:amount,lowMid:0.85,adaptive:adaptive,transientProtection:0.9)
        }
        var fold:Float=0, mirror:Float=0
        let off=make(true,0), d=make(), swapped=make()
        let split=make(), ranges=[1,37,257,1023,509,3001]
        var index=0,step=0
        while index<n {
            let end=min(n,index+ranges[step%ranges.count]); step+=1
            for i in index..<end {
                let l=pseudo(i,13)*0.17, r=pseudo(i,3907)*0.13
                let a=d.process(l,r), b=swapped.process(r,l), j=split.process(l,r)
                try expect(a==j && off.process(l,r)==SIMD4(l,r,0,0),"partition / exact bypass")
                for k in 0..<4 {
                    try expect(a[k].isFinite,"finite")
                    mirror=max(mirror,abs(a[k]-b[k^1]))
                }
                fold=max(fold,abs((a[0]+a[2])-l),abs((a[1]+a[3])-r))
            }
            index=end
        }
        try expect(fold<1e-6 && mirror<1e-6,"fold / symmetry")
        var midShare=0.0, bassShare=0.0
        for freq in [35.0,50,80,100,120,140,165,190,220,250,280,320,360,400,450,500,1000,2500,6000,11000,17000] {
            var fixed=Power(), adaptive=Power(), old=Power()
            let a=make(), f=make(false)
            var oldA=OldDiffuser(memory:.init(repeating:0,count:Int((rate*0.0037).rounded())),gain:0.53)
            var oldB=OldDiffuser(memory:.init(repeating:0,count:Int((rate*0.0078).rounded())),gain:-0.47)
            for i in 0..<n {
                let x=Float(sin(2*Double.pi*freq*Double(i)/rate))*0.15
                let p=a.process(x,x), q=f.process(x,x), v=oldA.tick(x), w=oldB.tick(x)
                if i>n/2 { adaptive.add(x,p[0],p[2]); fixed.add(x,q[0],q[2]); old.add(x,v,w) }
            }
            if freq==35 { bassShare=adaptive.share }
            if freq==250 { midShare=adaptive.share }
            print(String(format:"%.0f Hz @ %.0f · fixed/adapt power %+.2f/%+.2f dB · side %.3f/%.3f · corr %.2f/%.2f (legacy %.2f)",
                         freq,rate,fixed.db,adaptive.db,fixed.share,adaptive.share,fixed.rho,adaptive.rho,old.rho))
            try expect(abs(adaptive.db)<1.75 && abs(fixed.db)<1.75,"directional power bounds")
        }
        try expect(bassShare<0.015 && midShare>bassShare*8 && midShare>0.10,"deep bass protected / low-mid spread")
        // Coherent noise vs independent noise. Identical left-channel signals
        // isolate adaptation from the spectral partition and AP calibration.
        var coherent=Power(), independent=Power(), fixed=Power()
        let same=make(), different=make(), noAdapt=make(false)
        for i in 0..<n {
            let l=pseudo(i,93)*0.13,r=pseudo(i,99387)*0.13
            let a=same.process(l,l), b=different.process(l,r), f=noAdapt.process(l,r)
            if i>n/2 { coherent.add(l,a[0],a[2]); independent.add(l,b[0],b[2]); fixed.add(l,f[0],f[2]) }
        }
        print(String(format:"Noise side share: coherent %.3f independent %.3f fixed %.3f; pair power %.2f %.2f %.2f dB",
                     coherent.share,independent.share,fixed.share,coherent.db,independent.db,fixed.db))
        try expect(independent.share<coherent.share*0.5 && independent.share<fixed.share*0.5,"already diffuse audio")
        try expect(abs(coherent.db)<2 && abs(independent.db)<2,"noise power")
        // Mirror and silence at extremes, including anti-phase and single-side
        // content. No cross-channel reinjection is allowed.
        let hard=make(), anti=make(), zero=make()
        for i in 0..<Int(rate*0.25) {
            let x=pseudo(i,73)*0.2
            let h=hard.process(x,0), p=anti.process(x,-x)
            try expect(h[1]==0 && h[3]==0 && p[0] == -p[1] && p[2] == -p[3],"hard pan and polarity")
            try expect(zero.process(0,0)==SIMD4<Float>(repeating:0),"silence")
        }
        let perf=make()
        let t=Date()
        var accumulate:Float=0
        for i in 0..<n { accumulate+=perf.process(pseudo(i,19)*0.1,pseudo(i,89)*0.1)[2] }
        let time=Date().timeIntervalSince(t)
        print(String(format:"DSP runtime %.3fx realtime, checksum %.3f",time/(Double(n)/rate),accumulate))
        // Establish stationary state, then inject isolated sharp attack.
        // Measure the impulse increment over the same continuing background.
        let aa=make(), ar=make(), fa=make(false), fr=make(false)
        let start=Int(rate*0.55), end=min(n,start+Int(rate*0.035))
        var adaptiveTail=0.0,fixedTail=0.0
        for i in 0..<end {
            let background=Float(sin(2*Double.pi*250*Double(i)/rate))*0.025
            let x=background+(i==start ? 0.6:0)
            let a=aa.process(x,x), b=ar.process(background,background)
            let f=fa.process(x,x), g=fr.process(background,background)
            if i>=start {
                adaptiveTail+=Double((a[2]-b[2])*(a[2]-b[2]))
                fixedTail+=Double((f[2]-g[2])*(f[2]-g[2]))
            }
        }
        print(String(format:"Attack redistribution energy adaptive/fixed %.6f / %.6f; fold %.2g mirror %.2g",adaptiveTail,fixedTail,fold,mirror))
        try expect(adaptiveTail<fixedTail*0.5,"attack protection")
    }

    // Compare onset and tail budget of the old long-tail research network.
    // FDN is not a production decorrelator: it generates reverberant energy.
    let rate=48000.0
    var fdn=DiffuseFDN(sampleRate:rate,rt60:0.4,dampingHz:8000)
    var out=Array(repeating:0.0,count:8), work=out
    var early=0.0,late=0.0
    for i in 0..<Int(rate*0.5) {
        fdn.process(input:i==0 ? 1:0,output:&out,work:&work)
        let e=out.reduce(0){$0+$1*$1}
        if i<Int(rate*0.020) { early+=e } else { late+=e }
    }
    try expect(early==0 && late>0 && late.isFinite,"FDN is delayed / reserved for late diffusion")
    print("PASS  FDN comparison: no output before 20ms, tail energy",late)
    print("PASS  adaptive multiband diffusion, energy, onset, mirror, bypass and partition")
}
