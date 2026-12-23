import JacketCore
import SwiftUI

/// Spatial settings are edited as a draft for expensive preparation changes.
/// Live geometry and pose controls apply immediately when the draft is clean.
struct SpatialSettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    var snapshotHeight: CGFloat? = 1500
    @ViewState private var draft = SpatialSettings()
    @ViewState private var initialized = false
    @ViewState private var actionMessage: String?
    @ViewState private var showGeometry = false
    @ViewState private var showBands = false
    @ViewState private var showRoomDetails = false
    @ViewState private var showTrackingDetails = false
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
    private var needsPreparation: Bool { draft.requiresPreparation(comparedTo: player.spatialSettings) }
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
        if applyLive {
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
        actionMessage = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                statusSection
                if draft.enabled {
                    layoutSection
                    if draft.layout.usesCrossfeed { crossfeedSection }
                    if draft.layout.hasPointSources { geometrySection }
                    if draft.layout == .msThree { bandsSection }
                    if draft.layout.supportsRoom { roomSection }
                    if draft.layout.usesHeadTracking { trackingSection }
                }
                resetSection
            }
            .formStyle(.grouped)
            Divider()
            actionBar
        }
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
        .onAppear {
            if !initialized { draft = player.spatialSettings; initialized = true }
        }
        .onChange(of: player.spatialSettings) { old, new in
            if draft == old { draft = new }
        }
        .confirmationDialog("恢复空间音频默认参数？", isPresented: $confirmReset) {
            Button("恢复默认参数", role: .destructive) {
                let old = draft
                var reset = SpatialSettings()
                reset.enabled = old.enabled; reset.layout = old.layout
                reset.trackingEnabled = old.trackingEnabled
                reset.manualYawEnabled = old.manualYawEnabled
                reset.trackerSource = old.trackerSource
                draft = reset
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复共享的渲染、房间与追踪调节参数；保留空间音频开关、渲染模式与追踪方式。需点击应用后生效。")
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(dirty ? "有未应用的更改" : (player.isLoading ? "正在准备当前曲目" : "空间设置已应用"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(dirty ? JacketTheme.accentWarm : .primary)
                Text(dirty
                     ? (needsPreparation ? "应用后重新准备当前曲目，保留播放位置。" : "应用后立即更新当前配置。")
                     : "几何与头动参数实时更新；音频处理参数需应用。")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            Spacer()
            Button("撤销更改") { draft = player.spatialSettings; actionMessage = nil }
                .disabled(!dirty)
            Button("应用更改") { apply() }
                .buttonStyle(.borderedProminent)
                .disabled(!dirty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private var statusSection: some View {
        Section {
            Toggle("启用空间音频", isOn: binding(\.enabled))
            LabeledContent("已应用配置") {
                Text(player.spatialRenderSummary)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .multilineTextAlignment(.trailing)
            }
            if player.spatialSettings.enabled {
                LabeledContent("运行状态") {
                    Text(player.spatialStatusText)
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
            if player.isLoading {
                ProgressView("正在准备音频…").controlSize(.small)
            }
            if let error = player.errorMessage {
                Text(error).font(.caption).foregroundStyle(JacketTheme.accentWarm)
            }
        } header: {
            Label("空间音频", systemImage: "headphones")
        } footer: {
            Text("仅对 Jacket 的本地空间播放链路生效。关闭时保留普通立体声播放及已配置的空间参数。未应用的编辑离开此页面后将丢弃。")
        }
    }

    private var layoutSection: some View {
        Section {
            Picker("渲染模式", selection: binding(\.layout)) {
                ForEach(activeModes) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.menu)
            Text(draft.layout.detail)
                .font(.caption)
                .foregroundStyle(JacketTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if draft.layout.isLegacy {
                Label("旧版路径仅为已保存的配置保留；建议改用虚拟双音箱或独立 Crossfeed。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(JacketTheme.accentWarm)
            }
            if draft.layout == .adaptive {
                numberRow("环境分解强度", "0 = 双前方点源；1 = 完整估计的残余环境成分", \.adaptiveAmbientBlend, digits: 2)
                Slider(value: binding(\.adaptiveAmbientBlend), in: 0...1)
                Text("实验模式；高强度不一定带来更自然的结果。")
                    .font(.caption).foregroundStyle(JacketTheme.secondaryText)
            }
        } header: {
            Label("渲染方式", systemImage: "dot.radiowaves.left.and.right")
        } footer: {
            Text("Crossfeed 是耳机交叉馈送；虚拟双音箱使用 HRTF。房间是虚拟音箱的可选处理，不再是独立模式。M/S、环境床和自适应则改变声源组织方式。")
        }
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
                 ? "独立 Crossfeed 无 HRTF、房间或头动追踪，具有同相低频增益补偿。"
                 : "旧版自然音箱保留原有交叉馈送与 HRTF 级联。")
        }
    }

    private var geometrySection: some View {
        Section {
            if draft.layout == .speakerNatural {
                LabeledContent("固定侧音箱方位角", value: "±32°")
            } else {
                numberRow("单侧方位角", "从正前方量起；30° 表示左右音箱夹角 60°", \.sideAzimuthDeg, unit: "°", digits: 0, live: true)
                Slider(value: binding(\.sideAzimuthDeg, live: true), in: 0...90, step: 1)
            }
            numberRow("声源基准半径", "几何距离与衰减相互关联", \.speakerRadiusMeters, unit: "m", live: true)
            if draft.layout == .msThree {
                numberRow("Mid 总电平", "线性振幅倍数，1 = 不变", \.centerGain, unit: "×")
                numberRow("Side 总电平", "作用于四频段合成后的 Side；1 = 不变", \.sideGain, unit: "×")
            }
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
        } header: {
            Label("声源几何与电平", systemImage: "ruler")
        } footer: {
            Text("无待应用更改时，几何参数实时更新；Mid / Side 电平属于整曲预处理，修改后需应用。几何参数在点声源模式间共享。")
        }
    }

    private var bandsSection: some View {
        Section {
            Toggle("低频 Side 归零（低频单声道）", isOn: binding(\.bassMonoEnabled))
            numberRow("低频分界", "默认 140 Hz", \.bassMonoHz, unit: "Hz", digits: 0)
            if !draft.bassMonoEnabled {
                numberRow("低频 Side 增益", nil, \.sideLowGainDb, unit: "dB", digits: 1)
            }
            numberRow("低中频 Side 增益", "默认 140 Hz–1.8 kHz", \.sideMidGainDb, unit: "dB", digits: 1)
            numberRow("高中频 Side 增益", "默认 1.8–5.5 kHz", \.sideUpperMidGainDb, unit: "dB", digits: 1)
            numberRow("高频 Side 增益", "仅应用一次，默认 −8 dB", \.sideHighGainDb, unit: "dB", digits: 1)
            DisclosureGroup("调整其余分频点", isExpanded: $showBands) {
                numberRow("低中频 / 高中频分界", nil, \.sideMidCrossoverHz, unit: "Hz", digits: 0)
                numberRow("高中频 / 高频分界", nil, \.hfSoftenFcHz, unit: "Hz", digits: 0)
            }
        } header: {
            Label("M/S 频段控制", systemImage: "slider.horizontal.3")
        } footer: {
            Text("四个互补频段仅修改 Side 成分；Mid 不经过这些分频段增益。分频点保持递增，整体 Side 电平在合成后应用。")
        }
    }

    private var roomSection: some View {
        Section {
            Toggle("添加房间反射与混响", isOn: binding(\.erEnabled))
            if draft.layout == .directStereo {
                LabeledContent("虚拟音箱场景", value: draft.erEnabled ? "Room · 含房间" : "Monitor · 干声")
            }
            if draft.erEnabled {
                Picker("房间尺度", selection: binding(\.erPreset)) {
                    ForEach(SpatialReverbPreset.selectableScales) { preset in
                        Text("\(preset.title) · ×\(preset.roomScale.formatted(.number.precision(.fractionLength(0...2))))").tag(preset)
                    }
                }
                .pickerStyle(.menu)
                if draft.layout == .msThree {
                    numberRow("Mid 房间发送量", "0 = 只有干声", \.centerReverbBlend)
                }
                numberRow(draft.layout == .msThree ? "Side 房间发送量" : "房间发送量", "0 = 无附加房间声；1 = 最大输入发送", \.sideReverbBlend)
                numberRow("早期反射电平", nil, \.earlyLevelDb, unit: "dB", digits: 1)
                numberRow("晚混响电平", nil, \.lateLevelDb, unit: "dB", digits: 1)
                numberRow("基础 RT60", "房间尺度会乘到此参数上", \.lateRt60Seconds, unit: "s", digits: 2)
                LabeledContent("尺度换算后 RT60（设计值）",
                               value: (draft.lateRt60Seconds * draft.erPreset.roomScale).formatted(.number.precision(.fractionLength(2))) + " s")
                DisclosureGroup("高级反射与混响", isExpanded: $showRoomDetails) {
                    numberRow("基础首组反射延迟", "实际延迟随房间尺度改变", \.earlyDelayMs, unit: "ms", digits: 1)
                    numberRow("晚混响高频阻尼", nil, \.lateDampingHz, unit: "Hz", digits: 0)
                    numberRow("瞬态保护", "0 = 关闭；1 = 最大抑制起音时的湿声发送", \.transientProtection)
                }
            }
        } header: {
            Label("房间声学", systemImage: "aqi.medium")
        } footer: {
            Text("房间预设仅改变尺度，并非真实测量房间；同尺度的重复预设已合并。关闭后不处理早期反射与晚混响，也不会改变干声 HRTF。")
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
                    ForEach(SpatialTrackerSource.allCases) { source in Text(source.title).tag(source) }
                }
                .pickerStyle(.menu)
                if draft.trackerSource == .visionCamera {
                    LabeledContent("摄像头权限", value: player.spatialCameraAuthorizationText)
                    HStack {
                        Button("请求摄像头权限") {
                            player.requestSpatialCameraPermission()
                        }
                        .disabled(dirty)
                        Button("打开系统权限设置") { player.openCameraPrivacySettings() }
                    }
                }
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
                numberRow("偏航灵敏度", nil, \.sensitivity, unit: "×", live: true)
                DisclosureGroup("高级追踪参数", isExpanded: $showTrackingDetails) {
                    numberRow("最大偏航角", nil, \.maxYawDeg, unit: "°", digits: 0, live: true)
                    numberRow("Listener 响应系数", "60 Hz 等效：0 = 冻结，1 = 不额外平滑", \.smoothing, live: true)
                    signToggle("翻转左右（yaw）", \.yawSign)
                    signToggle("翻转俯仰（pitch）", \.pitchSign)
                    signToggle("翻转侧倾（roll）", \.rollSign)
                    numberRow("One-Euro 最小截止", "越低越平稳、延迟可能越大", \.oneEuroMinCutoff, unit: "Hz", live: true)
                    numberRow("One-Euro β", nil, \.oneEuroBeta, digits: 3, live: true)
                    numberRow("One-Euro 导数截止", nil, \.oneEuroDerivativeCutoff, unit: "Hz", live: true)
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
