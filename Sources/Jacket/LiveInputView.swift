import AppKit
import CoreAudio
import JacketCore
import SwiftUI

struct LiveInputView: View {
    @EnvironmentObject private var player: AudioPlayer
    @ObservedObject var session: LiveInputSession
    var draftPending=false
    private enum Source: String, CaseIterable { case processTap, blackHole }
    @ViewState private var source:Source = .processTap
    @ViewState private var processes:[LiveAudioProcess]=[]
    @ViewState private var processID:AudioObjectID=0
    @ViewState private var devices:[AudioOutputDevice]=[]
    @ViewState private var inputUID=""
    @ViewState private var outputUID=""
    private var inputs:[AudioOutputDevice] { devices.filter(LiveInputSession.isBlackHole) }
    private var outputs:[AudioOutputDevice] { devices.filter(LiveInputSession.eligibleOutput) }
    private var canStart:Bool {
        !draftPending && !session.awaitingTapCleanup && outputs.contains{$0.uid==outputUID} &&
        (source == .processTap ? processes.contains{$0.id==processID} : inputs.contains{$0.uid==inputUID})
    }
    private var displayedSettings:SpatialSettings { session.active ? session.appliedSettings : player.spatialSettings }
    private var formatText:String {
        guard session.inputRate>0 else { return "—" }
        return String(format:"%.1f → %.1f kHz · Float32",session.inputRate/1000,session.outputRate/1000)
    }

    var body:some View {
        Form {
            Section {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text("实时外部输入").font(.headline)
                        Text("选择来源和耳机，再启动输入").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("刷新",action:refresh).disabled(session.busy || session.awaitingTapCleanup)
                }
                Picker("输入方式",selection:$source) {
                    Text("指定应用 · 原生 Tap").tag(Source.processTap)
                    Text("BlackHole").tag(Source.blackHole)
                }.pickerStyle(.segmented).disabled(session.busy || session.awaitingTapCleanup)
                if source == .processTap {
                    Picker("音频应用 / 进程",selection:$processID) {
                        Text("请选择应用").tag(AudioObjectID(0))
                        ForEach(processes) { p in
                            Text(p.name+" · PID "+String(p.pid)+(p.playing ? " · 播放中" : "")).tag(p.id)
                        }
                    }.disabled(session.busy || session.awaitingTapCleanup)
                    if processes.isEmpty {
                        Text("请先打开 IINA 或其他应用开始播放，再刷新。").foregroundStyle(.secondary)
                    }
                    Text("仅捕获所选进程，不捕获其他应用；原始输出在 Tap 运行时静音，停止后恢复。多进程应用请选择实际出声的进程。首次需要系统音频录制授权。IINA 可使用默认耳机输出，无需 BlackHole。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    if inputs.isEmpty {
                        Text("未检测到 BlackHole。请先安装 BlackHole 2ch，并在 IINA 的音频输出中选择它。")
                            .foregroundStyle(.secondary)
                        Link("打开 BlackHole 官方网站",destination:URL(string:"https://existential.audio/blackhole/")!)
                    }
                    Picker("虚拟输入",selection:$inputUID) {
                        if inputs.isEmpty { Text("未检测到设备").tag("") }
                        ForEach(inputs) { d in Text(d.name+" · "+String(format:"%.1f kHz",d.sampleRate/1000)).tag(d.uid) }
                    }.disabled(session.busy || inputs.isEmpty || session.awaitingTapCleanup)
                }
                Picker("实际耳机输出",selection:$outputUID) {
                    Text("请选择输出设备").tag("")
                    ForEach(outputs) { d in Text(d.name).tag(d.uid) }
                }.disabled(session.busy || session.awaitingTapCleanup)
                Text("不会修改系统默认设备、硬件音量、采样率或 Hog 设置。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Label("输入与输出",systemImage:"arrow.left.arrow.right") }

            Section {
                if draftPending { Text("请先应用或撤销空间音频草稿。").foregroundStyle(.orange) }
                LabeledContent("空间方案",value:displayedSettings.enabled ? displayedSettings.layout.title : "关闭 · 立体声直通")
                if displayedSettings.enabled && displayedSettings.layout == .adaptive {
                    LabeledContent("P/A",value:"连续 STFT · 因果版：" + displayedSettings.primaryAmbientAlgorithm.title)
                    Picker("试听",selection:$session.audition) {
                        ForEach(PrimaryAmbientAudition.allCases) { a in Text(a.title).tag(a) }
                    }.pickerStyle(.segmented)
                }
                LabeledContent("实际输入 → 输出",value:formatText)
                HStack {
                    Text("实时输出增益")
                    Slider(value:$session.gain,in:0...1)
                    Text(session.gain>0 ? String(format:"%.1f dB",20*log10(Double(session.gain))) : "静音")
                        .monospacedDigit().frame(width:65,alignment:.trailing)
                }
                Text("使用已应用的空间音频设置。修改设置后返回本页重新启动。独立中置、自定义 HRIR、Jacket 自定义 FIR 升频、整曲峰值余量与响度衰减不参与实时输入。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Label("实时处理",systemImage:"waveform.path") }

            if session.busy {
                Section {
                    DisclosureGroup("实际处理链路") { PipelineInspector(report:session.pipelineReport) }
                }
            }
            Section {
                HStack(alignment:.center,spacing:10) {
                    Circle().fill(session.active ? Color.green : Color.secondary.opacity(0.6)).frame(width:8,height:8)
                    Text(session.awaitingTapCleanup ? "正在释放 Tap，请稍候…" : session.status).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    if session.busy {
                        Button("停止",role:.destructive) { session.stop() }.controlSize(.large)
                    } else {
                        Button("启动实时输入") {
                            player.stop()
                            let settings=player.spatialSettings
                            if source == .processTap,let process=processes.first(where:{$0.id==processID}) {
                                Task { await session.startProcess(process:process,outputUID:outputUID,settings:settings) }
                            } else if source == .blackHole {
                                Task { await session.start(inputUID:inputUID,outputUID:outputUID,settings:settings) }
                            }
                        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!canStart)
                    }
                }
                if session.active {
                    DisclosureGroup("缓冲与采集诊断") {
                    LabeledContent("缓冲估计（不含设备和播放器）",value:String(format:"%.0f ms",session.estimatedLatencyMs))
                    LabeledContent("输入缓冲",value:String(format:"%.0f ms",session.inputBufferMs))
                    LabeledContent("输出预排队列",value:String(format:"%.0f ms",session.outputQueueMs))
                    LabeledContent("时钟校正（反馈值）",value:String(format:"%+.0f ppm",session.clockPPM))
                    LabeledContent("自动重新缓冲",value:"\(session.rebufferCount) 次")
                    LabeledContent("采集错误",value:"\(session.captureErrors) 次")
                    LabeledContent("输入来源",value:session.sourceName)
                    LabeledContent("已接收 PCM",value:session.captureFrames.formatted()+" 帧")
                    LabeledContent("输入信号",value:session.signalDetected ? "收到过非静音 PCM" : "尚未检测到非静音 PCM")
                    if source == .processTap && !session.signalDetected {
                        Text("若所选应用正在播放但一直收不到声音，请检查「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中的 Jacket 授权，授予后重新启动。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("校正值并非实测时钟偏差；输出欠载会自动恢复，不退出实时会话。").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        LabeledContent("头部姿态",value:session.trackerStatus)
                        if displayedSettings.enabled && displayedSettings.layout.usesHeadTracking && displayedSettings.trackingEnabled && !displayedSettings.manualYawEnabled && displayedSettings.trackerSource != .system {
                            Button("校准正前方") { session.calibrate() }
                        }
                    }
                    if !session.detail.isEmpty { Text(session.detail).font(.caption).foregroundStyle(.secondary) }
                }
            } header: { Label("运行状态",systemImage:"waveform.circle") }
            footer: { Text("停止或选择本地曲目即可退出外部输入。关闭设置窗口不会停止实时处理。") }
        }
        .formStyle(.grouped)
        .onAppear(perform:refresh)
        .tint(JacketTheme.accent)
    }

    private func refresh() {
        if session.busy {
            source=session.selectedProcess == nil ? .blackHole : .processTap
            processes=session.selectedProcess.map { [$0] } ?? []
            processID=session.selectedProcess?.id ?? 0
            devices=OutputDeviceManager.availableOutputDevices()
            inputUID=session.inputDeviceUID
            outputUID=session.outputDeviceUID
            return
        }
        guard !session.awaitingTapCleanup else { return }
        processes=LiveAudioProcess.available()
        if !processes.contains(where:{$0.id==processID}) {
            processID=processes.first(where:{$0.name.localizedCaseInsensitiveContains("IINA") && $0.playing})?.id ?? 0
        }
        devices=OutputDeviceManager.availableOutputDevices()
        if !inputs.contains(where:{$0.uid==inputUID}) {
            inputUID=inputs.first(where:{$0.name.lowercased().contains("2ch")})?.uid ?? inputs.first?.uid ?? ""
        }
        if !outputs.contains(where:{$0.uid==outputUID}) {
            if let selected=player.selectedOutputDevice,outputs.contains(where:{$0.uid==selected.uid}) { outputUID=selected.uid }
            else { outputUID=outputs.first(where:{$0.looksLikeHeadphones})?.uid ?? "" }
        }
    }
}
