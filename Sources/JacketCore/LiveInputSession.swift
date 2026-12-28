import AppKit
import AVFoundation
import AudioToolbox
import Combine
import CoreAudio
import Foundation

/// Experimental external input session. No system default, device rate,
/// volume or Hog ownership is changed. Normal playback has a separate engine.
@MainActor
public final class LiveInputSession: ObservableObject {
    @Published public private(set) var active=false
    @Published public private(set) var starting=false
    @Published public private(set) var status="未运行"
    @Published public private(set) var detail=""
    @Published public private(set) var trackerStatus="关闭"
    @Published public private(set) var inputRate=0.0
    @Published public private(set) var outputRate=0.0
    @Published public private(set) var estimatedLatencyMs=0.0
    @Published public private(set) var clockPPM=0.0
    @Published public private(set) var bufferedFrames=0
    @Published public private(set) var inputBufferMs=0.0
    @Published public private(set) var outputQueueMs=0.0
    @Published public private(set) var rebufferCount=0
    @Published public private(set) var captureErrors:UInt64=0
    @Published public private(set) var captureFrames:UInt64=0
    @Published public private(set) var signalDetected=false
    @Published public private(set) var sourceName=""
    @Published public var gain:Float=0.5 {
        didSet { renderer?.setVolume(min(1,max(0,gain))) }
    }
    @Published public var audition:PrimaryAmbientAudition = .combined {
        didSet { renderer?.setAdaptiveAudition(audition) }
    }
    public var busy:Bool { active || starting }
    @Published public private(set) var awaitingTapCleanup=false
    public static func isBlackHole(_ device:AudioOutputDevice)->Bool {
        let name=(device.name+" "+device.uid).lowercased()
        return name.contains("blackhole")
    }
    public static func eligibleOutput(_ device:AudioOutputDevice)->Bool {
        !isBlackHole(device) && !device.looksLikeCoreAudioAggregate
    }

    private let workerQueue=DispatchQueue(label:"Jacket.LiveInputDSP",qos:.userInitiated)
    private var capture:BlackHoleCapture?
    private var processCapture:ProcessTapCapture?
    private var ring:LivePCMRing?
    private var dsp:LiveInputDSP?
    private var engine:AVAudioEngine?
    private var renderer:SpatialRenderer?
    private var timer:Timer?
    private var sleepObserver:NSObjectProtocol?
    private var frameTracker:FacePoseTracker?
    private var motionTracker:HeadphoneMotionTracker?
    private var generation=0
    private var control:LiveBufferControl?
    private var transportEpoch=0
    private var pending=false
    private var hasStartedOutput=false
    private var startedAt=Date()
    private var lastStatusAt=Date.distantPast
    private var recoveryWaiting=false
    private var selectedInput:AudioOutputDevice?
    private var selectedOutput:AudioOutputDevice?
    private var currentSettings=SpatialSettings()
    private var lastRouteCheck=Date.distantPast
    private var tapLaunchInFlight=false

    public var pipelineReport: PipelineReport {
        let s = appliedSettings
        let ready = active ? "已启动" : starting ? "准备中" : "未运行"
        let rows = [
            PipelineRow("外部 PCM 捕获",ready,sourceName + String(format:" · %.4g kHz · %llu 帧",inputRate/1000,captureFrames)),
            PipelineRow("时钟与重采样",ready,String(format:"%.4g → %.4g kHz · ASRC 反馈 %+.0f ppm",inputRate/1000,outputRate/1000,clockPPM)),
            PipelineRow("实时处理",ready,busy ? s.signalPath + " · " + detail : "待启动"),
            PipelineRow("双耳 / 输出图",ready,renderer?.graphEvidence ?? "未连接"),
            PipelineRow("头动",ready,trackerStatus),
            PipelineRow("播放缓冲",ready,String(format:"估计 %.0f ms · 重缓冲 %d 次 · 采集错误 %llu 次",estimatedLatencyMs,rebufferCount,captureErrors)),
            PipelineRow("耳机输出",ready,selectedOutput?.name ?? "未选择"),
            PipelineRow("状态",ready,status)
        ]
        return .init(rows:rows,events:[],observations:[],spatialParameters:[])
    }

    public var appliedSettings:SpatialSettings { currentSettings }
    public var selectedProcess:LiveAudioProcess? { processCapture?.process ?? pendingProcess }
    public var inputDeviceUID:String { selectedInput?.uid ?? "" }
    public var outputDeviceUID:String { selectedOutput?.uid ?? "" }
    private var pendingProcess:LiveAudioProcess?
    public init() {}

    /// Resolve device IDs again at the moment of Start. IDs are not stable
    /// across hot-plug. Permission is requested only in response to Start.
    public func start(inputUID:String,outputUID:String,settings:SpatialSettings) async {
        guard !tapLaunchInFlight else { return }
        stop()
        let token=generation
        starting=true; status="正在请求音频输入权限…"
        observeSleep(generation:token)
        let granted:Bool
        switch AVCaptureDevice.authorizationStatus(for:.audio) {
        case .authorized: granted=true
        case .notDetermined: granted=await AVCaptureDevice.requestAccess(for:.audio)
        default: granted=false
        }
        guard token==generation else { return }
        guard granted else { fail("未获得音频输入权限。请在系统设置 → 隐私与安全性 → 麦克风中授权 Jacket。"); return }
        let devices=OutputDeviceManager.availableOutputDevices()
        guard let input=devices.first(where:{$0.uid==inputUID && Self.isBlackHole($0)}),
              let output=devices.first(where:{$0.uid==outputUID && Self.eligibleOutput($0)}),
              input.id != output.id else { fail("BlackHole 或实际耳机输出不可用。请刷新设备并选择不同的设备。"); return }
        guard input.sampleRate>=8000,input.sampleRate<=192000,output.sampleRate>0 else { fail("未能读取设备采样率。"); return }
        sourceName=input.name
        guard let ring=LivePCMRing(capacity:max(32768,Int(input.sampleRate))) else { fail("无法创建实时输入缓冲。"); return }
        let capture=BlackHoleCapture(device:input.id,rate:input.sampleRate,ring:ring)
        self.capture=capture; selectedInput=input
        do {
            var notes=try prepareOutput(rate:input.sampleRate,ring:ring,output:output,settings:settings)
            try capture.start()
            notes.append("采用 BlackHole 原始采样率；输出速率不同时由系统 SRC 转换")
            finishStart(notes)
        } catch { fail(error.localizedDescription) }
    }

    /// Native capture is intentionally process-scoped; it never changes the
    /// system's default output or asks for microphone access.
    public func startProcess(process:LiveAudioProcess,outputUID:String,settings:SpatialSettings) async {
        // Do not launch a new tap while an interrupted permission/IO startup
        // is still unwinding. The old generation is always cleaned up first.
        guard !tapLaunchInFlight else { return }
        stop()
        let token=generation
        tapLaunchInFlight=true; starting=true; status="正在建立应用音频 Tap…"
        observeSleep(generation:token)
        defer { tapLaunchInFlight=false; awaitingTapCleanup=false }
        guard let source=LiveAudioProcess.available().first(where:{$0.id==process.id && $0.pid==process.pid && $0.bundle==process.bundle}),
              let output=OutputDeviceManager.availableOutputDevices().first(where:{$0.uid==outputUID && Self.eligibleOutput($0)}),
              output.sampleRate>0 else {
            fail("应用音频进程或实际耳机输出不可用。请先播放，然后刷新并选择设备。"); return
        }
        pendingProcess=source
        sourceName=source.name
        var prepared:ProcessTapCapture?
        do {
            let tap=try await Task.detached(priority:.userInitiated) {
                try ProcessTapCapture.prepare(process:source,output:output)
            }.value
            prepared=tap
            guard token==generation else { tap.stop(); return }
            guard let ring=tap.ring else { throw LiveInputError("无法创建 Tap PCM 缓冲。") }
            var notes=try prepareOutput(rate:tap.rate,ring:ring,output:output,settings:settings)
            status="正在启动 Tap（如有提示，请允许系统音频录制）…"
            try await Task.detached(priority:.userInitiated) { try tap.start() }.value
            guard token==generation else { tap.stop(); return }
            guard let engine,let au=engine.outputNode.audioUnit,engine.isRunning,Self.boundDevice(au)==output.id else {
                throw LiveInputError("启动 Tap 时实际输出路由改变，已恢复源应用音频。")
            }
            processCapture=tap
            notes.append("仅捕获 \(source.name)（PID \(source.pid)）；停止即恢复原始输出")
            notes.append(tap.usesPhysicalClock ? "私有 Tap · 使用仅输出设备时钟" : "私有 Tap · 无物理输入设备")
            notes.append("采用实际 Tap PCM 采样率；输出速率不同时由系统 SRC 转换")
            finishStart(notes)
        } catch {
            prepared?.stop()
            guard token==generation else { return }
            fail(error.localizedDescription)
        }
    }

    private func prepareOutput(rate:Double,ring:LivePCMRing,output:AudioOutputDevice,settings:SpatialSettings) throws -> [String] {
        var config=settings
        var notes=[String]()
        if !config.enabled { config.layout = .crossfeed; notes.append("空间音频关闭：直通") }
        if config.usesPhase { config.next.backend = .hrtfHQ; notes.append("PHASE 暂不支持连续输入，使用 HRTF HQ") }
        if config.layout == .msThree && config.enabled { notes.append("实时 M/S 使用因果分频，本地使用零相位分频") }
        if config.layout == .adaptive && config.enabled {
            notes.append("连续 STFT · 因果版：\(config.primaryAmbientAlgorithm.title)")
            if config.next.refine || config.next.understand { notes.append("NMF/WPE 和乐器辅助不启用") }
            if settings.usesIndependentCenter { notes.append("实时输入采用前方双音箱，跳过独立中置") }
            if config.next.multiResolution { notes.append("多分辨率长窗改用因果单窗，保留目标协方差设置") }
            config.next.multiResolution=false
            if settings.usesFiveDirections { notes.append("五方向主声仅用于文件，实时输入使用双音箱") }
            config.next.fiveDirections=false
            config.next.independentCenter=false
            config.next.refine=false; config.next.understand=false
        }
        config.normalize()
        currentSettings=config
        guard rate>=8000,rate<=192000,let dsp=LiveInputDSP(rate:rate,settings:config) else {
            throw LiveInputError("无法创建实时 DSP 缓冲。")
        }
        self.ring=ring; self.dsp=dsp; selectedOutput=output
        control=LiveBufferControl(block:dsp.frames)
        inputRate=rate; outputRate=output.sampleRate
        status="启动独立音频输出…"
        let engine=AVAudioEngine()
        self.engine=engine
        guard let au=engine.outputNode.audioUnit else { throw LiveInputError("无法访问输出 AUHAL。") }
        var id=output.id
        let result=AudioUnitSetProperty(au,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&id,4)
        guard result==noErr, Self.boundDevice(au)==id else {
            throw LiveInputError("无法将输出绑定到 \(output.name)（\(result)）。没有修改系统默认设备。")
        }
        let renderer=SpatialRenderer(engine:engine)
        self.renderer=renderer
        renderer.apply(config)
        try renderer.connect(layout:dsp.layout,outputFormat:dsp.stereoFormat)
        renderer.setVolume(min(1,max(0,gain))); renderer.setAdaptiveAudition(audition)
        engine.prepare(); try engine.start()
        guard Self.boundDevice(au)==output.id else {
            throw LiveInputError("系统把 AUHAL 路由到了其他设备；为防止回授已停止。")
        }
        outputRate=engine.outputNode.outputFormat(forBus:0).sampleRate
        if outputRate<=0 { outputRate=output.sampleRate }
        return notes
    }

    private func observeSleep(generation token:Int) {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.willSleepNotification, object:nil, queue:.main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == token, self.busy else { return }
                // Restore a muted source immediately. Do not silently re-tap
                // a process that may have restarted or changed after wake.
                self.fail("系统休眠：实时输入已停止。唤醒后请重新选择来源与输出。")
            }
        }
    }

    private func finishStart(_ notes:[String]) {
        detail=notes.joined(separator:" · ")
        active=true; starting=false; status="等待实时 PCM / 预缓冲…"
        startedAt=Date(); lastStatusAt=Date.distantPast
        configureTracker(currentSettings)
        if currentSettings.manualYawEnabled { renderer?.setManualListener(yawDegrees:currentSettings.manualYawDeg) }
        let t=Timer(timeInterval:0.010,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer=t; RunLoop.main.add(t,forMode:.common)
    }

    private static func boundDevice(_ au:AudioUnit)->AudioDeviceID {
        var id:AudioDeviceID=0, size:UInt32=4
        return AudioUnitGetProperty(au,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&id,&size)==noErr ? id : 0
    }

    private func tick() {
        guard active,let ring,let dsp,let renderer,let engine,var state=control else { return }
        renderer.expireTrackedPoseIfNeeded()
        let now=Date()
        // Route checks remain frequent but are not necessary on every timer
        // callback. A changed device must still stop instead of feeding back.
        if now.timeIntervalSince(lastRouteCheck)>=0.020 {
            lastRouteCheck=now
            guard engine.isRunning,let endpoint=selectedOutput,let au=engine.outputNode.audioUnit,
                  Self.boundDevice(au)==endpoint.id else { fail("输出设备或渲染器已停止/更改；为防止回授已停止。"); return }
        }
        if ring.dropped>0 { fail("输入缓冲溢出（\(ring.dropped) 帧）。请重新启动或降低处理负载。"); return }
        if hasStartedOutput,let seconds=renderer.currentElapsedSeconds(),seconds.isFinite,seconds>=0 {
            state.observe(renderedFrames:Int64(seconds*dsp.rate))
        }
        if hasStartedOutput && state.drained {
            // Only the playback transport is stopped; the input AUHAL and DSP
            // remain alive. Any in-flight block belongs to the same PCM stream.
            transportEpoch+=1
            renderer.stop()
            state.reprime()
            hasStartedOutput=false
            recoveryWaiting=true
            rebufferCount+=1
            startedAt=now
            status="输出缓冲耗尽 · 自动重新缓冲…"
        }
        if hasStartedOutput && !pending {
            state.update(input:ring.available,now:ProcessInfo.processInfo.systemUptime)
        }
        control=state
        if now.timeIntervalSince(lastStatusAt)>=0.5 {
            lastStatusAt=now
            guard let output=selectedOutput,let au=engine.outputNode.audioUnit,
                  Self.boundDevice(au)==output.id,
                  abs(OutputDeviceManager.deviceInfo(output.id).sampleRate-output.sampleRate)<1 else {
                fail("输出设备连接或采样率已变化；为防止回授和时钟错误已停止。"); return
            }
            if let processCapture {
                if let message=processCapture.validate() { fail(message); return }
            } else {
                guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
                    fail("音频输入权限已撤回；实时输入已停止。"); return
                }
                guard let input=selectedInput,abs(OutputDeviceManager.deviceInfo(input.id).sampleRate-inputRate)<1 else {
                    fail("输入设备连接或采样率已变化；已停止。"); return
                }
            }
            let inputFrames=ring.available
            bufferedFrames=inputFrames+state.lead
            inputBufferMs=1000*Double(inputFrames)/dsp.rate
            outputQueueMs=1000*Double(state.lead)/dsp.rate
            estimatedLatencyMs=1000*Double(bufferedFrames+dsp.algorithmDelay+16)/dsp.rate
            clockPPM=state.ppm
            captureErrors=ring.captureErrors
            captureFrames=ring.received; signalDetected=ring.signalFrames>0
            if let face=frameTracker { trackerStatus=face.isRunningNow ? "Vision 头追运行中" : "Vision 待启动" }
            if let motion=motionTracker { trackerStatus=motion.statusText }
            if renderer.poseIsStale { trackerStatus="头动数据中断 · 暂时回到正前方" }
        }
        if !hasStartedOutput && now.timeIntervalSince(startedAt)>5 {
            status=recoveryWaiting ? "自动恢复 · 等待实时 PCM…" : "等待实时 PCM（请播放所选应用并检查授权）…"
        }
        // Apply the initial water mark only before the first batch.
        if !hasStartedOutput && state.scheduled==0 && ring.available<state.targetTotal { return }
        guard !pending,state.requestedBlocks>0,ring.available>=dsp.frames+32 else { return }
        // When there is enough output lead, leave a small source reserve for
        // normal capture callback jitter. When close to starving, prioritize output.
        let reserve=hasStartedOutput && state.lead>=dsp.frames*3 ? dsp.frames/2 : 0
        let availableBlocks=max(0,(ring.available-reserve-32)/dsp.frames)
        let count=min(state.requestedBlocks,availableBlocks)
        guard count>0 else { return }
        let ratio=1+state.ppm/1_000_000
        let token=generation
        pending=true
        workerQueue.async { [weak self] in
            var blocks:[(SpatialChannels,AVAudioPCMBuffer)]=[]
            var processingFailed=false
            for _ in 0..<count {
                guard dsp.read(ring,ratio:ratio) else { break }
                guard let block=dsp.processInput() else { processingFailed=true; break }
                blocks.append(block)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==token,self.active,var state=self.control else { return }
                self.pending=false
                if processingFailed { self.fail("实时 DSP 无法生成有效音频块。"); return }
                guard !blocks.isEmpty else { return }
                // Refresh the actual cursor immediately before committing the
                // batch: a delayed main-queue dispatch must not append across
                // an already exhausted player timeline.
                if self.hasStartedOutput,let elapsed=renderer.currentElapsedSeconds(),elapsed.isFinite,elapsed>=0 {
                    state.observe(renderedFrames:Int64(elapsed*dsp.rate))
                }
                if self.hasStartedOutput && state.drained {
                    self.transportEpoch+=1; renderer.stop(); state.reprime()
                    self.hasStartedOutput=false; self.recoveryWaiting=true
                    self.rebufferCount+=1; self.startedAt=Date()
                    self.status="输出缓冲耗尽 · 自动重新缓冲…"
                }
                guard let endpoint=self.selectedOutput,let au=engine.outputNode.audioUnit,
                      engine.isRunning,Self.boundDevice(au)==endpoint.id else {
                    self.fail("输出路由已变化；为防止回授已停止。"); return
                }
                do {
                    for block in blocks {
                        let first=state.scheduled==0
                        let end=state.append()
                        let epoch=self.transportEpoch
                        let completion:() -> Void = { [weak self] in
                            Task { @MainActor in
                                guard let self,self.generation==token,self.active,self.transportEpoch==epoch else { return }
                                self.control?.complete(through:end)
                            }
                        }
                        if first {
                            try renderer.schedule(channels:block.0,stereoBuffer:block.1,layout:dsp.layout,offset:0,completion:completion)
                        } else {
                            try renderer.appendLive(block.0,completion:completion)
                        }
                    }
                    self.control=state
                    if !self.hasStartedOutput && state.lead>=state.targetLead {
                        renderer.play()
                        self.hasStartedOutput=true; self.recoveryWaiting=false
                        self.status="实时运行 · \(self.currentSettings.enabled ? dsp.layout.title : "直通")"
                    }
                } catch { self.fail(error.localizedDescription) }
            }
        }
    }

    private func configureTracker(_ s:SpatialSettings) {
        guard s.enabled,s.layout.usesHeadTracking else { trackerStatus="关闭"; return }
        let token=generation
        if s.manualYawEnabled { trackerStatus="手动头位"; return }
        guard s.trackingEnabled else { trackerStatus="固定头位"; return }
        switch s.trackerSource {
        case .system: trackerStatus=s.nativeTracking ? "Apple 自动头追" : "系统头追授权不可用，固定头位"
        case .visionCamera:
            guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized else { trackerStatus="摄像头未授权，请在头动设置授权后重启"; return }
            let face=FacePoseTracker()
            face.configure(sensitivity:s.sensitivity,maxYawDeg:s.maxYawDeg,minCutoff:s.oneEuroMinCutoff,beta:s.oneEuroBeta,derivativeCutoff:s.oneEuroDerivativeCutoff,softYawLimit:s.experiments.softYawLimit)
            face.onFrame={ [weak self] yaw,pitch,roll,position,timing in
                guard let self,self.generation==token,self.active else { return }
                self.renderer?.ingestPose(yaw:yaw,pitch:pitch,roll:roll,position:s.next.translation ? position:.zero,timing:timing)
            }
            frameTracker=face
            do { try face.start(); trackerStatus="Vision 头追运行中" }
            catch { trackerStatus="摄像头启动失败：\(error.localizedDescription)" }
        case .airPodsMotion:
            let motion=HeadphoneMotionTracker()
            motion.configure(sensitivity:s.sensitivity,maxYawDeg:s.maxYawDeg,minCutoff:s.oneEuroMinCutoff,beta:s.oneEuroBeta,derivativeCutoff:s.oneEuroDerivativeCutoff,softYawLimit:s.experiments.softYawLimit)
            motion.onPose={ [weak self] yaw,pitch,roll,timing in
                Task { @MainActor [weak self] in
                    guard let self,self.generation==token,self.active else { return }
                    self.renderer?.ingestPose(yaw:yaw,pitch:pitch,roll:roll,timing:timing)
                }
            }
            motionTracker=motion; motion.start(); trackerStatus=motion.statusText
        }
    }

    public func calibrate() {
        guard active else { return }
        if let face=frameTracker,face.calibrate() { renderer?.resetListener(); trackerStatus="Vision 已校准正前方" }
        else if let motion=motionTracker,motion.calibrateZero() { renderer?.resetListener(); trackerStatus="AirPods 已校准正前方" }
        else { trackerStatus="当前头位不可校准（请正对屏幕或连接耳机）" }
    }

    private func fail(_ message:String) {
        stop(); status=message
    }
    public func stop() {
        generation+=1
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver=nil
        }
        timer?.invalidate(); timer=nil
        frameTracker?.stop(); frameTracker=nil; motionTracker?.stop(); motionTracker=nil
        // Stop capture first, then all playback nodes. Any in-flight DSP
        // block retains its own ring and state but is discarded by generation.
        capture?.stop(); capture=nil
        processCapture?.stop(); processCapture=nil
        if tapLaunchInFlight { awaitingTapCleanup=true }
        renderer?.stop(); engine?.stop(); renderer?.disconnect()
        renderer=nil; engine=nil; dsp=nil; ring=nil
        pendingProcess=nil; selectedInput=nil; selectedOutput=nil; active=false; starting=false
        control=nil; transportEpoch+=1; pending=false; hasStartedOutput=false; recoveryWaiting=false
        lastRouteCheck=Date.distantPast; rebufferCount=0; inputBufferMs=0; outputQueueMs=0; captureErrors=0; captureFrames=0; signalDetected=false; sourceName=""
        inputRate=0; outputRate=0; estimatedLatencyMs=0; clockPPM=0; bufferedFrames=0; trackerStatus="关闭"
        status="未运行"; detail=""
    }
}
