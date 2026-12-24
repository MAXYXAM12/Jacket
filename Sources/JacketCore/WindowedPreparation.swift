import Foundation
import AVFAudio
import JacketResearch

enum DSPConcurrency {
    // The double-rate STFT doubles the complex working set for each worker.
    static func lanes(rate: Double) -> Int {
        let host = ProcessInfo.processInfo
        let gib = Int(host.physicalMemory >> 30)
        let cap = gib >= 24 ? 12 : (gib >= 16 ? 8 : 4)
        return max(1, min(host.activeProcessorCount-2, rate > 65000 ? cap/2 : cap))
    }
}

/// A growing track cache with bounded analysis windows. Only the decode
/// worker mutates the cursors. Workers write private residuals. The player
/// never sees a frame until both overlapping windows have been combined.
final class WindowedPreparation {
    private final class Window {
        let start: Int
        var left: [Float], right: [Float]
        var good = false
        init(start:Int, count:Int) {
            self.start = start
            left = Array(repeating:0,count:count)
            right = left
        }
        func analyze(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, rate:Double,
                     config:SpatialPrepConfig, cancelled: () -> Bool) {
            guard !cancelled(), let model = ModelPrimaryAmbientProcessor(sampleRate:rate,
                transientProtection:config.primaryTransientProtection, bassProtection:config.primaryBassProtection,
                ambientLearning:config.primaryAmbientLearning, imagePreservation:config.primaryImagePreservation,
                statisticalShrinkage:config.primaryStatisticalShrinkage, stabilizeCenter:config.stabilizeCenter) else { return }
            let n = left.count
            var l = [Float](repeating:0,count:n), r = l
            let a = data[0]+start, b = data[1]+start
            guard model.process(left:a,right:b,primaryLeft:&l,primaryRight:&r,
                ambientLeft:&left,ambientRight:&right,frameCount:n,parallel:false,
                isCancelled:cancelled), !cancelled() else { return }
            good = !config.refine || jacketRefineWindow(a,b,&l,&r,&left,&right,Int32(n),rate,config.stabilizeCenter ? 1 : 0) != 0
        }
    }
    let output: SpatialChannels
    private let stereo, ambient: AVAudioPCMBuffer
    private let scene: SpatialScene.Mapper
    private let config: SpatialPrepConfig
    private let work: PreparationWork
    private let rate: Double
    private let length, step, overlap, lanes: Int
    private var sender: ResidualRouting.Sender
    private var start = 0, sent = 0
    private var deadline: TimeInterval?
    private let cancelled: @Sendable () -> Bool
    init(stereo:AVAudioPCMBuffer, config:SpatialPrepConfig, work:PreparationWork,
         cancelled:@escaping @Sendable () -> Bool) throws {
        let rate = stereo.format.sampleRate
        let frames = stereo.frameLength
        guard let mono = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
              let l = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:frames),
              let r = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:frames),
              let bed = AVAudioPCMBuffer(pcmFormat:stereo.format,frameCapacity:frames) else {
            throw AudioPipelineError.trackTooLong
        }
        l.frameLength = frames
        r.frameLength = frames
        bed.frameLength = frames
        guard let scene = SpatialScene.Mapper(bed,route:config.ambient) else {
            throw AudioPipelineError.trackTooLong
        }
        self.stereo = stereo
        self.config = config
        self.work = work
        self.cancelled = cancelled
        self.rate = rate
        self.scene = scene
        ambient = bed
        output = SpatialChannels(layout:.adaptive,buffers:[l,r],monoFormat:mono,
                                 stereoBuffer:bed,routed:scene.buffers)
        sender = .init(config,Float(config.adaptiveAmbientBlend))
        let hop = rate > 65000 ? 1024 : 512
        length = 384*hop
        overlap = 40*hop
        step = 344*hop
        lanes = DSPConcurrency.lanes(rate:rate)
    }

    func consume(_ decoded:Int, final:Bool, publish:(Int)->Void) throws {
        guard let x = stereo.floatChannelData, let y = ambient.floatChannelData,
              let l = output.buffers[0].floatChannelData?[0],
              let r = output.buffers[1].floatChannelData?[0] else {
            throw AudioPipelineError.invalidSource
        }
        // Keep the decoder's possible short-file fade outside published audio.
        let limit = final ? decoded : decoded - max(2,Int(ceil(0.010*rate)))
        while start < limit {
            if cancelled() { throw AudioPipelineError.cancelled }
            let target = start == 0 ? min(lanes,3) : lanes
            if !final && start+(target-1)*step+length > limit { return }
            var group = [Window]()
            var done = false
            for _ in 0..<target {
                let n = min(length,limit-start)
                group.append(Window(start:start,count:n))
                if final && start+n == limit { start = limit; done = true; break }
                start += step
            }
            work.startedSpatial = true
            let jobs = group
            DispatchQueue.concurrentPerform(iterations:jobs.count) { [self] i in
                jobs[i].analyze(x,rate:rate,config:config,cancelled:cancelled)
            }
            for window in jobs {
                if cancelled() { throw AudioPipelineError.cancelled }
                guard window.good else { throw AudioPipelineError.conversionFailed("流式空间分解失败") }
                for i in window.left.indices {
                    let j = window.start+i
                    if window.start > 0 && i < overlap {
                        let w = Float(0.5 - 0.5*cos(Double.pi*Double(i)/Double(overlap)))
                        y[0][j] += w*(window.left[i]-y[0][j])
                        y[1][j] += w*(window.right[i]-y[1][j])
                    } else {
                        y[0][j] = window.left[i]
                        y[1][j] = window.right[i]
                    }
                }
            }
            // While the music helper is busy, compute further windows. Never
            // let a late timeline block startup or rewrite scheduled samples.
            let clock = ProcessInfo.processInfo
            if sent > 0, config.understand, let deadline, !work.hasTimeline {
                if !done && clock.systemUptime < deadline { continue }
                if done {
                    while !work.hasTimeline && clock.systemUptime < deadline {
                        if cancelled() { throw AudioPipelineError.cancelled }
                        Thread.sleep(forTimeInterval:0.025)
                    }
                }
            }
            let music = work.availableMusic()
            let span = sent..<start
            guard ResidualRouting.route(x,l,r,y,amount:Float(config.adaptiveAmbientBlend),
                config:config,music:music ?? .init(),rate:rate,span:span,state:&sender,cancelled:cancelled),
                scene.fill(span,cancelled:cancelled), !cancelled() else { throw AudioPipelineError.cancelled }
            if sent == 0 && config.understand && music == nil {
                deadline = clock.systemUptime + min(8,max(0,Double(start)/rate-2))
                work.usedUnguidedIntro = true
            }
            sent = start
            if !done {
                work.stage("流式分析 · " + String(sent*100/Int(stereo.frameLength)) + "%")
                publish(sent)
            }
        }
        if final {
            guard sent == decoded, sent > 0 else { throw AudioPipelineError.invalidSource }
            if decoded != Int(ambient.frameLength) {
                for b in output.buffers + [ambient] + output.routed { b.frameLength = AVAudioFrameCount(decoded) }
            }
        }
    }
}
