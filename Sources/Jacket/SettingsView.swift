import AppKit
import JacketCore
import SwiftUI

struct BasicSettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    @AppStorage("jacket.appearance.followSystem") private var followSystemAppearance = true
    @AppStorage("jacket.appearance.dark") private var darkAppearance = false
    @AppStorage("jacket.appearance.accentHex") private var accentHex = JacketTheme.defaultAccentHex
    @ViewState private var customAccentHex = JacketTheme.defaultAccentHex
    private let accentPresets = ["#FA2D48", "#FF8A34", "#FFD60A", "#34C759", "#0A84FF", "#BF5AF2", "#FF69B4"]
    /// Diagnostics only: lets the offscreen snapshot render a finished state.
    var initialResponse: FilterResponseMeasurement?
    var snapshotHeight: CGFloat? = 900
    @ViewState private var response: FilterResponseMeasurement?
    @ViewState private var isMeasuring = false
    @ViewState private var measureToken = 0
    @ViewState private var showsVerificationDetail = false

    var panel = "basic"
    private var usesAppleSRC: Bool { player.srcMode != .jacket }
    private var spec: FilterDesignSpec { player.designSpec }

    @ViewState private var referenceRate = 44_100.0
    private var referenceOutput: Double {
        player.fixed96Active ? 96_000 : referenceRate * Double(player.effectiveUpsamplingFactor)
    }
    private var referenceSpec: FilterDesignSpec {
        spec.compatibleWithConversion(inputRate: referenceRate, outputRate: referenceOutput)
    }
    private var solution: FilterDesignSolution {
        FilterDesign.solve(spec: referenceSpec.prototype, inputRate: referenceRate)
    }

    private var referenceLabel: String {
        String(format: "%.1f → %.1f", referenceRate / 1000, referenceOutput / 1000)
    }

    private var responseKey: String {
        [
            spec.designMethod.rawValue,
            spec.phaseResponse.rawValue,
            spec.interpolation.rawValue,
            String(referenceRate),
            String(spec.passbandEdgeHz),
            String(spec.stopbandAttenuationDb),
            String(spec.passbandRippleDb),
            String(referenceOutput),
            String(player.upsamplingEnabled)
        ].joined(separator: "-")
    }

    private func binding<T>(_ keyPath: WritableKeyPath<FilterDesignSpec, T>) -> Binding<T> {
        Binding(
            get: { player.designSpec[keyPath: keyPath] },
            set: { newValue in
                player.updateDesignSpec { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    var body: some View {
        Form {
            switch panel {
            case "appearance":
                appearanceSection
                accentColorSection
            case "about":
                AboutJacket()
                aboutSection
            case "src": filterSection
            case "levels": levelSection
            case "status":
                if player.liveInput.busy {
                    Section { PipelineInspector(report:player.liveInput.pipelineReport) } header: { Label("外部输入 · 实际链路",systemImage:"waveform.path") }
                } else {
                    Section { PipelineInspector(report:player.pipelineReport) } header: { Label("本地播放 · 实际链路",systemImage:"waveform.path") }
                    pipelineSection
                    preparationSection
                }
            default: deviceSection
            }
        }
        .formStyle(.grouped)
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
        .onAppear {
            customAccentHex = accentHex
            if response == nil, let initialResponse { response = initialResponse }
        }
        .task(id: responseKey + panel + String(usesAppleSRC)) {
            guard panel == "src", !usesAppleSRC else { return }
            await measure()
        }
    }

    private var appearanceSection: some View {
        Section {
            Toggle("跟随系统外观", isOn: $followSystemAppearance)
            Picker("主题", selection: $darkAppearance) {
                Text("浅色").tag(false)
                Text("深色").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(followSystemAppearance)
        } header: {
            Label("外观", systemImage: "circle.lefthalf.filled")
        } footer: {
            Text(followSystemAppearance ? "自动使用 macOS 当前的浅色或深色外观。" : "手动主题会立即应用到曲库和设置；歌词页始终保持封面取色的深色背景。")
        }
    }

    private var accentColorSection: some View {
        Section {
            HStack(spacing: 12) {
                Text("预置颜色")
                Spacer()
                ForEach(accentPresets, id: \.self) { hex in
                    Button {
                        accentHex = hex
                        customAccentHex = hex
                    } label: {
                        ZStack {
                            Circle().fill(JacketTheme.color(hex: hex))
                            if accentHex == hex {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .overlay {
                            Circle().strokeBorder(.primary.opacity(accentHex == hex ? 0.42 : 0.12), lineWidth: 1)
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("使用 \(hex)")
                    .accessibilityLabel("主题色 \(hex)")
                }
            }

            HStack(spacing: 12) {
                Text("自定义色号")
                Spacer()
                Circle()
                    .fill(JacketTheme.accent)
                    .frame(width: 18, height: 18)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 1) }
                TextField("#FA2D48", text: $customAccentHex)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 112)
                    .onChange(of: customAccentHex) { _, value in
                        if let normalized = JacketTheme.normalizedHex(value) {
                            accentHex = normalized
                        }
                    }
                    .onSubmit {
                        guard let normalized = JacketTheme.normalizedHex(customAccentHex) else { return }
                        customAccentHex = normalized
                        accentHex = normalized
                    }
            }
        } header: {
            Label("主题色", systemImage: "paintpalette")
        } footer: {
            Text(JacketTheme.normalizedHex(customAccentHex) == nil
                ? "请输入 6 位十六进制 RGB 色号，例如 #FA2D48；当前输入尚未应用。"
                : "支持 #RRGGBB 或 RRGGBB，主题色会立即保存并应用到按钮、选中状态和播放控制。")
        }
    }

    // MARK: - 升频滤波（选择与参数合并）

    private var filterSection: some View {
        Section {
            Toggle("启用升频滤波", isOn: $player.upsamplingEnabled)

            if player.upsamplingEnabled {
                Toggle("此设备优先使用 96 kHz", isOn: $player.prefersFixed96)
                    .disabled(player.selectedOutputDevice == nil)
                if player.prefersFixed96 {
                    Text(player.fixed96Available
                        ? "仅本地播放 · \(player.selectedOutputDevice?.name ?? "")。44.1 → 96 使用 320/147，48 → 96 使用 2×，96 直通。88.2、176.4、192 也转换到 96 kHz。"
                        : "设备未报告支持 96 kHz，已沿用同族策略。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !player.fixed96Active {
                Picker("输出采样率", selection: Binding(
                    get: { player.effectiveUpsamplingFactor },
                    set: { player.upsamplingFactor = $0 }
                )) {
                    Text("88.2 / 96 kHz（2×）").tag(2)
                    if usesAppleSRC || spec.supportsFourTimes { Text("176.4 / 192 kHz（4×）").tag(4) }
                }
                .pickerStyle(.menu)

                Text(usesAppleSRC || spec.supportsFourTimes
                     ? "按源时钟族整数倍升频，设备不支持目标时尝试回落到同族较低采样率。"
                     : "当前滤波器结构仅支持 2×；更换回支持 4× 的算法后恢复所选倍率偏好。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                }
                Group {
                    Picker("本地升频转换器", selection: $player.srcMode) {
                        ForEach(SRCMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }.pickerStyle(.menu)
                    Text(player.srcMode.summary)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !usesAppleSRC {
                Picker("图表参考音源", selection: $referenceRate) {
                    Text("44.1 kHz").tag(44_100.0)
                    Text("48 kHz").tag(48_000.0)
                }.pickerStyle(.segmented)
                if referenceSpec != spec {
                    Text("该转换比例不支持当前算法，图表和实际转换均使用线性相位 Kaiser。原偏好保留。")
                        .font(.caption).foregroundStyle(.orange)
                }
                parameterRow("插值算法", note: spec.interpolation.summary) {
                Picker("插值算法", selection: binding(\.interpolation)) {
                    ForEach(InterpolationAlgorithm.allCases) { algorithm in
                        Text(algorithm.rawValue).tag(algorithm)
                    }
                }
                .pickerStyle(.menu)
            }

            if spec.interpolation == .polyphaseSinc {
            parameterRow("设计方法", note: spec.designMethod.summary) {
                Picker("设计方法", selection: binding(\.designMethod)) {
                    ForEach(DesignMethod.allCases) { method in
                        Text(method.shortName).tag(method)
                    }
                }
                .pickerStyle(.menu)
            }

            parameterRow(
                "相位类型",
                note: spec.designMethod.locksPhase
                    ? "此设计固定使用线性相位"
                    : "线性相位保持恒定群延迟（脉冲可有前后振铃）；混合与最小相位重新分配前后振铃，群延迟随频率变化",
                locked: spec.designMethod.locksPhase,
                lockedValue: "Linear Phase"
            ) {
                Picker("相位类型", selection: binding(\.phaseResponse)) {
                    ForEach(PhaseResponse.allCases) { phase in
                        Text(phase.rawValue).tag(phase)
                    }
                }
                .pickerStyle(.menu)
            }

            parameterRow("通带边缘", note: "滤波器保持平坦的最高频率（1–21 kHz）") {
                HStack(spacing: 3) {
                    TextField(
                        "通带",
                        value: Binding(
                            get: { spec.passbandEdgeHz / 1000 },
                            set: { value in
                                player.updateDesignSpec { $0.passbandEdgeHz = min(21, max(1, value)) * 1000 }
                            }
                        ),
                        format: .number.precision(.fractionLength(1))
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 66)
                    Text("kHz")
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                }
            }

            parameterRow("阻带衰减", note: "阻带允许的最大残留电平（60–200 dB）") {
                HStack(spacing: 3) {
                    TextField(
                        "阻带",
                        value: Binding(
                            get: { spec.stopbandAttenuationDb },
                            set: { value in
                                player.updateDesignSpec { $0.stopbandAttenuationDb = min(200, max(60, value)) }
                            }
                        ),
                        format: .number.precision(.fractionLength(0))
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 66)
                    Text("dB")
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                }
            }

            parameterRow(
                "通带最大偏差",
                note: spec.designMethod.locksPassbandRipple
                    ? "高斯窗没有独立纹波控制，偏差由窗形与抽头决定"
                    : "相对 0 dB 的最大绝对偏差，不是峰峰值纹波",
                locked: spec.designMethod.locksPassbandRipple,
                lockedValue: "由窗形决定"
            ) {
                Picker("通带最大偏差", selection: binding(\.passbandRippleDb)) {
                    ForEach(PassbandRippleOption.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                .pickerStyle(.menu)
            }

            derivedBlock
            measurementBlock
            } else {
                Text("短插值用于对照实验；窗函数、相位、通带与阻带目标不参与其设计。")
                    .font(.caption).foregroundStyle(JacketTheme.secondaryText)
                measurementBlock
            }
            }
            }
            Button("将升频设置应用到当前曲目") { player.applyDSPSettingsToCurrentTrack() }
                .disabled(player.currentTrack == nil)
        } header: {
            Label("升频滤波", systemImage: "slider.horizontal.3")
        } footer: {
            Text("仅影响需要转换采样率的本地文件。转换器、倍率和滤波参数在下次载入时生效，点击应用可在当前位置重新准备。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func parameterRow<Content: View>(
        _ title: String,
        note: String? = nil,
        locked: Bool = false,
        lockedValue: String? = nil,
        @ViewBuilder control: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12))
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(JacketTheme.accentWarm)
                    }
                }
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if locked, let lockedValue {
                Text(lockedValue)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 200, alignment: .trailing)
            } else {
                control()
                    .labelsHidden()
                    .disabled(locked)
                    .frame(width: 200, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
        .opacity(locked ? 0.66 : 1)
    }

    // MARK: - 自动求解（只读）

    private var derivedBlock: some View {
        let spec = referenceSpec
        let taps = response?.tapsPerPhase ?? solution.tapsPerPhase
        let groupDelayMs = response?.groupDelayMs(at: 1000) ?? solution.groupDelayMs
        let windowName = spec.designMethod == .equiripple ? "优化方式" : "Kaiser β"
        let windowValue: String
        let windowDetail: String
        switch spec.designMethod {
        case .equiripple:
            windowValue = "IRLS"
            windowDetail = "Lawson 迭代"
        case .gaussian:
            windowValue = "—"
            windowDetail = "高斯窗不适用"
        default:
            windowValue = String(format: "%.2f", solution.kaiserBeta)
            windowDetail = "窗形参数"
        }
        return VStack(alignment: .leading, spacing: 8) {
            sectionDivider("自动求解 · 参考音源")
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: 3),
                alignment: .leading,
                spacing: 8
            ) {
                derivedCell(
                    "阻带起点",
                    String(format: "%.2f kHz", solution.stopbandEdgeHz / 1000),
                    spec.designMethod.derivesSymmetricStopband ? "Fin − fp" : "Fin / 2"
                )
                derivedCell(
                    "过渡带宽",
                    String(format: "%.2f kHz", solution.transitionWidthHz / 1000),
                    "fs − fp"
                )
                derivedCell(
                    "FIR 抽头",
                    "\(taps)",
                    response == nil ? "每相 · 预估" : "每相 · 实测"
                )
                derivedCell(windowName, windowValue, windowDetail)
                derivedCell(
                    "内核群延迟 · 1 kHz",
                    String(format: "%.2f ms", groupDelayMs),
                    spec.phaseResponse == .linear ? "线性相位" : "随频率变化"
                )
                derivedCell(
                    "过采样倍率",
                    player.fixed96Active && referenceRate == 44_100 ? "320/147" : "\(Int(referenceOutput/referenceRate))×",
                    player.fixed96Active && referenceRate == 44_100 ? "320 相 · 抽取 147" : "多相 \(Int(referenceOutput/referenceRate)) 相"
                )
            }
        }
        .padding(.top, 6)
    }

    private func derivedCell(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 实测

    private var measurementBlock: some View {
        let spec = referenceSpec
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionDivider("实测 · \(referenceLabel) kHz（参考设计）")
                if isMeasuring {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                }
                if let response, !isMeasuring, spec.interpolation == .polyphaseSinc {
                    let outcome = verdict(for: response)
                    StatusPill(tone: outcome.tone, text: outcome.text)
                }
            }

            if let response {
                HStack(spacing: 8) {
                    ResponseMetric(
                        title: "通带最大偏差",
                        value: formatDeviation(response.passbandMaxDeviationDb),
                        unit: "dB",
                        target: spec.interpolation == .polyphaseSinc && !spec.designMethod.locksPassbandRipple ? String(format: "≤ %.3f", spec.passbandRippleDb) : "参考值",
                        passed: spec.interpolation != .polyphaseSinc || spec.designMethod.locksPassbandRipple || response.passbandMaxDeviationDb <= spec.passbandRippleDb + 1e-10
                    )
                    ResponseMetric(
                        title: "通带峰峰值",
                        value: formatDeviation(response.passbandPeakToPeakDb),
                        unit: "dB",
                        target: "参考值",
                        passed: true
                    )
                    ResponseMetric(
                        title: "阻带最差",
                        value: String(format: "%.0f", response.worstStopbandDb),
                        unit: "dB",
                        target: spec.interpolation == .polyphaseSinc ? String(format: "≤ -%.0f", spec.stopbandAttenuationDb) : "参考值",
                        passed: spec.interpolation != .polyphaseSinc || response.worstStopbandDb <= -spec.stopbandAttenuationDb
                    )
                    ResponseMetric(
                        title: "实测抽头",
                        value: "\(response.tapsPerPhase)",
                        unit: "/phase",
                        target: "参考内核",
                        passed: true
                    )
                }
                FilterResponseView(measurement: response, spec: spec)
                    .opacity(isMeasuring ? 0.35 : 1)
                    .overlay(alignment: .center) {
                        if isMeasuring {
                            Text("按新参数重新计算…")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(JacketTheme.secondaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: Capsule())
                        }
                    }
            } else {
                HStack(spacing: 8) {
                    if isMeasuring { ProgressView().controlSize(.small) }
                    Text(isMeasuring ? "正在计算参考内核响应…" : "当前参考设计未通过校验，请调整通带或阻带参数")
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
        }
        .padding(.top, 8)
    }

    private func verdict(for measurement: FilterResponseMeasurement) -> (tone: VerdictTone, text: String) {
        guard measurement.meets(spec) else { return (.fail, "未达标，无法用于播放") }
        return (.ok, "已通过频响校验")
    }

    /// Ripple values are often far below 1e-5 dB; printing 0.00000 would look
    /// like a missing measurement, so switch to a smaller unit instead.
    private func formatDeviation(_ value: Double) -> String {
        if value >= 1e-4 { return String(format: "%.5f", value) }
        if value >= 1e-6 { return String(format: "%.6f", value) }
        return "< 0.000001"
    }

    private func sectionDivider(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
        }
    }

    // MARK: - 音频管线

    private var pipelineSection: some View {
        Section {
            LabeledContent("当前设置预期路径") {
                Text(pipelineDescription)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.accent)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("预计中间精度") {
                Text(player.usesDirectFloatPath ? "无 FP64 中间级" : "Float64 · FIR 累加 / 电平计算")
                    .font(.system(size: 10, design: .monospaced))
            }
            LabeledContent("设备量化") {
                Text(player.outputDevice.isFloat32
                     ? "32-bit Float · 不抖动"
                     : "\(player.outputDevice.physicalFormatName) · 不抖动 / 不噪声整形")
                    .font(.system(size: 10, design: .monospaced))
            }
            LabeledContent("预计准备策略") {
                Text(PlaybackPlan(player.spatialSettings,peakProtection:player.peakProtection,normalization:player.normalizationEnabled).summary)
                    .font(.system(size: 10, design: .monospaced))
            }
            if player.upsamplingEnabled, !usesAppleSRC, let response {
                LabeledContent("参考设计内核") {
                    Text("\(referenceSpec.interpolation == .polyphaseSinc ? referenceSpec.designMethod.shortName : referenceSpec.interpolation.rawValue) · \(response.tapsPerPhase) taps/phase")
                        .font(.system(size: 10, design: .monospaced))
                }
            }
        } header: {
            Label("音频管线", systemImage: "waveform.path")
        }
    }

    private var preparationSection: some View {
        Section {
            if !player.preparationStage.isEmpty {
                Label(player.preparationStage, systemImage:"waveform")
                if player.preparedFraction > 0 { ProgressView(value:player.preparedFraction) }
            }
            Text(player.appliedPathDetails).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            LabeledContent("首批可播放",value:player.firstReadyMs.map { String(format:"%.2f 秒",$0/1000) } ?? "—")
            LabeledContent("整曲准备完成",value:player.lastPreparationMs.map { String(format:"%.2f 秒",$0/1000) } ?? "—")
            if !player.guidanceStatus.isEmpty { Text(player.guidanceStatus).font(.caption) }
        } header: {
            Label("本地曲目准备",systemImage:"timer")
        } footer: {
            Text("计时从载入本地曲目开始，包含设备准备和 Apple 分析。首批可播放指已交给播放引擎，不含设备实际出声延迟。")
        }
    }

    private var pipelineDescription: String {
        if player.previewingExport { return "已渲染 WAV → 同率 Float32 → 输出" }
        if player.usesDirectFloatPath {
            return "解码 → Float32 → 32-bit Float 输出"
        }
        var parts = ["解码 Float32"]
        if player.upsamplingEnabled {
            let ratio = player.fixed96Active ? "96 kHz" : "\(player.effectiveUpsamplingFactor)×"
            parts.append(ratio + " " + (usesAppleSRC ? player.srcMode.title : (spec.interpolation == .polyphaseSinc ? "多相 FIR" : spec.interpolation.rawValue)))
        }
        if player.normalizationEnabled { parts.append("仅向下归一化") }
        if player.peakProtection && player.canUsePeakHeadroom { parts.append("输出余量") }
        parts.append("Float32")
        if player.spatialSettings.enabled {
            parts.append(player.spatialSettings.signalPath)
        }
        parts.append(player.spatialSettings.enabled && player.spatialSettings.usesPhase ? "系统默认输出" : "Core Audio")
        return parts.joined(separator: " → ")
    }

    // MARK: - 数字电平管理

    private var levelSection: some View {
        Section {
            HStack {
                Toggle("整曲峰值余量", isOn: Binding(
                    get: { player.peakProtection },
                    set: { player.peakProtection = $0 }
                ))
                Text("可选静态衰减")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                let customLimiter = player.customRendererLabel(for:player.spatialSettings) != nil && player.spatialSettings.outputLimiter
                let staticProtection = player.peakProtection || player.normalizationEnabled
                Text(staticProtection ? "峰值目标（估算真峰值）" : "峰值目标（采样峰值）")
                Spacer()
                TextField(
                    "天花板",
                    value: Binding(
                        get: { player.ceilingDb },
                        set: { player.ceilingDb = min(-0.1, max(-6, $0)) }
                    ),
                    format: .number.precision(.fractionLength(1))
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 62)
                .disabled(!staticProtection && !customLimiter)
                Text(staticProtection ? "dBTP" : "dBFS")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
            }

            Toggle("整曲响度衰减（不提升安静曲目）", isOn: $player.normalizationEnabled)
            HStack {
                Text("目标响度（仅衰减）")
                Spacer()
                TextField(
                    "目标响度",
                    value: Binding(
                        get: { player.normalizationTargetLufs },
                        set: { player.normalizationTargetLufs = min(-6, max(-30, $0)) }
                    ),
                    format: .number.precision(.fractionLength(1))
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 62)
                .disabled(!player.normalizationEnabled)
                Text("LUFS")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            Text("普通路径的「峰值目标」用于干声及空间声源余量；自定义双耳路径的峰值上限只在实际卷积后检查，前级仅保留所选响度衰减。分块分析仍可使用；开启整曲峰值余量时等待整曲空间峰值检查，只有响度衰减时可先测量再渐进起播。Apple 渲染后的峰值仍可能超过目标，其 Peak Limiter 使用自身默认阈值。自定义 HRIR / BRIR 使用此目标进行卷积后估算真峰值保护及可选联动采样峰值限幅。参数随下次载入或点击应用生效。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("将电平设置应用到当前曲目") { player.applyDSPSettingsToCurrentTrack() }
                .disabled(player.currentTrack == nil)
            if let b = player.binauralPostProcessing {
                LabeledContent("自定义双耳静态衰减",value:formatDecibels(b.staticGainDb) + " dB")
                LabeledContent("联动限幅最大衰减",value:formatDecibels(b.minimumLimiterGainDb) + " dB")
                LabeledContent("双耳 PCM 峰值",value:formatDecibels(b.analysis.samplePeakDb) + " dBFS")
                LabeledContent("双耳估算真峰值",value:formatDecibels(b.analysis.truePeakDb) + " dBTP")
                LabeledContent("双耳响度",value:formatDecibels(b.analysis.loudnessLufs) + " LUFS")
            }
            if let analysis = player.analysis {
                Text("空间化前干声测量").font(.caption.weight(.medium))
                LabeledContent("Sample Peak") {
                    Text(formatDecibels(analysis.samplePeakDb) + " dBFS")
                        .font(.system(size: 10, design: .monospaced))
                }
                LabeledContent("True Peak（估算）") {
                    Text(formatDecibels(analysis.truePeakDb) + " dBTP")
                        .font(.system(size: 10, design: .monospaced))
                }
                LabeledContent("Integrated Loudness") {
                    Text(formatDecibels(analysis.loudnessLufs) + " LUFS")
                        .font(.system(size: 10, design: .monospaced))
                }
                LabeledContent("已应用增益") {
                    Text(String(format: "%.2f dB", analysis.gainAppliedDb))
                        .font(.system(size: 10, design: .monospaced))
                }
            }
        } header: {
            Label("数字电平管理", systemImage: "shield.lefthalf.filled")
        }
    }

    // MARK: - 输出设备

    private var deviceSection: some View {
        Section {
            HStack(spacing: 8) {
                Picker("本地播放设备", selection: Binding(
                    get: { player.selectedOutputUID ?? "" },
                    set: { if !$0.isEmpty { player.selectOutputDevice(uid: $0) } }
                )) {
                    ForEach(player.availableOutputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .pickerStyle(.menu)
                Button {
                    player.refreshAvailableOutputDevices()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 10))
                }
            }

            Toggle("独占输出（Hog Mode）", isOn: $player.hogModeEnabled)
                .disabled(player.usesSystemPhaseOutput)
            if player.usesSystemPhaseOutput { Text("PHASE 实际使用系统默认输出，设备选择仅保存为 Apple HRTF 路径偏好；Jacket 音量为软件衰减。").font(.caption).foregroundStyle(.secondary) }

            LabeledContent("设备最高支持采样率") {
                Text(player.deviceMaximumRateSummary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            LabeledContent("物理输出格式") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(player.outputDevice.isFloat32 ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(player.outputDevice.physicalFormatName)
                        .font(.system(size: 11, design: .monospaced))
                    if player.usesNativeFloatOutput {
                        Text("内置固定")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("验证输出链路") { player.verifyOutputPath() }
                Spacer(minLength: 8)
                if let report = player.outputVerification {
                    Label(
                        report.passed ? "通过" : "未通过",
                        systemImage: report.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(report.passed ? .green : .orange)
                    Button {
                        showsVerificationDetail = true
                    } label: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(JacketTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("查看完整链路")
                    .popover(isPresented: $showsVerificationDetail, arrowEdge: .leading) {
                        verificationDetail(report)
                    }
                } else {
                    Text("未验证")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("音频 MIDI 设置") {
                    let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                Spacer()
            }

            if let message = player.outputConfigurationMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
            if player.hasActiveEngineRate, player.upsamplingEnabled, !player.deviceRateMatchesEngine {
                Text("升频已启用，但设备采样率不是引擎渲染的 \(player.engineRateSummary)。请在“音频 MIDI 设置”中切换设备采样率。")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
        } header: {
            Label("输出设备", systemImage: "headphones")
        } footer: {
            Text("Jacket 通过 AUHAL 锁定所选设备，不跟随 macOS 系统默认输出切换。内置端点固定 32-bit Float 输出。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func verificationDetail(_ report: OutputVerificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("输出链路 · \(report.deviceName)")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(report.timestamp, style: .time)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            ForEach(report.items) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(item.passed ? .green : .orange)
                        .font(.system(size: 11))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label)
                            .font(.system(size: 11, weight: .medium))
                        Text(item.detail)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(JacketTheme.secondaryText)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    // MARK: - 说明

    private var aboutSection: some View {
        Section {
            Text("启用任一 DSP 阶段时峰值监测随流运行；dBTP 为四相窗化 sinc FIR 估算，LUFS 按 ITU-R BS.1770-4 作 K 加权、400 ms 分块 75% 重叠与双门限积分。内置端点在全部 DSP 关闭时走 Float32 直通，不再做 Float64 中间转换。等波纹设计用迭代重加权最小二乘求解 Chebyshev 目标；混合/最小相位由实倒谱法生成，有限长 FIR 无法保持线性相位的深阻带零点，因此其实测阻带会低于标称值，图表如实显示。")
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
                .lineSpacing(3)
        }
    }

    // MARK: - 测量

    private func measure() async {
        measureToken += 1
        let token = measureToken
        guard player.upsamplingEnabled else { response = nil; isMeasuring = false; return }
        isMeasuring = true
        response = nil
        let spec = referenceSpec
        let inputRate = referenceRate
        let rate = referenceOutput
        // Debounce typing and selection changes before starting numerical work.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, token == measureToken else { return }
        let measured = await Task.detached(priority: .userInitiated) { () -> FilterResponseMeasurement? in
            FilterDesign.verifiedKernel(
                inputRate: inputRate,
                outputRate: rate,
                spec: spec
            ).measurement
        }.value
        guard !Task.isCancelled, token == measureToken else { return }
        response = measured
        isMeasuring = false
    }
}

// MARK: - 局部组件

enum VerdictTone {
    case ok
    case warn
    case fail

    var color: Color {
        switch self {
        case .ok: return .green
        case .warn: return .orange
        case .fail: return JacketTheme.accentWarm
        }
    }

    var icon: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "checkmark.circle"
        case .fail: return "exclamationmark.triangle.fill"
        }
    }
}

private struct StatusPill: View {
    let tone: VerdictTone
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tone.icon)
                .font(.system(size: 8, weight: .semibold))
            Text(text)
                .font(.system(size: 9, weight: .medium))
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tone.color.opacity(0.12), in: Capsule())
    }
}

private struct ResponseMetric: View {
    let title: String
    let value: String
    let unit: String
    let target: String
    let passed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                Text(unit)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(passed ? Color.primary.opacity(0.92) : JacketTheme.accentWarm)
            Text(target)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
        }
    }
}


let jacketSettingsPageKey = "jacket.settings.page"

private struct SettingsPage: Identifiable {
    let id, name, symbol, group, terms: String
    init(_ id:String,_ name:String,_ symbol:String,_ group:String,_ terms:String) {
        self.id=id; self.name=name; self.symbol=symbol; self.group=group; self.terms=terms
    }
    static let groups = ["播放","声音处理","测量与诊断","应用"]
    static let all:[Self] = [
        .init("basic","输出设备","headphones","播放","耳机 DAC 独占 hog 硬件 音量 采样率"),
        .init("live","外部输入","arrow.left.arrow.right","播放","实时 进程 Tap BlackHole IINA 缓冲 时钟"),
        .init("presets","参数预设","bookmark","声音处理","保存 搭配 导入 导出 备份"),
        .init("src","升频与滤波","waveform","声音处理","采样率 SRC Kaiser Apple 相位 FIR 窗 频响"),
        .init("advanced","空间音频","cube.transparent","声音处理",""),
        .init("levels","电平与响度","slider.horizontal.3","声音处理","LUFS 峰值 音量 归一化 余量"),
        .init("probe","空间探针","scope","测量与诊断","HRTF 扫描 ITD ILD IACC 头向 yaw 标定 频响 房间 声像 脉冲 链路检查 报告 JSON"),
        .init("status","播放诊断","waveform.path.ecg","测量与诊断","链路 管线 耗时 准备 实时 JSON"),
        .init("appearance","外观","paintpalette","应用","主题 深色 浅色 颜色"),
        .init("about","关于 Jacket","info.circle","应用","检查 更新 版本 GitHub")
    ]
    func matches(_ query: String) -> Bool {
        if id == "advanced", SpatialSettingsPanel.matching(query) != nil { return true }
        let index = [name,group,terms].joined(separator:" ")
        return query.split(whereSeparator:\.isWhitespace).allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    var initialResponse: FilterResponseMeasurement?
    var snapshotHeight: CGFloat?
    @AppStorage(jacketSettingsPageKey) private var page: String = "basic"
    @ViewState private var draftPending=false
    private var current:SettingsPage { SettingsPage.all.first { $0.id==page } ?? SettingsPage.all[0] }

    @StateObject private var probe = SpatialProbeSession()
    @ViewState private var query = ""
    @ViewState private var requestedPanel: SpatialSettingsPanel?
    private func selectPage(_ id:String) {
        if id == "advanced", !query.isEmpty { requestedPanel = SpatialSettingsPanel.matching(query) }
        if id == "probe", !probe.running, !query.isEmpty {
            let text = query.lowercased()
            if ["标定","房间","声像"].contains(where:text.contains) { probe.tab = .grid }
            else if ["检查","脉冲"].contains(where:text.contains) { probe.tab = .audit }
            else { probe.tab = .direction }
        }
        page = id
        searching = false
        query = ""
    }
    @FocusState private var searching: Bool
    private var filtered:[SettingsPage] { SettingsPage.all.filter { $0.matches(query) } }
    private var navigation:some View {
        VStack(spacing: 0) {
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索设置", text:$query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit {
                        if let first = filtered.first { selectPage(first.id) }
                    }
                    .onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .padding(7).background(.quaternary,in:RoundedRectangle(cornerRadius:7))
            .padding(.horizontal,12).frame(height:48)
            if filtered.isEmpty {
                Text("没有匹配的设置").font(.callout).foregroundStyle(.secondary).padding(.top,18)
                Spacer()
            } else {
                List(selection:Binding<String?>(get:{current.id},set:{ if let id=$0 { selectPage(id) } })) {
                    ForEach(SettingsPage.groups,id:\.self) { group in
                        let items = filtered.filter{$0.group==group}
                        if !items.isEmpty {
                            Section(group) {
                                ForEach(items) { item in
                                    HStack {
                                        Label {
                                            if item.id == "advanced", let hit = SpatialSettingsPanel.matching(query) {
                                                Text("空间 · " + hit.rawValue).lineLimit(1)
                                            } else { Text(item.name) }
                                        } icon: { Image(systemName:item.symbol) }
                                        if item.id=="advanced" && draftPending {
                                            Spacer()
                                            Circle().fill(JacketTheme.accentWarm).frame(width:6,height:6).help("有未应用的更改")
                                        }
                                        if item.id=="probe" && probe.running {
                                            Spacer()
                                            ProgressView().controlSize(.mini)
                                        }
                                    }.padding(.vertical,2).tag(item.id)
                                }
                            }
                        }
                    }
                }.listStyle(.sidebar)
            }
        }.frame(width:176)
    }
    var body:some View {
        let height = snapshotHeight ?? min(760,max(465,(NSScreen.main?.visibleFrame.height ?? 860)-108))
        let spatial = current.id == "advanced" || current.id == "probe"
        HStack(spacing:0) {
            navigation
            Divider()
            VStack(spacing:0) {
                HStack {
                    Text(current.name).font(.title3.weight(.semibold))
                    Spacer()
                    if current.id == "advanced" {
                        Button { page = "probe" } label: { Label("空间探针",systemImage:"scope") }.controlSize(.small)
                    } else if current.id == "probe" {
                        Button(draftPending ? "查看空间草稿" : "空间音频") { page = "advanced" }.controlSize(.small)
                    } else if draftPending {
                        Button("查看空间草稿") { page="advanced" }.controlSize(.small)
                    }
                }.frame(height:48).padding(.horizontal,20)
                Divider()
                ZStack {
                    SpatialSettingsView(snapshotHeight:height-49, draftPending:$draftPending, page:$page, probeSession:probe,requestedPanel:$requestedPanel)
                        .opacity(spatial ? 1:0).allowsHitTesting(spatial)
                        .disabled(!spatial).accessibilityHidden(!spatial)
                    if current.id=="live" {
                        LiveInputView(session:player.liveInput,draftPending:draftPending)
                    } else if current.id=="presets" {
                        ListeningPresetView(session:player.liveInput,draftPending:$draftPending)
                    } else if !spatial {
                        BasicSettingsView(initialResponse:initialResponse,snapshotHeight:height-49,panel:current.id)
                            .id(current.id)
                    }
                }.frame(width:640,height:height-49)
            }
        }
        .frame(width:817,height:height)
        .tint(JacketTheme.accent)
    }
}
