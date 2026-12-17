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

    private var spec: FilterDesignSpec { player.designSpec }

    private var solution: FilterDesignSolution {
        FilterDesign.solve(spec: spec, inputRate: 44_100)
    }

    private var responseKey: String {
        [
            spec.designMethod.rawValue,
            spec.phaseResponse.rawValue,
            spec.interpolation.rawValue,
            String(spec.passbandEdgeHz),
            String(spec.stopbandAttenuationDb),
            String(spec.passbandRippleDb)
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
            appearanceSection
            accentColorSection
            deviceSection
            filterSection
            levelSection
            pipelineSection
            aboutSection
        }
        .formStyle(.grouped)
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
        .onAppear {
            customAccentHex = accentHex
            if response == nil, let initialResponse { response = initialResponse }
        }
        .task(id: responseKey) {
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
                Picker("输出采样率", selection: Binding(
                    get: { player.upsamplingFactor },
                    set: { player.upsamplingFactor = $0 }
                )) {
                    Text("88.2 / 96 kHz（2×）").tag(2)
                    Text("176.4 / 192 kHz（4×）").tag(4)
                }
                .pickerStyle(.menu)

                Text("始终按源时钟族做整数倍升频：44.1→88.2/176.4、48→96/192 kHz；设备不支持时自动回落到可用速率。")
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.tertiaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)

                parameterRow("插值算法", note: spec.interpolation.summary) {
                Picker("插值算法", selection: binding(\.interpolation)) {
                    ForEach(InterpolationAlgorithm.allCases) { algorithm in
                        Text(algorithm.rawValue).tag(algorithm)
                    }
                }
                .pickerStyle(.menu)
            }

            parameterRow("设计方法", note: spec.designMethod.summary) {
                Picker("设计方法", selection: binding(\.designMethod)) {
                    ForEach(DesignMethod.allCases) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .pickerStyle(.menu)
            }

            parameterRow(
                "相位类型",
                note: spec.designMethod.locksPhase
                    ? "半带结构要求线性相位，因此固定"
                    : "线性相位无前振铃；混合/最小相位把能量前移，代价是深阻带零点",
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
            }
        } header: {
            Label("升频滤波", systemImage: "slider.horizontal.3")
        } footer: {
            Text("设计方法、相位、通带与阻带共同决定内核；β、抽头数与群延迟由程序求解，并用实际系数复核。带锁的项由所选方法决定，不能单独修改。选择在下一首载入时生效。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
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
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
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
        let taps = response?.tapsPerPhase ?? solution.tapsPerPhase
        let groupDelayMs = response == nil
            ? solution.groupDelayMs
            : (Double(taps - 1) / 2) / 44_100 * 1000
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
            sectionDivider("自动求解 · 按 44.1 kHz 源")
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
                    "群延迟",
                    String(format: "%.2f ms", groupDelayMs),
                    spec.phaseResponse == .linear ? "线性相位" : "随频率变化"
                )
                derivedCell(
                    "过采样倍率",
                    spec.designMethod == .halfband ? "2×（半带）" : "2×",
                    "多相 2 相"
                )
            }
        }
        .padding(.top, 6)
    }

    private func derivedCell(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
            Text(detail)
                .font(.system(size: 8))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    // MARK: - 实测

    private var measurementBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionDivider("实测 · 按实际系数 · 44.1→88.2 kHz")
                if isMeasuring {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                }
                if let response, !isMeasuring {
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
                        target: String(format: "≤ %.3f", spec.passbandRippleDb),
                        passed: response.passbandMaxDeviationDb <= spec.passbandRippleDb + 0.001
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
                        target: String(format: "≤ -%.0f", spec.stopbandAttenuationDb),
                        passed: response.worstStopbandDb <= -spec.stopbandAttenuationDb + 0.001
                    )
                    ResponseMetric(
                        title: "实测抽头",
                        value: "\(response.tapsPerPhase)",
                        unit: "/phase",
                        target: "实际使用",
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
                    ProgressView().controlSize(.small)
                    Text("正在用播放实际使用的系数绘制响应…")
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
        let passTarget = spec.passbandRippleDb
        let stopTarget = -spec.stopbandAttenuationDb
        let passOK = measurement.passbandMaxDeviationDb <= passTarget + 0.001
        let stopOK = measurement.worstStopbandDb <= stopTarget + 0.001
        let passNear = measurement.passbandMaxDeviationDb <= passTarget + 1.0
        let stopNear = measurement.worstStopbandDb <= stopTarget + 1.0

        if passOK && stopOK {
            return (.ok, "通带与阻带均达标")
        }
        if passNear && stopNear {
            var gaps: [String] = []
            if !passOK {
                gaps.append(String(format: "通带差 %.2f dB", measurement.passbandMaxDeviationDb - passTarget))
            }
            if !stopOK {
                gaps.append(String(format: "阻带差 %.1f dB", measurement.worstStopbandDb - stopTarget))
            }
            return (.warn, "设计容差内 · " + gaps.joined(separator: " · "))
        }
        let reason = spec.phaseResponse == .linear ? "抽头不足" : "相位整形取舍"
        return (.fail, "未达标 · \(reason)")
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
                .foregroundStyle(JacketTheme.tertiaryText)
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
        }
    }

    // MARK: - 音频管线

    private var pipelineSection: some View {
        Section {
            LabeledContent("当前路径") {
                Text(pipelineDescription)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.accent)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("中间精度") {
                Text(player.usesDirectFloatPath ? "无 FP64 中间级" : "Float64 · FIR 累加 / 电平计算")
                    .font(.system(size: 10, design: .monospaced))
            }
            LabeledContent("设备量化") {
                Text(player.outputDevice.isFloat32
                     ? "32-bit Float · 不抖动"
                     : "\(player.outputDevice.physicalFormatName) · 不抖动 / 不噪声整形")
                    .font(.system(size: 10, design: .monospaced))
            }
            LabeledContent("内存策略") {
                Text("分块流式解码与滤波 · 只保留最终 Float32 缓冲")
                    .font(.system(size: 10, design: .monospaced))
            }
            if let response {
                LabeledContent("当前内核") {
                    Text("\(spec.designMethod.shortName) · \(spec.phaseResponse.rawValue) · \(response.tapsPerPhase) taps/phase")
                        .font(.system(size: 10, design: .monospaced))
                }
            }
        } header: {
            Label("音频管线", systemImage: "waveform.path")
        }
    }

    private var pipelineDescription: String {
        if player.usesDirectFloatPath {
            return "解码 → Float32 → 32-bit Float 输出"
        }
        var parts = ["解码 → Float64"]
        if player.upsamplingEnabled { parts.append("\(player.upsamplingFactor)× 多相 FIR") }
        if player.normalizationEnabled { parts.append("响度归一化") }
        if player.peakProtection && player.canUsePeakHeadroom { parts.append("输出余量") }
        parts.append("唯一一次 Float32 → AUHAL")
        return parts.joined(separator: " → ")
    }

    // MARK: - 数字电平管理

    private var levelSection: some View {
        Section {
            HStack {
                Toggle("输出余量衰减", isOn: Binding(
                    get: { player.peakProtection && player.canUsePeakHeadroom },
                    set: { player.peakProtection = $0 }
                ))
                .disabled(!player.canUsePeakHeadroom)
                if !player.canUsePeakHeadroom {
                    Text("内置输出固定 32-bit Float，无需此项")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                }
            }

            HStack {
                Text("输出天花板")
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
                .disabled(!player.canUsePeakHeadroom || !player.peakProtection)
                Text("dBTP")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
            }

            Toggle("音量归一化", isOn: $player.normalizationEnabled)
            HStack {
                Text("目标响度")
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
            Text("按整曲 ITU-R BS.1770-4 积分响度在 Float64 域施加一次静态增益，再作唯一的 Float32 转换；增益受输出天花板约束，不插入压缩器或 Limiter。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)

            if let analysis = player.analysis {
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
                Picker("当前输出选择", selection: Binding(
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
                    Label("刷新输出设备列表", systemImage: "arrow.clockwise")
                        .font(.system(size: 10))
                }
            }

            Toggle("Hog Mode 独占输出", isOn: $player.hogModeEnabled)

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
                            .font(.system(size: 8))
                            .foregroundStyle(JacketTheme.tertiaryText)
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
                        .foregroundStyle(JacketTheme.tertiaryText)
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
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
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
            Text("启用任一 DSP 阶段时峰值监测随流运行；dBTP 为 4 倍线性插值估算，LUFS 按 ITU-R BS.1770-4 作 K 加权、400 ms 分块 75% 重叠与双门限积分。内置端点在全部 DSP 关闭时走 Float32 直通，不再做 Float64 中间转换。等波纹设计用迭代重加权最小二乘求解 Chebyshev 目标；混合/最小相位由实倒谱法生成，有限长 FIR 无法保持线性相位的深阻带零点，因此其实测阻带会低于标称值，图表如实显示。")
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
                .lineSpacing(3)
        }
    }

    // MARK: - 测量

    private func measure() async {
        measureToken += 1
        let token = measureToken
        isMeasuring = true
        let spec = player.designSpec
        let measured = await Task.detached(priority: .userInitiated) { () -> FilterResponseMeasurement? in
            FilterDesign.verifiedKernel(
                inputRate: 44_100,
                outputRate: 88_200,
                spec: spec
            ).measurement
        }.value
        guard token == measureToken else { return }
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
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                Text(unit)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(JacketTheme.tertiaryText)
            }
            .foregroundStyle(passed ? Color.primary.opacity(0.92) : JacketTheme.accentWarm)
            Text(target)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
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

/// 设置窗口入口：按侧栏的「基础 / 高级」切换页面。
struct SettingsView: View {
    var initialResponse: FilterResponseMeasurement?
    var snapshotHeight: CGFloat? = 900
    @AppStorage(jacketSettingsPageKey) private var page: String = "basic"

    var body: some View {
        Group {
            if page == "advanced" {
                SpatialSettingsView(snapshotHeight: snapshotHeight)
            } else {
                BasicSettingsView(initialResponse: initialResponse, snapshotHeight: snapshotHeight)
            }
        }
        .tint(JacketTheme.accent)
    }
}
