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
            guard !cancelled() else { return }
            let n = left.count
            let a = data[0]+start, b = data[1]+start
            var l = [Float](repeating:0,count:n), r = l
            if config.primaryAmbientAlgorithm == .covarianceModel && config.modelVersion == SpatialModelVersion.priorAPES {
                guard let model = PriorGuidedAPESProcessor(sampleRate:rate,
                    transientProtection:config.primaryTransientProtection, bassProtection:config.primaryBassProtection,
                    ambientLearning:config.primaryAmbientLearning, imagePreservation: config.primaryImagePreservation,
                    statisticalShrinkage:config.primaryStatisticalShrinkage, stabilizeCenter:config.stabilizeCenter,
                    externalAmbientPrior:nil, priorBlend:0) else { return }
                guard model.process(left:a,right:b,primaryLeft:&l,primaryRight:&r,
                    ambientLeft:&left,ambientRight:&right,frameCount:n,parallel:false,
                    isCancelled:cancelled), !cancelled() else { return }
            } else if config.primaryAmbientAlgorithm == .covarianceModel && config.modelVersion == SpatialModelVersion.paramWiener {
                guard let model = ParametricWienerPAModel(sampleRate:rate,
                    transientProtection:config.primaryTransientProtection, bassProtection:config.primaryBassProtection,
                    ambientLearning:config.primaryAmbientLearning,
                    statisticalShrinkage:config.primaryStatisticalShrinkage, stabilizeCenter:config.stabilizeCenter,
                    externalAmbientPrior:nil, priorBlend:0) else { return }
                guard model.process(left:a,right:b,primaryLeft:&l,primaryRight:&r,
                    ambientLeft:&left,ambientRight:&right,frameCount:n,parallel:false,
                    isCancelled:cancelled), !cancelled() else { return }
            } else {
                guard let model = ModelPrimaryAmbientProcessor(sampleRate:rate,
                    transientProtection:config.primaryTransientProtection, bassProtection:config.primaryBassProtection,
                    ambientLearning:config.primaryAmbientLearning, imagePreservation:config.primaryImagePreservation,
                    statisticalShrinkage:config.primaryStatisticalShrinkage, stabilizeCenter:config.stabilizeCenter, confidenceProtection:config.confidenceProtection,
                    externalAmbientPrior:nil, priorBlend:0) else { return }
                guard model.process(left:a,right:b,primaryLeft:&l,primaryRight:&r,
                    ambientLeft:&left,ambientRight:&right,frameCount:n,parallel:false,
                    isCancelled:cancelled), !cancelled() else { return }
            }
            good = true
        }
    }
    let output: SpatialChannels
    private let stereo, ambient: AVAudioPCMBuffer
    private let scene: SpatialScene.Mapper
    private let late: SpatialRoomProcessor.LateField?
    private let config: SpatialPrepConfig
    private let work: PreparationWork
    private let rate: Double
    private let diskBacked: Bool
    private let length, step, overlap, lanes, tailFrames: Int
    private var sender: ResidualRouting.Sender
    private var start = 0, sent = 0
    private var centerState = ResidualRouting.CenterState()
    private let cancelled: @Sendable () -> Bool
    init(stereo:AVAudioPCMBuffer, config:SpatialPrepConfig, work:PreparationWork, tailFrames:Int = 0,
         diskBacked:Bool = false, cancelled:@escaping @Sendable () -> Bool) throws {
        let rate = stereo.format.sampleRate
        self.tailFrames = tailFrames
        let frames = stereo.frameLength + AVAudioFrameCount(tailFrames)
        guard let mono = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
              let l = PreparedPCMAllocator.make(mono,frames:frames,diskBacked:diskBacked),
              let r = PreparedPCMAllocator.make(mono,frames:frames,diskBacked:diskBacked),
              let bed = PreparedPCMAllocator.make(stereo.format,frames:frames,diskBacked:diskBacked) else {
            throw AudioPipelineError.trackTooLong
        }
        l.frameLength = frames
        r.frameLength = frames
        bed.frameLength = frames
        guard let scene = SpatialScene.Mapper(bed,config:config,diskBacked:diskBacked) else {
            throw AudioPipelineError.trackTooLong
        }
        self.diskBacked = diskBacked
        self.stereo = stereo
        self.config = config
        self.work = work
        self.cancelled = cancelled
        self.rate = rate
        self.scene = scene
        late = .init(rate:rate,config:config)
        ambient = bed
        var fronts = [l,r]
        if config.centerAllocation > 0 {
            guard let c = PreparedPCMAllocator.make(mono,frames:frames,diskBacked:diskBacked) else {
                throw AudioPipelineError.trackTooLong
            }
            c.frameLength = frames
            fronts.append(c)
        }
        let tail = config.separateTail ? SpatialChannels.makeTail(stereo.format,frames,fdn:config.fdnEnabled,diskBacked:diskBacked) : nil
        guard tail != nil || !config.separateTail else { throw AudioPipelineError.trackTooLong }
        output = SpatialChannels(layout:.adaptive,buffers:fronts,monoFormat:mono,
                                 stereoBuffer:bed,routed:scene.buffers,lateBed:tail)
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
        let center = output.buffers.count == 3 ? output.buffers[2].floatChannelData?[0] : nil
        // Keep the decoder's possible short-file fade outside published audio.
        let limit = final ? decoded : decoded - max(2,Int(ceil(0.010*rate)))
        while start < limit {
            if cancelled() { throw AudioPipelineError.cancelled }
            // The trailing overlap is still withheld. Publish one safe prefix
            // at a time during startup instead of waiting for three windows.
            // Begin wider parallel batches only after a two-window lead.
            let steadyLanes = work.streamingGate == nil && !work.offlineWindows ? lanes : min(lanes,3)
            // Start with shorter hop-aligned priors, growing gradually so the
            // second batch fits inside the first published playback interval.
            let hops = start == 0 ? 192 : start < step ? 224 : start < 2*step ? 288 : 384
            let windowLength = length / 384 * hops
            let target = sent < 2 * step ? 1 : steadyLanes
            if !final && start+(target-1)*step+windowLength > limit { return }
            // Do not gate unpublished work while waiting for guidance. The
            // transport cannot advance until it receives its first interval.
            if sent > 0, let gate = work.streamingGate,
               !gate.awaitPermission(at:Double(start)/rate,cancelled:cancelled) {
                throw AudioPipelineError.cancelled
            }
            var group = [Window]()
            var done = false
            for _ in 0..<target {
                guard start < limit else { break }
                let n = min(windowLength, limit-start)
                guard n > 0 else { break }
                group.append(Window(start:start,count:n))
                if start+n == limit { start = limit; done = true; break }
                start += windowLength-overlap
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
            let span = sent..<start
            guard !cancelled(),
                  ResidualRouting.route(x,l,r,y,amount:Float(config.adaptiveAmbientBlend),
                    config:config,rate:rate,span:span,state:&sender,cancelled:cancelled),
                  late?.fill(l,r,output.lateBed,span,cancelled:cancelled) != false,
                  ResidualRouting.allocate(l,r,center,span,config.centerAllocation,rate,&centerState,cancelled),
                  scene.fill(span,cancelled:cancelled), !cancelled() else { throw AudioPipelineError.cancelled }
            if diskBacked {
                // Hint only for immutable file-backed pages behind the lead.
                // Backward seeks fault in identical PCM, including DSP history.
                let retain = Int(32 * rate)
                let from = max(0, sent-retain), to = max(0,start-retain)
                if from < to {
                    for b in output.buffers + [ambient,stereo] + output.routed + [output.lateBed].compactMap({ $0 }) {
                        PreparedPCMAllocator.cool(b,from:from,to:to)
                    }
                }
            }
            sent = start
            if !done {
                work.stage("流式分析 · " + String(sent*100/Int(stereo.frameLength)) + "%")
                publish(sent)
            }
        }
        if final {
            guard sent == decoded, sent > 0 else { throw AudioPipelineError.invalidSource }
            let total = decoded + tailFrames
            guard total <= Int(ambient.frameLength) else { throw AudioPipelineError.trackTooLong }
            if total != Int(ambient.frameLength) {
                output.lateBed?.frameLength = AVAudioFrameCount(total)
                for b in output.buffers + [ambient] + output.routed { b.frameLength = AVAudioFrameCount(total) }
            }
            // Keep the last analysis window identical to playback. Only the
            // causal late-field and routing filters see the zero excitation.
            if tailFrames > 0 {
                for p in [l,r,y[0],y[1]] { (p + decoded).update(repeating:0,count:tailFrames) }
                center?.advanced(by:decoded).update(repeating:0,count:tailFrames)
                let span = decoded..<total
                guard late?.fill(l,r,output.lateBed,span,cancelled:cancelled) != false,
                      ResidualRouting.allocate(l,r,center,span,config.centerAllocation,rate,&centerState,cancelled),
                      scene.fill(span,cancelled:cancelled) else { throw AudioPipelineError.cancelled }
            }
        }
    }
}
