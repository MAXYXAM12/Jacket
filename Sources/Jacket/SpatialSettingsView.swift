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
    @ViewState private var calibrating = false
    @ViewState private var calibrationReport: SpatialCalibrationReport?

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

    private var customLabel: String? { player.customRendererLabel(for:draft) }
    private var dirty: Bool { draft != player.spatialSettings }
    private enum Panel: String, Identifiable {
        case overview = "概览", analysis = "P/A 分解", bands = "M/S 分频", scene = "声场", room = "房间", renderer = "渲染", pose = "头动", diagnostics = "测量"
        var id: Self { self }
    }
    @ViewState private var panel: Panel = .overview
    @ViewState private var quickOriginals: [SpatialQuickControl: SpatialSettings] = [:]
    @ViewState private var showAlgorithm = false
    @ViewState private var showPrimaryProtection = true
    @ViewState private var showEnvAdvanced = false
    @ViewState private var showModelExperiments = false
    private var panels: [Panel] {
        guard draft.enabled else { return [.overview] }
        var items = [Panel.overview]
        if draft.layout == .adaptive { items.append(.analysis) }
        if draft.layout == .msThree { items.append(.bands) }
        if draft.layout.hasPointSources { items.append(.scene) }
        if draft.layout.supportsRoom { items.append(.room) }
        if draft.layout.usesHeadTracking { items += [.renderer,.pose,.diagnostics] }
        return items
    }
    private var draftPlan: PlaybackPlan { startupPlan(for: draft) }
    private var appliedPlan: PlaybackPlan { startupPlan(for: player.spatialSettings) }
    private func startupPlan(for settings: SpatialSettings) -> PlaybackPlan {
        PlaybackPlan(settings, peakProtection: player.peakProtection, normalization: player.normalizationEnabled)
    }
    private var actionHint: String {
        if player.liveInput.busy { return "外部输入使用启动时的设置。应用更改后，请重新启动输入。" }
        if !dirty {
            if !draft.enabled { return "启用后选择空间方案，再应用更改。" }
            return draft.usesRays ? "镜像路径随几何变化，调整声源后需应用。" : "头位与普通几何实时更新，其余参数需应用。"
        }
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
        if applyLive && !player.liveInput.busy && player.changeForDraft(next) == .live {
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
                        Picker("方案",selection: Binding(get: { draft.layout }, set: { value in edit { $0.selectLayout(value) } })) {
                            ForEach(activeModes) { mode in Text(mode.title).tag(mode) }
                        }.labelsHidden().frame(maxWidth:230)
                    }
                }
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
                    if draft.enabled {
                        overviewSection
                        if draft.layout.hasPointSources { quickSection }
                    }
                    if draft.enabled && draft.layout.usesCrossfeed { crossfeedSection }
                    startupSection
                    statusSection
                    resetSection
                case .analysis:
                    analysisSection
                case .scene:
                    stageSection
                    geometrySection
                    if draft.layout == .adaptive { routingSection; sendSection }
                case .bands: bandsSection
                case .room: roomSection
                case .renderer: engineSection
                case .pose: trackingSection
                case .diagnostics: diagnosticsSection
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
        .onChange(of: draft) { _, _ in audit = nil }
        .onChange(of:dirty,initial:true) { _, value in draftPending=value }
        .onChange(of: player.spatialSettings) { old, new in
            if draft == old || draft == new { draft = new; quickOriginals.removeAll() }
        }
        .confirmationDialog("恢复空间音频默认参数？", isPresented: $confirmReset) {
            Button("恢复默认参数", role: .destructive) {
                draft = draft.restoringModeDefaults()
                quickOriginals.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复当前方案的推荐参数（默认干声、关闭人工房间）；保留空间音频开关、空间布局与追踪方式。需点击应用后生效。")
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
        let before = draft
        edit {
            $0.next.refinement = refine ? .combined : .off
            $0.next.understand = understand
        }
        var changes: [String] = []
        if before.next.refinement != draft.next.refinement { changes.append("精修 → \(draft.next.refinement.label)") }
        if before.next.understand != draft.next.understand { changes.append("乐器辅助 → \(understand ? "开" : "关")") }
        actionMessage = changes.isEmpty ? "已使用这组精修设置，草稿参数未变化。" : "精修设置已更新：" + changes.joined(separator: "；") + "。点击「应用更改」生效。"
    }

    private var overviewSection: some View {
        Section {
            Text(draft.layout.detail).font(.callout)
            if draft.layout.hasPointSources {
                SpatialStage(settings:draft,custom:customLabel)
            }
            if draft.layout.usesHeadTracking {
                HStack(spacing:6) {
                    ForEach(panels.filter { $0 != .overview && $0 != .diagnostics },id:\.self) { item in
                        Button { panel = item } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Text(item.rawValue).font(.caption).foregroundStyle(.secondary)
                                Text(stageValue(item)).font(.system(size:11,weight:.medium))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }.padding(8).frame(maxWidth:.infinity,alignment:.leading)
                                .background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:8))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("前往" + item.rawValue)
                    }
                }
            }
            if draft.layout == .adaptive {
                if player.spatialSettings.enabled && player.spatialSettings.layout == .adaptive &&
                    player.spatialSettings.adaptiveAmbientBlend > 0 && !dirty && !player.liveInput.busy && !player.previewingExport {
                    Picker("独听渲染路径",selection:$player.primaryAmbientAudition) {
                        ForEach(PrimaryAmbientAudition.allCases) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented)
                }
            }
        } header: { Label(dirty ? "方案预览 · 尚未应用" : "本地播放方案",systemImage:"waveform.path") }
    }

    private var quickSection: some View {
        let config = SpatialPrepConfig(settings: draft)
        let active = SpatialQuickControl.allCases.filter { $0.isActive(in: draft, effective: config) && (customLabel == nil || $0 != .distance) }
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
                 : "箭头表示已应用值与草稿值。快捷调节与各页共用参数。")
        }
    }

    private func quickRow(_ control: SpatialQuickControl) -> some View {
        let current = control.value(in: player.spatialSettings)
        let proposed = control.value(in: draft)
        let title = control == .late && draft.usesAppleRoomControls ? "Apple Reverb 电平" : control.title
        let parameter = control == .late && draft.usesAppleRoomControls ? "房间 → Apple Reverb 电平" : control.parameter
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title, value: (current == proposed ? "" : quickValue(current,control)+" → ") + quickValue(proposed,control))
            Slider(value: Binding(get: { control.value(in: draft) }, set: { value in
                guard value != control.value(in: draft) else { return }
                if quickOriginals[control] == nil { quickOriginals[control] = draft }
                edit { control.set(value, in: &$0) }
            }), in: control.range, step: control.step)
            .accessibilityLabel(Text(title))
            Text(parameter).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func quickValue(_ value: Double, _ control: SpatialQuickControl) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + control.unit
    }

    private var statusSection: some View {
        Section {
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
            if let customLabel {
                LabeledContent("优先使用",value:customLabel)
                Text("当前选择的 Apple 后端用于数据不匹配时回退。切换到 PHASE 会停用自定义数据。").font(.caption).foregroundStyle(.secondary)
            } else if player.referenceHRIRName != nil {
                Text("已保留自定义数据。请检查固定头位、干声双音箱、采样率、后端和曲长。").font(.caption).foregroundStyle(.secondary)
            }
            Picker("空间渲染器", selection: Binding(get: { draft.effectiveBackend }, set: { value in edit { $0.next.backend = value } })) {
                Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                Text("Apple Auto").tag(SpatialBackend.automatic)
                if draft.canUsePhase { Text("PHASE · 实验").tag(SpatialBackend.phase) }
            }
            .pickerStyle(.segmented)
            if draft.effectiveBackend != draft.next.backend {
                Text("当前布局不支持 PHASE，使用 HRTF HQ；返回兼容布局会恢复保存的选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if draft.usesPhase {
                Text("PHASE 使用系统默认输出与独立播放时钟。建议先降低音量。当前后端强制使用点声源，不使用 Apple Peak Limiter。音频按当前系统默认输出的采样率准备，不改系统默认设备，也不申请独占。").font(.caption).foregroundStyle(JacketTheme.accentWarm)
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
                let hrirBlockers = player.customRendererBlockers(for:draft)
                if player.referenceHRIRName != nil {
                    if hrirBlockers.isEmpty {
                        Text("自定义双耳当前可生效：固定头位双耳卷积，不使用距离/房间几何模型。")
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
                                $0.roomEnabledAcrossLayouts = false
                                $0.next.backend = .hrtfHQ
                                $0.trackingEnabled = false
                                $0.manualYawEnabled = false
                            }
                        }
                        .buttonStyle(.bordered)
                        Text("已写入草稿，点击「应用更改」后生效。若提示采样率不匹配，请调整输出采样率或重新导出对应采样率的 HRIR。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("生效条件：开启空间音频、布局为「\(SpatialLayout.directStereo.title)」、关闭房间/反射、固定正前方（关闭自动追踪与手动偏航）、非 PHASE 后端，且 HRIR 采样率与输出采样率一致。BRIR 已包含房间，不叠加人工房间；HpTF 只作用于自定义双耳输出。仅支持 10 分钟以内的本地曲目，不支持实时输入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("个性化空间音频", value: AppleCapabilities.profile
                ? "已签名授权，由系统根据个人配置应用" : "当前签名无权限，使用通用渲染")
            limiterControls
        } header: { Label("双耳渲染", systemImage:"waveform.circle") }
    }

    private var diagnosticsSection: some View {
        Section {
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
            calibrationSection
        } header: { Label("测量与诊断",systemImage:"chart.xyaxis.line") }
        footer: { if draft.canUsePhase && !draft.usesPhase { Text("在「房间 → 分频镜像」中可按声源测量 ETC 和分频带 IACC。") } }
    }

    @ViewBuilder private var calibrationSection: some View {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("全量 Apple HRTF 空间基标定（子进程离线渲染）") {
                    runSpatialCalibration()
                }.disabled(calibrating || !AppleCapabilities.spatialMixer)
                if calibrating {
                    ProgressView().controlSize(.small)
                    Text("正在子进程渲染方向基、声像律、去相关与外部化网格…").font(.caption).foregroundStyle(.secondary)
                }
                if calibrationReport != nil {
                    Button("导出标定 JSON…") { exportCalibrationJSON() }
                }
            }
            Text("以 HRTF HQ 通用曲线离线渲染，不占用声卡、不弹头追权限。完成后自动缓存；结果只在你点击下面按钮时才写入设置草稿。")
                .font(.caption).foregroundStyle(.secondary)
            if let report = calibrationReport {
                if !report.available {
                    Text(report.unavailableReason ?? "当前系统不可用").font(.caption).foregroundStyle(JacketTheme.accentWarm)
                } else {
                    Text("macOS \(report.osBuild) · \(Int(report.sampleRate)) Hz · 方向基 \(report.directionBasis.count) 点 · 去相关 \(report.decorrelation.count) 行 · 外部化网格 \(report.externalizationPoints.count) 点")
                        .font(.caption).foregroundStyle(.secondary)
                    if let zero = report.directionBasis.first(where: { abs($0.azimuthDeg) < 0.01 }),
                       let left30 = report.directionBasis.first(where: { abs($0.azimuthDeg + 30) < 0.01 }),
                       let right30 = report.directionBasis.first(where: { abs($0.azimuthDeg - 30) < 0.01 }) {
                        Text(String(format: "方向基抽检：0° ILD %.2f dB，−30° ILD %.2f dB / ITD %@，+30° ILD %.2f dB",
                                    zero.ildDb, left30.ildDb,
                                    left30.itdCrossCorrelationUs.map { String(format: "%.0f µs", $0) } ?? "—", right30.ildDb))
                            .font(.caption).textSelection(.enabled)
                    }
                    if let pc = report.frontPannerComparison {
                        Text(String(format: "FrontPanner 对比：梳状残差 旧 %.2f / 参数化 %.2f dB；等效方位误差 旧 %.1f° / 参数化 %.1f°",
                                    pc.legacyMeanCombDb, pc.parametricMeanCombDb,
                                    pc.legacyMeanAbsErrorDeg, pc.parametricMeanAbsErrorDeg))
                            .font(.caption).textSelection(.enabled)
                    }
                    if let best = report.panningSummaries.sorted(by: { $0.meanAbsAzimuthErrorDeg < $1.meanAbsAzimuthErrorDeg }).first {
                        Text("方向误差最小声像方案：\(best.weightTableDescription)（平均误差 \(String(format: "%.1f", best.meanAbsAzimuthErrorDeg))°，梳状残差 \(String(format: "%.2f", best.meanCombResidualDb)) dB）")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    ForEach(Array(report.recommendedExternalization.enumerated()), id: \.offset) { _, row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.presetLabel).font(.caption).fontWeight(.medium)
                                Text(String(format: "DRR %.1f dB · C80 %.1f dB · RT60 %@ · 晚场 IACC %.2f · 混响 %@ / %.0f dB · 发送 %.2f",
                                            row.drrDb, row.c80Db,
                                            row.rt60Seconds.map { String(format: "%.2f s", $0) } ?? "未测得",
                                            row.lateIaccMid, row.reverbPresetRaw, row.reverbLevelDb, row.sideReverbSend))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("写入草稿") { applyExternalizationDraft(row) }
                                .font(.caption)
                        }
                    }
                    if let msg = actionMessage {
                        Text(msg).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func runSpatialCalibration() {
        calibrating = true
        let store = SpatialCalibrationStore()
        let fingerprint = SpatialCalibrationReport.contextKey(backend: .hrtfHQ, sampleRate: 48_000, osBuild: SpatialBasisProbe.currentOSBuild)
        if let cached = store.load(fingerprint: fingerprint), cached.available {
            calibrationReport = cached
            calibrating = false
            actionMessage = "已载入本机缓存的全量标定结果。"
            return
        }
        Task {
            do {
                let report = try await AppleWorker.spatialCalibration(SpatialCalibrationJob(request: SpatialCalibrationRequest(backend: .hrtfHQ, sampleRate: 48_000)))
                if report.available { try? store.save(report) }
                await MainActor.run { calibrationReport = report; calibrating = false }
            } catch {
                await MainActor.run { calibrating = false; actionMessage = "标定子进程未完成：\(error.localizedDescription)" }
            }
        }
    }

    private func applyExternalizationDraft(_ row: SpatialExternalizationPoint) {
        edit { s in
            s.speakerRadiusMeters = 1.2 * row.distanceFactor
            s.distanceReferenceMeters = row.referenceDistanceMeters
            s.distanceRolloffFactor = row.rolloffFactor
            s.roomEnabledAcrossLayouts = true
            s.next.room = .apple
            s.next.lateEnabled = true
            if let preset = SpatialReverbPreset(rawValue: row.reverbPresetRaw) { s.erPreset = preset }
            s.lateLevelDb = row.reverbLevelDb
            s.sideReverbBlend = row.sideReverbSend
            s.centerReverbBlend = row.sideReverbSend
        }
        actionMessage = "已将「\(row.presetLabel)」的距离与 Apple 混响参数写入草稿，确认后请点击「应用」生效（不自动启用 P/A 或改变模型版本）。"
    }

    private func exportCalibrationJSON() {
        guard let report = calibrationReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Jacket-Apple-HRTF-标定.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(report).write(to: url, options: .atomic)
            actionMessage = "标定 JSON 已导出。"
        } catch {
            actionMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private var limiterControls: some View {
        Group {
                Toggle("双耳渲染后启用限幅", isOn: binding(\.outputLimiter))
                    .disabled(draft.usesPhase || (!AppleCapabilities.limiter && customLabel == nil && !draft.outputLimiter))
                if draft.usesPhase {
                    Text("PHASE 不使用此限幅器。切回兼容渲染器后恢复已保存的偏好。").font(.caption).foregroundStyle(.secondary)
                } else if customLabel == nil {
                Text("Apple Peak Limiter（使用系统组件自身阈值，不随「电平」页的峰值目标变化）。整曲峰值余量开启时额外检查估算真峰值。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(AppleLimiterInfo.thresholdSummary)
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Apple 渲染使用 Apple Peak Limiter 自身阈值；自定义 HRIR / BRIR 使用电平页目标值的左右联动采样峰值限幅。整曲峰值余量开启时额外检查估算真峰值。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func experimentBinding<T>(_ keyPath: WritableKeyPath<SpatialExperimentOptions, T>, live: Bool = false) -> Binding<T> {
        Binding(get: { draft.experiments[keyPath: keyPath] },
                set: { value in edit(live: live) { $0.experiments[keyPath: keyPath] = value } })
    }

    private var draftLiveBadge: some View {
        Group {
            if dirty {
                Text("已暂存为草稿（存在未应用更改）")
                    .font(.caption2).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(JacketTheme.accentWarm.opacity(0.16), in: Capsule())
                    .foregroundStyle(JacketTheme.accentWarm)
            }
        }
    }

    private var hasFourPointAmbientRoute: Bool {
        draft.effectiveAmbient == .diffuse ||
        (draft.effectiveAmbient == .multiband && draft.next.diffusionAmount > 0)
    }

    private var ambientPointSummary: String {
        let angles = draft.ambientAzimuths
        guard !angles.isEmpty else { return "无环境发送（未单独标点）" }
        return angles.map { String(format: "%+.0f°", $0) }.joined(separator: "、")
    }

    private var mainAmbientChoices: [AmbientRoute] {
        var list: [AmbientRoute] = [.bed, .points, .multiband, .diffuse]
        if draft.next.ambient == .quad { list.append(draft.next.ambient) }
        return list
    }

    private func ambientChoiceTitle(_ item: AmbientRoute) -> String {
        switch item {
        case .bed: return "环境床（固定在世界坐标）"
        case .points: return "侧后点声源"
        case .multiband: return "环绕扩散（分频去相关）"
        case .diffuse: return "四向扩散（全通）"
        case .quad: return item.rawValue + "（旧预设兼容）"
        }
    }

    private var routingSection: some View {
        Section {
            if !draft.hasPA {
                Text("需要在「P/A 分解」页启用非零总环境发送强度；已保存的声场偏好保留。").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                Picker("环境形态",selection:binding(\.next.ambient)) {
                    ForEach(mainAmbientChoices,id:\.self) { item in Text(ambientChoiceTitle(item)).tag(item) }
                }.disabled(draft.usesPhase)
                Text("分频扩散按频段处理，四向扩散使用全通滤波器。旧预设的四声道床仍可使用。")
                    .font(.caption).foregroundStyle(.secondary)
                if draft.usesPhase {
                    LabeledContent("实际环境路径",value:"独立侧后方声源（PHASE）")
                }
                if draft.effectiveAmbient == .points || draft.effectiveAmbient == .diffuse || draft.effectiveAmbient == .multiband {
                    numberRow(hasFourPointAmbientRoute ? "第一对侧后方位角" : "侧后方方位角","从正前方量起，允许 90° 到 165°",\.next.ambientAngle,unit:"°",digits:0,live:true)
                    Slider(value:binding(\.next.ambientAngle,live:true),in:90...165,step:1)
                    if hasFourPointAmbientRoute {
                        LabeledContent("第二对点声源固定位于",
                                       value: String(format: "±%.0f°", SpatialSettings.secondaryAmbientPointAzimuthDeg))
                            .font(.caption)
                    }
                    LabeledContent("当前环境点位置", value: ambientPointSummary)
                        .font(.caption)
                }
                if draft.effectiveAmbient == .multiband {
                    numberRow("扩散强度（总体扩散量）","0 保留原环境声的两个侧后方向",\.next.diffusionAmount)
                    Slider(value:binding(\.next.diffusionAmount),in:0...1)
                    DisclosureGroup("高级扩散参数",isExpanded:$showEnvAdvanced) {
                        Toggle("自适应扩散",isOn:binding(\.next.diffusionAdaptive))
                        numberRow("中低频扩散","120–500 Hz 优先，120 Hz 以下渐进保护",\.next.diffusionLowMid)
                        Slider(value:binding(\.next.diffusionLowMid),in:0...1)
                        Group {
                            numberRow("扩散瞬态保护","在鼓点和拨弦的起音处减少扩散",\.next.diffusionTransient)
                            Slider(value:binding(\.next.diffusionTransient),in:0...1)
                        }.disabled(!draft.next.diffusionAdaptive)
                    }
                    Text("分频后按左右共享的能量与相关性调节侧后方向。").font(.caption).foregroundStyle(.secondary)
                }
                if draft.primaryAmbientAlgorithm == .covarianceModel {
                    Divider()
                    targetCovarianceControls
                }
            }.disabled(!draft.hasPA)
            if draft.layout == .adaptive && !draft.usesPhase {
                Toggle("参数化声源分配（实验）",isOn:experimentBinding(\.parametricScene))
                    .disabled(!draft.canUseParametricScene)
                if draft.experiments.parametricScene && draft.effectiveAmbient == .diffuse && draft.hasPA {
                    numberRow("四向扩散旋转量", "调整两对侧向信号的混合比例。", \.next.diffusionAmount)
                    Slider(value: binding(\.next.diffusionAmount), in: 0...1)
                }
                Text("仅作用于五方向主声或四向全通扩散。采用预设权重，不会自动加载测量报告。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Label("环境声源",systemImage:"point.3.connected.trianglepath.dotted") }
    }

    private var targetCovarianceControls: some View {
        Group {
            let effective = SpatialPrepConfig(settings: draft)
            let sendStage = draft.usesDirectionalSendCovariance
            numberRow("目标协方差（去相关）", !sendStage && draft.effectiveModelVersion != SpatialModelVersion.legacy ? "未启用分频发送级，有效值为 0。" : String(format: "有效值 = 滑块 × (1 − 声像保真) = %.3f（当前在%@生效）", sendStage ? effective.directionalSendCovariance : effective.covarianceStrength, sendStage ? "分频发送级" : "环境残余级"), \.next.covarianceStrength)
                .disabled(!sendStage && draft.effectiveModelVersion != SpatialModelVersion.legacy)
            Slider(value:binding(\.next.covarianceStrength),in:0...1,step:0.05)
                .disabled(!sendStage && draft.effectiveModelVersion != SpatialModelVersion.legacy)
            if !sendStage && draft.effectiveModelVersion != SpatialModelVersion.legacy {
                Text("实验模型仅支持分频发送级协方差。残余级偏好已保留。").font(.caption)
            }
            Toggle("在分频环境发送级应用目标协方差（实验）",
                   isOn:binding(\.next.directionalSendCovarianceEnabled))
                .disabled(!draft.canUseDirectionalSendCovariance)
            if !draft.canUseDirectionalSendCovariance {
                Text("需选择「环绕扩散（分频去相关）」且扩散强度大于 0、声像保真小于 1；当前偏好保留，不重复去相关。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(draft.primaryImagePreservation >= 1)
    }

    private var effectiveMidSendBinding: Binding<Double> {
        Binding(get: { draft.effectiveAmbientMidSend },
                set: { value in edit { $0.setEffectiveAmbientMidSend(value) } })
    }

    private var effectiveSideSendBinding: Binding<Double> {
        Binding(get: { draft.effectiveAmbientSideSend },
                set: { value in edit { $0.setEffectiveAmbientSideSend(value) } })
    }

    private func effectiveSendRow(_ title: String, _ note: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12))
                    Text(note).font(.caption).foregroundStyle(JacketTheme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 86)
            }
            Slider(value: value, in: 0...1, step: 0.01)
        }
        .padding(.vertical, 2)
    }

    private var sendSection: some View {
        Section {
            Group {
                let mid = draft.effectiveAmbientMidSend
                let side = draft.effectiveAmbientSideSend
                effectiveSendRow("Mid 有效发送（乐器辅助前）", "直接设置送往环境声道的比例，另一侧保持不变", effectiveMidSendBinding)
                effectiveSendRow("Side 有效发送（乐器辅助前）", "未发送部分保留在前方主声", effectiveSideSendBinding)
                VStack(alignment:.leading,spacing:6) {
                    Text("乐器辅助前的有效发送").font(.caption).foregroundStyle(.secondary)
                    ForEach(["Mid","Side"],id:\.self) { name in
                        let amount = name == "Mid" ? mid : side
                        HStack {
                            Text(name).frame(width:36,alignment:.leading)
                            ProgressView(value:amount).tint(name == "Mid" ? JacketTheme.accent : .teal)
                            Text(amount,format:.percent.precision(.fractionLength(1))).monospacedDigit()
                        }
                    }
                }
            }
            .disabled(!draft.hasPA)
        } header: { Label("M/S 环境分配",systemImage:"arrow.triangle.branch") }
        footer: { Text("滑块直接设置有效发送量（替代旧版“分解强度 × 发送比例”的嵌套滑块）；调低不会关闭 P/A 分解。总环境发送强度仍可在「P/A 分解」页等比缩放两侧。仅作用于估计的环境声，系数不表示整首歌的能量占比。") }
    }

    private func stageValue(_ page:Panel) -> String {
        switch page {
        case .analysis: return draft.effectivePAModelTitle
        case .scene: return draft.layout == .msThree ? "三路" : draft.frontLayout.rawValue
        case .room: return draft.roomLabel
        case .renderer: return customLabel ?? draft.effectiveBackend.rawValue
        case .pose: return pose.title
        case .bands: return "四频段"
        default: return page.rawValue
        }
    }

    private var stageSection: some View {
        Section {
            SpatialStage(settings:draft,custom:customLabel)
            if draft.hasModel && !draft.usesPhase {
                Picker("前方布局",selection:Binding(get:{draft.frontLayout},set:{ choice in
                    edit { $0.chooseFront(choice) }
                })) {
                    ForEach(FrontLayout.allCases,id:\.self) { layout in Text(layout.displayTitle).tag(layout) }
                }.pickerStyle(.segmented)
                if draft.usesIndependentCenter || (draft.next.independentCenter && !draft.usesFiveDirections) {
                    HStack {
                        Text("中置分配")
                        Slider(value:binding(\.next.centerAllocation),in:0...1,step:0.05)
                        Text(draft.next.centerAllocation,format:.percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width:44,alignment:.trailing)
                    }
                    Text("精修：\(draft.next.refinement.label) · " + (draft.usesIndependentCenter
                        ? "独立中置生效中。切回双音箱时保留精修设置。"
                        : "独立中置已暂停（需 NMF/EM 开启且分配大于 0）。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if !draft.usesIndependentCenter {
                        Button("恢复独立中置（启用 NMF / EM，分配为 0 时恢复 50%）") {
                            edit { $0.chooseFront(.center) }
                        }.buttonStyle(.link)
                    }
                } else if draft.usesFiveDirections {
                    Text("五方向按声像分配到中央、半角与外侧。实时输入仍用双音箱。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(draft.next.independentCenter ? "独立中置已暂停。重新选择会启用 NMF / EM 和中置分配。" : "选择独立中置会同时启用 NMF / EM。五方向为实验布局。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if draft.layout == .adaptive {
                Text("当前使用双音箱。其他布局需要启用协方差分解，并选择 HRTF HQ 或 Apple Auto。").font(.caption).foregroundStyle(.secondary)
            }
            draftLiveBadge
        } header: { Label("声源俯视图",systemImage:"scope") }
        footer: { Text("正前方朝上。图中显示配置位置，不含高度、反射和实时头动。") }
    }

    private var startupSection: some View {
        Section {
            if dirty {
                LabeledContent("草稿策略 · 尚未应用", value: draftPlan.summary)
                LabeledContent("已应用策略", value: appliedPlan.summary)
            } else {
                LabeledContent("已应用策略", value: draftPlan.summary)
            }
            Toggle("流式分块分析",isOn:binding(\.streamingAnalysis))
                .disabled(draftPlan.streamingBlockReason != nil)
            if let reason = draftPlan.streamingBlockReason {
                Text(reason + "；保留已保存偏好。").font(.caption).foregroundStyle(.secondary)
            } else if draftPlan.streaming {
                Text("边解码边分析。局部统计可能改变声场；长曲需要磁盘暂存。").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("首批完成后开始播放",isOn:binding(\.progressiveStart))
                .disabled(draftPlan.progressiveBlockReason != nil)
            if let reason = draftPlan.progressiveBlockReason {
                Text(reason + "；保留已保存偏好。").font(.caption).foregroundStyle(.secondary)
            }
        } header: { Label("起播方式",systemImage:"play.circle") }
    }

    private var analysisModelPicker: some View {
        Group {
            let compatible = !SpatialModelVersion.selectable.contains(draft.paSelection)
            Picker("本地分解模型", selection: Binding(get: { draft.paSelection }, set: { version in
                edit { $0.selectPAModel(version) }
            })) {
                if compatible {
                    Text(draft.savedPAModelTitle + " · 旧预设").tag(draft.paSelection).disabled(true)
                }
                ForEach(SpatialModelVersion.selectable, id: \.self) { version in
                    Text(SpatialModelVersion.title(version)).tag(version)
                }
            }
            if compatible {
                Text("已保留旧算法。切换前可另存预设，之后可通过载入旧预设恢复。")
                    .font(.caption).foregroundStyle(JacketTheme.accentWarm)
            } else {
                Text(draft.modelVersion == SpatialModelVersion.paramWiener
                     ? "增强环境提取。建议独听环境声，检查人声是否也被移走。"
                     : draft.modelVersion == SpatialModelVersion.priorAPES
                     ? "根据方向先验分配主声，方向不明确时退回协方差估计。"
                     : "优先保持原声像，支持多分辨率、主声置信保护与残余级去相关。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var analysisSection: some View {
        Section {
                analysisModelPicker
                if draft.primaryAmbientAlgorithm == .covarianceModel && draft.hasPA {
                    HStack {
                        Button("仅基础分解") { setAnalysis(refine:false,understand:false) }
                        Button("NMF + WPE") { setAnalysis(refine:true,understand:false) }
                        Button("NMF + WPE + 乐器") { setAnalysis(refine:true,understand:true) }
                            .disabled(!AppleCapabilities.music)
                    }.buttonStyle(.bordered)
                    Text("快捷组合仅改变精修与乐器辅助，保留上方模型及环境发送量。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let actionMessage {
                    Text(actionMessage).font(.caption).foregroundStyle(JacketTheme.accentWarm)
                }
                numberRow("总环境发送强度","设为 0 时跳过 P/A，保留原立体声；非零值等比缩放两侧有效环境发送，不改变分解掩膜",\.adaptiveAmbientBlend)
                Slider(value:binding(\.adaptiveAmbientBlend),in:0...1)
                Text("本地文件配置 · " + draft.activeAnalysisStages.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Text(player.liveInput.busy
                    ? "实时输入沿用启动时的因果单窗分析。切换本地模型不会切换正在运行的实时算法。"
                    : "实时输入使用因果单窗分析，跳过本地模型版本、离线精修与乐器辅助。")
                    .font(.caption).foregroundStyle(.secondary)
                if draft.adaptiveAmbientBlend > 0 {
                    if draft.primaryAmbientAlgorithm == .covarianceModel {
                        if SpatialModelVersion.known.contains(draft.modelVersion), draft.modelVersion != draft.effectiveModelVersion {
                            Text("当前保存了实验版本偏好，但实际生效版本为 \(SpatialModelVersion.title(draft.effectiveModelVersion))。")
                                .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                        }
                        DisclosureGroup("模型整合与连续性实验",isExpanded:$showModelExperiments) {
                            Toggle("分块环境先验与精修初始化（实验）",isOn:experimentBinding(\.refineContinuity))
                            if draft.experiments.refineContinuity {
                                LabeledContent("分块环境先验权重",value:String(format:"%.2f",draft.experiments.crossWindowPriorBlend))
                                    .font(.caption)
                                Slider(value:experimentBinding(\.crossWindowPriorBlend),in:0...1,step:0.05)
                            }
                            Toggle("E7 状态空间子带先验平滑",isOn:experimentBinding(\.stateSpacePrior))
                            Text("仅本地分解。v1 和 P2 平滑八个频带的相干度，APES 调节方向修正量。开启后需额外分析。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    DisclosureGroup("主声保护（低频 / 起音 / 中央）",isExpanded:$showPrimaryProtection) {
                        Toggle("稳定中央声像", isOn: binding(\.stabilizeCenter))
                        Text("仅在左右高度相关、接近居中时，减少环境分配带来的偏移。")
                            .font(.caption).foregroundStyle(.secondary)
                        if draft.primaryAmbientAlgorithm != .classic {
                            numberRow("主声瞬态保留", "保护检测到的起音，减少鼓点和辅音被误分到环境床。", \.primaryTransientProtection, digits: 2)
                            Slider(value: binding(\.primaryTransientProtection), in: 0...1)
                            numberRow("分解低频环境保留", "将 80 Hz 以下部分估计残余保留在前方，至 220 Hz 平滑退出；不强制单声道（与 M/S 页低频单声道化不同）。", \.primaryBassProtection, digits: 2)
                            Slider(value: binding(\.primaryBassProtection), in: 0...1)
                        }
                        if draft.primaryAmbientAlgorithm == .covarianceModel {
                            if draft.effectiveModelVersion == SpatialModelVersion.legacy {
                            Toggle("主声置信保护（实验）",isOn:binding(\.next.confidenceProtectionEnabled))
                            Text("在约 120–800 Hz 优先保留稳定方向、中央、硬声像和起音；低置信时减少环境发送。")
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            if draft.effectiveModelVersion == SpatialModelVersion.legacy || draft.next.refinement != .off {
                            numberRow("方向聚焦", String(format: "当前有效值 %.3f = 滑块 × (1 − 声像保真²)。0 关闭；声像保真为 1 时停用。", draft.directionalFocus * (1 - draft.primaryImagePreservation * draft.primaryImagePreservation)), \.directionalFocus, digits: 2)
                                .disabled(draft.primaryImagePreservation >= 1)
                            Slider(value: binding(\.directionalFocus), in: 0...1)
                                .disabled(draft.primaryImagePreservation >= 1)
                            }
                        }
                    }
                    if draft.primaryAmbientAlgorithm == .covarianceModel {
                        if draft.effectiveModelVersion == SpatialModelVersion.legacy {
                        Toggle("多分辨率分析",isOn:binding(\.next.multiResolution))
                        if draft.next.multiResolution {
                            Text("长窗估计低频方向，短窗跟踪高频瞬态。整曲和分块分析会增加计算量，实时输入仍使用因果单窗。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        } else {
                            Text("实验模型不使用经典模型的多分辨率和主声置信保护。方向聚焦仅在精修时生效。").font(.caption)
                        }
                        Toggle("NMF / EM 空间精修", isOn: binding(\.next.nmfEnabled))
                        Toggle("WPE 晚期能量抑制", isOn: binding(\.next.wpeEnabled))
                        if draft.next.wpeEnabled {
                            Toggle("保护持续音（实验）", isOn: binding(\.next.sustainProtectionEnabled))
                                .help("降低 WPE 对稳定延音的抑制，部分混响也可能被保留。")
                        }
                        Text("NMF 与 WPE 仅对协方差模型生效，可独立启用。外部实时输入会跳过两项精修。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("纯算法高级参数",isExpanded:$showAlgorithm) {
                        if draft.primaryAmbientAlgorithm == .enhanced {
                            numberRow("声道不平衡约束", "降低不相关但左右能量不等的信号被判为主要成分的概率；不是左右平衡。", \.primaryImbalanceConstraint, digits: 2)
                            Slider(value: binding(\.primaryImbalanceConstraint), in: 0...1)
                        }
                        if draft.primaryAmbientAlgorithm == .covarianceModel {
                            numberRow("环境模型学习", "0 = 等能量不相关环境模型；1 = 使用正则化的环境统计模型。", \.primaryAmbientLearning, digits: 2)
                            Slider(value: binding(\.primaryAmbientLearning), in: 0...1)
                            let autoImage = draft.modelVersion == SpatialModelVersion.paramWiener
                            let hasImageControl = draft.canAdjustPAImage
                            if autoImage {
                                Text("P2 基础分解按相干度自动保护声像。保真滑块仅影响精修时的方向聚焦与分频发送级协方差。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Group {
                                numberRow(autoImage ? "精修与发送的声像保真" : "声像保真",
                                          hasImageControl ? String(format: "启用对应处理时，目标协方差 × %.2f，方向聚焦 × %.2f。", 1 - draft.primaryImagePreservation, 1 - draft.primaryImagePreservation * draft.primaryImagePreservation) : "当前未使用相关处理，保留滑块偏好。", \.primaryImagePreservation, digits: 2)
                                Slider(value: binding(\.primaryImagePreservation), in: 0...1)
                            }.disabled(!hasImageControl)
                            numberRow("统计偏差修正", "针对有限 STFT 样本导致的虚假特征值差异；较高值保留更多不确定残余。", \.primaryStatisticalShrinkage, digits: 2)
                            Slider(value: binding(\.primaryStatisticalShrinkage), in: 0...1)
                        }
                    }
                }
                Toggle("Apple Music Understanding 乐器辅助",isOn:binding(\.next.understand))
                    .disabled(!AppleCapabilities.music && !draft.next.understand)
                if let reason = AppleCapabilities.musicUnavailableReason {
                    Text(reason + (draft.next.understand ? "。已保存开启偏好，当前仅用 DSP。" : "。"))
                        .font(.caption).foregroundStyle(JacketTheme.accentWarm)
                } else if player.liveInput.busy || !draft.hasPA {
                    Text("仅本地文件启用 P/A 时使用。实时输入与 P/A 旁路均跳过乐器辅助。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("可用。人声、鼓和贝斯的活动曲线用于调节环境发送。分析失败时自动回退纯 DSP。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !dirty && draft.next.understand && !player.guidanceStatus.isEmpty {
                        Text("当前播放 · " + player.guidanceStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if draft.next.understand && AppleCapabilities.music {
                    Toggle("先用 DSP 起播，乐器曲线就绪后淡入（实验）",isOn:experimentBinding(\.nonBlockingMusicPrior))
                    Toggle("持久化乐器时间线磁盘缓存（重播免重算、逐样本可复现）",isOn:experimentBinding(\.persistMusicPrior))
                }
                if draft.layout == .adaptive || draft.effectiveRoomEnabled {
                    Text("清晰度保护摘要：" + draft.clarityProtectionSummary)
                        .font(.caption).foregroundStyle(.secondary)
                }
        } header: { Label("主声与环境声分解",systemImage:"waveform") }
    }

    private var crossfeedSection: some View {
        Section {
            numberRow("交叉馈送电平", "较低电平意味着更轻微的处理，推荐先从 −12 dB 试听。", \.activeCrossfeedGain, unit: "dB", digits: 1)
            numberRow("对侧延迟", "模拟额外传播时间", \.activeCrossfeedDelay, unit: "ms", digits: 2)
            numberRow("低通截止频率", "控制参与交叉馈送的频率范围", \.activeCrossfeedCutoff, unit: "Hz", digits: 0)
        } header: {
            Label("Crossfeed", systemImage: "hifispeaker.2")
        } footer: {
            Text(draft.layout == .crossfeed
                 ? "独立 Crossfeed 无 HRTF、房间或头动追踪，具有同相低频增益补偿。以上三项参数独立于旧版自然音箱，互不修改。"
                 : "旧版自然音箱保留原有交叉馈送与 HRTF 级联。以上三项参数独立于独立 Crossfeed，互不修改。")
        }
    }

    private var geometrySection: some View {
        Section {
            if customLabel == "实测 BRIR" {
                Text("方位与距离由实测 BRIR 决定。").foregroundStyle(.secondary)
            } else if draft.layout == .speakerNatural {
                LabeledContent("固定侧音箱方位角", value: "±32°")
            } else {
                numberRow("单侧方位角", customLabel != nil
                    ? "自定义 HRIR 唯一使用的几何参数：左右声源位于 ±方位角卷积"
                    : "从正前方量起；30° 表示左右音箱夹角 60°。双音箱、M/S 与自适应各自记住调过的角度。", \.sideAzimuthDeg, unit: "°", digits: 0, live: true)
                Slider(value: binding(\.sideAzimuthDeg, live: true), in: 0...90, step: 1)
                LabeledContent("各布局记住的角度", value: String(format: "双音箱 %.0f° · M/S %.0f° · 自适应 %.0f°",
                    draft.layoutAzimuths.direct ?? draft.sideAzimuthDeg,
                    draft.layoutAzimuths.msThree ?? draft.sideAzimuthDeg,
                    draft.layoutAzimuths.adaptive ?? draft.sideAzimuthDeg))
                    .font(.caption)
            }
            draftLiveBadge
            if customLabel == nil {
            numberRow("声源基准半径", "水平距离 = 基准半径 × 距离倍数", \.speakerRadiusMeters, unit: "m", live: true)
            Slider(value:binding(\.speakerRadiusMeters,live:true),in:0.3...5,step:0.05)
            DisclosureGroup("高级几何与距离", isExpanded: $showGeometry) {
                if draft.layout == .msThree {
                    numberRow("中置高度", nil, \.centerElevationMeters, unit: "m", live: true)

                    numberRow("中置距离倍数", nil, \.centerDistanceFactor, unit: "×", live: true)

                }
                numberRow("侧声源高度", nil, \.sideElevationMeters, unit: "m", live: true)

                numberRow("侧声源距离倍数", nil, \.sideDistanceFactor, unit: "×", live: true)

                numberRow("距离衰减参考距离", nil, \.distanceReferenceMeters, unit: "m", live: true)

                numberRow("距离衰减系数", "0 = 无距离滚降", \.distanceRolloffFactor, live: true)

            }
            }
        } header: {
            Label("声源几何", systemImage: "ruler")
        } footer: {
            if customLabel == nil { Text("普通几何可实时调整。镜像反射的几何更改需应用。") }
            else { Text("自定义双耳数据不叠加虚拟距离衰减。") }
        }
    }

    private var bandsSection: some View {
        Section {
            SideResponsePreview(settings: draft)
            numberRow("Mid 总电平", "线性振幅倍数，1 = 不变", \.centerGain, unit: "×")
            numberRow("Side 总电平", "作用于四频段合成后的 Side；1 = 不变", \.sideGain, unit: "×")
            Toggle("M/S 低频单声道化（低频 Side 归零）", isOn: binding(\.bassMonoEnabled))
            numberRow("低频分界", "默认 140 Hz", \.bassMonoHz, unit: "Hz", digits: 0)
            if !draft.bassMonoEnabled {
                numberRow("低频 Side 增益", nil, \.sideLowGainDb, unit: "dB", digits: 1)
                Slider(value: binding(\.sideLowGainDb), in: -18...6, step: 0.5)
            }
            let bandCfg = SpatialPrepConfig(settings: draft)
            numberRow("低中频 Side 增益", String(format: "实际分频 %.0f–%.0f Hz", bandCfg.bassMonoHz, bandCfg.sideMidCrossoverHz), \.sideMidGainDb, unit: "dB", digits: 1)
            Slider(value: binding(\.sideMidGainDb), in: -18...6, step: 0.5)
            numberRow("高中频 Side 增益", String(format: "实际分频 %.0f–%.0f Hz", bandCfg.sideMidCrossoverHz, bandCfg.hfSoftenFcHz), \.sideUpperMidGainDb, unit: "dB", digits: 1)
            Slider(value: binding(\.sideUpperMidGainDb), in: -18...6, step: 0.5)
            numberRow("高频 Side 增益", nil, \.sideHighGainDb, unit: "dB", digits: 1)
            Slider(value: binding(\.sideHighGainDb), in: -18...6, step: 0.5)
            DisclosureGroup("调整其余分频点", isExpanded: $showBands) {
                numberRow("低中频 / 高中频分界", nil, \.sideMidCrossoverHz, unit: "Hz", digits: 0)
                numberRow("高中频 / 高频分界", "至少比上一级高 500 Hz；临时限制不会改写保存值。", \.hfSoftenFcHz, unit: "Hz", digits: 0)
                if draft.effectiveSideHighCrossoverHz != draft.hfSoftenFcHz {
                    LabeledContent("高中频 / 高频实际分界",
                                   value: draft.effectiveSideHighCrossoverHz.formatted(.number.precision(.fractionLength(0))) + " Hz")
                }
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
        LabeledContent("早反射净发送电平（不含路径损耗）",
                       value: draft.earlyNetSendDb.map { String(format: "%+.2f dB", $0) } ?? "−∞ dB（发送关闭）")
            .font(.caption)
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

        if draft.next.lateEnabled {
            Toggle("八向 FDN 晚混响",isOn:binding(\.next.fdnEnabled))
            Toggle("中低频晚混响避让（实验）",isOn:binding(\.next.lateSendBudgetEnabled))
                .help("仅调节人工晚混响的输入，不改干声、早反射或录音自身的环境声。")
            if draft.next.fdnEnabled {
                Text("八条反馈延迟线独立定位，高频衰减更快。" + SpatialSettings.fdnCostDescription(durationSeconds: player.currentTrack?.duration, sampleRate: player.currentTrack?.sampleRate ?? 48_000))
                    .font(.caption).foregroundStyle(.secondary)
            }
            numberRow("晚混响电平", draft.next.jointRoomBudget
                ? String(format: "已联动预算：晚混响有效电平 = 滑块 %+.1f dB + 预算修正 %+.1f dB = %+.1f dB（不乘早反射发送量）", draft.lateLevelDb, DirectionalRoom.wetTrimDB(draft), draft.lateLevelDb + DirectionalRoom.wetTrimDB(draft))
                : String(format: "晚场电平独立控制（不乘早反射发送量）；当前有效电平 %+.1f dB。", draft.lateLevelDb + DirectionalRoom.wetTrimDB(draft)), \.lateLevelDb, unit:"dB", digits:1)
            numberRow("基础 RT60","房间尺度会乘到此参数上",\.lateRt60Seconds,unit:"s",digits:2)
            numberRow("高频阻尼",nil,\.lateDampingHz,unit:"Hz",digits:0)
            RoomDecayPreview(settings:draft)
        }
    }

    private var roomSection: some View {
        Section {
            Toggle("启用房间声学", isOn: binding(\.roomEnabledAcrossLayouts))
            if draft.layout == .directStereo {
                LabeledContent("虚拟音箱场景", value: draft.effectiveRoomEnabled ? "Room · 含房间" : "Monitor · 干声")
            }
            if draft.effectiveRoomEnabled {
                if !draft.usesPhase {
                    Picker("房间引擎",selection: Binding(get: { draft.effectiveRoomEngine }, set: { value in edit { $0.next.room = value } })) {
                        Text("Jacket · 早期反射与晚混响").tag(RoomEngine.jacket)
                        Text("Apple Reverb").tag(RoomEngine.apple)
                        if draft.canUsePhase {
                            Text("镜像反射 + Apple Reverb").tag(RoomEngine.rays)
                            Text("分频镜像 + Jacket 晚混响（实验）").tag(RoomEngine.calibrated)
                        }
                    }
                }

                if !draft.usesPhase && draft.effectiveRoomEngine != draft.next.room {
                    Text("当前布局不支持所选镜像房间，使用 Apple Reverb；返回兼容布局会恢复保存的选择。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if draft.usesPhase {
                    Text("PHASE 使用自己的房间。要选 Jacket，请在「渲染」切换至 Apple Auto 或 HRTF HQ。").font(.callout).foregroundStyle(.secondary)
                } else if draft.layout == .adaptive {
                    Text("仅处理前方主声。分解出的环境声仍按「声场」中的设置独立发送。").font(.callout).foregroundStyle(.secondary)
                }
                Picker(draft.usesPhase || draft.effectiveRoomEngine == .apple || draft.effectiveRoomEngine == .rays ? "房间预设" : "房间尺度", selection: binding(\.erPreset)) {
                    ForEach(SpatialReverbPreset.selectableScales) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                Text(draft.usesPhase || draft.effectiveRoomEngine == .apple
                    ? "当前引擎将所选尺度名称映射到 Apple 内置工厂混响脉冲响应（而非 Jacket 尺寸倍率）。"
                    : "当前引擎将房间尺度作为尺寸倍率 ×\(draft.erPreset.roomScale, specifier: "%.1f") 乘到延迟与 RT60 上。")
                    .font(.caption).foregroundStyle(.secondary)
                if draft.layout == .msThree {
                    numberRow("Mid 房间发送量", "0 = Mid 不发送湿声；不影响 Side", \.centerReverbBlend)
                }
                Toggle(draft.usesAppleRoomControls ? "启用 Apple Reverb" : "启用晚混响", isOn: binding(\.next.lateEnabled))
                if draft.usesCalibratedRoom {
                    calibratedControls
                } else {
                numberRow(draft.layout == .msThree ? "Side 房间发送量" : "房间发送量", draft.layout == .msThree ? "0 = Side 不发送湿声；不影响 Mid" : "0 = 无房间湿声；1 = 最大发送", \.sideReverbBlend)
                if draft.usesPhase || draft.effectiveRoomEngine != .apple {
                    numberRow("早期反射电平", nil, \.earlyLevelDb, unit: "dB", digits: 1)
                }
                if !draft.hasArtificialRoomWetSignal {
                    Text(!draft.hasConfiguredRoomSend ? "房间已启用，但输入发送量为 0，实际没有湿声。" :
                        "房间已启用，但 Apple Reverb 已关闭，实际没有湿声。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if draft.usesAppleRoomControls {
                    Text("Apple 工厂预设包含自身早期反射和晚期混响，开关与电平控制整个 Apple 湿声阶段。镜像反射（若选用）独立。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if draft.next.lateEnabled { numberRow(draft.usesAppleRoomControls ? "Apple Reverb 电平" : "晚混响电平", nil, \.lateLevelDb, unit: "dB", digits: 1) }
                if SpatialPrepConfig(settings: draft).roomEnabled {
                    if draft.usesLateRoomStage {
                        numberRow("基础 RT60", "房间尺度会乘到此参数上", \.lateRt60Seconds, unit: "s", digits: 2)
                        LabeledContent("尺度换算后 RT60（设计值）",
                                       value: (draft.lateRt60Seconds * draft.erPreset.roomScale).formatted(.number.precision(.fractionLength(2))) + " s")
                    }
                    DisclosureGroup("高级反射与混响", isExpanded: $showRoomDetails) {
                        numberRow("基础首组反射延迟", "实际延迟随房间尺度改变", \.earlyDelayMs, unit: "ms", digits: 1)
                        if draft.usesLateRoomStage {
                            numberRow("晚混响高频阻尼", nil, \.lateDampingHz, unit: "Hz", digits: 0)
                        }
                        numberRow("房间湿声瞬态抑制", "0 = 关闭；1 = 最大抑制起音时的湿声发送（不影响分解瞬态与扩散瞬态）", \.transientProtection)
                    }
                    EarlyReflectionPreview(settings: draft)
                    if draft.usesLateRoomStage { RoomDecayPreview(settings: draft) }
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
            } else if draft.usesRays {
                Text("传统镜像模式为每只前方音箱生成六个反射方向。Apple 预设可能自带早反射。")
            }
        }
    }

    private var trackingSection: some View {
        Section {
            draftLiveBadge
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
                    numberRow("最大追踪角（防漂移限位）", draft.experiments.softYawLimit ? "软限位：0.7 倍限位角以下线性跟随，之后平滑趋近上限" : "硬截断：超过限位角后角度斜率降为 0", \.maxYawDeg, unit: "°", digits: 0, live: true)
                    numberRow("渲染器跟随速度", "60 Hz 等效：0 冻结；1 不额外平滑。传感器滤波仍保留。", \.smoothing, live: true)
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
                Toggle("软角度限位（防止大角度转头突然粘头）",isOn:experimentBinding(\.softYawLimit,live:true))
            } else if pose == .manual {
                if draft.layout.hasPointSources { SpatialStage(settings:draft) }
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
            Button("载入 P/A 参考配置 · 前方 ±30° / 环境 ±110°") {
                draft = SpatialSettings.adaptiveReference.preservingYawCalibration(from:draft)
                quickOriginals.removeAll()
            }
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
