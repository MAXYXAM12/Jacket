import AudioToolbox
import CoreAudio
import Foundation

struct LiveInputError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message=message }
}

/// Input-only AUHAL. It never writes to BlackHole's output side or changes
/// system defaults. The callback only copies PCM into a fixed SPSC buffer.
final class BlackHoleCapture: @unchecked Sendable {
    let ring: LivePCMRing
    let device: AudioDeviceID
    let rate: Double
    private let ceiling = 16384
    private let scratch: UnsafeMutablePointer<Float>
    private var unit: AudioUnit?
    private var started = false

    init(device:AudioDeviceID,rate:Double,ring:LivePCMRing) {
        self.device=device; self.rate=rate; self.ring=ring
        scratch = .allocate(capacity:ceiling*2)
        scratch.initialize(repeating:0,count:ceiling*2)
    }
    deinit { stop(); scratch.deinitialize(count:ceiling*2); scratch.deallocate() }

    func start() throws {
        var description=AudioComponentDescription(componentType:kAudioUnitType_Output,
            componentSubType:kAudioUnitSubType_HALOutput,componentManufacturer:kAudioUnitManufacturer_Apple,
            componentFlags:0,componentFlagsMask:0)
        guard let component=AudioComponentFindNext(nil,&description) else { throw LiveInputError("系统缺少 AUHAL 输入组件。") }
        var instance:AudioComponentInstance?
        try check(AudioComponentInstanceNew(component,&instance),"创建输入 AUHAL")
        guard let u=instance else { throw LiveInputError("无法创建输入 AUHAL。") }
        unit=u
        do {
            var one:UInt32=1,zero:UInt32=0
            try check(AudioUnitSetProperty(u,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Input,1,&one,4),"启用输入")
            try check(AudioUnitSetProperty(u,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Output,0,&zero,4),"关闭虚拟声卡输出总线")
            var d=device
            try check(AudioUnitSetProperty(u,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&d,4),"绑定 BlackHole")
            // Verify native device layout before requesting a two-channel client format.
            var native=AudioStreamBasicDescription()
            var size=UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioUnitGetProperty(u,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Input,1,&native,&size),"读取 BlackHole 输入格式")
            guard native.mChannelsPerFrame==2,abs(native.mSampleRate-rate)<1 else {
                throw LiveInputError("请使用 BlackHole 2ch，并在音频 MIDI 设置中固定采样率后重试。")
            }
            var asbd=AudioStreamBasicDescription(mSampleRate:rate,mFormatID:kAudioFormatLinearPCM,
                mFormatFlags:kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked|kAudioFormatFlagsNativeEndian,
                mBytesPerPacket:8,mFramesPerPacket:1,mBytesPerFrame:8,mChannelsPerFrame:2,mBitsPerChannel:32,mReserved:0)
            try check(AudioUnitSetProperty(u,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Output,1,&asbd,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)),"设置 Float32 双声道")
            var maxFrames:UInt32=0, maxSize:UInt32=4
            if AudioUnitGetProperty(u,kAudioUnitProperty_MaximumFramesPerSlice,kAudioUnitScope_Global,0,&maxFrames,&maxSize)==noErr,
               maxFrames>UInt32(ceiling) { throw LiveInputError("BlackHole 缓冲大于外部输入的预分配上限。") }
            var bound:AudioDeviceID=0, boundSize:UInt32=4
            try check(AudioUnitGetProperty(u,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&bound,&boundSize),"检查输入路由")
            guard bound==device else { throw LiveInputError("输入绑定失败，没有开始录音。") }
            var cb=AURenderCallbackStruct(inputProc:{ ref,flags,time,_,frames,_ in
                let capture=Unmanaged<BlackHoleCapture>.fromOpaque(ref).takeUnretainedValue()
                return capture.render(flags,time,frames)
            },inputProcRefCon:Unmanaged.passUnretained(self).toOpaque())
            try check(AudioUnitSetProperty(u,kAudioOutputUnitProperty_SetInputCallback,kAudioUnitScope_Global,0,&cb,
                UInt32(MemoryLayout<AURenderCallbackStruct>.size)),"注册输入回调")
            try check(AudioUnitInitialize(u),"初始化输入")
            try check(AudioOutputUnitStart(u),"启动 BlackHole 输入")
            started=true
        } catch { stop(); throw error }
    }
    private func render(_ flags:UnsafeMutablePointer<AudioUnitRenderActionFlags>,_ ts:UnsafePointer<AudioTimeStamp>,_ n:UInt32)->OSStatus {
        guard n>0 else { return noErr }
        guard let u=unit,n<=UInt32(ceiling) else { ring.markCaptureError(); return kAudioUnitErr_TooManyFramesToProcess }
        var list=AudioBufferList(mNumberBuffers:1,mBuffers:AudioBuffer(mNumberChannels:2,
            mDataByteSize:n*8,mData:UnsafeMutableRawPointer(scratch)))
        let result=AudioUnitRender(u,flags,ts,1,n,&list)
        if result==noErr,list.mBuffers.mDataByteSize==n*8,let data=list.mBuffers.mData {
            ring.push(data.assumingMemoryBound(to:Float.self),frames:Int(n))
        } else { ring.markCaptureError() }
        return result
    }
    func stop() {
        if let u=unit {
            if started { AudioOutputUnitStop(u) }
            started=false
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
            unit=nil
        }
    }
    private func check(_ status:OSStatus,_ item:String) throws {
        guard status==noErr else { throw LiveInputError("\(item)失败（OSStatus \(status)）。") }
    }
}
