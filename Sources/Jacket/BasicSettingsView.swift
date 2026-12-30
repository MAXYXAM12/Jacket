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

    var initialResponse: FilterResponseMeasurement?
    var snapshotHeight: CGFloat? = nil
    var panel = "output"
    var navRequest: NavAnchorRequest? = nil
    var navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })

    @ViewState private var response: FilterResponseMeasurement?
    @ViewState private var isMeasuring = false
    @ViewState private var measureToken = 0
    @ViewState private var showsVerificationDetail = false
    @ViewState private var referenceRate = 44_100.0
    @ViewState private var highlightedAnchorID: String?
    @ViewState private var anchorTask: Task<Void, Never>?

    private var canonicalPanel: String {
        switch panel {
        case "basic", "levels": return "output"
        default: return panel
        }
    }
    private var usesAppleSRC: Bool { player.srcMode != .jacket }
    private var rateControlsOverridden: Bool {
        player.upsamplingRateMode != .familyFactor || player.spatialRateCapAppliesToDevice
    }
    private var rateOverrideCaption: String? {
        if player.spatialRateCapAppliesToDevice {
            return "当前为外置设备且已开启空间音频：按 HRTF HQ 策略最高 2× 升频，固定 96k 与 4× 偏好暂被策略接管（偏好保留，关空间或切策略即恢复）。"
        }
        if player.upsamplingRateMode != .familyFactor {
            return "当前已选择按设备最高采样率输出，固定 96 kHz 与 2×/4× 倍率选择暂不参与计算（偏好保留）。"
        }
        return nil
    }
    private var spec: FilterDesignSpec { player.filterSpecForEditing(sourceRate: referenceRate) }
    private var referenceOutput: Double {
        if player.upsamplingRateMode != .familyFactor || player.spatialRateCapAppliesToDevice {
            return player.policyTargetRatePreview(sourceRate: referenceRate)
        }
        return player.fixed96Active ? 96_000 : referenceRate * Double(player.effectiveUpsamplingFactor)
    }
    private var referenceSpec: FilterDesignSpec {
        UpsamplingDevicePolicy.jacketKernelSpec(base: spec, sourceRate: referenceRate, targetRate: referenceOutput)
    }
    private var solution: FilterDesignSolution {
        FilterDesign.solve(spec: referenceSpec.prototype, inputRate: referenceRate)
    }
    private var referenceLabel: String {
        String(format: "%.1f → %.1f", referenceRate / 1000, referenceOutput / 1000)
    }
    private var rateRatioParts: (up: Int, down: Int) {
        let inR = max(1, Int(referenceRate.rounded()))
        let outR = max(1, Int(referenceOutput.rounded()))
        var a = max(inR, outR), b = min(inR, outR)
        while b > 0 { let r = a % b; a = b; b = r }
        let g = max(1, a)
        return (outR / g, inR / g)
    }
    private var rateRatioTitle: String {
        let r = rateRatioParts
        return r.down == 1 ? "\(r.up)×" : "\(r.up)/\(r.down)"
    }
    private var rateRatioDetail: String {
        let r = rateRatioParts
        return r.down == 1 ? "整数倍多相 · \(r.up) 相" : "有理多相 · \(r.up) 相抽取 \(r.down)"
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
            String(player.upsamplingEnabled),
            String(player.perFamilyFilterEnabled),
            String(player.upsamplingRateMode.rawValue)
        ].joined(separator: "-")
    }

    init(
        initialResponse: FilterResponseMeasurement? = nil,
        snapshotHeight: CGFloat? = nil,
        panel: String = "output",
        navRequest: NavAnchorRequest? = nil,
        navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })
    ) {
        self.initialResponse = initialResponse
        self.snapshotHeight = snapshotHeight
        self.panel = panel
        self.navRequest = navRequest
        self.navigator = navigator
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SettingsLazyStack(alignment: .leading, spacing: 14) {
                    switch canonicalPanel {
                    case "appearance":
                        appearanceCard
                        accentColorCard
                    case "about":
                        aboutCard
                        aboutNotesCard
                    case "src":
                        srcPresetSection
                        filterCard
                        srcApplyCard
                    case "status":
                        statusCards
                    default:
                        gainStageOverviewCard
                        deviceCard
                        levelsCard
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: 1120, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .onAppear { applyAnchor(navRequest, proxy: proxy) }
            .onChange(of: navRequest?.id) { _, _ in applyAnchor(navRequest, proxy: proxy) }
        }
        .tint(JacketTheme.accent)
        .onAppear {
            customAccentHex = accentHex
            if response == nil, let initialResponse { response = initialResponse }
        }
        .task(id: responseKey + canonicalPanel + String(usesAppleSRC)) {
            guard canonicalPanel == "src", !usesAppleSRC else { return }
            await measure()
        }
    }

    private func applyAnchor(_ request: NavAnchorRequest?, proxy: ScrollViewProxy) {
        guard let anchor = request?.anchor else { return }
        let target: String?
        switch anchor {
        case "section:levels": target = "section:levels"
        case "param:peakProtection": target = "param:peakProtection"
        case "param:ceilingDb": target = "param:ceilingDb"
        case "param:normalization", "param:normalizationEnabled", "param:normalizationTargetLufs": target = "param:normalization"
        case "param:spatialHeadroom": target = "param:spatialHeadroom"
        case "param:outputLimiter": target = "param:outputLimiter"
        case "param:upsampling": target = "param:upsampling"
        case "param:converter": target = "param:converter"
        case "param:factor": target = "param:factor"
        case "param:designSpec": target = "param:designSpec"
        case "section:srcPresets", "preset:src": target = "section:srcPresets"
        case "section:device": target = "section:device"
        default: target = nil
        }
        guard let target else { return }
        highlightedAnchorID = target
        proxy.scrollTo(target, anchor: .top)
        anchorTask?.cancel()
        anchorTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            proxy.scrollTo(target, anchor: .top)
            try? await Task.sleep(for: .seconds(3.4))
            guard !Task.isCancelled else { return }
            if highlightedAnchorID == target { highlightedAnchorID = nil }
        }
    }

    @ViewBuilder
    private func anchorBox<V: View>(_ id: String, @ViewBuilder content: () -> V) -> some View {
        let active = highlightedAnchorID == id
        VStack(alignment: .leading, spacing: 0) {
            content()
                .padding(.horizontal, active ? 8 : 0)
                .padding(.vertical, active ? 6 : 0)
        }
        .background(active ? JacketTheme.accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(active ? JacketTheme.accent : Color.clear, lineWidth: 1.4)
        }
        .id(id)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<FilterDesignSpec, T>) -> Binding<T> {
        Binding(
            get: { player.filterSpecForEditing(sourceRate: referenceRate)[keyPath: keyPath] },
            set: { newValue in player.updateFilterSpec(sourceRate: referenceRate) { $0[keyPath: keyPath] = newValue } }
        )
    }

    // MARK: - Appearance

    private var appearanceCard: some View {
        SettingsCard("主题与外观", subtitle: "手动主题立即应用到曲库与设置；歌词页始终保持封面取色的深色背景。", systemImage: "circle.lefthalf.filled") {
            LabeledSwitchRow(title: "跟随系统外观", isOn: $followSystemAppearance)
            HStack {
                Text("主题模式")
                    .font(.system(size: 12.5))
                Spacer()
                Picker("主题模式", selection: $darkAppearance) {
                    Text("浅色").tag(false)
                    Text("深色").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .disabled(followSystemAppearance)
            }
            Text(followSystemAppearance ? "当前自动使用 macOS 的浅色或深色外观。" : "已使用手动主题。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var accentColorCard: some View {
        SettingsCard("主题强调色", subtitle: JacketTheme.normalizedHex(customAccentHex) == nil
            ? "请输入 6 位十六进制 RGB 色号，例如 #FA2D48；当前输入尚未应用。"
            : "支持 #RRGGBB 或 RRGGBB，立即保存并应用到按钮、选中状态和播放控制。", systemImage: "paintpalette") {
            HStack(spacing: 10) {
                Text("预置颜色")
                    .font(.system(size: 12.5))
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
                        .frame(width: 24, height: 24)
                        .overlay {
                            Circle().strokeBorder(.primary.opacity(accentHex == hex ? 0.5 : 0.12), lineWidth: 1.2)
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("使用 \(hex)")
                }
            }
            HStack(spacing: 12) {
                Text("自定义色号")
                    .font(.system(size: 12.5))
                Spacer()
                Circle()
                    .fill(JacketTheme.accent)
                    .frame(width: 20, height: 20)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 1) }
                TextField("#FA2D48", text: $customAccentHex)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 120)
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
        }
    }

    // MARK: - SRC

    private struct SRCChoice {
        let id: String
        let title: String
        let desc: String
        let apply: (AudioPlayer) -> Void
        let matches: (AudioPlayer) -> Bool
    }

    private var srcChoices: [SRCChoice] {
        [
            SRCChoice(
                id: "bypass", title: "原采样率直通",
                desc: "不做采样率转换，保留录音原始采样率与频谱。",
                apply: { p in p.upsamplingEnabled = false },
                matches: { p in !p.upsamplingEnabled }
            ),
            SRCChoice(
                id: "2x", title: "均衡 2× FIR",
                desc: "Jacket 线性相位 Kaiser 多相 FIR，2× 升频（18 kHz 通带 / −150 dB 阻带）。",
                apply: { p in
                    p.perFamilyFilterEnabled = false
                    p.upsamplingEnabled = true
                    p.upsamplingFactor = 2
                    p.srcMode = .jacket
                    p.updateDesignSpec { $0 = .standard }
                },
                matches: { p in
                    p.upsamplingEnabled && p.srcMode == .jacket && p.upsamplingFactor == 2 &&
                    abs(p.designSpec.passbandEdgeHz - 18_000) < 1 && abs(p.designSpec.stopbandAttenuationDb - 150) < 0.01 &&
                    p.designSpec.designMethod == .kaiser && p.designSpec.phaseResponse == .linear
                }
            ),
            SRCChoice(
                id: "ultra", title: "极致保真 2× FIR",
                desc: "更宽通带与更深阻带：19 kHz 通带、−160 dB 阻带、0.001 dB 纹波（2×）。",
                apply: { p in
                    p.perFamilyFilterEnabled = false
                    p.upsamplingEnabled = true
                    p.upsamplingFactor = 2
                    p.srcMode = .jacket
                    p.updateDesignSpec { spec in
                        spec = FilterDesignSpec(
                            passbandEdgeHz: 19_000,
                            stopbandAttenuationDb: 160,
                            passbandRippleDb: 0.001,
                            designMethod: .kaiser,
                            phaseResponse: .linear,
                            interpolation: .polyphaseSinc
                        )
                    }
                },
                matches: { p in
                    p.upsamplingEnabled && p.srcMode == .jacket && p.upsamplingFactor == 2 &&
                    abs(p.designSpec.passbandEdgeHz - 19_000) < 1 && abs(p.designSpec.stopbandAttenuationDb - 160) < 0.01 &&
                    p.designSpec.phaseResponse == .linear
                }
            ),
            SRCChoice(
                id: "apple", title: "Apple Mastering 2×",
                desc: "系统 AVAudioConverter Mastering 最大质量档，2× 升频。",
                apply: { p in
                    p.perFamilyFilterEnabled = false
                    p.upsamplingEnabled = true
                    p.upsamplingFactor = 2
                    p.srcMode = .mastering
                },
                matches: { p in p.upsamplingEnabled && p.srcMode == .mastering && p.upsamplingFactor == 2 }
            )
        ]
    }

    private var srcPresetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCard("升频质量预设", subtitle: "一键选择常用组合。升频与电平设置会直接写入播放器偏好；点击右侧按钮即可让当前曲目立即按新设置重载（保留播放进度）。", systemImage: "sparkles") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(srcChoices, id: \.id) { choice in
                        let active = choice.matches(player)
                        Button {
                            choice.apply(player)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(choice.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if active {
                                        Label("当前选择", systemImage: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(JacketTheme.accent)
                                    }
                                }
                                Text(choice.desc)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
                            .background(active ? JacketTheme.accent.opacity(0.08) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(active ? JacketTheme.accent : Color.primary.opacity(0.09), lineWidth: active ? 1.6 : 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }
                }
                HStack(spacing: 12) {
                    Button("将升频设置应用到当前曲目") { player.applyDSPSettingsToCurrentTrack() }
                        .buttonStyle(.borderedProminent)
                        .disabled(player.currentTrack == nil)
                    if player.currentTrack == nil {
                        Text("当前没有载入本地曲目；新设置会在下次播放时自动生效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("保留播放位置与暂停状态")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .id("section:srcPresets")
            if player.upsamplingEnabled && player.upsamplingFactor == 4 && player.effectiveUpsamplingFactor != 4 {
                SettingsCallout(
                    tone: .warning,
                    text: "已选择 4× 倍率，但当前滤波器结构不支持 4×（半带、等波纹、非线性相位或非多相插值均限 2×），实际按 \(player.effectiveUpsamplingFactor)× 转换。偏好倍率已保留。"
                )
            }
        }
    }

    private var srcApplyCard: some View {
        SettingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.currentTrack == nil ? "下次播放曲目时自动使用新设置" : "修改转换器、倍率或滤波规格后需重新准备当前曲目")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("重载不会丢失播放位置与暂停状态；外部输入运行时不参与整曲升频。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("将升频设置应用到当前曲目") { player.applyDSPSettingsToCurrentTrack() }
                    .buttonStyle(.borderedProminent)
                    .disabled(player.currentTrack == nil)
            }
        }
    }

    private var filterCard: some View {
        SettingsCard("转换器与滤波器规格", systemImage: "slider.horizontal.3") {
            anchorBox("param:upsampling") {
                LabeledSwitchRow(title: "启用升频滤波", isOn: $player.upsamplingEnabled)
            }

            if player.upsamplingEnabled {
                anchorBox("param:converter") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("本地升频转换器", selection: $player.srcMode) {
                            ForEach(SRCMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        Text(player.srcMode.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(player.outputIsBuiltInLike
                         ? "当前输出：内置端点（如 External Headphones）· 保持家族倍率/固定 96k 逻辑"
                         : "当前输出：外置设备（如 USB DAC）· 非空间默认设备最高率，开空间限 2×")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("目标采样率策略", selection: $player.upsamplingRateMode) {
                        Text("跟随源家族倍率（2× / 4× 或固定 96k）").tag(UpsamplingDevicePolicy.RateMode.familyFactor)
                        Text("设备最高支持采样率（外置非空间默认）").tag(UpsamplingDevicePolicy.RateMode.deviceMaxRate)
                        Text("同家族设备最高整数倍率（44.1→176.4k 等）").tag(UpsamplingDevicePolicy.RateMode.deviceFamilyMaxRate)
                    }
                    .pickerStyle(.menu)
                    if player.upsamplingRateMode == .deviceMaxRate {
                        LabeledSwitchRow(title: "开启 192 kHz 整曲内存保护上限（推荐默认）", isOn: $player.deviceMaxRateMemoryGuardEnabled)
                        let mb192 = 300.0 * 192_000 * 2 * 4 / 1_048_576
                        let mb384 = 300.0 * 384_000 * 2 * 4 / 1_048_576
                        Text(String(format: "此设备报告最高支持 %.1f kHz；%@", player.maxDeviceSupportedRateEstimate / 1000, player.deviceMaxRateMemoryGuardEnabled ? "当前默认限制最高 192 kHz。" : "已关闭内存保护，允许升到设备绝对最高（最高钳制 384 kHz）。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(String(format: "内存参考：5 分钟曲在 192 kHz 下整曲 Float32 立体声约 %.0f MiB（384 kHz 约 %.0f MiB），相比 44.1 kHz 原率增大约 4.3× / 8.7×。", mb192, mb384))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(format: "策略目标预览（若开启升频）：44.1 kHz 源 → %.1f kHz，48 kHz 源 → %.1f kHz", player.policyTargetRatePreview(sourceRate: 44_100) / 1000, player.policyTargetRatePreview(sourceRate: 48_000) / 1000))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Hog 独占未开启时 DAC 物理时钟保持当前值，引擎输出端会转换到设备实际时钟；开 Hog 并允许切钟时 DAC 才会锁到目标率。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    LabeledSwitchRow(title: "此设备优先使用 96 kHz", isOn: $player.prefersFixed96)
                        .disabled(player.selectedOutputDevice == nil || rateControlsOverridden)
                    if let overrideCaption = rateOverrideCaption {
                        Text(overrideCaption)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if player.prefersFixed96 {
                        Text(player.fixed96Available
                            ? "仅本地播放 · \(player.selectedOutputDevice?.name ?? "")。44.1 → 96 使用 320/147，48 → 96 使用 2×，96 直通。88.2、176.4、192 也转换到 96 kHz。"
                            : "设备未报告支持 96 kHz，已沿用同族策略。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !player.fixed96Active {
                    anchorBox("param:factor") {
                        VStack(alignment: .leading, spacing: 6) {
                            Picker("输出采样率", selection: Binding(
                                get: { player.effectiveUpsamplingFactor },
                                set: { player.upsamplingFactor = $0 }
                            )) {
                                Text("88.2 / 96 kHz（2×）").tag(2)
                                if usesAppleSRC || spec.supportsFourTimes {
                                    Text("176.4 / 192 kHz（4×）").tag(4)
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(rateControlsOverridden)
                            if let overrideCaption = rateOverrideCaption {
                                Text(overrideCaption)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(usesAppleSRC || spec.supportsFourTimes
                                     ? "按源时钟族整数倍升频，设备不支持目标时尝试回落到同族较低采样率。"
                                     : "当前滤波器结构仅支持 2×；更换回支持 4× 的算法后恢复所选倍率偏好。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                LabeledSwitchRow(title: "按源时钟家族分别配置滤波（44.1k / 48k 独立）", isOn: $player.perFamilyFilterEnabled)
                Text(player.perFamilyFilterEnabled
                     ? "开启后按源采样率自动选用对应家族规格：44.1 kHz 家族（含 88.2k 等）与 48 kHz 家族（含 96k/192k 等）各自独立保存。切换下方「滤波配置与图表家族」即可分别编辑与预览。"
                     : "已切回统一滤波配置：所有源采样率共用下方同一套通用滤波规格。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !usesAppleSRC {
                    Picker("滤波配置与图表家族", selection: $referenceRate) {
                        Text("44.1 kHz").tag(44_100.0)
                        Text("48 kHz").tag(48_000.0)
                    }
                    .pickerStyle(.segmented)
                    HStack(alignment: .center, spacing: 12) {
                        Button("恢复 44.1k / 48k 实测最佳默认") { player.resetFamilyFilterDefaults() }
                            .controlSize(.small)
                    }
                    Text("实测默认：44.1k 家族 Halfband 19 kHz / 120 dB（65 taps 短核，避开 44.1k 半带 140 dB 导致的 91 taps 膨胀）；48k 家族 Halfband 19 kHz / 140 dB（48k 下仍为 65 taps，尾音最低且 21.5 kHz 内 0 dB 平坦）。当 Halfband 遇到非 2× 目标（如外置升满 192 kHz、fixed96 或 4×）时，自动按「18 kHz 内完美 + 严格线性相位 + 低前振铃」原则回退到 Kaiser 18 kHz / 120 dB 多相（0–18k 实测偏差 0.0000 dB，前/后振铃 −48.9 dB @44.1k、−70.9 dB @48k）；若你手动选用 Kaiser 等非半带规格，则完全按你填的参数执行（非 2× 自动确保线性相位）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if referenceSpec != spec {
                        Text("该转换比例不支持当前算法，图表和实际转换均使用线性相位 Kaiser。原偏好保留。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    anchorBox("param:designSpec") {
                        VStack(alignment: .leading, spacing: 12) {
                            srcParamRow("插值算法", note: spec.interpolation.summary) {
                                Picker("插值算法", selection: binding(\.interpolation)) {
                                    ForEach(InterpolationAlgorithm.allCases) { algorithm in
                                        Text(algorithm.rawValue).tag(algorithm)
                                    }
                                }
                                .pickerStyle(.menu)
                            }

                            if spec.interpolation == .polyphaseSinc {
                                srcParamRow("设计方法", note: spec.designMethod.summary) {
                                    Picker("设计方法", selection: binding(\.designMethod)) {
                                        ForEach(DesignMethod.allCases) { method in
                                            Text(method.shortName).tag(method)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }

                                srcParamRow(
                                    "相位类型",
                                    note: spec.designMethod.locksPhase
                                        ? "此设计固定使用线性相位"
                                        : "线性相位保持恒定群延迟（脉冲可有前后振铃）；混合与最小相位重新分配前后振铃",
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

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("通带边缘")
                                            .font(.system(size: 12.5, weight: .medium))
                                        Spacer()
                                        TextField("", value: Binding(
                                            get: { spec.passbandEdgeHz / 1000 },
                                            set: { value in
                                                player.updateFilterSpec(sourceRate: referenceRate) { $0.passbandEdgeHz = min(21, max(1, value)) * 1000 }
                                            }
                                        ), format: .number.precision(.fractionLength(1)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 64)
                                        Text("kHz")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Slider(value: Binding(
                                        get: { spec.passbandEdgeHz / 1000 },
                                        set: { value in
                                            player.updateFilterSpec(sourceRate: referenceRate) { $0.passbandEdgeHz = min(21, max(1, value)) * 1000 }
                                        }
                                    ), in: 1...21, step: 0.5)
                                    Text("滤波器保持平坦的最高频率（1–21 kHz）")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("阻带衰减")
                                            .font(.system(size: 12.5, weight: .medium))
                                        Spacer()
                                        TextField("", value: Binding(
                                            get: { spec.stopbandAttenuationDb },
                                            set: { value in
                                                player.updateFilterSpec(sourceRate: referenceRate) { $0.stopbandAttenuationDb = min(200, max(60, value)) }
                                            }
                                        ), format: .number.precision(.fractionLength(0)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 64)
                                        Text("dB")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Slider(value: Binding(
                                        get: { spec.stopbandAttenuationDb },
                                        set: { value in
                                            player.updateFilterSpec(sourceRate: referenceRate) { $0.stopbandAttenuationDb = min(200, max(60, value)) }
                                        }
                                    ), in: 60...200, step: 1)
                                    Text("阻带允许的最大残留电平（60–200 dB，数值越大镜像抑制越深）")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                srcParamRow(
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
                            }
                        }
                    }

                    if spec.interpolation == .polyphaseSinc {
                        derivedBlock
                    } else {
                        Text("短插值用于对照实验；窗函数、相位、通带与阻带目标不参与其设计。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    measurementBlock
                } else {
                    Text("当前使用 Apple 系统转换器，滤波器设计参数不参与转换；频响由系统组件决定。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func srcParamRow<Content: View>(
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
                        .font(.system(size: 12.5, weight: .medium))
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(JacketTheme.accent)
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
                    .foregroundStyle(.secondary)
                    .frame(width: 200, alignment: .trailing)
            } else {
                control()
                    .labelsHidden()
                    .disabled(locked)
                    .frame(width: 210, alignment: .trailing)
            }
        }
        .opacity(locked ? 0.7 : 1)
    }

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
        return VStack(alignment: .leading, spacing: 10) {
            Text("自动求解 · 参考音源（只读）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 3),
                alignment: .leading,
                spacing: 10
            ) {
                derivedCell("阻带起点", String(format: "%.2f kHz", solution.stopbandEdgeHz / 1000),
                            spec.designMethod.derivesSymmetricStopband ? "Fin − fp" : "Fin / 2")
                derivedCell("过渡带宽", String(format: "%.2f kHz", solution.transitionWidthHz / 1000), "fs − fp")
                derivedCell("FIR 抽头", "\(taps)", response == nil ? "每相 · 预估" : "每相 · 实测")
                derivedCell(windowName, windowValue, windowDetail)
                derivedCell("内核群延迟 · 1 kHz", String(format: "%.2f ms", groupDelayMs),
                            spec.phaseResponse == .linear ? "线性相位" : "随频率变化")
                derivedCell("过采样倍率", rateRatioTitle, rateRatioDetail)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func derivedCell(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var measurementBlock: some View {
        let spec = referenceSpec
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("实测频响 · \(referenceLabel) kHz")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if isMeasuring {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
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
                FilterResponseView(measurement: response, spec: spec).equatable()
                    .opacity(isMeasuring ? 0.4 : 1)
            } else {
                HStack(spacing: 8) {
                    if isMeasuring { ProgressView().controlSize(.small) }
                    Text(isMeasuring ? "正在计算参考内核响应…" : "当前参考设计未通过校验，请调整通带或阻带参数")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
        }
    }

    private func verdict(for measurement: FilterResponseMeasurement) -> (tone: VerdictTone, text: String) {
        guard measurement.meets(spec) else { return (.fail, "未达标，无法用于播放") }
        return (.ok, "已通过频响校验")
    }

    private func formatDeviation(_ value: Double) -> String {
        if value >= 1e-4 { return String(format: "%.5f", value) }
        if value >= 1e-6 { return String(format: "%.6f", value) }
        return "< 0.000001"
    }

    private func measure() async {
        measureToken += 1
        let token = measureToken
        guard player.upsamplingEnabled else { response = nil; isMeasuring = false; return }
        isMeasuring = true
        let spec = referenceSpec
        let inputRate = referenceRate
        let rate = referenceOutput
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, token == measureToken else { return }
        let measured = await Task.detached(priority: .userInitiated) { () -> FilterResponseMeasurement? in
            FilterDesign.verifiedKernel(inputRate: inputRate, outputRate: rate, spec: spec).measurement
        }.value
        guard !Task.isCancelled, token == measureToken else { return }
        response = measured
        isMeasuring = false
    }

    // MARK: - Output & levels

    private var gainStageOverviewCard: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "slider.vertical.3")
                    .font(.title3)
                    .foregroundStyle(JacketTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("三级增益保护，各司其职")
                        .font(.system(size: 13, weight: .semibold))
                    Text("① 前级静态峰值保护（上方峰值余量，整体衰减不动态压缩） → ② 空间静态余量（随峰值余量按多总线求和预留） → ③ 双耳后级限幅（下方开关，Apple Peak Limiter）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var deviceCard: some View {
        SettingsCard("输出设备与独占", subtitle: "Jacket 通过 AUHAL 锁定所选设备，不跟随 macOS 系统默认输出切换；内置端点固定 32-bit Float 输出。", systemImage: "headphones") {
            anchorBox("section:device") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text("本地播放设备")
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("本地播放设备", selection: Binding(
                            get: { player.selectedOutputUID ?? "" },
                            set: { if !$0.isEmpty { player.selectOutputDevice(uid: $0) } }
                        )) {
                            ForEach(player.availableOutputDevices) { device in
                                Text(device.name).tag(device.uid)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 300, alignment: .trailing)
                        Button {
                            player.refreshAvailableOutputDevices()
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text("播放器音量")
                                .font(.system(size: 12.5))
                            Slider(value: $player.volume, in: 0...1)
                                .frame(maxWidth: .infinity)
                            Text(player.volumeReadout)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 74, alignment: .trailing)
                        }
                        Text("\(player.usesHardwareVolume ? "使用设备硬件音量控制" : "使用软件数字增益") · 调节范围 \(player.volumeRangeSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LabeledSwitchRow(title: "独占输出（Hog Mode）", isOn: $player.hogModeEnabled)
                    Text("当前独占状态：\(player.hogStatusSummary)")
                        .font(.caption)
                        .foregroundStyle(player.hogReleasedOnPause || player.isHogBypassedForPhase ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if player.isHogBypassedForPhase {
                        Text("PHASE 后端输出跟随系统默认设备，与 Hog 独占冲突（macOS 会把系统默认切到非独占设备）。当前已自动旁路 Hog，并同步所选设备为系统默认；切回 HRTF HQ 后自动恢复你的 Hog 偏好。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledSwitchRow(title: "Hog 暂停 1.5 秒自动释放独占", isOn: $player.hogPauseAutoReleaseEnabled)
                        .opacity(player.hogModeEnabled && !player.isHogBypassedForPhase ? 1 : 0.55)
                    Text("开启后，Hog 独占播放中暂停约 1.5 秒即主动释放设备供其他应用使用；再次播放（或跳转后播放）会自动重新独占并锁回目标采样率，确认时钟稳定后再出声。偏好开关本身始终保留。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("非 Hog 模式下：播放切换曲目采样率或升频目标率时，也会自动写入设备/MIDI 标称采样率（仅写入设备支持的速率；正在非独占播放中改偏好不会强行改钟）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    LabeledContent("设备最高支持采样率", value: player.deviceMaximumRateSummary)
                    HStack {
                        Text("物理输出格式")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(player.outputDevice.isFloat32 ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(player.outputDevice.physicalFormatName)
                                .font(.system(size: 11.5, design: .monospaced))
                            if player.usesNativeFloatOutput {
                                Text("内置固定")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if player.hasActiveEngineRate {
                        LabeledContent("当前引擎渲染采样率", value: player.engineRateSummary)
                    }

                    HStack(spacing: 10) {
                        Button("验证输出链路") { player.verifyOutputPath() }
                        if let report = player.outputVerification {
                            Label(
                                report.passed ? "链路验证通过" : "链路验证未通过",
                                systemImage: report.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(report.passed ? .green : .orange)
                            Button {
                                showsVerificationDetail = true
                            } label: {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: $showsVerificationDetail, arrowEdge: .leading) {
                                verificationDetail(report)
                            }
                        } else {
                            Text("尚未运行验证")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("打开音频 MIDI 设置") {
                            let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
                            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                        }
                        .controlSize(.small)
                    }

                    if let message = player.outputConfigurationMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if player.hasActiveEngineRate, player.upsamplingEnabled, !player.deviceRateMatchesEngine {
                        Text("升频已启用，但设备采样率不是引擎渲染的 \(player.engineRateSummary)。请在“音频 MIDI 设置”中切换设备采样率。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func verificationDetail(_ report: OutputVerificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("输出链路 · \(report.deviceName)")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(report.timestamp, style: .time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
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
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private var levelsCard: some View {
        let customLimiter = player.customRendererLabel(for: player.spatialSettings) != nil && player.spatialSettings.outputLimiter
        let staticProtection = player.peakProtection || player.normalizationEnabled
        return anchorBox("section:levels") {
            SettingsCard("数字电平与响度管理", systemImage: "shield.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 14) {
                anchorBox("param:peakProtection") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            LabeledSwitchRow(title: "整曲峰值余量（静态整体衰减 · 不压缩动态）", isOn: $player.peakProtection)
                            Spacer(minLength: 8)
                        }
                        Text("测量整曲估算真峰，超过天花板时只做一次性整体衰减，并为双耳渲染预留余量。开启时需整曲准备完才播放。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                anchorBox("param:ceilingDb") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(staticProtection ? "峰值天花板（估算真峰值）" : "峰值目标（采样峰值）")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            Slider(value: Binding(
                                get: { player.ceilingDb },
                                set: { player.ceilingDb = min(-0.1, max(-6, $0)) }
                            ), in: -6 ... -0.1, step: 0.1)
                            .frame(width: 180)
                            .disabled(!staticProtection && !customLimiter)
                            TextField("", value: Binding(
                                get: { player.ceilingDb },
                                set: { player.ceilingDb = min(-0.1, max(-6, $0)) }
                            ), format: .number.precision(.fractionLength(1)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                            .disabled(!staticProtection && !customLimiter)
                            Text(staticProtection ? "dBTP" : "dBFS")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                        }
                    }
                }

                anchorBox("param:normalization") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledSwitchRow(title: "响度向下归一（不提升安静曲目）", isOn: $player.normalizationEnabled)
                        HStack(spacing: 10) {
                            Text("目标响度")
                                .font(.system(size: 12.5))
                            Spacer()
                            Slider(value: Binding(
                                get: { player.normalizationTargetLufs },
                                set: { player.normalizationTargetLufs = min(-6, max(-30, $0)) }
                            ), in: -30 ... -6, step: 0.5)
                            .frame(width: 180)
                            .disabled(!player.normalizationEnabled)
                            TextField("", value: Binding(
                                get: { player.normalizationTargetLufs },
                                set: { player.normalizationTargetLufs = min(-6, max(-30, $0)) }
                            ), format: .number.precision(.fractionLength(1)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                            .disabled(!player.normalizationEnabled)
                            Text("LUFS")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                        }
                        .opacity(player.normalizationEnabled ? 1 : 0.55)
                    }
                }

                Text("普通路径的「峰值目标」用于干声及空间声源余量；自定义双耳路径的峰值上限只在卷积后检查。Apple 渲染后的 Peak Limiter 使用系统组件自身阈值，不随此处天花板变化。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                anchorBox("param:outputLimiter") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledSwitchRow(title: "双耳后级限幅（Peak Limiter）", isOn: $player.spatialSettings.outputLimiter)
                        Text("在双耳渲染之后限制峰值：普通渲染挂载系统 Apple Peak Limiter（阈值由系统组件自身决定），自定义 HRIR 路径用上方「峰值目标」做联动限幅。Crossfeed 不挂载；纯线性外化/保真预设默认关闭。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                anchorBox("param:spatialHeadroom") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("空间静态余量（随整曲峰值余量联动）")
                            .font(.system(size: 12, weight: .medium))
                        Text("空间静态余量无需手动开关：开启上方「整曲峰值余量」后自动按各空间总线峰值求和计算保守衰减；关闭整曲峰值余量时按纯线性路径输出，数字峰值余量由 Core Audio 后级衰减承担。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 12) {
                    Button("将电平与设备设置应用到当前曲目") { player.applyDSPSettingsToCurrentTrack() }
                        .buttonStyle(.borderedProminent)
                        .disabled(player.currentTrack == nil)
                    Text(player.currentTrack == nil ? "当前无本地曲目，设置随下次播放生效" : "立即重载当前曲目并保留播放进度")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let b = player.binauralPostProcessing {
                    Divider()
                    Text("当前自定义双耳后级结果")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    LabeledContent("自定义双耳静态衰减", value: formatDecibels(b.staticGainDb) + " dB")
                    LabeledContent("联动限幅最大衰减", value: formatDecibels(b.minimumLimiterGainDb) + " dB")
                    LabeledContent("双耳 PCM 峰值", value: formatDecibels(b.analysis.samplePeakDb) + " dBFS")
                    LabeledContent("双耳估算真峰值", value: formatDecibels(b.analysis.truePeakDb) + " dBTP")
                    LabeledContent("双耳响度", value: formatDecibels(b.analysis.loudnessLufs) + " LUFS")
                }
                if let analysis = player.analysis {
                    Divider()
                    Text("当前曲目空间化前干声测量")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    LabeledContent("Sample Peak", value: formatDecibels(analysis.samplePeakDb) + " dBFS")
                    LabeledContent("True Peak（估算）", value: formatDecibels(analysis.truePeakDb) + " dBTP")
                    LabeledContent("Integrated Loudness", value: formatDecibels(analysis.loudnessLufs) + " LUFS")
                    LabeledContent("已应用增益", value: String(format: "%.2f dB", analysis.gainAppliedDb))
                }
            }
            }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusCards: some View {
        if player.liveInput.busy {
            SettingsCard("外部输入 · 实际链路", subtitle: "当前正在运行实时外部输入，以下展示输入会话的真实处理链路。", systemImage: "waveform.path") {
                PipelineInspector(report: player.liveInput.pipelineReport)
            }
        } else {
            SettingsCard("本地播放 · 实际执行链路", subtitle: "来自播放引擎实时追踪报告，包含各节点状态、PCM 抽样和准备事件。", systemImage: "waveform.path") {
                PipelineInspector(report: player.pipelineReport)
            }
            SettingsCard("音频管线预期与格式", systemImage: "point.3.filled.connected.trianglepath.dotted") {
                VStack(alignment: .leading, spacing: 10) {
                    statusKV("当前设置预期路径", pipelineDescription)
                    statusKV("预计中间精度", player.usesDirectFloatPath ? "无 FP64 中间级" : "Float64 · FIR 累加 / 电平计算")
                    statusKV("设备量化", player.outputDevice.isFloat32 ? "32-bit Float · 不抖动" : "\(player.outputDevice.physicalFormatName) · 不抖动 / 不噪声整形")
                    statusKV("预计准备策略", PlaybackPlan(player.spatialSettings, peakProtection: player.peakProtection, normalization: player.normalizationEnabled).summary)
                    if player.upsamplingEnabled, !usesAppleSRC, let response {
                        statusKV("参考设计内核", "\(referenceSpec.interpolation == .polyphaseSinc ? referenceSpec.designMethod.shortName : referenceSpec.interpolation.rawValue) · \(response.tapsPerPhase) taps/phase")
                    }
                    if !player.rendererNote.isEmpty {
                        Text("渲染器提示：" + player.rendererNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            SettingsCard("本地曲目准备时间线", systemImage: "timer") {
                VStack(alignment: .leading, spacing: 8) {
                    if !player.preparationStage.isEmpty {
                        Label(player.preparationStage, systemImage: "waveform")
                        if player.preparedFraction > 0 { ProgressView(value: player.preparedFraction) }
                    }
                    Text(player.appliedPathDetails)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    LabeledContent("首批可播放", value: player.firstReadyMs.map { String(format: "%.2f 秒", $0 / 1000) } ?? "—")
                    LabeledContent("整曲准备完成", value: player.lastPreparationMs.map { String(format: "%.2f 秒", $0 / 1000) } ?? "—")
                    if !player.guidanceStatus.isEmpty { Text(player.guidanceStatus).font(.caption) }
                }
                Text("计时从载入本地曲目开始，包含设备准备和 Apple 分析。首批可播放指已交给播放引擎，不含设备实际出声延迟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusKV(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pipelineDescription: String {
        if player.previewingExport { return "已渲染 WAV → 同率 Float32 → 输出" }
        if player.usesDirectFloatPath { return "解码 → Float32 → 32-bit Float 输出" }
        var parts = ["解码 Float32"]
        if player.upsamplingEnabled {
            let ratio = player.fixed96Active ? "96 kHz" : "\(player.effectiveUpsamplingFactor)×"
            parts.append(ratio + " " + (usesAppleSRC ? player.srcMode.title : (spec.interpolation == .polyphaseSinc ? "多相 FIR" : spec.interpolation.rawValue)))
        }
        if player.normalizationEnabled { parts.append("仅向下归一化") }
        if player.peakProtection && player.canUsePeakHeadroom { parts.append("输出余量") }
        parts.append("Float32")
        if player.spatialSettings.enabled { parts.append(player.spatialSettings.signalPath) }
        parts.append("Core Audio")
        return parts.joined(separator: " → ")
    }

    // MARK: - About

    private var aboutCard: some View {
        Form {
            AboutJacket()
        }
        .formStyle(.grouped)
        .frame(height: 250)
    }

    private var aboutNotesCard: some View {
        SettingsCard("测量与滤波设计说明", systemImage: "info.circle") {
            Text("启用任一 DSP 阶段时峰值监测随流运行；dBTP 为四相窗化 sinc FIR 估算，LUFS 按 ITU-R BS.1770-4 作 K 加权、400 ms 分块 75% 重叠与双门限积分。内置端点在全部 DSP 关闭时走 Float32 直通。等波纹设计用迭代重加权最小二乘求解 Chebyshev 目标；混合/最小相位由实倒谱法生成，有限长 FIR 无法保持线性相位的深阻带零点，因此其实测阻带会低于标称值，图表如实显示。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum VerdictTone {
    case ok
    case warn
    case fail

    var color: Color {
        switch self {
        case .ok: return .green
        case .warn: return .orange
        case .fail: return .red
        }
    }

    var icon: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.circle.fill"
        }
    }
}

private struct StatusPill: View {
    let tone: VerdictTone
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tone.icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 8)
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
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                Text(unit)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(passed ? Color.primary.opacity(0.92) : Color.red)
            Text(target)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
