import Foundation
import AVFAudio

/// Use in the isolated analyzer only. Render the current front geometry
/// twice, with identical routing and no music, camera or physical output.
public enum RoomProbe {
    enum Failure: Error { case invalid, silent, render }
    @MainActor public static func report(_ settings:SpatialSettings,side:Int) throws -> String {
        guard AppleCapabilities.spatialMixer else { return "系统未提供 Spatial Mixer，无法测量双耳输出。" }
        var s=settings
        s.normalize()
        guard s.usesCalibratedRoom, (0..<(s.usesFiveDirections ? 5 : s.usesIndependentCenter ? 3 : 2)).contains(side) else { throw Failure.invalid }
        s.trackingEnabled=false; s.manualYawEnabled=false; s.outputLimiter=false
        let rate=48000.0
        let format=AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let mono=AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let count=Int(min(5,max(1,2*s.erPreset.roomScale*s.lateRt60Seconds+0.4))*rate)
        let start=8192
        func make(_ fmt:AVAudioFormat) throws -> AVAudioPCMBuffer {
            guard let b=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(count)) else { throw Failure.invalid }
            b.frameLength=b.frameCapacity
            for i in 0..<Int(fmt.channelCount) { b.floatChannelData![i].update(repeating:0,count:count) }
            return b
        }
        @MainActor func capture(wet:Bool, includeLate:Bool = true) throws -> [[Double]] {
            var q=s
            if !wet { q.sideReverbBlend=0 }
            let input=try make(format)
            let fronts=try (0..<(q.usesFiveDirections ? 5 : q.usesIndependentCenter ? 3 : 2)).map { _ in try make(mono) }
            fronts[side].floatChannelData![0][start]=0.125
            let bed=try make(format)
            let mapper=SpatialScene.Mapper(bed,config:.init(settings:q))
            guard mapper?.fill(0..<count,cancelled:{false}) == true else { throw Failure.invalid }
            guard let tail=SpatialChannels.makeTail(format,AVAudioFrameCount(count),fdn:SpatialPrepConfig(settings:q).fdnEnabled) else { throw Failure.invalid }
            for ch in 0..<Int(tail.format.channelCount) { tail.floatChannelData![ch].update(repeating:0,count:count) }
            if wet,includeLate,let state=SpatialRoomProcessor.LateField(rate:rate,config:.init(settings:q)) {
                let x=input.floatChannelData!
                for ch in 0...1 { x[ch][start] = side == 2 ? 0.08838835 : (side == ch ? 0.125 : 0) }
                guard state.fill(x[0],x[1],tail,0..<count) else { throw Failure.render }
            }
            let channels=SpatialChannels(layout:q.layout,buffers:fronts,monoFormat:mono,stereoBuffer:bed,
                                         routed:mapper?.buffers ?? [],lateBed:tail)
            let engine=AVAudioEngine()
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:2048)
            let renderer=SpatialRenderer(engine:engine)
            defer { renderer.stop(); engine.stop(); renderer.disconnect() }
            renderer.apply(q)
            try renderer.connect(layout:q.layout,outputFormat:format)
            engine.prepare(); try engine.start()
            try renderer.schedule(channels:channels,stereoBuffer:input,layout:q.layout,offset:0,completion:{})
            renderer.play()
            let out=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048)!
            var pair=[[Double](),[Double]()]
            while pair[0].count<count {
                let n=AVAudioFrameCount(min(count-pair[0].count,2048))
                guard try engine.renderOffline(n,to:out) == .success, out.frameLength == n else { throw Failure.render }
                for ch in 0...1 {
                    let src=out.floatChannelData![ch]
                    for i in 0..<Int(n) { pair[ch].append(Double(src[i])) }
                }
            }
            return pair
        }
        let a=try capture(wet:false), b=try capture(wet:true)
        let peak=a.flatMap{$0}.map(abs).max() ?? 0
        guard peak>1e-8,let i=(0..<count).first(where:{max(abs(a[0][$0]),abs(a[1][$0]))>peak*0.001}) else { throw Failure.silent }
        let interval=Int(rate*min(0.001,0.45*(DirectionalRoom.paths(s,side:side).map(\.relativeDelaySeconds).min() ?? 0.002)))
        var ab=0.0,aa=0.0,bb=0.0
        for ch in 0...1 {
            for j in i..<min(count,i+interval) {
                ab+=a[ch][j]*b[ch][j]; aa+=a[ch][j]*a[ch][j]; bb+=b[ch][j]*b[ch][j]
            }
        }
        // A dry/wet capture pair that is not aligned on its reflection-free
        // onset cannot be subtracted to identify reverberant energy.
        guard aa>1e-15,bb>1e-15,ab>0 else { throw Failure.silent }
        let gain: Double? = ab / sqrt(aa * bb) > 0.995 ? ab / aa : nil
        var dry=[Double](),wet=[Double](),energy=[Double]()
        for j in i..<count {
            energy.append(b[0][j]*b[0][j]+b[1][j]*b[1][j])
            if let gain { for ch in 0...1 { dry.append(a[ch][j]*gain); wet.append(b[ch][j]-a[ch][j]*gain) } }
        }
        let split=Int(rate*0.08)
        let e=energy.prefix(split).reduce(0,+), tail=energy.dropFirst(split).reduce(0,+)
        func fmt(_ n:Double?) -> String { n.map { String(format:"%.2f",$0) } ?? "—" }
        let drr=BinauralMetrics.drrDb(direct:dry,reverberant:wet)
        // Ignore dry/wet residuals below a -60 dB energy floor: those do not
        // establish that the full response contains measurable room decay.
        let edt=(drr.map { $0 < 60 } ?? false) ? RoomDecayMeasurement.earlyDecay(energy, sampleRate: rate) : nil
        var lines=["Apple 离线脉冲 · 48 kHz · 固定正前 · 关闭限幅",
                   "DRR "+fmt(drr)+" dB · C80 "+fmt(tail>1e-18 ? 10*log10(e/tail) : nil)+" dB · EDT "+(edt.map { String(format:"%.3f s",$0) } ?? "未测得")]
        if let gain {
            // Keep the identical wet graph and its headroom, silence only the
            // late bus. Report component energies separately from interference.
            let early = try capture(wet:true,includeLate:false)
            var directPower=0.0, reflectionPower=0.0, latePower=0.0
            for c in 0...1 {
                for j in i..<count {
                    let d = gain*a[c][j], er = early[c][j]-d, lr = b[c][j]-early[c][j]
                    directPower += d*d
                    reflectionPower += er*er
                    latePower += lr*lr
                }
            }
            let total = directPower+reflectionPower+latePower
            if total > 1e-18 {
                lines.append(String(format:"双耳分量能量 · 直达 %.1f%% · 早反射 %.1f%% · 晚场 %.1f%%（不含交叉项）",
                    100*directPower/total,100*reflectionPower/total,100*latePower/total))
            }
        }
        let stop=min(count,i+split)
        let directStop = min(count, i + interval)
        let dryMetrics = BinauralMetrics.measure(left: Array(a[0][i..<directStop]),
                                                 right: Array(a[1][i..<directStop]), sampleRate: rate)
        let itd = dryMetrics?.itdSeconds.map { String(format:"%+.0f µs",$0 * 1_000_000) } ?? "未测得"
        lines.append("直达起音 ITD " + itd + "（短窗相关峰估计，正值为右耳较晚）")
        let step = Int(rate * 0.002)
        let bins = stride(from:0,to:min(energy.count,step*125),by:step).map { j in
            energy[j..<min(j+step,energy.count)].reduce(0,+)
        }
        if let peak = bins.max(), peak > 0 {
            let curve = bins.map { String(format:"%.2f",max(-90,10*log10(max(1e-12,$0/peak)))) }
            lines.append("ETC=" + curve.joined(separator:","))
        }
        for hz in [125.0,250,500,1000,2000,4000] {
            var l=RoomOctaveFilter(rate:rate,center:hz),r=RoomOctaveFilter(rate:rate,center:hz)
            let left=b[0][i..<stop].map { l.sample($0) },right=b[1][i..<stop].map { r.sample($0) }
            let m=BinauralMetrics.measure(left:left,right:right,sampleRate:rate)
            var dl=RoomOctaveFilter(rate:rate,center:hz),dr=RoomOctaveFilter(rate:rate,center:hz)
            var dryBand=0.0,fullBand=0.0
            for j in i..<stop {
                fullBand+=left[j-i]*left[j-i]+right[j-i]*right[j-i]
                guard let gain else { continue }
                let x=dl.sample(a[0][j]*gain),y=dr.sample(a[1][j]*gain)
                dryBand+=x*x+y*y
            }
            let change=dryBand>1e-16 && fullBand>0 ? 10*log10(fullBand/dryBand) : nil
            var levels=[Double]()
            for j in stride(from:0,to:left.count-479,by:480) {
                let el=left[j..<j+480].reduce(0.0){$0+$1*$1}, er=right[j..<j+480].reduce(0.0){$0+$1*$1}
                if min(el,er)>fullBand*1e-6 { levels.append(10*log10(el/er)) }
            }
            let span:Double? = levels.count>1 ? levels.max()! - levels.min()! : nil
            lines.append("\(Int(hz)) Hz · IACC "+fmt(m?.iacc)+" · ILD "+fmt(m?.ildDb)+" dB · ILD 波动 "+fmt(span)+" dB · 相对干声 "+fmt(change)+" dB")
        }
        if gain == nil { lines.append("干声与完整脉冲未对齐，无法测得 DRR、EDT 或相对干声电平。") }
        return (lines+["IACC 限于双耳输出前 80 ms（±1 ms）；ILD 波动为 10 ms 窗间极差。EDT 需要有效衰减拟合。未经过耳机。"]).joined(separator:"\n")
    }
}
