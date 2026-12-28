import AppKit
import UniformTypeIdentifiers
import JacketCore
import SwiftUI

/// Spatial settings are edited as a draft for expensive preparation changes.
/// Live geometry and pose controls apply immediately when the draft is clean.
struct SpatialSettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    var snapshotHeight: CGFloat? = 1500
    @Binding var draftPending: Bool
    @ViewState private var draft = SpatialSettings()
    @ViewState private var initialized = false
    @ViewState private var actionMessage: String?
    @ViewState private var showGeometry = false
    @ViewState private var showBands = false
    @ViewState private var showRoomDetails = false
    @ViewState private var showTrackingDetails = false
    @ViewState private var measuring = false
    @ViewState private var measurements = ""
    @ViewState private var audit: SpatialAudit?
    @ViewState private var confirmReset = false

    private enum ListeningPose: String, CaseIterable, Identifiable {
        case fixed, tracking, manual
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fixed: return "固定正前方"
            case .tracking: return "自动头动追踪"
            case .manual: return "手动测试"
            }
        }
    }

    private var dirty: Bool { draft != player.spatialSettings }
    private enum Panel: String, Identifiable {
        case overview = "方案", analysis = "P/A 分解", bands = "M/S 分频", scene = "声场", room = "房间", renderer = "渲染", pose = "头动"
        var id: Self { self }
    }
    @ViewState private var panel: Panel = .overview
    @ViewState private var quickOriginals: [SpatialQuickControl: SpatialSettings] = [:]
    @ViewState private var showAlgorithm = false
    @ViewState private var showDiagnostics = false
    private var panels: [Panel] {
        guard draft.enabled else { return [.overview] }
        var items = [Panel.overview]
        if draft.layout == .adaptive { items.append(.analysis) }
        if draft.layout == .msThree { items.append(.bands) }
        if draft.layout.hasPointSources { items.append(.scene) }
        if draft.layout.supportsRoom { items.append(.room) }
        if draft.layout.usesHeadTracking { items += [.renderer,.pose] }
        return items
    }
    private var plan: PlaybackPlan { PlaybackPlan(draft,peakProtection:player.peakProtection,normalization:player.normalizationEnabled) }
    private var actionHint: String {
        if player.liveInput.busy { return "外部输入使用启动时的设置。应用更改后，请重新启动输入。" }
        if !dirty { return "几何和头位支持实时调整。其他参数编辑后统一应用。" }
        if player.currentTrack == nil { return "应用后保存，下次载入时生效。" }
        switch player.changeForDraft(draft) {
        case .audio: return "重新准备当前曲目，保留播放位置和暂停状态。"
        case .graph: return "复用已准备的音频，只重连渲染器。"
        case .live: return "实时参数立即更新，起播策略从下次载入生效。"
        }
    }
    private var pose: ListeningPose {
        draft.manualYawEnabled ? .manual : (draft.trackingEnabled ? .tracking : .fixed)
    }
    private var activeModes: [SpatialLayout] {
        SpatialLayout.selectableModes + (draft.layout.isLegacy ? [draft.layout] : [])
    }

    private func edit(live: Bool = false, _ mutate: (inout SpatialSettings) -> Void) {
        let applyLive = live && !dirty
        var next = draft
        mutate(&next)
        next.normalize()
        draft = next
        if applyLive && !next.requiresPreparation(comparedTo:player.spatialSettings) {
            player.updateSpatialSettings { $0 = next }
            draft = player.spatialSettings
        }
        actionMessage = nil
    }

    private func binding<T>(_ keyPath: WritableKeyPath<SpatialSettings, T>, live: Bool = false) -> Binding<T> {
        Binding(get: { draft[keyPath: keyPath] }, set: { value in
            edit(live: live) { $0[keyPath: keyPath] = value }
        })
    }

    private func apply() {
        player.updateSpatialSettings { $0 = draft }
        draft = player.spatialSettings
        quickOriginals.removeAll()
        actionMessage = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Toggle("空间音频",isOn:binding(\.enabled)).toggleStyle(.switch)
                    Spacer()
                    if draft.enabled {
                        Picker("方案",selection:binding(\.layout)) {
                            ForEach(activeModes) { mode in Text(mode.title).tag(mode) }
                        }.labelsHidden().frame(maxWidth:230)
                    }
                }
                Text(draft.signalPath).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
                if panels.count > 1 {
                    Picker("空间设置",selection:$panel) {
                        ForEach(panels) { item in Text(item.rawValue).tag(item) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            .padding(.horizontal,20).padding(.vertical,12)
            Divider()
            Form {
                switch panel {
                case .overview:
                    if draft.enabled { overviewSection; quickSection }
                    if draft.enabled && draft.layout.usesCrossfeed { crossfeedSection }
                    statusSection
                    resetSection
                case .analysis:
                    analysisSection
                    if draft.adaptiveAmbientBlend > 0 { sendSection }
                case .scene:
                    geometrySection
                    if draft.layout == .adaptive && draft.adaptiveAmbientBlend > 0 { routingSection }
                case .bands: bandsSection
                case .room: roomSection
                case .renderer: engineSection
                case .pose: trackingSection
                }
            }
            .id(panel)
            .formStyle(.grouped)
            .onChange(of:panels) { _, choices in
                if !choices.contains(panel) { panel = .overview }
            }
            Divider()
            actionBar
        }
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
        .onAppear {
            if !initialized { draft = player.spatialSettings; initialized = true }
        }
        .onChange(of:dirty,initial:true) { _, value in draftPending=value }
        .onChange(of: player.spatialSettings) { old, new in
            if draft == old { draft = new }
        }
        .confirmationDialog("恢复空间音频默认参数？", isPresented: $confirmReset) {
            Button("恢复默认参数", role: .destructive) {
                draft = draft.restoringModeDefaults()
                quickOriginals.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复当前方案的推荐渲染、房间与追踪调节参数；保留空间音频开关、渲染模式与追踪方式。需点击应用后生效。")
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(dirty ? "有未应用的更改" : (player.isLoading ? "正在准备当前曲目" : "空间设置已应用"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(dirty ? JacketTheme.accentWarm : .primary)
                Text(actionHint)
                    .font(.caption)
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            Spacer()
            Button("撤销更改") { draft = player.spatialSettings; quickOriginals.removeAll(); actionMessage = nil }
                .disabled(!dirty)
            Button("应用更改") { apply() }
                .buttonStyle(.borderedProminent)
                .disabled(!dirty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private func setAnalysis(refine: Bool, understand: Bool) {
        edit {
            $0.primaryAmbientAlgorithm = .covarianceModel
            $0.next.refinement = refine ? .combined : .off
            $0.next.understand = understand
            if $0.adaptiveAmbientBlend == 0 { $0.adaptiveAmbientBlend = 0.5 }
        }
    }

    private var overviewSection: some View {
        Section {
            Text(draft.layout.detail).font(.callout)
            if draft.layout == .adaptive {
                HStack {
                    Button("基础分解") { setAnalysis(refine:false,understand:false) }
                    Button("双项精修") { setAnalysis(refine:true,understand:false) }
                    Button("双项精修 + 乐器辅助") { setAnalysis(refine:true,understand:true) }
                        .disabled(!AppleCapabilities.music)
                }.buttonStyle(.bordered)
                Text("仅切换分解方案，保留声源、房间和追踪设置。基础分解最快，乐器辅助首次需等待 Apple 分析。")
                    .font(.caption).foregroundStyle(.secondary)
                if plan.spatial?.refine == true || draft.streamingAnalysis {
                    LabeledContent("起播策略",value:plan.summary)
                }
                if player.spatialSettings.enabled && player.spatialSettings.layout == .adaptive &&
                    player.spatialSettings.adaptiveAmbientBlend > 0 {
                    Picker("独听渲染路径",selection:$player.primaryAmbientAudition) {
                        ForEach(PrimaryAmbientAudition.allCases) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented)
                }
            }
        } header: { Label("当前方案",systemImage:"waveform.path") }
    }

    private var quickSection: some View {
        let config = SpatialPrepConfig(settings: draft)
        let active = SpatialQuickControl.allCases.filter { $0.isActive(in: draft, effective: config) }
        return Section {
            if active.isEmpty {
                Text("当前方案没有可用的快捷空间控制。").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(active) { control in
                quickRow(control)
            }
            if !quickOriginals.isEmpty {
                Button("撤销快捷调节") {
                    let originals = quickOriginals
                    edit { settings in
                        for (control, original) in originals { control.restore(from: original, in: &settings) }
                    }
                    quickOriginals.removeAll()
                }
            }
        } header: {
            Label("快捷调节", systemImage: "slider.horizontal.3")
        } footer: {
            Text(player.liveInput.busy
                 ? "这里预览本地播放参数。实时输入只使用启动时受支持的参数，更改后请重新启动输入。"
                 : "左值是已应用参数，右值是草稿。快捷调节与高级页使用同一参数，按「应用更改」后试听；不会改变其他调音或旧预设。")
        }
    }

    private func quickRow(_ control: SpatialQuickControl) -> some View {
        let current = control.value(in: player.spatialSettings)
        let proposed = control.value(in: draft)
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(control.title, value: quickValue(current, control) + " → " + quickValue(proposed, control))
            Slider(value: Binding(get: { control.value(in: draft) }, set: { value in
                guard value != control.value(in: draft) else { return }
                if quickOriginals[control] == nil { quickOriginals[control] = draft }
                edit { control.set(value, in: &$0) }
            }), in: control.range, step: control.step)
            .accessibilityLabel(Text(control.title))
            Text(control.parameter).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func quickValue(_ value: Double, _ control: SpatialQuickControl) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + control.unit
    }

    private var statusSection: some View {
        Section {
            Button("载入 P/A 参考配置 · 前方 ±30° / 环境 ±110°") {
                draft = SpatialSettings.adaptiveReference.preservingYawCalibration(from:draft)
                quickOriginals.removeAll()
            }
            LabeledContent("已应用配置") {
                Text(player.spatialRenderSummary)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .multilineTextAlignment(.trailing)
            }
            if player.spatialSettings.enabled {
                LabeledContent("运行状态") {
                    Text(player.spatialStatusText)
                        .font(.caption)
                        .foregroundStyle(JacketTheme.secondaryText)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
            if !player.rendererNote.isEmpty {
                Text(player.rendererNote).font(.caption).foregroundStyle(.secondary)
            }
            if !player.guidanceStatus.isEmpty {
                Text(player.guidanceStatus).font(.caption).foregroundStyle(.secondary)
            }
            if !player.preparationStage.isEmpty {
                LabeledContent("当前任务",value:player.preparationStage)
                if player.preparedFraction > 0 { ProgressView(value:player.preparedFraction) }
            }
            if let first = player.firstReadyMs {
                LabeledContent("首批可播放", value:String(format:"%.2f 秒",first/1000))
            }
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(JacketTheme.accentWarm)
            }
        } header: {
            Label("播放状态", systemImage: "headphones")
        } footer: {
            Text("本地播放按已应用的参数处理。外部输入在启动时读取空间设置，修改后请重新启动输入。")
        }
    }

    private var engineSection: some View {
        Section {
            Picker("空间渲染器", selection: binding(\.next.backend)) {
                Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                Text("Apple Auto").tag(SpatialBackend.automatic)
                if draft.canUsePhase { Text("PHASE · 实验").tag(SpatialBackend.phase) }
            }
            .pickerStyle(.segmented)
            if draft.usesPhase {
                Text("PHASE 使用系统默认输出与独立播放时钟。建议先降低音量。当前后端强制使用点声源，无法保证设备采样率和独占输出。").font(.caption).foregroundStyle(JacketTheme.accentWarm)
                if draft.outputLimiter {
                    Text("注意：PHASE 不挂载 Apple Peak Limiter，已跳过下方限幅器设置（参数保留，切回 HRTF HQ / Auto 恢复）。")
                        .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                }
            }
            DisclosureGroup("自定义 HRIR / BRIR / HpTF · 实验") {
                if let name = player.referenceHRIRName {
                    LabeledContent("本次会话的双耳数据", value: name)
                    Button("清除并返回 Apple 后端") { player.clearReferenceHRIR() }
                }
                Button("导入 SOFA 桥接或双音箱 BRIR JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    Task { @MainActor in
                        do { try await player.loadReferenceHRIR(from: url) }
                        catch { actionMessage = "HRIR 导入失败：\(error.localizedDescription)" }
                    }
                }
                if let name = player.referenceHeadphoneName {
                    LabeledContent("本次会话的 HpTF", value: name)
                    Button("旁路耳机补偿") { player.clearReferenceHeadphone() }
                }
                Button("导入耳机 HpTF 曲线 JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    Task { @MainActor in
                        do { try await player.loadReferenceHeadphone(from: url); actionMessage = nil }
                        catch { actionMessage = "HpTF 导入失败：\(error.localizedDescription)" }
                    }
                }
                if let actionMessage { Text(actionMessage).font(.caption) }
                let hrirBlockers = OfflineHRIRPlayback.blockers(settings: draft,
                    outputSampleRate: player.expectedCustomHRIROutputSampleRate,
                    datasetSampleRate: player.referenceHRIRSampleRate)
                if player.referenceHRIRName != nil {
                    if hrirBlockers.isEmpty {
                        Text("自定义双耳当前可生效：按 ±\(Int(draft.sideAzimuthDeg))° 方位角卷积，仅叠加方位角，不使用距离/房间几何模型。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自定义 HRIR 当前不会生效，将回退到所选 Apple 后端。原因：")
                                .font(.caption).fontWeight(.semibold)
                                .foregroundStyle(JacketTheme.accentWarm)
                            ForEach(hrirBlockers, id: \.self) { reason in
                                Text("• " + reason).font(.caption).foregroundStyle(JacketTheme.accentWarm)
                            }
                        }
                        Button("一键满足自定义 HRIR 条件（草稿）") {
                            edit {
                                $0.enabled = true
                                $0.layout = .directStereo
                                $0.erEnabled = false
                                $0.next.adaptiveRoom = false
                                $0.trackingEnabled = false
                                $0.manualYawEnabled = false
                                $0.outputLimiter = false
                            }
                        }
                        .buttonStyle(.bordered)
                        Text("已写入草稿，点击「应用更改」后生效。若提示采样率不匹配，请调整输出采样率或重新导出对应采样率的 HRIR。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("生效条件：开启空间音频、布局为「\(SpatialLayout.directStereo.title)」、关闭房间/反射、固定正前方（关闭自动追踪与手动偏航）、关闭 Apple Peak Limiter，且 HRIR 采样率与输出采样率一致。BRIR 已包含房间，不叠加人工房间；HpTF 只作用于自定义双耳输出。不支持实时输入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("个性化空间音频", value: AppleCapabilities.profile
                ? "已签名授权，由系统根据个人配置应用" : "当前签名无权限，使用通用渲染")
            DisclosureGroup("双耳测量与诊断",isExpanded:$showDiagnostics) {
            if draft.layout == .adaptive && draft.adaptiveAmbientBlend > 0 {
                HStack {
                    Button("分析 P/A 与房间发送") {
                        let snapshot = draft
                        measuring = true
                        Task {
                            let report = await Task.detached(priority:.utility) { try? SpatialAudit.run(snapshot) }.value
                            guard draft == snapshot else { measuring = false; audit = nil; return }
                            audit = report
                            measuring = false
                            if report == nil { actionMessage = "分析未完成" }
                        }
                    }.disabled(measuring)
                    if let audit {
                        Button("导出诊断 JSON") {
                            let panel = NSSavePanel()
                            panel.allowedContentTypes = [.json]
                            panel.nameFieldStringValue = "Jacket-Signal-Report.json"
                            if panel.runModal() == .OK, let url = panel.url {
                                do {
                                    let encoder = JSONEncoder()
                                    encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
                                    try encoder.encode(audit).write(to:url,options:.atomic)
                                } catch { actionMessage = error.localizedDescription }
                            }
                        }
                    }
                }
                Text("使用合成信号和当前草稿，记录双耳渲染前的各级能量，不读取曲库。").font(.caption).foregroundStyle(.secondary)
                    .onChange(of:draft) { _,_ in audit = nil }
                if let audit {
                    Text(audit.path).font(.caption)
                    if draft.usesFiveDirections {
                        FiveDirectionChart(energy:audit.fiveDirectionEnergy)
                    }
                    if audit.residualRetention.contains(where:{ $0 != nil }) {
                        Text("置信保护后保留的候选环境能量").font(.caption)
                        ForEach(0..<3,id:\.self) { i in
                            if let fraction = audit.residualRetention[i] {
                                HStack {
                                    Text("\(audit.bandsHz[i])–\(audit.bandsHz[i+1]) Hz").frame(width:100,alignment:.leading)
                                    ProgressView(value:fraction)
                                    Text(fraction,format:.percent.precision(.fractionLength(1))).monospacedDigit()
                                }.font(.caption)
                            }
                        }
                    }
                }
            }
            HStack {
                Button("离线测量 Apple 双耳输出") {
                    measuring = true
                    Task {
                        measurements = await AppleWorker.measure()
                        measuring = false
                    }
                }.disabled(measuring)
                if measuring { ProgressView().controlSize(.small) }
                Text("固定脉冲 · 不播放声音").font(.caption).foregroundStyle(.secondary)
                if !measurements.isEmpty {
                    Spacer()
                    Button("复制结果") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(measurements,forType:.string)
                    }
                }
            }
            if !measurements.isEmpty {
                ScrollView([.horizontal,.vertical]) {
                    Text(measurements).font(.system(size:10,design:.monospaced)).textSelection(.enabled)
                }.frame(height:140)
            }
            }
            if !draft.usesPhase {
                Toggle("双耳渲染后使用 Apple Peak Limiter",isOn:binding(\.outputLimiter))
                    .disabled(!AppleCapabilities.limiter && !draft.outputLimiter)
                Text(AppleCapabilities.limiter
                    ? "位于空间渲染器之后，使用 Apple 默认阈值（不跟随「设置」页的干声峰值目标）。开启后自定义 HRIR / BRIR 将静默回退到 HRTF HQ；若正在使用自定义 HRIR，请先确认。"
                    : "当前环境没有可用的 Apple Peak Limiter。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("采样率转换器和升频倍率统一在「升频与滤波」中设置。").font(.caption).foregroundStyle(.secondary)
        } header: {
            Label("Apple 空间渲染", systemImage:"waveform.circle")
        }
    }

    private var routingSection: some View {
        Section {
            if draft.usesPhase {
                LabeledContent("环境路径",value:"独立侧后方声源（PHASE 强制覆盖）")
            } else {
                Picker("环境路径",selection:binding(\.next.ambient)) {
                    ForEach(AmbientRoute.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
                }
            }
            if draft.effectiveAmbient == .points || draft.effectiveAmbient == .diffuse || draft.effectiveAmbient == .multiband {
                numberRow("侧后方方位角","从正前方量起，允许 90° 到 165°",\.next.ambientAngle,unit:"°",digits:0,live:true)
                Slider(value:binding(\.next.ambientAngle,live:true),in:90...165,step:1)
            }
            if draft.effectiveAmbient == .multiband {
                Toggle("自适应扩散",isOn:binding(\.next.diffusionAdaptive))
                numberRow("总体扩散量","0 保留原环境声的两个侧后方向",\.next.diffusionAmount)
                Slider(value:binding(\.next.diffusionAmount),in:0...1)
                numberRow("中低频扩散","120–500 Hz 优先，120 Hz 以下渐进保护",\.next.diffusionLowMid)
                Slider(value:binding(\.next.diffusionLowMid),in:0...1)
                if draft.next.diffusionAdaptive {
                    numberRow("扩散瞬态保护","在鼓点和拨弦的起音处减少扩散",\.next.diffusionTransient)
                    Slider(value:binding(\.next.diffusionTransient),in:0...1)
                }
                Text("分频后按左右共享的能量与相关性调节侧后方向。关闭自适应可比较固定扩散，旧四向扩散仍可选择。").font(.caption).foregroundStyle(.secondary)
            }
        } header: { Label("环境声源",systemImage:"point.3.connected.trianglepath.dotted") }
    }

    private var sendSection: some View {
        Section {
                numberRow("Mid 发送比例","未发送的估计环境声保留在前方",\.next.midSend)
                Slider(value:binding(\.next.midSend),in:0...1)
                numberRow("Side 发送比例",nil,\.next.sideSend)
                Slider(value:binding(\.next.sideSend),in:0...1)
            let mid = draft.adaptiveAmbientBlend*draft.next.midSend
            let side = draft.adaptiveAmbientBlend*draft.next.sideSend
            LabeledContent("引导前的发送系数",value:String(format:"Mid × %.2f    Side × %.2f",mid,side))
        } header: { Label("M/S 环境分配",systemImage:"arrow.triangle.branch") }
        footer: { Text("仅作用于估计的环境声。未发送的分量保留在前方，系数不表示整首歌的能量占比。") }
    }

    @ViewBuilder
    private var independentCenterControls: some View {
        Toggle("五方向主声（实验）",isOn:binding(\.next.fiveDirections))
            .disabled(draft.usesPhase)
        if draft.usesPhase && draft.next.fiveDirections {
            Text("PHASE 下五方向主声不生效：开关已禁用并保留参数，实际回退为前方双音箱，环境路径强制为点声源。切回 HRTF HQ 或 Apple Auto 后自动恢复。")
                .font(.caption).foregroundStyle(JacketTheme.accentWarm)
        } else if !draft.usesFiveDirections && draft.next.fiveDirections {
            Text("五方向主声当前未生效（回退为前方双音箱）：需要环境分解强度 > 0、协方差模型分解算法且非 PHASE 后端。")
                .font(.caption).foregroundStyle(JacketTheme.accentWarm)
        }
        if draft.usesFiveDirections {
            Text("按前方声像连续分配至中央、半角和外侧音箱。替代独立中置，仅用于本地播放和导出。")
                .font(.caption).foregroundStyle(.secondary)
        }
        let supported = draft.next.nmfEnabled && !draft.usesPhase && !draft.usesFiveDirections
        Toggle("独立中置 L/C/R（实验）", isOn: binding(\.next.independentCenter))
            .disabled(draft.usesFiveDirections || (!supported && !draft.next.independentCenter))
        if supported && draft.next.independentCenter {
            HStack {
                Text("中置分配")
                Slider(value: binding(\.next.centerAllocation), in: 0...1, step: 0.05)
                Text("\(Int((100 * draft.next.centerAllocation).rounded()))%").monospacedDigit()
            }
            Text("把稳定的居中成分移至正前方。0% 恢复双音箱。中置可能包含多种乐器。")
                .font(.caption).foregroundStyle(.secondary)
        } else if !supported && !draft.usesFiveDirections {
            Text("独立中置需要 NMF / EM 和 HRTF HQ 或 Auto。当前使用前方双音箱。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var analysisSection: some View {
        Section {
            numberRow("环境分解强度","设为 0 时跳过 P/A，保留前方双音箱",\.adaptiveAmbientBlend)
            Slider(value:binding(\.adaptiveAmbientBlend),in:0...1)
            if draft.adaptiveAmbientBlend > 0 {
                Toggle("稳定中央声像", isOn: binding(\.stabilizeCenter))
                Text("仅在左右高度相关、接近居中时，减少环境分配带来的偏移。关闭可对照原始分解。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("分解算法",selection:binding(\.primaryAmbientAlgorithm)) {
                    ForEach(PrimaryAmbientAlgorithm.allCases) { item in Text(item.title).tag(item) }
                }
                if player.liveInput.busy && draft.primaryAmbientAlgorithm != .covarianceModel {
                    Text("外部实时输入当前正在运行：实时模式固定使用在线协方差模型，此处选择的「\(draft.primaryAmbientAlgorithm.title)」不会作用于实时输入，仅用于本地文件。重启输入也不会改变此规则。")
                        .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                } else if draft.layout == .adaptive && draft.primaryAmbientAlgorithm != .covarianceModel {
                    Text("注意：切换到外部实时输入时，分解算法会被强制改为协方差模型。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if draft.primaryAmbientAlgorithm == .covarianceModel {
                    Toggle("多分辨率分析",isOn:binding(\.next.multiResolution))
                    if draft.next.multiResolution {
                        Text("长窗估计低频方向，短窗跟踪高频瞬态。整曲和分块分析会增加计算量，实时输入仍使用因果单窗。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("主声置信保护（实验）",isOn:binding(\.next.confidenceProtectionEnabled))
                    Text("在约 120–800 Hz 优先保留稳定方向、中央、硬声像和起音；低置信时减少环境发送。")
                        .font(.caption).foregroundStyle(.secondary)
                    if draft.effectiveAmbient == .multiband {
                        Toggle("在分频环境发送级应用目标协方差（实验）",
                               isOn:binding(\.next.directionalSendCovarianceEnabled))
                            .help("将下方「目标协方差」数值（含声像保真折算）移至实际四向发送，并把原位置残余协方差置 0，避免重复去相关。")
                    }
                    let paConfig = SpatialPrepConfig(settings: draft)
                    let sendCovOn = draft.effectiveAmbient == .multiband && draft.next.directionalSendCovarianceEnabled
                    let covNote: String = {
                        if draft.primaryImagePreservation >= 1 { return "声像保真为 1 时停用（当前有效值 0）。" }
                        if sendCovOn {
                            return String(format: "开启上方分频发送开关后，此滑块数值移至分频环境发送（声像保真折算后有效值 %.3f）；原位置的残余去相关自动关闭，避免重复去相关。", paConfig.directionalSendCovariance)
                        }
                        if draft.primaryImagePreservation > 0 {
                            return String(format: "降低环境残余声道相关性。声像保真按 (1 − p) 折算：滑块 %.3f，实际残余去相关有效值 %.3f。", draft.next.covarianceStrength, paConfig.covarianceStrength)
                        }
                        return "降低环境残余的声道相关性。0 关闭；声像保真大于 0 时按 (1 − p) 比例折算。"
                    }()
                    numberRow("目标协方差", covNote, \.next.covarianceStrength)
                    Slider(value:binding(\.next.covarianceStrength),in:0...1,step:0.05)
                        .disabled(draft.primaryImagePreservation >= 1)
                    Toggle("NMF / EM 空间精修", isOn: binding(\.next.nmfEnabled))
                    independentCenterControls
                    Toggle("WPE 晚期能量抑制", isOn: binding(\.next.wpeEnabled))
                    if draft.next.wpeEnabled {
                        Toggle("保护持续音（实验）", isOn: binding(\.next.sustainProtectionEnabled))
                            .help("降低 WPE 对稳定延音的抑制，部分混响也可能被保留。")
                    }
                    Text("NMF 与 WPE 可独立启用。关闭两项保留基础 P/A。外部实时输入会跳过两项精修。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("流式分块分析（实验）",isOn:binding(\.streamingAnalysis))
                        .disabled(draft.usesPhase || player.peakProtection || player.normalizationEnabled)
                    if draft.usesPhase || player.peakProtection || player.normalizationEnabled {
                        Text("流式分析开关已禁用：需要 HRTF HQ 或 Auto，并关闭「设置」页的「输出余量衰减」（当前\(player.peakProtection ? "已开启" : "已关闭")）与「响度对齐」（当前\(player.normalizationEnabled ? "已开启" : "已关闭")）。")
                            .font(.caption).foregroundStyle(player.peakProtection ? JacketTheme.accentWarm : .secondary)
                    } else if draft.streamingAnalysis {
                        Text("边解码边分解，保留完整播放缓冲。局部统计会影响声场。乐器辅助开启时首批等待活动曲线确定。").font(.caption).foregroundStyle(.secondary)
                    }
                    if draft.next.refine && !plan.streaming {
                        Toggle("首批就绪后播放，后台继续精修",isOn:binding(\.progressiveStart))
                            .disabled(draft.usesPhase || player.peakProtection)
                        if draft.usesPhase {
                            Text("PHASE 使用整曲调度，此开关当前不生效。").font(.caption).foregroundStyle(.secondary)
                        } else if player.peakProtection {
                            Text("「设置」页的「输出余量衰减」已开启（默认开启），整曲静态余量测完前无法分段交付播放；去「设置」关闭后可在此启用首批就绪后播放。")
                                .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                        } else {
                            Text("按顺序交付已完成的区间。关闭后等待整曲完成。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("Apple Music Understanding 乐器辅助",isOn:binding(\.next.understand))
                    .disabled(!AppleCapabilities.music && !draft.next.understand)
                Text(AppleCapabilities.music ? (plan.streaming ? "活动曲线与分解并行计算，整曲使用同一份曲线；首次可能需要等待。" : "与分解并行分析人声、鼓和贝斯。首次播放需等待活动曲线，同一会话可复用。") : "需要 macOS 27 和支持该框架的构建。")
                    .font(.caption).foregroundStyle(.secondary)
                if draft.primaryAmbientAlgorithm != .classic {
                    DisclosureGroup("算法参数",isExpanded:$showAlgorithm) {
                if draft.primaryAmbientAlgorithm == .enhanced {
                    numberRow("声道不平衡约束", "降低不相关但左右能量不等的信号被判为主要成分的概率；不是左右平衡。", \.primaryImbalanceConstraint, digits: 2)
                    Slider(value: binding(\.primaryImbalanceConstraint), in: 0...1)
                }
                if draft.primaryAmbientAlgorithm == .covarianceModel {
                    numberRow("环境模型学习", "0 = 等能量不相关环境模型；1 = 使用正则化的整曲统计模型。", \.primaryAmbientLearning, digits: 2)
                    Slider(value: binding(\.primaryAmbientLearning), in: 0...1)
                    numberRow("声像保真", "0 = 完整矩阵 Wiener；1 = 左右使用共同掩膜，保持每个时频单元的声道比例与相位差。", \.primaryImagePreservation, digits: 2)
                    Slider(value: binding(\.primaryImagePreservation), in: 0...1)
                    let focusNote: String = draft.primaryImagePreservation > 0
                        ? String(format: "声像保真按 (1 − p²) 折算方向聚焦：滑块 %.2f，实际有效值 %.3f（1 − %.2f² = %.2f）。", draft.directionalFocus, SpatialPrepConfig(settings: draft).effectiveFocus, draft.primaryImagePreservation, 1 - draft.primaryImagePreservation * draft.primaryImagePreservation)
                        : "0 关闭。将主方向以外的部分声音送入环境声，起音和深低频受保护。"
                    numberRow("方向聚焦", focusNote, \.directionalFocus, digits: 2)
                    Slider(value: binding(\.directionalFocus), in: 0...1)
                        .disabled(draft.primaryImagePreservation >= 1)
                    numberRow("统计偏差修正", "针对有限 STFT 样本导致的虚假特征值差异；较高值保留更多不确定残余。", \.primaryStatisticalShrinkage, digits: 2)
                    Slider(value: binding(\.primaryStatisticalShrinkage), in: 0...1)
                }
                if draft.primaryAmbientAlgorithm != .classic {
                    numberRow("瞬态保留", "保护检测到的起音，减少鼓点和辅音被误分到环境床。", \.primaryTransientProtection, digits: 2)
                    Slider(value: binding(\.primaryTransientProtection), in: 0...1)
                    numberRow("低频保留", "将 80 Hz 以下部分估计残余保留在前方，至 220 Hz 平滑退出；不强制单声道。", \.primaryBassProtection, digits: 2)
                    Slider(value: binding(\.primaryBassProtection), in: 0...1)
                }
                    }
                }
            }
        } header: { Label("主声与环境声分解",systemImage:"waveform") }
    }

    private var crossfeedSection: some View {
        Section {
            numberRow("交叉馈送电平", "较低电平意味着更轻微的处理，推荐先从 −12 dB 试听。", \.naturalCrossfeedDb, unit: "dB", digits: 1)
            numberRow("对侧延迟", "模拟额外传播时间", \.naturalDelayMs, unit: "ms", digits: 2)
            numberRow("低通截止频率", "控制参与交叉馈送的频率范围", \.naturalCutoffHz, unit: "Hz", digits: 0)
        } header: {
            Label("Crossfeed", systemImage: "hifispeaker.2")
        } footer: {
            Text(draft.layout == .crossfeed
                 ? "独立 Crossfeed 无 HRTF、房间或头动追踪，具有同相低频增益补偿。注意：以上三项参数与旧版自然音箱共享，修改会同时影响两者。"
                 : "旧版自然音箱保留原有交叉馈送与 HRTF 级联。注意：以上三项参数与独立 Crossfeed 共享，修改会同时影响两者。")
        }
    }

    private var geometrySection: some View {
        let customHRIRActive = player.referenceHRIRName != nil && OfflineHRIRPlayback.supports(draft)
        return Section {
            if draft.layout == .speakerNatural {
                LabeledContent("固定侧音箱方位角", value: "±32°")
            } else {
                numberRow("单侧方位角", customHRIRActive
                    ? "自定义 HRIR 唯一使用的几何参数：左右声源位于 ±方位角卷积"
                    : "从正前方量起；30° 表示左右音箱夹角 60°", \.sideAzimuthDeg, unit: "°", digits: 0, live: true)
                Slider(value: binding(\.sideAzimuthDeg, live: true), in: 0...90, step: 1)
            }
            if customHRIRActive {
                Text("自定义 HRIR / BRIR 卷积为纯角度渲染（不叠加距离或房间模型）：以下半径、高度、距离衰减参数已暂时禁用，仅单侧方位角生效。")
                    .font(.caption).foregroundStyle(JacketTheme.accentWarm)
            }
            numberRow("声源基准半径", customHRIRActive ? "自定义 HRIR 卷积不使用距离模型（已禁用）" : "几何距离与衰减相互关联", \.speakerRadiusMeters, unit: "m", live: true)
                .disabled(customHRIRActive)
            if draft.layout == .msThree {
                numberRow("Mid 总电平", "线性振幅倍数，1 = 不变", \.centerGain, unit: "×")
                numberRow("Side 总电平", "作用于四频段合成后的 Side；1 = 不变", \.sideGain, unit: "×")
            }
            DisclosureGroup("高级几何与距离", isExpanded: $showGeometry) {
                if draft.layout == .msThree {
                    numberRow("中置高度", nil, \.centerElevationMeters, unit: "m", live: true)
                        .disabled(customHRIRActive)
                    numberRow("中置距离倍数", nil, \.centerDistanceFactor, unit: "×", live: true)
                        .disabled(customHRIRActive)
                }
                numberRow("侧声源高度", nil, \.sideElevationMeters, unit: "m", live: true)
                    .disabled(customHRIRActive)
                numberRow("侧声源距离倍数", nil, \.sideDistanceFactor, unit: "×", live: true)
                    .disabled(customHRIRActive)
                numberRow("距离衰减参考距离", nil, \.distanceReferenceMeters, unit: "m", live: true)
                    .disabled(customHRIRActive)
                numberRow("距离衰减系数", "0 = 无距离滚降", \.distanceRolloffFactor, live: true)
                    .disabled(customHRIRActive)
            }
        } header: {
            Label("声源几何与电平", systemImage: "ruler")
        } footer: {
            Text("无待应用更改时，普通模式几何参数实时更新。镜像反射和 Mid / Side 电平修改后需应用。几何参数在点声源模式间共享。")
        }
    }

    private var bandsSection: some View {
        Section {
            Toggle("低频 Side 归零（低频单声道）", isOn: binding(\.bassMonoEnabled))
            numberRow("低频分界", "默认 140 Hz", \.bassMonoHz, unit: "Hz", digits: 0)
            if !draft.bassMonoEnabled {
                numberRow("低频 Side 增益", nil, \.sideLowGainDb, unit: "dB", digits: 1)
            }
            let bandCfg = SpatialPrepConfig(settings: draft)
            numberRow("低中频 Side 增益", String(format: "实际分频 %.0f–%.0f Hz", bandCfg.bassMonoHz, bandCfg.sideMidCrossoverHz), \.sideMidGainDb, unit: "dB", digits: 1)
            numberRow("高中频 Side 增益", String(format: "实际分频 %.0f–%.0f Hz", bandCfg.sideMidCrossoverHz, bandCfg.hfSoftenFcHz), \.sideUpperMidGainDb, unit: "dB", digits: 1)
            numberRow("高频 Side 增益", "仅应用一次，默认 −8 dB", \.sideHighGainDb, unit: "dB", digits: 1)
            DisclosureGroup("调整其余分频点", isExpanded: $showBands) {
                numberRow("低中频 / 高中频分界", nil, \.sideMidCrossoverHz, unit: "Hz", digits: 0)
                numberRow("高中频 / 高频分界", nil, \.hfSoftenFcHz, unit: "Hz", digits: 0)
            }
        } header: {
            Label("M/S 频段控制", systemImage: "slider.horizontal.3")
        } footer: {
            Text("四个互补频段仅修改 Side 成分；Mid 不经过这些分频段增益。若上方分频点高于下方，DSP 内部会在不小于上方分频点 +500 Hz 处渲染，但不会改写你输入的草稿数值。")
        }
    }

    @ViewBuilder
    private var calibratedControls: some View {
        numberRow("早反射发送量", "0 仅关闭镜像路径，保留晚混响", \.sideReverbBlend)
        Slider(value:binding(\.sideReverbBlend),in:0...1,step:0.01)
        numberRow("早反射电平", String(format: "湿声叠加 = 发送量 × 电平(dB)（另含距离/吸声损耗）。折算预算后早反射发送增益约 %+.2f dB", 20 * log10(max(1e-6, DirectionalRoom.earlySend(draft)))), \.earlyLevelDb, unit:"dB", digits:1)
        Toggle("增加二阶反射",isOn:binding(\.next.extraReflections))
        Toggle("微调左右到达时间",isOn:binding(\.next.staggeredReflections))
        Text("侧墙时间偏移最多 0.37 ms。中置保持左右对称。").font(.caption).foregroundStyle(.secondary)
        Toggle("联动早反射和晚混响（实验）",isOn:binding(\.next.jointRoomBudget))
        if draft.next.jointRoomBudget {
            Text(String(format:"发送端联合修正 %+.2f dB · 按最强声源的中频路径功率估算，超过 −9 dB 时等比降低 ER 和 LR。",DirectionalRoom.wetTrimDB(draft)))
                .font(.caption).foregroundStyle(.secondary)
        }
        EarlyReflectionPreview(settings:draft)
        Toggle("独立晚混响",isOn:binding(\.next.lateEnabled))
        Text("仅控制「分频镜像 + Jacket 晚混响」引擎的独立晚场；切换到其他房间引擎时此开关不影响它们的混响。")
            .font(.caption).foregroundStyle(.secondary)
        if draft.next.lateEnabled {
            Toggle("八向 FDN 晚混响",isOn:binding(\.next.fdnEnabled))
            Toggle("中低频晚混响避让（实验）",isOn:binding(\.next.lateSendBudgetEnabled))
                .help("仅调节人工晚混响的输入，不改干声、早反射或录音自身的环境声。")
            if draft.next.fdnEnabled {
                Text("八条反馈延迟线独立定位，高频衰减更快。相对双声道晚混响，每分钟音频在 48 kHz 约多用 66 MiB 缓存。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            numberRow("晚混响电平", draft.next.jointRoomBudget
                ? String(format: "已联动预算：晚混响有效电平 = 滑块 %+.1f dB + 预算修正 %+.1f dB = %+.1f dB（另乘发送系数）", draft.lateLevelDb, DirectionalRoom.wetTrimDB(draft), draft.lateLevelDb + DirectionalRoom.wetTrimDB(draft))
                : "晚混响实际湿声为发送量与电平叠乘。", \.lateLevelDb, unit:"dB", digits:1)
            numberRow("基础 RT60","房间尺度会乘到此参数上",\.lateRt60Seconds,unit:"s",digits:2)
            numberRow("高频阻尼",nil,\.lateDampingHz,unit:"Hz",digits:0)
            RoomDecayPreview(settings:draft)
        }
    }

    private var roomSection: some View {
        Section {
            let roomToggle = Binding<Bool>(
                get: { draft.layout == .adaptive ? draft.next.adaptiveRoom : draft.erEnabled },
                set: { value in edit { $0.next.adaptiveRoom = value; $0.erEnabled = value } }
            )
            Toggle(draft.layout == .adaptive ? "为前方声源添加房间" : "添加房间反射与混响", isOn: roomToggle)
            Text("房间开关在切换布局时保持一致（底层同时记录房间状态与自适应房间状态）。")
                .font(.caption).foregroundStyle(.secondary)
            if draft.layout == .directStereo {
                LabeledContent("虚拟音箱场景", value: draft.erEnabled ? "Room · 含房间" : "Monitor · 干声")
            }
            if draft.effectiveRoomEnabled {
                if !draft.usesPhase {
                    Picker("房间引擎",selection:binding(\.next.room)) {
                        Text("Jacket · 早期反射与晚混响").tag(RoomEngine.jacket)
                        Text("Apple Reverb").tag(RoomEngine.apple)
                        if draft.canUsePhase {
                            Text("镜像反射 + Apple Reverb").tag(RoomEngine.rays)
                            Text("分频镜像 + Jacket 晚混响（实验）").tag(RoomEngine.calibrated)
                        }
                    }
                }

                if draft.usesPhase {
                    Text("PHASE 使用自己的房间。要选 Jacket，请在「渲染」切换至 Apple Auto 或 HRTF HQ。").font(.callout).foregroundStyle(.secondary)
                } else if draft.layout == .adaptive {
                    Text("仅处理前方主声。分解出的环境声仍按「声场」中的设置独立发送。").font(.callout).foregroundStyle(.secondary)
                }
                let appleIROnly = draft.usesPhase || (!draft.usesCalibratedRoom && draft.next.room == .apple)
                Picker(appleIROnly ? "空间预设（Apple 内置脉冲响应）" : "房间尺度", selection: binding(\.erPreset)) {
                    ForEach(SpatialReverbPreset.selectableScales) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                Text(appleIROnly
                    ? "当前引擎将所选尺度名称映射到 Apple 内置工厂混响脉冲响应（而非 Jacket 尺寸倍率）。"
                    : "当前引擎将房间尺度作为尺寸倍率 ×\(draft.erPreset.roomScale, specifier: "%.1f") 乘到延迟与 RT60 上。")
                    .font(.caption).foregroundStyle(.secondary)
                if draft.layout == .msThree {
                    numberRow("Mid 房间发送量", "0 = 只有干声", \.centerReverbBlend)
                }
                if draft.usesCalibratedRoom {
                    calibratedControls
                } else {
                let sideSendNote: String = draft.layout == .msThree
                    ? "0 仅关闭 Side 侧向发送；Mid 混响仍按上方「Mid 房间发送量」独立工作（当前 Mid ×\(String(format: "%.2f", draft.centerReverbBlend))）。1 = 最大输入发送"
                    : "0 = 关闭前方左/右声源房间发送；1 = 最大输入发送"
                numberRow(draft.layout == .msThree ? "Side 房间发送量" : "房间发送量", sideSendNote, \.sideReverbBlend)
                if draft.sideReverbBlend == 0 {
                    if draft.next.room == .jacket && draft.layout != .msThree {
                        Text("当前房间发送量为 0，Jacket 房间（含自适应前方房间）不会生成湿声，请调高此数值。")
                            .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                    } else if draft.layout == .adaptive || draft.layout != .msThree || draft.centerReverbBlend == 0 {
                        Text("当前房间发送量为 0，前方声源没有湿声发送。")
                            .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                    }
                }
                if draft.usesPhase || draft.next.room != .apple {
                    numberRow("早期反射电平", nil, \.earlyLevelDb, unit: "dB", digits: 1)
                }
                numberRow("混响电平", draft.next.room == .apple ? "Apple Reverb 输出湿声电平（前置节点仍按发送比例送入）" : "湿声为「房间发送量 × 混响电平(dB)」叠乘，调任一项都会改变响度", \.lateLevelDb, unit: "dB", digits: 1)
                if SpatialPrepConfig(settings: draft).roomEnabled {
                    numberRow("基础 RT60", "房间尺度会乘到此参数上", \.lateRt60Seconds, unit: "s", digits: 2)
                    LabeledContent("尺度换算后 RT60（设计值）",
                                   value: (draft.lateRt60Seconds * draft.erPreset.roomScale).formatted(.number.precision(.fractionLength(2))) + " s")
                    DisclosureGroup("高级反射与混响", isExpanded: $showRoomDetails) {
                        numberRow("基础首组反射延迟", "实际延迟随房间尺度改变", \.earlyDelayMs, unit: "ms", digits: 1)
                        numberRow("晚混响高频阻尼", nil, \.lateDampingHz, unit: "Hz", digits: 0)
                        numberRow("房间湿声瞬态保护", "仅作用于 Jacket 房间湿声发送：0 = 关闭；1 = 最大抑制起音时的湿声发送", \.transientProtection)
                    }
                    EarlyReflectionPreview(settings: draft)
                    RoomDecayPreview(settings: draft)
                } else {
                    if draft.usesRays {
                        EarlyReflectionPreview(settings: draft)
                    }
                    Text("Apple Reverb / PHASE 的内部响应未测量，不以 Jacket 模型替代其 RT60。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                }
            }
        } header: {
            Label("房间声学", systemImage: "aqi.medium")
        } footer: {
            if draft.usesCalibratedRoom {
                Text("分频镜像与晚混响分别调节。关闭晚混响可单听早反射。此模式不叠加 Apple Reverb。")
            } else {
                Text("传统镜像模式为每只前方音箱生成六个反射方向。Apple 预设可能自带早反射。")
            }
        }
    }

    private var trackingSection: some View {
        Section {
            Picker("听者姿态", selection: Binding(
                get: { pose },
                set: { selection in
                    edit(live: true) {
                        $0.trackingEnabled = selection == .tracking
                        $0.manualYawEnabled = selection == .manual
                    }
                }
            )) {
                ForEach(ListeningPose.allCases) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.menu)
            if pose == .tracking {
                Picker("姿态来源", selection: binding(\.trackerSource, live: true)) {
                    ForEach(SpatialTrackerSource.allCases) { source in
                        Text(source.title).tag(source)
                            .disabled(source == .system && !AppleCapabilities.headTracking)
                    }
                }
                .pickerStyle(.menu)
                if draft.trackerSource == .visionCamera {
                    if !AppleCapabilities.headTracking {
                        Text("本地签名可使用摄像头或 Core Motion。系统自动头追需要单独签名授权。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("正视屏幕时校准。摄像头自动锁定非镜像坐标；备用角度经自动对齐后才参与追踪。")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("摄像头权限", value: player.spatialCameraAuthorizationText)
                    HStack {
                        Button("请求摄像头权限") {
                            player.requestSpatialCameraPermission()
                        }
                        .disabled(dirty)
                        Button("打开系统权限设置") { player.openCameraPrivacySettings() }
                    }
                }
                if draft.trackerSource == .visionCamera && draft.layout.hasPointSources {
                    Toggle("估算头部平移 · 实验",isOn:binding(\.next.translation,live:true))
                    Text("请先校准正前方。根据脸框估算小范围位移，仅适合固定摄像头。").font(.caption).foregroundStyle(.secondary)
                }
                if draft.trackerSource == .system {
                    Text(AppleCapabilities.headTracking ? "需要兼容的 AirPods，由系统管理校准。" : "当前签名不含自动头追权限。请选 Core Motion 或摄像头。").font(.caption).foregroundStyle(.secondary)
                } else {
                HStack {
                    Button("校准正前方") {
                        actionMessage = player.calibrateSpatialCenter() ? "已校准当前头位为正前方" : "校准失败：未取得姿态数据"
                    }
                    Button("重置校准") {
                        player.resetSpatialListener()
                        actionMessage = "已重置校准"
                    }
                }
                .disabled(dirty)
                LabeledContent("左右方向",value:draft.next.yawOverride(for:draft.trackerSource) == nil ? "自动（传感器坐标）":"已按姿态来源校准")
                Text(player.spatialStatusText).font(.caption).foregroundStyle(.secondary)
                Text("若物理右转仍显示头部向左，先正视屏幕校准正前方，再向右转约 20° 并点击下方按钮。曲目和音乐预设不会改变此校准。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("识别当前姿态为右转") {
                        actionMessage=player.confirmRightTurnDirection() ? "校准成功，已保存此姿态来源的方向":"未取得有效偏航。请先校准正前方，向右转至少 12° 后重试。"
                        draft=player.spatialSettings
                    }
                    Button("恢复自动方向") {
                        edit(live:true) { $0.next.setYawOverride(nil,for:$0.trackerSource) }
                    }
                }.disabled(dirty || player.liveInput.busy)
                Toggle("短时偏航预测",isOn:Binding(
                    get:{ draft.next.predictionMS > 0 },
                    set:{ enabled in edit(live:true) { $0.next.predictionMS = enabled ? 25:0 } }
                ))
                if draft.next.predictionMS>0 {
                    HStack {
                        Text("预测上限")
                        Slider(value:binding(\.next.predictionMS,live:true),in:1...45,step:1)
                        Text("\(Int(draft.next.predictionMS)) ms").monospacedDigit()
                    }
                    Text("根据帧龄、滤波滞后与输出延迟估算，最多补偿 5°。停止、反向或失去可靠姿态时暂停预测。延迟为软件估计。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                numberRow("偏航灵敏度", nil, \.sensitivity, unit: "×", live: true)
                DisclosureGroup("高级追踪参数", isExpanded: $showTrackingDetails) {
                    numberRow("最大偏航角", nil, \.maxYawDeg, unit: "°", digits: 0, live: true)
                    numberRow("Listener 响应系数", "60 Hz 等效：0 = 冻结，1 = 不额外平滑", \.smoothing, live: true)
                    Picker("Yaw 方向覆盖",selection:Binding<Double>(
                        get:{ draft.next.yawOverride(for:draft.trackerSource) ?? 0 },
                        set:{ value in edit(live:true) { settings in
                            settings.next.setYawOverride(value==0 ? nil:value,for:settings.trackerSource)
                        }}
                    )) {
                        Text("自动").tag(0.0)
                        Text("传感器负角 → 右转").tag(-1.0)
                        Text("传感器正角 → 右转").tag(1.0)
                    }
                    signToggle("翻转俯仰（pitch）", \.pitchSign)
                    signToggle("翻转侧倾（roll）", \.rollSign)
                    numberRow("One-Euro 最小截止", "越低越平稳、延迟可能越大", \.oneEuroMinCutoff, unit: "Hz", live: true)
                    numberRow("One-Euro β", nil, \.oneEuroBeta, digits: 3, live: true)
                    numberRow("One-Euro 导数截止", nil, \.oneEuroDerivativeCutoff, unit: "Hz", live: true)
                    Text("头位平滑为两级串联：先经 One-Euro 滤波，再经上方 Listener 响应系数平滑；「短时偏航预测」在末端补偿这两级带来的滞后。加大平滑同时开启预测会使两者互相牵扯。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                }
            } else if pose == .manual {
                numberRow("手动偏航角", "不读取摄像头或运动传感器", \.manualYawDeg, unit: "°", digits: 0, live: true)
                Slider(value: binding(\.manualYawDeg, live: true), in: -180...180, step: 1)
                Button("回到正前方") { edit(live: true) { $0.manualYawDeg = 0 } }
            }
            if let actionMessage {
                Text(actionMessage).font(.caption).foregroundStyle(JacketTheme.secondaryText)
            }
        } header: {
            Label("听者姿态与头动追踪", systemImage: "faceid")
        } footer: {
            Text("固定、自动追踪、手动测试互斥；新配置默认固定正前方。追踪仅使用所选姿态来源，关闭或切换来源时回到正前方。")
        }
    }

    private func signToggle(_ title: String, _ keyPath: WritableKeyPath<SpatialSettings, Double>) -> some View {
        Toggle(title, isOn: Binding(get: { draft[keyPath: keyPath] < 0 }, set: { flag in
            edit(live: true) { $0[keyPath: keyPath] = flag ? -1 : 1 }
        }))
    }

    private var resetSection: some View {
        Section {
            Button("恢复空间参数默认值…") { confirmReset = true }
        } footer: {
            Text("参数会用于后续曲目；恢复默认值也需应用，不会自动关闭已启用的空间音频。")
        }
    }

    private func numberRow(_ title: String, _ note: String? = nil,
                           _ keyPath: WritableKeyPath<SpatialSettings, Double>,
                           unit: String = "", digits: Int = 2, live: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12))
                if let note {
                    Text(note).font(.caption).foregroundStyle(JacketTheme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            TextField(title, value: binding(keyPath, live: live),
                      format: .number.precision(.fractionLength(0...digits)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 86)
            if !unit.isEmpty {
                Text(unit).font(.caption).foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 27, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct FiveDirectionChart: View {
    let energy: [Double]
    var body: some View {
        let sum = max(1e-20,energy.reduce(0,+))
        VStack(alignment:.leading) {
            Text("前方五路相对能量 · 双耳渲染前").font(.caption)
            ForEach(0..<min(5,energy.count), id:\.self) { index in
                HStack {
                    Text(["左","左中","中","右中","右"][index]).frame(width:34)
                    ProgressView(value:energy[index]/sum)
                    Text(energy[index]/sum,format:.percent.precision(.fractionLength(1))).monospacedDigit()
                }.font(.caption)
            }
        }
    }
}
