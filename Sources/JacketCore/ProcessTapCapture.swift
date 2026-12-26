import AppKit
import AudioToolbox
import CoreAudio
import Foundation

/// The picker exposes actual HAL audio clients, including separate helper
/// processes where an application uses them. Never implicitly select all audio.
public struct LiveAudioProcess: Identifiable, Equatable, Sendable {
    public let id: AudioObjectID
    public let pid: pid_t
    public let bundle: String
    public let name: String
    public let playing: Bool
    @MainActor public static func available() -> [LiveAudioProcess] {
        let ownPID=ProcessInfo.processInfo.processIdentifier
        let ownBundle=Bundle.main.bundleIdentifier ?? "app.jacket.audio"
        return WebAudioCapture.audioProcesses().compactMap { p in
            guard p.pid>0,p.pid != ownPID,p.object != 0,
                  p.bundle != ownBundle,!p.bundle.hasPrefix(ownBundle+".") else { return nil }
            let app=NSRunningApplication(processIdentifier:p.pid)
            let bundle=p.bundle.isEmpty ? (app?.bundleIdentifier ?? "") : p.bundle
            guard bundle != ownBundle,!bundle.hasPrefix(ownBundle+".") else { return nil }
            let name=app?.localizedName ?? (bundle.isEmpty ? "音频进程" : bundle)
            return LiveAudioProcess(id:p.object,pid:p.pid,bundle:bundle,name:name,
                                    playing:ProcessTapCapture.isPlaying(p.object))
        }.sorted { a,b in
            if a.playing != b.playing { return a.playing }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return a.pid<b.pid
        }
    }
}

/// A private, stereo, strictly inclusive process tap. No physical input (and
/// in particular no microphone), no system route/rate/volume writes, no Hog.
/// The prepared tap does not mute its target until the IOProc actually reads.
final class ProcessTapCapture: @unchecked Sendable {
    let process:LiveAudioProcess
    private(set) var rate=0.0
    private(set) var ring:LivePCMRing?
    private(set) var usesPhysicalClock=false
    private var tapID:AudioObjectID=0
    private var aggregateID:AudioObjectID=0
    private var proc:AudioDeviceIOProcID?
    private var tapFormat=AudioStreamBasicDescription()
    private var inputFormats:[AudioStreamBasicDescription]=[]
    private var running=false

    private init(process:LiveAudioProcess) { self.process=process }
    deinit { stop() }

    /// Run preparation/start on a background queue (HAL publication and the
    /// system permission prompt can take time). The session fences cancellation
    /// with a generation; it does not tear down a still-starting tap concurrently.
    static func prepare(process:LiveAudioProcess,output:AudioOutputDevice) throws -> ProcessTapCapture {
        let c=ProcessTapCapture(process:process)
        do {
            try c.prepare(output:output)
            return c
        } catch { c.stop(); throw error }
    }

    private func prepare(output:AudioOutputDevice) throws {
        guard Self.pid(process.id)==process.pid,process.pid != ProcessInfo.processInfo.processIdentifier else {
            throw LiveInputError("所选音频进程已退出或改变，请先播放并刷新应用列表。")
        }
        let description=CATapDescription(stereoMixdownOfProcesses:[process.id])
        description.name="Jacket · "+process.name
        description.isPrivate=true
        description.muteBehavior = .mutedWhenTapped
        // The initializer includes exactly the passed object IDs, never all
        // processes. On restart the user must explicitly select a new object.
        if #available(macOS 26.0, *) { description.isProcessRestoreEnabled=false }
        var id:AudioObjectID=0
        try Self.check(AudioHardwareCreateProcessTap(description,&id),"创建应用音频 Tap")
        guard id != 0 else { throw LiveInputError("系统未返回有效的 Tap。") }
        tapID=id
        guard let format=Self.format(kAudioTapPropertyFormat,on:id),Self.isFloatPCM(format),
              format.mChannelsPerFrame==2,format.mSampleRate>=8000,format.mSampleRate<=192000 else {
            throw LiveInputError("所选应用的 Tap 未提供支持的双声道 Float32 PCM。")
        }
        tapFormat=format
        guard let uid=Self.string(kAudioTapPropertyUID,on:id),!uid.isEmpty else {
            throw LiveInputError("无法读取应用 Tap UID。")
        }
        do {
            try makeAggregate(tapUID:uid,clock:nil)
        } catch {
            // Some HAL versions need a physical main clock. Only allow this
            // fallback on a verified output-only device; do not include any
            // microphone or incoming hardware stream in the aggregate.
            destroyAggregate()
            guard let count=Self.streams(output.id,scope:kAudioObjectPropertyScopeInput)?.count,count==0 else {
                throw error
            }
            try makeAggregate(tapUID:uid,clock:output.uid)
            usesPhysicalClock=true
        }
        guard let first=inputFormats.first,
              let pcm=LivePCMRing(capacity:max(32768,Int(first.mSampleRate))) else {
            throw LiveInputError("无法创建实时采集队列。")
        }
        rate=first.mSampleRate
        ring=pcm
    }

    private func makeAggregate(tapUID:String,clock:String?) throws {
        var spec:[String:Any]=[
            kAudioAggregateDeviceNameKey:"Jacket Private Process Tap",
            kAudioAggregateDeviceUIDKey:"app.jacket.processtap."+UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey:true,
            kAudioAggregateDeviceIsStackedKey:0,
            // Do not block AudioDeviceStart waiting for an app's first sample.
            kAudioAggregateDeviceTapAutoStartKey:false,
            kAudioAggregateDeviceTapListKey:[
                [kAudioSubTapUIDKey:tapUID,kAudioSubTapDriftCompensationKey:true] as CFDictionary
            ]
        ]
        if let clock {
            spec[kAudioAggregateDeviceMainSubDeviceKey]=clock
            spec[kAudioAggregateDeviceSubDeviceListKey]=[[kAudioSubDeviceUIDKey:clock] as CFDictionary]
        }
        var id:AudioObjectID=0
        try Self.check(AudioHardwareCreateAggregateDevice(spec as CFDictionary,&id),"创建私有 Tap 聚合设备")
        guard id != 0 else { throw LiveInputError("未返回私有聚合设备。") }
        aggregateID=id
        // The streams may be published asynchronously by coreaudiod.
        for _ in 0..<30 {
            if let streams=Self.streams(id,scope:kAudioObjectPropertyScopeInput),!streams.isEmpty { break }
            Thread.sleep(forTimeInterval:0.05)
        }
        Thread.sleep(forTimeInterval:0.25)
        guard let formats=Self.formats(id), Self.validInputFormats(formats) else {
            throw LiveInputError("私有聚合设备未提供独立的双声道 Float32 Tap 输入。")
        }
        inputFormats=formats
    }

    func start() throws {
        guard aggregateID != 0,let ring,
              Self.pid(process.id)==process.pid else { throw LiveInputError("所选应用已退出。") }
        var handle:AudioDeviceIOProcID?
        // Preallocated ring; no buffer allocation, blocking IO or FFT in callback.
        let result=AudioDeviceCreateIOProcIDWithBlock(&handle,aggregateID,nil) { _,inData,_,outData,_ in
            Self.ingest(inData,into:ring)
            // A physical-clock fallback must never send captured PCM to the
            // subdevice; the separate Jacket render graph alone outputs audio.
            for buffer in UnsafeMutableAudioBufferListPointer(outData) {
                if let data=buffer.mData { memset(data,0,Int(buffer.mDataByteSize)) }
            }
        }
        guard result==noErr,let handle else { throw LiveInputError("创建 Tap IOProc 失败（\(result)）。") }
        proc=handle
        try Self.check(AudioDeviceStart(aggregateID,handle),"启动应用音频捕获（请检查系统音频录制权限）")
        running=true
    }

    /// Called outside audio IO. A changed source/object/format must not be
    /// rendered at the wrong sample rate or accidentally follow a new PID.
    func validate() -> String? {
        guard Self.pid(process.id)==process.pid else { return "所选音频进程已退出，请刷新并重新选择。" }
        guard let tap=Self.format(kAudioTapPropertyFormat,on:tapID),Self.sameFormat(tap,tapFormat),
              let formats=Self.formats(aggregateID),formats.count==inputFormats.count,
              zip(formats,inputFormats).allSatisfy({Self.sameFormat($0.0,$0.1)}) else {
            return "应用音频格式或设备已改变，已恢复原始音频输出；请重新启动捕获。"
        }
        return nil
    }

    func stop() {
        if let proc,aggregateID != 0 {
            if running { AudioDeviceStop(aggregateID,proc) }
            AudioDeviceDestroyIOProcID(aggregateID,proc)
        }
        proc=nil; running=false
        destroyAggregate()
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID=0 }
    }
    private func destroyAggregate() {
        if aggregateID != 0 { AudioHardwareDestroyAggregateDevice(aggregateID); aggregateID=0 }
    }

    static func ingest(_ data:UnsafePointer<AudioBufferList>,into ring:LivePCMRing) {
        let list=UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating:data))
        if list.count==1,let b=list.first,b.mNumberChannels==2,
           let p=b.mData,b.mDataByteSize>0,b.mDataByteSize%8==0 {
            ring.push(p.assumingMemoryBound(to:Float.self),frames:Int(b.mDataByteSize)/8)
        } else if list.count==2,list[0].mNumberChannels==1,list[1].mNumberChannels==1,
                  let l=list[0].mData,let r=list[1].mData,
                  list[0].mDataByteSize==list[1].mDataByteSize,list[0].mDataByteSize>0,list[0].mDataByteSize%4==0 {
            ring.pushPlanar(l.assumingMemoryBound(to:Float.self),r.assumingMemoryBound(to:Float.self),
                            frames:Int(list[0].mDataByteSize)/4)
        } else if list.contains(where:{$0.mDataByteSize>0}) { ring.markCaptureError() }
    }
    static func validInputFormats(_ f:[AudioStreamBasicDescription])->Bool {
        guard let first=f.first, first.mSampleRate>=8000,first.mSampleRate<=192000,
              f.allSatisfy({isFloatPCM($0) && abs($0.mSampleRate-first.mSampleRate)<1}) else { return false }
        return (f.count==1 && first.mChannelsPerFrame==2) ||
               (f.count==2 && f.allSatisfy({$0.mChannelsPerFrame==1}))
    }
    private static func isFloatPCM(_ f:AudioStreamBasicDescription)->Bool {
        guard f.mFormatID==kAudioFormatLinearPCM,f.mBitsPerChannel==32,
              f.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              f.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return false }
        let planar=(f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        return f.mBytesPerFrame==(planar ? 4 : 4*f.mChannelsPerFrame)
    }
    private static func sameFormat(_ a:AudioStreamBasicDescription,_ b:AudioStreamBasicDescription)->Bool {
        abs(a.mSampleRate-b.mSampleRate)<1 && a.mFormatID==b.mFormatID && a.mFormatFlags==b.mFormatFlags &&
        a.mBytesPerFrame==b.mBytesPerFrame && a.mChannelsPerFrame==b.mChannelsPerFrame && a.mBitsPerChannel==b.mBitsPerChannel
    }
    static func isPlaying(_ object:AudioObjectID)->Bool {
        var a=address(kAudioProcessPropertyIsRunningOutput), value:UInt32=0, size:UInt32=4
        return AudioObjectGetPropertyData(object,&a,0,nil,&size,&value)==noErr && value != 0
    }
    private static func pid(_ object:AudioObjectID)->pid_t? {
        var a=address(kAudioProcessPropertyPID), value:pid_t=0,size=UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(object,&a,0,nil,&size,&value)==noErr && value>0 ? value : nil
    }
    private static func streams(_ device:AudioDeviceID,scope:AudioObjectPropertyScope)->[AudioStreamID]? {
        var a=address(kAudioDevicePropertyStreams,scope:scope), size:UInt32=0
        guard AudioObjectGetPropertyDataSize(device,&a,0,nil,&size)==noErr else { return nil }
        if size==0 { return [] }
        var values=[AudioStreamID](repeating:0,count:Int(size)/MemoryLayout<AudioStreamID>.size)
        guard !values.isEmpty,AudioObjectGetPropertyData(device,&a,0,nil,&size,&values)==noErr else { return nil }
        return Array(values.prefix(Int(size)/MemoryLayout<AudioStreamID>.size))
    }
    private static func formats(_ device:AudioDeviceID)->[AudioStreamBasicDescription]? {
        guard let streams=streams(device,scope:kAudioObjectPropertyScopeInput) else { return nil }
        let formats=streams.compactMap { format(kAudioStreamPropertyVirtualFormat,on:$0) }
        return formats.count==streams.count ? formats:nil
    }
    private static func format(_ property:AudioObjectPropertySelector,on object:AudioObjectID)->AudioStreamBasicDescription? {
        var a=address(property), value=AudioStreamBasicDescription(),size=UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(object,&a,0,nil,&size,&value)==noErr ? value:nil
    }
    private static func string(_ property:AudioObjectPropertySelector,on object:AudioObjectID)->String? {
        var a=address(property), value:CFString?,size=UInt32(MemoryLayout<CFString?>.size)
        let ok=withUnsafeMutablePointer(to:&value) { ptr in AudioObjectGetPropertyData(object,&a,0,nil,&size,ptr)==noErr }
        return ok ? value as String?:nil
    }
    private static func address(_ property:AudioObjectPropertySelector,scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal)->AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:property,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    private static func check(_ result:OSStatus,_ what:String) throws {
        guard result==noErr else { throw LiveInputError("\(what)失败（OSStatus \(result)）。") }
    }
}
