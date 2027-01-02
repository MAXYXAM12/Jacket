import Foundation
import AVFAudio

extension R9 {
    static func point(_ degrees:Double,_ elevation:Double)->AVAudio3DPoint {
        let az = degrees*Double.pi/180, el = elevation*Double.pi/180
        return AVAudio3DPoint(x:Float(sin(az)*cos(el)),y:Float(sin(el)),z:Float(-cos(az)*cos(el)))
    }

    // Packet clock and 16 guard blocks on each side match render.py/AppleHQ.m.
    static func render(_ scene:Scene,_ options:Options,cancel:()->Bool = {false})throws->PCM {
        guard options.width>0,options.width<=90,abs(options.yaw)<=180 else { throw Failure.invalid }
        for (id,move) in options.placements {
            guard scene.controls.contains(id),abs(move.azimuth)<=180,abs(move.elevation)<=90 else { throw Failure.placement }
        }
        var lanes = scene.lanes.filter{$0.audio.contains(where:{$0 != 0})}
        for c in 0...1 {
            let audio = scene.bed.map{$0[c]}
            if audio.contains(where:{$0 != 0}) || (c==1 && lanes.isEmpty) {
                lanes.append(Lane(id:0,group:0,part:"bed",pan:[c==0 ? -1.0 : 1.0],audio:audio))
            }
        }
        let count = scene.bed.count
        let rate = scene.rate, hop = Int((Double(rate)*0.005).rounded(.toNearestOrEven))
        let guardSize = 16*hop, frames = (count+hop-1)/hop*hop+2*guardSize
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:2),
              let mono = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:1) else { throw Failure.hq }
        var output = PCM(repeating:.zero,count:count)
        for first in stride(from:0,to:lanes.count,by:10) {
            try autoreleasepool {
                let engine = AVAudioEngine()
                defer { engine.stop(); engine.reset() }
                try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:4096)
                let env = AVAudioEnvironmentNode()
                engine.attach(env); engine.connect(env,to:engine.mainMixerNode,format:stereo)
                env.outputType = .headphones
                env.listenerPosition = AVAudio3DPoint(x:0,y:0,z:0)
                env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw:0,pitch:0,roll:0)
                env.reverbParameters.enable = false
                env.distanceAttenuationParameters.referenceDistance = 1
                env.distanceAttenuationParameters.rolloffFactor = 1
                env.renderingAlgorithm = .HRTFHQ
                if #available(macOS 15.0,*) { env.isListenerHeadTrackingEnabled = false }
                var players = [AVAudioPlayerNode](), buses = [AVAudioNodeBus]()
                func position(_ i:Int,_ sample:Int)->AVAudio3DPoint {
                    let lane = lanes[i], move = options.placements[lane.group]
                    let t = Double(sample-guardSize)+Double(hop)*0.5
                    let az = options.width*lane.panAt(t,rate)+(move?.azimuth ?? 0)-options.yaw
                    return point(az,move?.elevation ?? 0)
                }
                for i in first..<min(first+10,lanes.count) {
                    let player = AVAudioPlayerNode()
                    engine.attach(player)
                    let bus = env.nextAvailableInputBus
                    engine.connect(player,to:env,fromBus:0,toBus:bus,format:mono)
                    player.sourceMode = .pointSource; player.renderingAlgorithm = .HRTFHQ
                    player.reverbBlend = 0; player.volume = 1; player.position = position(i,0)
                    players.append(player); buses.append(bus)
                }
                engine.prepare(); try engine.start()
                func verify()throws {
                    guard env.outputType == .headphones else { throw Failure.hq }
                    for (i,p) in players.enumerated() {
                        guard p.renderingAlgorithm == .HRTFHQ,p.sourceMode == .pointSource,
                              let dest = p.destination(forMixer:env,bus:buses[i]),
                              dest.renderingAlgorithm == .HRTFHQ,dest.sourceMode == .pointSource else { throw Failure.hq }
                    }
                }
                try verify()
                guard let buf = AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(hop)),
                      let data = buf.floatChannelData else { throw Failure.hq }
                var queued = 0
                for sample in stride(from:0,to:frames,by:hop) {
                    if cancel() { throw Failure.cancelled }
                    while queued<frames && queued<sample+128*hop {
                        let len = min(64*hop,frames-queued)
                        for (j,p) in players.enumerated() {
                            guard let buffer = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:AVAudioFrameCount(len)),
                                  let dest = buffer.floatChannelData?[0] else { throw Failure.hq }
                            buffer.frameLength = AVAudioFrameCount(len)
                            let src = lanes[first+j].audio
                            for i in 0..<len {
                                let k = queued+i-guardSize
                                dest[i] = src.indices.contains(k) ? src[k] : 0
                            }
                            p.scheduleBuffer(buffer,at:nil,options:[])
                        }
                        queued += len
                    }
                    if sample==0 { for p in players { p.play() } }
                    for (j,p) in players.enumerated() { p.position = position(first+j,sample) }
                    var ready = false
                    for _ in 0..<12 {
                        let status = try engine.renderOffline(AVAudioFrameCount(hop),to:buf)
                        if status == .success && Int(buf.frameLength)==hop { ready = true; break }
                        guard status == .cannotDoInCurrentContext else { throw Failure.hq }
                        Thread.sleep(forTimeInterval:0.001)
                    }
                    guard ready else { throw Failure.hq }
                    if sample>=guardSize && sample<guardSize+count {
                        let start = sample-guardSize
                        for i in 0..<min(hop,count-start) { output[start+i] += SIMD2<Float>(data[0][i],data[1][i]) }
                    }
                }
                try verify()
                for p in players { p.stop() }
            }
        }
        guard output.allSatisfy({$0.x.isFinite && $0.y.isFinite}),
              output.contains(where:{$0 != .zero}) || !lanes.contains(where:{$0.audio.contains(where:{$0 != 0})}) else { throw Failure.hq }
        return output
    }

    // The Lab preserves IDs within each <=24 s selection. Longer tracks use overlapped
    // scenes. Optional state carries only reliable independent centers forward.
    // A manual move is never recycled onto a later selection.
    static func prepare(_ buffer:AVAudioPCMBuffer,options:Options,ceiling:Double?,cancel:()->Bool,
                        report:(String)->Void)throws->String {
        let rate = Int(buffer.format.sampleRate.rounded()), total = Int(buffer.frameLength)
        guard let src = buffer.floatChannelData,buffer.format.channelCount==2,total>0,
              abs(buffer.format.sampleRate-Double(rate))<0.01 else { throw Failure.invalid }
        if total>24*rate && !options.placements.isEmpty { throw Failure.placement }
        let length = total<=24*rate ? total : 414*step*rate/48000
        let fade = overlap*rate/48000
        var start = 0, peak:Float = 0, maxLanes = 0, sections = 0
        let continuity = options.handoff && total>24*rate ? Continuity() : nil
        var tail = PCM(), ids = [Int]()
        while start<total {
            if cancel() { throw Failure.cancelled }
            let stop = min(start+length,total), count = stop-start
            report("R9 · 场景分析 " + String(start/rate) + "–" + String(stop/rate) + " s")
            let input = (start..<stop).map{SIMD2<Float>(src[0][$0],src[1][$0])}
            let scene = try analyze(input,rate:rate,options:options,continuity:continuity,cancel:cancel)
            maxLanes = max(maxLanes,scene.lanes.count); sections += 1
            ids = scene.controls
            report("R9 · Apple HRTF HQ · " + String(scene.lanes.count) + " 路对象 + 立体声底层")
            let pcm = try render(scene,options,cancel:cancel)
            let end = stop==total ? count : count-fade
            for i in 0..<end {
                var v = pcm[i]
                if i<tail.count {
                    let a = Float(sin((Double(i)+0.5)*rad/Double(fade)))
                    v = tail[i]+(v-tail[i])*(a*a)
                }
                peak = max(peak,abs(v.x),abs(v.y))
                src[0][start+i] = v.x; src[1][start+i] = v.y
            }
            if stop==total { break }
            tail = Array(pcm.suffix(fade))
            start += end
        }
        if let ceiling,peak>0 {
            let scale = min(1,Float(pow(10,ceiling/20))/peak)
            if scale<1 {
                for i in 0..<total { src[0][i] *= scale; src[1][i] *= scale }
            }
        }
        let linkSummary = continuity.map{" · 跨场景续接 \($0.carried) 次"} ?? ""
        return "Apple HRTF HQ · R9 · 最多 \(maxLanes) 路对象 + 双声道底层 · " +
            (sections==1 ? "可控组 \(ids)" : "\(sections) 个重叠场景") + linkSummary
    }
}
