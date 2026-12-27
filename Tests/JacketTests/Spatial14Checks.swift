import Foundation
import AVFAudio
import JacketCore

private func testYawPrediction() throws {
    var p=HeadPrediction()
    var before=0.0, after=0.0
    func tick(_ t:Double,_ angle:Double,valid:Bool=true)->Double {
        p.predict(filtered:angle,timing:.init(captured:t,processing:0.012,rawYaw:angle,reliable:valid),
                  now:t+0.021,outputDelay:0.009,limitMS:35)
    }
    for j in 0..<28 {
        let t=Double(j)/60, x=t*90
        let predicted=tick(t,x)
        let expected=x+2.7
        before+=pow(expected-x,2); after+=pow(expected-predicted,2)
        try expect(abs(p.offset)<=5 && p.horizon<=0.035,"predictor limits")
    }
    try expect(after<before*0.15,"constant-speed prediction")
    let last=27.0*1.5
    try expect(tick(28.0/60,last)==last,"stop")
    _=tick(29.0/60,last+1); _=tick(30.0/60,last+2)
    try expect(tick(31.0/60,last+1)==last+1,"reverse")
    try expect(tick(32.0/60,last,valid:false)==last,"untrusted pose")
    try expect(tick(3.0,0)==0,"discontinuity")
    for j in 0..<12 {
        let v=j%2==0 ? 0.04 : -0.04
        try expect(tick(3+Double(j+1)/60,v)==v,"static jitter")
    }
    print(String(format:"PASS  yaw synthetic 90 deg/s, 30 ms path: RMS %.4f -> %.4f deg, stop/reverse/clock/jitter",sqrt(before/28),sqrt(after/28)))
}

private func testTransport() throws {
    // Complex correlated test pair with known R. Two columns of a Cholesky factor.
    let a=0.64,b=0.36,c=0.16,d=0.075
    let r=StereoCovariance(ll:a,rr:b,crossReal:c,crossImag:d)
    let m=SpatialCovarianceMap(r,amount:0.30)
    let x=m.apply(.init(sqrt(a),0,c/sqrt(a),-d/sqrt(a)))
    let y=m.apply(.init(0,0,sqrt(b-(c*c+d*d)/a),0))
    let left=x[0]*x[0]+x[1]*x[1]+y[0]*y[0]+y[1]*y[1]
    let right=x[2]*x[2]+x[3]*x[3]+y[2]*y[2]+y[3]*y[3]
    let re=x[0]*x[2]+x[1]*x[3]+y[0]*y[2]+y[1]*y[3]
    let im=x[1]*x[2]-x[0]*x[3]+y[1]*y[2]-y[0]*y[3]
    try expect(abs(left-a)+abs(right-b)+abs(re-0.7*c)+abs(im-0.7*d)<1e-10,"complex target matrix")
    for j in 0...100 {
        let z=Double(j)/100
        let a=SpatialCovarianceMap(.init(ll:0.5,rr:0.5,crossReal:z*0.5),amount:1)
        try expect(a.left-abs(a.re)>=0.779999 && a.left+abs(a.re)<=1.220001,"ill-conditioned map")
    }
    print("PASS  PSD, trace, complex cross-covariance, bounded correction")
}

private func testAnalysis14(_ rate:Double) throws {
    let n=Int(rate*(rate==48000 ? 3.8:2.1))+137
    var l=[Float](repeating:0,count:n),r=l
    var seed:UInt64=941
    func noise()->Float {
        seed=seed &* 6364136223846793005 &+ 1
        return Float(Int32(truncatingIfNeeded:seed>>32))/Float(Int32.max)
    }
    for i in 0..<n {
        let t=Double(i)*2*Double.pi/rate
        let center=Float(0.12*sin(121*t)+0.06*cos(730*t))
        l[i]=center+0.07*noise()+Float(0.08*cos(t*178))
        r[i]=center+0.07*noise()+Float(0.09*sin(t*214))
        if i%2301==0 { l[i]+=0.3 }
    }
    func process(_ x:[Float],_ y:[Float],_ multi:Bool,_ target:Double,_ parallel:Bool=false) throws ->([Float],[Float],Double) {
        guard let m=ModelPrimaryAmbientProcessor(sampleRate:rate,stabilizeCenter:true,multiResolution:multi,covarianceStrength:target) else { throw CheckError(message:"FFT") }
        var p=[Float](repeating:0,count:n),q=p,a=p,b=p
        let t=ProcessInfo.processInfo.systemUptime
        try expect(m.process(left:x,right:y,primaryLeft:&p,primaryRight:&q,ambientLeft:&a,ambientRight:&b,frameCount:n,parallel:parallel),"window analysis")
        let elapsed=ProcessInfo.processInfo.systemUptime-t
        for i in 0..<n {
            try expect(abs(x[i]-p[i]-a[i])<1e-6 && abs(y[i]-q[i]-b[i])<1e-6,"P+A reconstruction")
        }
        return (p,q,elapsed)
    }
    let base=try process(l,r,false,0), long=try process(l,r,true,0)
    let both=try process(l,r,true,0.7), mirror=try process(r,l,true,0.7)
    var err:Float=0,delta:Float=0,cov:Float=0
    for i in 0..<n {
        err=max(err,abs(both.0[i]-mirror.1[i]),abs(both.1[i]-mirror.0[i]))
        delta=max(delta,abs(base.0[i]-long.0[i]))
        cov=max(cov,abs(both.0[i]-long.0[i]))
    }
    try expect(err<1e-5 && delta>1e-5 && cov>1e-6,"symmetry or inactive analysis \(err), \(delta), \(cov)")
    if rate==48000 {
        let parallel=try process(l,r,true,0.7,true)
        try expect(parallel.0==both.0 && parallel.1==both.1,"lane boundaries")
        let mono=try process(l,l,true,0.8)
        let hard=try process(l,[Float](repeating:0,count:n),true,0.8)
        let anti=try process(l,l.map { -$0 },true,0.8)
        for i in 0..<n {
            try expect(abs(mono.0[i]-mono.1[i])<1e-6 && abs(hard.1[i])<1e-6 && abs(anti.0[i]+anti.1[i])<1e-6,"mono, hard, inverted")
        }
    }
    print(String(format:"PASS  %.0f Hz single %.1f ms, multiscale %.1f ms, combined %.1f ms / %.2f s; mirror %.3g, changes %.3g / %.3g", rate,base.2*1000,long.2*1000,both.2*1000,Double(n)/rate,err,delta,cov))
}

private func testFDN14(_ rate:Double,_ settings:SpatialSettings) throws {
    let config=SpatialPrepConfig(settings:settings)
    let f=DiffuseFDN.Multiband(rate:rate,config:config)
    let n=Int(2.0*rate)
    var energy=SIMD8<Double>.zero
    var late=0.0,density=0,total=0
    for i in 0..<n {
        let y=f.sample(i==0 ? 1:0,0)
        let e=y*y
        energy+=e
        if i>Int(1.4*rate) { late+=e.sum() }
        if i>Int(rate*0.2) && i<Int(rate*0.45) {
            total+=1
            if e.sum()>1e-15 { density+=1 }
        }
    }
    let deviation=10*log10(energy.sum())-settings.lateLevelDb
    let left:Double=energy[0]+energy[2]+energy[4]+energy[6]
    let right:Double=energy[1]+energy[3]+energy[5]+energy[7]
    let lr:Double=10.0*log10(left/right)
    try expect(abs(deviation)<0.6 && abs(lr)<1.0 && late<energy.sum()*1e-7 && energy.min()>0,"FDN power, balance and stability \(deviation), \(lr)")
    try expect(density>total/3,"FDN density \(density) of \(total)")
    let input=AVAudioPCMBuffer(pcmFormat:AudioPipeline.makeOutputFormat(targetSampleRate:rate),frameCapacity:AVAudioFrameCount(n))!
    input.frameLength=input.frameCapacity
    for ch in 0..<2 { input.floatChannelData![ch].update(repeating:0,count:n) }
    input.floatChannelData![0][0]=1
    var direct=settings; direct.layout = .directStereo; direct.erEnabled=true
    let scene=try require(SpatialPreprocessor.process(stereo:input,config:.init(settings:direct)),"FDN direct")
    let tail=try require(scene.lateBed,"FDN bus")
    try expect(tail.format.channelCount==8 && scene.memoryBytes==n*40,"eight mono taps")
    for channel in 0..<8 {
        let window=try require(PCMWindow.view(tail,start:113,end:n-3,channel:channel),"mono view")
        try expect(window.floatChannelData![0]==tail.floatChannelData![channel]+113,"zero-copy slice")
    }
    print(String(format:"PASS  FDN %.0f Hz gain error %+.3f dB, L/R %+.3f dB, active frames %.1f%%",rate,deviation,lr,100*Double(density)/Double(total)))
}

func checkSpatial14() throws {
    try checkDirectionalPAExperiments()
    try checkPrimaryAmbientConfidence()
    try checkRoomMetrics15()
    try testTransport()
    try testYawPrediction()
    var presets=[SpatialSettings]()
    for i in 0...7 {
        let file=URL(fileURLWithPath:"Experiments/014/Presets/M\(i).json")
        let p=try ListeningPreset.imported(Data(contentsOf:file),existing:[])
        let back=try ListeningPreset.imported(p.exported(),existing:[])
        let s=p.spatial
        try expect(s==back.spatial && s.next.multiResolution == [1,3,5,6,7].contains(i),"preset migration")
        try expect((s.next.covarianceStrength>0)==[2,3,5,6,7].contains(i) && s.next.fdnEnabled==(i>=4) && (s.next.predictionMS>0)==(i==7),"preset matrix")
        presets.append(s)
    }
    try expect(presets[7].change(from:presets[6]) == .live,"prediction does not reload")
    var phase=presets[5]; phase.next.backend = .phase
    try expect(!SpatialPrepConfig(settings:phase).fdnEnabled,"PHASE fallback")
    for rate in [44100.0,48000,88200,96000] {
        try testAnalysis14(rate)
        try testFDN14(rate,presets[5])
    }
    let decay=try require(SpatialRoomProcessor.measureLateDecay(settings:presets[5]),"FDN decay")
    let directions=try require(decay.directionalTail,"eight-direction diagnostics")
    try expect(directions.directions.map(\.azimuthDegrees) == [-38,38,-82,82,-124,124,-160,160],
               "FDN diagnostics follow the actual send order")
    try expect(abs(directions.directions.map(\.energyFraction).reduce(0,+)-1)<1e-12,
               "FDN energy fractions are normalized")
    try expect(abs(directions.leftRightBalanceDB ?? 99)<0.5 &&
               (0...1).contains(directions.meanAbsolutePairCorrelation ?? -1) &&
               (0...1).contains(directions.earlyOccupancy ?? -1), "finite and bounded directional metrics")
    let bass=try require(decay.bands[1].rt60FromT20,"low RT")
    let high=try require(decay.bands[6].rt60FromT20,"high RT")
    try expect(high<bass && abs(bass-decay.designRT60)<0.16,"band RT60 \(bass) \(high)")
    try expect(DirectionalRoom.earlyDecay([1,0,0],rate:48000)==nil,"no fictitious direct EDT")
    var shortest = presets[5]
    shortest.lateRt60Seconds = 0.10
    shortest.erPreset = .smallRoom
    let shortDecay = try require(SpatialRoomProcessor.measureLateDecay(settings: shortest), "short FDN curve")
    try expect(shortDecay.seconds.count > 2 && shortDecay.rt60FromT20 == nil && shortDecay.rt60FromT30 == nil,
               "short stepped FDN keeps the curve without claiming a broadband fit")
    try expect(DirectionalRoom.earlyDecay([1,0,0],rate:48000)==nil,"no fictitious direct EDT")
    let ref=try require(DirectionalRoom.reference(presets[5],side:0),"FDN reference")
    print("PASS  FDN RT60 targets",decay.designRT60,"250/8k",bass,high,"DRR",ref.drrDB as Any,"C80",ref.c80DB as Any,"EDT",ref.edt as Any)
}

func checkSpatial14Render() throws {
    guard AppleCapabilities.spatialMixer else {
        print("SKIP  Apple Spatial Mixer unavailable; no headphone or room rendering result")
        return
    }
    let file=URL(fileURLWithPath:"Experiments/014/Presets/M5.json")
    let p=try ListeningPreset.imported(Data(contentsOf:file),existing:[])
    try MainActor.assumeIsolated {
        for side in 0...2 {
            let report=try RoomProbe.report(p.spatial,side:side)
            try expect(report.contains("DRR") && !report.contains("DRR —"),"FDN binaural impulse missing")
            print("PASS  offline HRTF / FDN source",side,report)
        }
    }
}

func benchmarkSpatial14() throws {
    let seconds=19.25
    let source=try makeTestFile(rate:48000,seconds:seconds)
    defer { try? FileManager.default.removeItem(at:source) }
    for preset in [0,5] {
        let url=URL(fileURLWithPath:"Experiments/014/Presets/M\(preset).json")
        let p=try ListeningPreset.imported(Data(contentsOf:url),existing:[])
        for rolling in [false,true] {
            var s=p.spatial; s.streamingAnalysis=rolling
            let start=ProcessInfo.processInfo.systemUptime
            var first:Double?
            let work=PreparationWork(expectsMusic:false,prefix:{ _,_ in
                if first==nil { first=ProcessInfo.processInfo.systemUptime-start }
            })
            let result=try AudioPipeline.prepare(url:source,targetSampleRate:96000,peakProtection:false,
                ceilingDb:-1,spatial:.init(settings:s),work:work)
            let total=ProcessInfo.processInfo.systemUptime-start
            let ch=try require(result.spatial,"benchmark spatial")
            try expect(ch.lateBed?.format.channelCount == (preset==5 ? 8:2),"integrated tail mismatch")
            try expect(Int(result.buffer.frameLength)==Int(96000*seconds),"full length")
            print(String(format:"M%d 19.25s 48->96 kHz rolling=%d first=%.3fs total=%.3fs spatial=%.1f MiB",
                         preset,rolling ? 1:0,first ?? total,total,Double(ch.memoryBytes)/1048576))
        }
    }
}
