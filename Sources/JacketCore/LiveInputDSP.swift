import AVFoundation
import Foundation
import JacketResearch

final class LivePCMRing: @unchecked Sendable {
    private let handle: UnsafeMutableRawPointer
    init?(capacity: Int) {
        guard let h = jacketLiveRingCreate(UInt32(capacity)) else { return nil }
        handle = h
    }
    deinit { jacketLiveRingDestroy(handle) }
    var available: Int { Int(jacketLiveRingAvailable(handle)) }
    var dropped: UInt64 { UInt64(jacketLiveRingDropped(handle)) }
    var received: UInt64 { UInt64(jacketLiveRingWritten(handle)) }
    var signalFrames: UInt64 { UInt64(jacketLiveRingSignalFrames(handle)) }
    var captureErrors: UInt64 { UInt64(jacketLiveRingCaptureErrors(handle)) }
    func markCaptureError() { jacketLiveRingMarkCaptureError(handle) }
    @discardableResult func push(_ data: UnsafePointer<Float>, frames: Int) -> Bool {
        frames > 0 && jacketLiveRingPush(handle,data,UInt32(frames)) != 0
    }
    @discardableResult func pushPlanar(_ l: UnsafePointer<Float>,_ r: UnsafePointer<Float>,frames: Int)->Bool {
        frames>0 && jacketLiveRingPushPlanar(handle,l,r,UInt32(frames)) != 0
    }
    func read(into left: inout [Float], _ right: inout [Float], ratio: Double) -> Bool {
        let count = left.count
        guard count > 0, count == right.count else { return false }
        return jacketLiveRingRead(handle,&left,&right,UInt32(count),ratio) != 0
    }
    func read(count: Int, ratio: Double) -> ([Float],[Float])? {
        var l=[Float](repeating:0,count:count),r=l
        guard jacketLiveRingRead(handle,&l,&r,UInt32(count),ratio) != 0 else { return nil }
        return (l,r)
    }
}

/// DSP worker only. Output is prepared in bounded blocks; never called from
/// hardware I/O callbacks. The layout and selected settings are immutable.
final class LiveInputDSP: @unchecked Sendable {
    let frames: Int
    let rate: Double
    let layout: SpatialLayout
    let config: SpatialPrepConfig
    let bypass: Bool
    private var late: SpatialRoomProcessor.LateField?
    private var frontRoom: SpatialRoomProcessor.FrontRoom?
    private var online: OnlinePrimaryAmbient?
    private var simple: StreamingSpatialProcessor?
    private var diffusion: AdaptiveDiffusion?
    private var diffusers: [SpatialScene.Mapper.Diffuser] = []
    let stereoFormat: AVAudioFormat, monoFormat: AVAudioFormat
    var algorithmDelay: Int { online?.delayFrames ?? 0 }
    init?(rate:Double, settings:SpatialSettings) {
        guard let stereo=AVAudioFormat(standardFormatWithSampleRate:rate,channels:2),
              let mono=AVAudioFormat(standardFormatWithSampleRate:rate,channels:1) else { return nil }
        stereoFormat=stereo; monoFormat=mono; self.rate=rate
        bypass = !settings.enabled
        layout = bypass ? .crossfeed : settings.layout
        config = SpatialPrepConfig(settings:settings)
        if !bypass { late = .init(rate:rate,config:config) }
        let hop = ModelPrimaryAmbientProcessor.analysisSize(sampleRate:rate)/4
        frames = hop*2
        if !bypass && layout == .adaptive {
            guard let p=OnlinePrimaryAmbient(sampleRate:rate,config:config) else { return nil }
            online=p
            frontRoom = .init(rate:rate,config:config)
            if config.ambient == .multiband { diffusion=config.makeDiffusion(rate:rate) }
            if config.ambient == .diffuse {
                for (i,delay) in [0.0037,0.0037,0.0078,0.0078].enumerated() {
                    diffusers.append(.init(history:[Float](repeating:0,count:max(1,Int((rate*delay).rounded()))),gain:i<2 ? 0.53 : -0.47))
                }
            }
        } else if !bypass {
            simple=StreamingSpatialProcessor(sampleRate:rate,config:config)
        }
    }
    private var inputL = [Float](), inputR = [Float]()
    func read(_ ring: LivePCMRing, ratio: Double) -> Bool {
        if inputL.isEmpty {
            inputL = .init(repeating:0,count:frames)
            inputR = .init(repeating:0,count:frames)
        }
        return ring.read(into:&inputL,&inputR,ratio:ratio)
    }
    func processInput() -> (SpatialChannels, AVAudioPCMBuffer)? { process(inputL,inputR) }

    // Worker owns the pool. The lease lives until every player (including
    // delayed mirror nodes) releases the last no-copy view.
    private final class Lease {}
    private final class Slot {
        let pcm: AVAudioPCMBuffer
        weak var active: Lease?
        init(_ pcm: AVAudioPCMBuffer) { self.pcm = pcm }
    }
    private var slots = [Slot]()
    private func acquire(_ fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
        let slot: Slot
        if let available = slots.first(where:{ $0.active == nil && $0.pcm.format.isEqual(fmt) }) {
            slot = available
        } else {
            guard let pcm = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(frames)) else { return nil }
            pcm.frameLength = AVAudioFrameCount(frames)
            if slots.count >= 192 { return pcm }
            slot = Slot(pcm)
            slots.append(slot)
        }
        let lease = Lease()
        slot.active = lease
        let pcm = slot.pcm
        return AVAudioPCMBuffer(pcmFormat:fmt,bufferListNoCopy:pcm.audioBufferList,
            deallocator:{ [pcm,lease] _ in withExtendedLifetime((pcm,lease)) {} })
    }
    private func buffer(_ data:[[Float]], format:AVAudioFormat) -> AVAudioPCMBuffer? {
        guard data.count==Int(format.channelCount), data.allSatisfy({ $0.count==frames }),
              let b=acquire(format),
              let dst=b.floatChannelData else { return nil }
        b.frameLength=AVAudioFrameCount(frames)
        for i in data.indices { data[i].withUnsafeBufferPointer { dst[i].update(from:$0.baseAddress!,count:frames) } }
        return b
    }
    func process(_ l:[Float], _ r:[Float]) -> (SpatialChannels, AVAudioPCMBuffer)? {
        guard l.count==frames,r.count==frames,let original=buffer([l,r],format:stereoFormat) else { return nil }
        let channels:[[Float]]
        if let online { guard let q=online.process(left:l,right:r) else { return nil }; channels=q }
        else if bypass { channels=[l,r] }
        else { guard let q=simple?.process(left:l,right:r) else { return nil }; channels=q }
        var tail: AVAudioPCMBuffer?
        if let late {
            guard let fmt = SpatialChannels.tailFormat(stereoFormat,fdn:config.fdnEnabled) else { return nil }
            tail = acquire(fmt)
            guard channels.count >= 2, late.fill(channels[0],channels[1],tail,0..<frames) else { return nil }
        }
        if layout == .adaptive {
            guard channels.count==4, let a=buffer([channels[0]],format:monoFormat),
                  let b=buffer([channels[1]],format:monoFormat),
                  let bed=buffer([channels[2],channels[3]],format:stereoFormat) else { return nil }
            guard let left=a.floatChannelData?[0],let right=b.floatChannelData?[0],
                  frontRoom?.apply(left,right,0..<frames) != false else { return nil }
            let routed:[AVAudioPCMBuffer]
            switch config.ambient {
            case .bed: routed=[]
            case .points:
                guard let left=PCMWindow.view(bed,channel:0),let right=PCMWindow.view(bed,channel:1) else { return nil }
                routed=[left,right]
            case .quad:
                let data=[channels[2].map{$0*0.5},channels[3].map{$0*0.5},
                          channels[2].map{$0*0.8660254},channels[3].map{$0*0.8660254}]
                guard let q=buffer(data,format:SpatialScene.quadFormat(rate)) else { return nil }; routed=[q]
            case .multiband:
                guard let diffusion else { return nil }
                let out=(0..<4).compactMap { _ in acquire(monoFormat) }
                guard out.count==4 else { return nil }
                for b in out { b.frameLength=AVAudioFrameCount(frames) }
                let ptr=out.compactMap { $0.floatChannelData?[0] }
                guard ptr.count==4 else { return nil }
                for j in 0..<frames {
                    let y=diffusion.process(channels[2][j],channels[3][j])
                    ptr[0][j]=y[0]; ptr[1][j]=y[1]; ptr[2][j]=y[2]; ptr[3][j]=y[3]
                }
                routed=out
            case .diffuse:
                var out:[AVAudioPCMBuffer]=[]
                for i in diffusers.indices {
                    var data=[Float](repeating:0,count:frames)
                    for j in 0..<frames { data[j]=diffusers[i].sample(channels[2+i%2][j]) }
                    guard let b=buffer([data],format:monoFormat) else { return nil }; out.append(b)
                }
                routed=out
            }
            return (.init(layout:layout,buffers:[a,b],monoFormat:monoFormat,stereoBuffer:bed,routed:routed,lateBed:tail),original)
        }
        if layout == .crossfeed || layout == .ambienceBed {
            guard let stereo=buffer(channels,format:stereoFormat) else { return nil }
            return (.init(layout:layout,buffers:[],monoFormat:nil,stereoBuffer:stereo),original)
        }
        let buffers=channels.compactMap { buffer([$0],format:monoFormat) }
        guard buffers.count==channels.count else { return nil }
        return (.init(layout:layout,buffers:buffers,monoFormat:monoFormat,lateBed:tail),original)
    }
}
