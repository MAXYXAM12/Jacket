import Foundation
import AVFoundation
import AudioToolbox

/// Offline synthetic smoke tests. No audio engine, microphone, volume or
/// connected audio devices are accessed.
public enum LiveInputDiagnostics {
    public static func run() throws -> String {
        func require(_ condition:Bool,_ message:String) throws {
            if !condition { throw LiveInputError("Live check: "+message) }
        }
        guard let ring=LivePCMRing(capacity:4096) else { throw LiveInputError("Ring allocation") }
        let data=(0..<3000).flatMap { i -> [Float] in
            let x=Float(sin(2*Double.pi*1000*Double(i)/48000))
            return [x,-x]
        }
        try require(data.withUnsafeBufferPointer { ring.push($0.baseAddress!,frames:3000) },"ring write")
        let unavailable=ring.read(count:3000,ratio:1)
        try require(unavailable==nil && ring.available==3000,"failed read is non-consuming")
        guard let pair=ring.read(count:1024,ratio:1) else { throw LiveInputError("Ring read") }
        var exact: Float = 0
        for i in pair.0.indices {
            let l = abs(pair.0[i] - data[2*i])
            let r = abs(pair.1[i] - data[2*i+1])
            exact = max(exact, max(l, r))
        }
        try require(exact<1e-6,"unity-rate ring sample error \(exact)")
        guard let pair2=ring.read(count:1024,ratio:1.001) else { throw LiveInputError("Fractional ring read") }
        var frac: Double = 0
        for i in pair2.0.indices {
            let frame: Double = 1024.0 + Double(i) * 1.001
            let x = sin(2.0 * Double.pi * 1000.0 * frame / 48000.0)
            let l = abs(Double(pair2.0[i]) - x)
            let r = abs(Double(pair2.1[i]) + x)
            frac = max(frac, max(l, r))
        }
        try require(frac<0.001,"fractional clock correction \(frac)")
        let tooMuch=[Float](repeating:0,count:8194)
        try require(!tooMuch.withUnsafeBufferPointer { ring.push($0.baseAddress!,frames:4097) } && ring.dropped==4097,"backpressure, not overwrite")

        ring.markCaptureError()
        try require(ring.captureErrors==1,"capture error accounting independent of FIFO overflow")

        // Native Tap input may be either one interleaved buffer or two mono
        // buffers. Verify exact stereo ordering and error/permission telemetry.
        guard let tapRing=LivePCMRing(capacity:4096) else { throw LiveInputError("Tap ring") }
        let left=(0..<1024).map { Float($0)/2048 },right=left.map { -$0 }
        let silent=[Float](repeating:0,count:256)
        try require(silent.withUnsafeBufferPointer { l in
            silent.withUnsafeBufferPointer { r in tapRing.pushPlanar(l.baseAddress!,r.baseAddress!,frames:256) }
        },"planar silence FIFO")
        try require(tapRing.received==256 && tapRing.signalFrames==0,"silence vs received frames")
        let abl=AudioBufferList.allocate(maximumBuffers:2)
        defer { abl.unsafeMutablePointer.deallocate() }
        abl.unsafeMutablePointer.pointee.mNumberBuffers=2
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                abl[0]=AudioBuffer(mNumberChannels:1,mDataByteSize:4096,mData:UnsafeMutableRawPointer(mutating:l.baseAddress!))
                abl[1]=AudioBuffer(mNumberChannels:1,mDataByteSize:4096,mData:UnsafeMutableRawPointer(mutating:r.baseAddress!))
                ProcessTapCapture.ingest(UnsafePointer(abl.unsafeMutablePointer),into:tapRing)
            }
        }
        try require(tapRing.received==1280 && tapRing.signalFrames==1023,"Tap planar PCM and activity")
        guard let decoded=tapRing.read(count:1200,ratio:1) else { throw LiveInputError("Tap planar read") }
        var planarError: Float = 0
        for index in 256..<1200 {
            let leftError = abs(decoded.0[index] - left[index - 256])
            let rightError = abs(decoded.1[index] - right[index - 256])
            planarError = max(planarError, max(leftError, rightError))
        }
        try require(planarError<1e-6,"Tap planar stereo channel order")
        abl[0].mDataByteSize=32; abl[1].mDataByteSize=16
        ProcessTapCapture.ingest(UnsafePointer(abl.unsafeMutablePointer),into:tapRing)
        try require(tapRing.captureErrors==1 && tapRing.received==1280,"reject malformed PCM")
        var stereo=AudioStreamBasicDescription(mSampleRate:48000,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked,mBytesPerPacket:8,mFramesPerPacket:1,
            mBytesPerFrame:8,mChannelsPerFrame:2,mBitsPerChannel:32,mReserved:0)
        try require(ProcessTapCapture.validInputFormats([stereo]),"stereo Float32 tap format")
        var mono=stereo; mono.mChannelsPerFrame=1; mono.mBytesPerFrame=4; mono.mBytesPerPacket=4
        try require(ProcessTapCapture.validInputFormats([mono,mono]),"split mono buffers")
        try require(!ProcessTapCapture.validInputFormats([stereo,mono]),"reject extra input stream")
        mono.mSampleRate=96000
        try require(!ProcessTapCapture.validInputFormats([mono,stereo]),"reject differing clocks")
        stereo.mBitsPerChannel=16
        try require(!ProcessTapCapture.validInputFormats([stereo]),"reject unexpected PCM format")

        // One hour with independent clocks, 256-frame capture bursts,
        // a 100 ms scheduling stall, and a forced 300 ms interruption.
        // The first must be absorbed; the second must re-prime just once.
        for drift in [450.0,-450.0,1200.0,-1200.0] {
            let block=1024, rate=48000.0, step=0.005
            var control=LiveBufferControl(block:block)
            var input=Double(control.targetTotal), produced=0.0, clock=0.0
            var running=false, resets=0, minimum=Int.max
            for i in 0..<720000 {
                let time=Double(i)*step
                produced+=rate*step*(1+drift/1e6)
                let burst=floor(produced/256)*256
                input+=burst; produced-=burst
                if running { clock+=rate*step }
                if (i>=10000 && i<10020)||(i>=24000 && i<24060) { continue }
                if running {
                    control.observe(renderedFrames:Int64(clock))
                    if control.drained {
                        resets+=1; control.reprime(); clock=0; running=false
                    }
                }
                if running { control.update(input:Int(input),now:time) }
                if running || control.scheduled>0 || input>=Double(control.targetTotal) {
                    let reserve=running && control.lead>=3*block ? block/2 : 0
                    let availableFrames: Int = Int(input) - reserve - 32
                    let count: Int = min(control.requestedBlocks, max(0, availableFrames / block))
                    for _ in 0..<count where input>=Double(block)*(1+control.ppm/1e6)+16 {
                        input-=Double(block)*(1+control.ppm/1e6)
                        _=control.append()
                    }
                    if !running && control.lead>=control.targetLead { running=true }
                }
                if time>250 && running { minimum=min(minimum,control.lead) }
                try require(input>=0 && input<rate,"bounded input backlog")
            }
            try require(resets==1 && running && minimum>=block*3,"stall tolerance and automatic re-prime (\(drift) ppm, resets \(resets))")
            try require(abs(control.ppm-drift)<250,"clock servo convergence (\(drift) → \(control.ppm))")
        }

        var notes=[String]()
        for rate in [48000.0,96000.0] {
            var s=SpatialSettings.adaptiveReference
            s.primaryAmbientAlgorithm = .covarianceModel
            s.directionalFocus=0.85
            if rate==96000 { s.next.covarianceStrength=0.65 }
            s.adaptiveAmbientBlend=0.8
            s.next.midSend=0.8; s.next.sideSend=0.9; s.stabilizeCenter=true
            let cfg=SpatialPrepConfig(settings:s)
            guard let p=OnlinePrimaryAmbient(sampleRate:rate,config:cfg),
                  let mirror=OnlinePrimaryAmbient(sampleRate:rate,config:cfg),
                  let joined=OnlinePrimaryAmbient(sampleRate:rate,config:cfg) else { throw LiveInputError("P/A setup") }
            let h=p.hopSize, count=h*96
            func noise(_ i:Int,_ seed:UInt64)->Float {
                var v=UInt64(i)&+seed; v=(v^(v>>30))&*0xbf58476d1ce4e5b9; v=(v^(v>>27))&*0x94d049bb133111eb
                return Float(Double((v^(v>>31))&0xffff)/32768-1)
            }
            let l=(0..<count).map { i in Float(0.30*sin(2*Double.pi*700*Double(i)/rate))+0.11*noise(i,1234) }
            let r=(0..<count).map { i in Float(0.30*sin(2*Double.pi*700*Double(i)/rate))+0.11*noise(i,99345) }
            var streamed=[[Float]](repeating:[],count:4)
            let start=Date()
            for j in stride(from:0,to:count,by:h*2) {
                guard let q=p.process(left:Array(l[j..<j+2*h]),right:Array(r[j..<j+2*h])) else { throw LiveInputError("P/A block") }
                for k in 0..<4 { streamed[k]+=q[k] }
            }
            let runtime=Date().timeIntervalSince(start), realtime=runtime/(Double(count)/rate)
            guard let m=mirror.process(left:r,right:l),let full=joined.process(left:l,right:r) else { throw LiveInputError("P/A mirror") }
            var reconstruction:Float=0,partition:Float=0,symmetry:Float=0
            var ambient=0.0
            let delay=p.delayFrames
            for i in 0..<count {
                let x=i>=delay ? l[i-delay] : 0, y=i>=delay ? r[i-delay] : 0
                reconstruction=max(reconstruction,abs(x-streamed[0][i]-streamed[2][i]),abs(y-streamed[1][i]-streamed[3][i]))
                for k in 0..<4 {
                    try require(streamed[k][i].isFinite,"P/A finite")
                    partition=max(partition,abs(streamed[k][i]-full[k][i]))
                    symmetry=max(symmetry,abs(streamed[k][i]-m[k^1][i]))
                }
                ambient += Double(streamed[2][i]*streamed[2][i]+streamed[3][i]*streamed[3][i])
            }
            try require(reconstruction<1e-6 && partition<1e-6 && symmetry<1e-5,"P/A complement / partition / mirror: \(reconstruction), \(partition), \(symmetry)")
            try require(ambient/Double(count)>1e-5,"P/A genuinely extracted ambience")
            guard let centered=OnlinePrimaryAmbient(sampleRate:rate,config:cfg),let center=centered.process(left:l,right:l) else { throw LiveInputError("center test") }
            let leaked=center[2].map(abs).max() ?? 1
            try require(leaked<1e-4,"center preservation \(leaked)")
            var alternateResiduals=[[Float]]()
            for algorithm in [PrimaryAmbientAlgorithm.classic,.enhanced] {
                var settings=s
                settings.primaryAmbientAlgorithm=algorithm
                let selected=SpatialPrepConfig(settings:settings)
                guard selected.primaryAmbientAlgorithm == algorithm,
                      let online=OnlinePrimaryAmbient(sampleRate:rate,config:selected),
                      let prefix=OnlinePrimaryAmbient(sampleRate:rate,config:selected),
                      let output=online.process(left:l,right:r),
                      let early=prefix.process(left:Array(l.prefix(count/2)),right:Array(r.prefix(count/2)))
                else { throw LiveInputError("causal alternative setup") }
                try require(early.indices.allSatisfy { early[$0].elementsEqual(output[$0].prefix(count/2)) },
                            "causal alternative changed output based on future input")
                var error:Float=0
                for i in 0..<count {
                    let x=i>=delay ? l[i-delay] : 0, y=i>=delay ? r[i-delay] : 0
                    error=max(error,abs(x-output[0][i]-output[2][i]),abs(y-output[1][i]-output[3][i]))
                }
                try require(error<1e-6 && output.flatMap{$0}.allSatisfy{$0.isFinite}, "causal alternative reconstruction")
                try require(zip(output[2],full[2]).contains { abs($0.0-$0.1)>1e-4 },
                            "causal alternative must not be replaced by covariance model")
                alternateResiduals.append(output[2])
            }
            try require(zip(alternateResiduals[0],alternateResiduals[1]).contains { abs($0.0-$0.1)>1e-4 },
                        "causal PCA and robust Wiener must produce distinct residuals")
            var wetSettings=s
            wetSettings.next.adaptiveRoom=true
            wetSettings.next.room = .jacket
            let wetConfig=SpatialPrepConfig(settings:wetSettings)
            guard let wet=LiveInputDSP(rate:rate,settings:wetSettings) else { throw LiveInputError("Live room") }
            var reference=SpatialRoomProcessor.State(sampleRate:rate,config:wetConfig,send:wetConfig.sideReverbBlend)
            var roomError:Float=0
            for start in stride(from:0,to:count,by:wet.frames) {
                let range=start..<(start+wet.frames)
                guard let output=wet.process(Array(l[range]),Array(r[range]))?.0,
                      let front=output.buffers[0].floatChannelData?[0],
                      let bed=output.stereoBuffer?.floatChannelData?[0] else { throw LiveInputError("Live room output") }
                for i in range {
                    let expected=Float(reference.process(Double(streamed[0][i])))
                    roomError=max(roomError,abs(front[i-start]-expected),abs(bed[i-start]-streamed[2][i]))
                }
            }
            try require(roomError<1e-6,"live front room history and dry ambience")
            wetSettings.next.room = .calibrated
            let tailConfig=SpatialPrepConfig(settings:wetSettings)
            guard let room=LiveInputDSP(rate:rate,settings:wetSettings) else { throw LiveInputError("Live tail") }
            var tailReference=SpatialRoomProcessor.State(sampleRate:rate,config:tailConfig,send:1)
            var tailPeak:Float=0
            for start in stride(from:0,to:count,by:room.frames) {
                let range=start..<(start+room.frames)
                guard let output=room.process(Array(l[range]),Array(r[range]))?.0,
                      let front=output.buffers[0].floatChannelData?[0],
                      let bed=output.stereoBuffer?.floatChannelData?[0],
                      let tail=output.lateBed?.floatChannelData?[0] else { throw LiveInputError("Missing live tail") }
                for i in range {
                    let expected=Float(tailReference.lateSample(Double(streamed[0][i])))
                    let j=i-start
                    tailPeak=max(tailPeak,abs(tail[j]))
                    roomError=max(roomError,abs(front[j]-streamed[0][i]),abs(bed[j]-streamed[2][i]),abs(tail[j]-expected))
                }
            }
            try require(roomError<1e-6 && tailPeak>0,"independent live late tail across packets")
            wetSettings.next.ambient = .multiband
            guard let diffuse=LiveInputDSP(rate:rate,settings:wetSettings) else { throw LiveInputError("diffusion DSP") }
            let diffusionReference=SpatialPrepConfig(settings:wetSettings).makeDiffusion(rate:rate)
            for start in stride(from:0,to:count,by:diffuse.frames) {
                let range=start..<(start+diffuse.frames)
                guard let packet=diffuse.process(Array(l[range]),Array(r[range]))?.0,
                      let channels=packet.stereoBuffer?.floatChannelData else { throw LiveInputError("diffusion packet") }
                let out=packet.routed.compactMap { $0.floatChannelData?[0] }
                try require(out.count==4,"diffusion route")
                for j in 0..<diffuse.frames {
                    let expected=diffusionReference.process(channels[0][j],channels[1][j])
                    for k in 0..<4 { try require(out[k][j]==expected[k],"diffusion live state") }
                }
            }
            wetSettings.next.fdnEnabled=true
            let fdn=DiffuseFDN.Multiband(rate:rate,config:.init(settings:wetSettings))
            guard let stream=LiveInputDSP(rate:rate,settings:wetSettings) else { throw LiveInputError("FDN live") }
            for start in stride(from:0,to:count,by:stream.frames) {
                let range=start..<(start+stream.frames)
                guard let output=stream.process(Array(l[range]),Array(r[range]))?.0,
                      let late=output.lateBed,late.format.channelCount==8,let values=late.floatChannelData
                else { throw LiveInputError("FDN layout") }
                for i in range {
                    let y=fdn.sample(Double(streamed[0][i]),Double(streamed[1][i]))
                    for j in 0..<8 {
                        try require(abs(values[j][i-start]-Float(y[j]))<1e-6,"FDN live continuity")
                    }
                }
            }
            // All routes prepare matching immutable PCM blocks, without a live engine.
            for layout in SpatialLayout.selectableModes {
                s.layout=layout
                for route in layout == .adaptive ? AmbientRoute.allCases : [.bed] {
                    s.next.ambient=route; s.normalize()
                    guard let dsp=LiveInputDSP(rate:rate,settings:s),
                          let packet=dsp.process(Array(l.prefix(dsp.frames)),Array(r.prefix(dsp.frames))) else { throw LiveInputError("DSP route \(layout)") }
                    try require(packet.0.layout==layout && packet.1.frameLength==UInt32(dsp.frames),"route frame count")
                    let expected = layout == .adaptive ? (route == .bed ? 0 : route == .quad ? 1 : route == .points ? 2 : 4) : 0
                    try require(packet.0.routed.count==expected,"ambient routing \(route)")
                }
            }
            notes.append(String(format:"%.0f Hz · algorithm delay %.1f ms · %.2f× realtime budget · residual %.2e · mirror %.2e",rate,1000*Double(delay)/rate,realtime,reconstruction,symmetry))
        }
        return "PASS  BlackHole / Process Tap synthetic PCM / ASRC / 60-minute clock & recovery simulation · "+notes.joined(separator:" | ")
    }
}
