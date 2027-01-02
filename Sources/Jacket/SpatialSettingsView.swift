import AppKit
import JacketCore
import SwiftUI
import UniformTypeIdentifiers

private enum StudioListeningPose: String, CaseIterable, Identifiable {
    case fixed, tracking, manual
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fixed: return "固定正前方"
        case .tracking: return "自动头动追踪"
        case .manual: return "手动测试（固定偏航角）"
        }
    }
}

enum SpatialStudioScope: Equatable {
    case spatialMain
    case binauralHead
}

struct SpatialStudioView: View, Equatable {
    @ObservedObject var store: SpatialDraftStore
    var navRequest: NavAnchorRequest? = nil
    var navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive
    var scope: SpatialStudioScope = .spatialMain
    private var player: AudioPlayer { playerBox.player }

    static let countBodyCalls = ProcessInfo.processInfo.environment["JACKET_SETTINGS_RESIZE_SELFTEST"] != nil
    nonisolated(unsafe) static var bodyEvalCount = 0

    static func == (lhs: SpatialStudioView, rhs: SpatialStudioView) -> Bool {
        lhs.store === rhs.store && lhs.input == rhs.input && lhs.navRequest == rhs.navRequest && lhs.scope == rhs.scope
    }

    @AppStorage("jacket.spatial.tier") private var tierRaw = SpatialSettingsTier.simple.rawValue
    @AppStorage("jacket.spatial.studioMenu") private var spatialMenuRaw = 0
    @AppStorage("jacket.binaural.studioMenu") private var binauralMenuRaw = 0
    @ViewState private var highlightedKey: String?
    @ViewState private var highlightedStage: SpatialDspStageID?
    @ViewState private var customHRIRExpanded = false
    @ViewState private var confirmResetDefaults = false
    @ViewState private var actionMessage: String?
    @ViewState private var showLiveSupportInfo = false
    @ViewState private var anchorTask: Task<Void, Never>?

    private var tier: SpatialSettingsTier {
        SpatialSettingsTier(rawValue: tierRaw) ?? .simple
    }

    private var tierBinding: Binding<SpatialSettingsTier> {
        Binding(
            get: { tier },
            set: { newValue in
                setTier(newValue)
            }
        )
    }

    private var draft: SpatialSettings { store.draft }

    private var scopeStages: [SpatialDspStageID] {
        switch scope {
        case .binauralHead:
            return [.binauralRender, .headTracking]
        case .spatialMain:
            return [.paDecomposition, .paRefinement, .ambienceSend, .frontAllocation, .roomAcoustics]
        }
    }

    private func scopeReports(_ reports: [SpatialDspStageReport]) -> [SpatialDspStageReport] {
        reports.filter { scopeStages.contains($0.stageID) }
    }
    private var dirty: Bool { store.draft != player.spatialSettings }
    private var customLabel: String? { input.customLabelForDraft }
    private var customBinauralActive: Bool { customLabel != nil }

    private func setTier(_ value: SpatialSettingsTier) {
        tierRaw = value.rawValue
    }

    private func edit(_ mutate: (inout SpatialSettings) -> Void) {
        store.edit(mutate)
        actionMessage = nil
    }

    private func binding<T>(_ keyPath: WritableKeyPath<SpatialSettings, T>) -> Binding<T> {
        Binding(
            get: { store.draft[keyPath: keyPath] },
            set: { value in edit { $0[keyPath: keyPath] = value } }
        )
    }

    private func inspectReports() -> [SpatialDspStageReport] {
        SpatialDspHierarchy.inspect(
            settings: store.draft,
            peakProtection: player.peakProtection,
            normalization: player.normalizationEnabled,
            ceilingDb: player.ceilingDb,
            upsampling: player.upsamplingEnabled,
            factor: player.upsamplingFactor,
            srcMode: player.srcMode,
            customBinauralActive: customBinauralActive,
            liveInput: false
        )
    }

    private func mergedReasons(from reports: [SpatialDspStageReport]) -> [String: String] {
        var map: [String: String] = [:]
        for report in reports {
            for (key, value) in report.inactiveReasons where !value.isEmpty {
                if map[key] == nil { map[key] = value }
            }
        }
        return map
    }

    private func effectiveReason(_ key: String, raw: [String: String]) -> String? {
        switch key {
        case "next.midSend", "next.sideSend":
            return draft.hasPA ? nil : raw[key]
        default:
            guard let r = raw[key], !r.isEmpty else { return nil }
            return r
        }
    }

    func simpleKeys(in s: SpatialSettings) -> Set<String> {
        var keys: Set<String> = ["enabled", "layout", "next.backend"]
        if s.layout.hasPointSources { keys.insert("sideAzimuthDeg") }
        if s.layout.usesCrossfeed {
            keys.formUnion(["naturalCrossfeedDb", "naturalDelayMs", "naturalCutoffHz"])
        }
        if s.layout == .adaptive {
            keys.formUnion(["effectiveMidSend", "effectiveSideSend", "next.ambient"])
            if s.canAdjustPAImage { keys.insert("primaryImagePreservation") }
            if s.effectiveAmbient != .quad {
                keys.insert("next.ambientAngle")
            }
            if s.effectiveAmbient == .diffuse && s.experiments.parametricScene {
                keys.insert("next.diffusionAmount")
            }
        }
        if s.layout == .msThree {
            keys.formUnion(["centerGain", "sideGain", "bassMonoEnabled", "bassMonoHz"])
        }
        if s.layout.supportsRoom {
            keys.insert("roomEnabledAcrossLayouts")
            if s.effectiveRoomEnabled {
                keys.formUnion(["erPreset", "sideReverbBlend"])
            }
        }
        if s.layout.usesHeadTracking {
            keys.insert("listeningPose")
            keys.insert("sensitivity")
            keys.insert("trackerSource")
            if s.manualYawEnabled { keys.insert("manualYawDeg") }
        }
        return keys
    }

    private struct StudioMenuItem: Identifiable {
        let id: Int
        let title: String
        let stages: [SpatialDspStageID]
    }

    private var menuItems: [StudioMenuItem] {
        switch scope {
        case .spatialMain:
            return [
                StudioMenuItem(id: 0, title: "分解与保护", stages: [.paDecomposition, .paRefinement]),
                StudioMenuItem(id: 1, title: "环境发送", stages: [.ambienceSend]),
                StudioMenuItem(id: 2, title: "前方布局", stages: [.frontAllocation]),
                StudioMenuItem(id: 3, title: "房间声学", stages: [.roomAcoustics]),
            ]
        case .binauralHead:
            return [
                StudioMenuItem(id: 0, title: "双耳渲染", stages: [.binauralRender]),
                StudioMenuItem(id: 1, title: "头动追踪", stages: [.headTracking]),
            ]
        }
    }

    private var activeMenuIndex: Int {
        let raw = scope == .spatialMain ? spatialMenuRaw : binauralMenuRaw
        return menuItems.indices.contains(raw) ? raw : 0
    }

    private var activeMenuBinding: Binding<Int> {
        Binding(
            get: { activeMenuIndex },
            set: { newValue in
                guard menuItems.indices.contains(newValue) else { return }
                if scope == .spatialMain { spatialMenuRaw = newValue } else { binauralMenuRaw = newValue }
            }
        )
    }

    private func menuIndex(for stage: SpatialDspStageID) -> Int? {
        menuItems.first(where: { $0.stages.contains(stage) })?.id
    }

    private func selectMenu(for stage: SpatialDspStageID) -> Bool {
        guard let idx = menuIndex(for: stage) else { return false }
        if scope == .spatialMain { spatialMenuRaw = idx } else { binauralMenuRaw = idx }
        return true
    }

    private func setSimpleMenu(_ index: Int) {
        guard menuItems.indices.contains(index) else { return }
        if scope == .spatialMain { spatialMenuRaw = index } else { binauralMenuRaw = index }
    }

    private func simpleMenuIndex(forKey key: String) -> Int? {
        switch scope {
        case .spatialMain:
            switch key {
            case "layout", "sideAzimuthDeg", "naturalCrossfeedDb", "naturalDelayMs", "naturalCutoffHz":
                return 2
            case "effectiveMidSend", "effectiveSideSend", "next.ambient", "next.ambientAngle", "next.diffusionAmount",
                 "centerGain", "sideGain", "bassMonoEnabled", "bassMonoHz":
                return 1
            case "roomEnabledAcrossLayouts", "erPreset", "sideReverbBlend":
                return 3
            case "primaryImagePreservation", "adaptiveAmbientBlend":
                return 0
            default:
                return nil
            }
        case .binauralHead:
            switch key {
            case "listeningPose", "manualYawDeg", "sensitivity", "trackerSource": return 1
            case "next.backend": return 0
            default: return nil
            }
        }
    }

    var body: some View {
        let _ = { if Self.countBodyCalls { Self.bodyEvalCount += 1 } }()
        let reports = inspectReports()
        let rawReasons = mergedReasons(from: reports)
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                Picker("空间调校菜单", selection: activeMenuBinding) {
                    ForEach(menuItems) { item in
                        Text(item.title).tag(item.id)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 10)

                Divider()

                studioToolbar

                Divider()

                ScrollView {
                    SettingsLazyStack(alignment: .leading, spacing: 12) {
                        Color.clear.frame(height: 0).id("studio-top-anchor")
                        if scope == .spatialMain { nextSceneCard }
                        menuContent(reports: reports, reasons: rawReasons, proxy: proxy)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id("studio-scroll-\(scope == .spatialMain ? "main" : "bin")-\(activeMenuIndex)-\(tierRaw)")
            }
            .onAppear {
                if let raw = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_MENU"], let m = Int(raw), menuItems.indices.contains(m) {
                    activeMenuBinding.wrappedValue = m
                }
                if let t = navRequest?.tier, tier != t { setTier(t) }
                applyAnchor(navRequest, proxy: proxy)
            }
            .onChange(of: navRequest?.id) { _, _ in
                applyAnchor(navRequest, proxy: proxy)
            }
        }
        .tint(JacketTheme.accent)
        .confirmationDialog("恢复当前方案推荐默认参数？", isPresented: $confirmResetDefaults) {
            Button("写入空间草稿（不自动应用）") {
                store.setDraft(draft.restoringModeDefaults(), preservingYawCalibration: false)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复当前布局的推荐参数（默认干声、关闭人工房间）；保留空间音频开关、布局与头动方式。写入草稿后点底部「应用更改」生效。")
        }
    }

    private var studioToolbar: some View {
        HStack(spacing: 12) {
            Toggle("启用空间音频", isOn: binding(\.enabled))
                .toggleStyle(.switch)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(highlightedKey == "enabled" ? JacketTheme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .id("studio-master-toggle")
            Text(draft.enabled ? draft.signalPath : "空间处理已关闭 · 本地输出原始立体声")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Picker("视图层级", selection: tierBinding) {
                ForEach(SpatialSettingsTier.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 204)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func scheduleScrollAndHighlight(paramKey: String?, stage: SpatialDspStageID?, proxy: ScrollViewProxy) {
        anchorTask?.cancel()
        anchorTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            if let paramKey {
                proxy.scrollTo("param:\(paramKey)", anchor: .top)
            } else if let stage {
                proxy.scrollTo("stage:\(stage.rawValue)", anchor: .top)
            }
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            if highlightedKey == paramKey { highlightedKey = nil }
            if highlightedStage == stage { highlightedStage = nil }
        }
    }

    // MARK: - Anchor routing

    private func applyAnchor(_ request: NavAnchorRequest?, proxy: ScrollViewProxy) {
        guard let anchor = request?.anchor else {
            if let t = request?.tier, tier != t { setTier(t) }
            return
        }
        if anchor.hasPrefix("tier:") {
            let raw = String(anchor.dropFirst(5))
            if let t = SpatialSettingsTier(rawValue: raw) { setTier(t) }
            proxy.scrollTo("studio-top-anchor", anchor: .top)
            return
        }
        if anchor.hasPrefix("stage:") {
            let raw = String(anchor.dropFirst(6))
            guard let stage = SpatialDspStageID(rawValue: raw) else { return }
            guard menuIndex(for: stage) != nil else {
                redirectStageOutsideScope(stage)
                return
            }
            if tier == .simple { setTier(.advanced) }
            selectMenu(for: stage)
            highlightedStage = stage
            scheduleScrollAndHighlight(paramKey: nil, stage: stage, proxy: proxy)
            return
        }

        let key: String
        let forcedExpert: Bool
        if anchor.hasPrefix("expert:") {
            key = String(anchor.dropFirst(7))
            forcedExpert = true
        } else if anchor.hasPrefix("param:") {
            key = String(anchor.dropFirst(6))
            forcedExpert = false
        } else {
            return
        }

        if key == "enabled" {
            if forcedExpert || request?.tier == .expert {
                setTier(.expert)
            } else if request?.tier == .simple {
                setTier(.simple)
            }
            highlightedKey = "enabled"
            proxy.scrollTo("studio-top-anchor", anchor: .top)
            anchorTask?.cancel()
            anchorTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                proxy.scrollTo("studio-top-anchor", anchor: .top)
                try? await Task.sleep(for: .seconds(3.4))
                guard !Task.isCancelled else { return }
                highlightedKey = nil
            }
            return
        }

        guard let descriptor = SpatialDspHierarchy.descriptor(for: key) else { return }
        if descriptor.isGlobalDSP || descriptor.stage == .spatialOutput {
            let targetPage = descriptor.stage == .upsampling ? "src" : "output"
            navigator.open(targetPage, anchor: "param:\(key)", tier: forcedExpert ? .expert : request?.tier)
            return
        }

        let simpleSet = simpleKeys(in: draft)
        let targetTier: SpatialSettingsTier
        if forcedExpert || request?.tier == .expert {
            targetTier = .expert
        } else if (tier == .simple || request?.tier == .simple) && simpleSet.contains(key) {
            targetTier = .simple
        } else if descriptor.tier == .expert {
            targetTier = .expert
        } else {
            targetTier = .advanced
        }

        if targetTier == .simple {
            guard key == "layout" || simpleMenuIndex(forKey: key) != nil || descriptor.stage != .decode else {
                redirectStageOutsideScope(descriptor.stage)
                return
            }
            if tier != .simple { setTier(.simple) }
            if let sIdx = simpleMenuIndex(forKey: key) {
                setSimpleMenu(sIdx)
            } else if key == "layout" {
                setSimpleMenu(2)
            }
            highlightedKey = key
            scheduleScrollAndHighlight(paramKey: key, stage: nil, proxy: proxy)
        } else {
            let belongsHere = key == "layout" ? (scope == .spatialMain) : (menuIndex(for: descriptor.stage) != nil)
            guard belongsHere else {
                redirectStageOutsideScope(descriptor.stage)
                return
            }
            if tier != targetTier { setTier(targetTier) }
            if key == "layout" {
                setSimpleMenu(2)
            } else {
                selectMenu(for: descriptor.stage)
            }
            if key == "customHRIR" { customHRIRExpanded = true }
            highlightedKey = key
            scheduleScrollAndHighlight(paramKey: key, stage: nil, proxy: proxy)
        }
    }

    private func redirectStageOutsideScope(_ stage: SpatialDspStageID) {
        switch stage {
        case .binauralRender, .headTracking:
            navigator.open("binaural", anchor: "stage:\(stage.rawValue)", tier: .advanced)
        case .upsampling:
            navigator.open("src")
        case .staticLevel, .spatialOutput:
            navigator.open("output", anchor: "section:levels")
        default:
            if scope == .spatialMain {
                navigator.open("spatial", anchor: "stage:paDecomposition", tier: .advanced)
            } else {
                navigator.open("binaural", anchor: "stage:binauralRender", tier: .advanced)
            }
        }
    }

    // MARK: - Simple tier

    @ViewBuilder
    private func simpleTabContent(tabIndex: Int, reasons raw: [String: String], proxy: ScrollViewProxy) -> some View {
        switch scope {
        case .spatialMain:
            switch tabIndex {
            case 0:
                if draft.layout == .adaptive {
                    adaptiveDecompositionSimpleCard(reasons: raw)
                } else {
                    if !draft.usesNextScene { nonPASimpleCard }
                }
                SettingsCard("起播策略与分解独听", subtitle: "渐进起播写入草稿、应用后生效；独听为当前播放会话的即时试听，不改预设。", systemImage: "play.circle") {
                    startupExtrasContent
                }
                simpleFooterCard
            case 1:
                if draft.layout == .adaptive {
                    adaptiveSendSimpleCard(reasons: raw)
                } else if draft.layout == .msThree {
                    if !draft.usesNextScene { msSimpleCard(reasons: raw, proxy: proxy) }
                } else {
                    SettingsCard("环境发送", subtitle: "当前方案不经过自适应 P/A 环境总线。", systemImage: "speaker.wave.3") {
                        Text(emptyStageMessage(for: .ambienceSend))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button("前往前方布局调摆位/串音") { activeMenuBinding.wrappedValue = 2 }
                                .controlSize(.small)
                        }
                    }
                }
            case 2:
                layoutAndGeometryCard(reasons: raw)
                    .id("studio-top")
            default:
                if draft.layout.supportsRoom {
                    roomSimpleCard(reasons: raw)
                } else {
                    SettingsCard("房间声学", subtitle: "当前空间方案不支持独立人工房间。", systemImage: "house.lodge") {
                        Text("切换到「自适应空间增强」或「虚拟双音箱」等支持点声源/自适应的方案后，可为前方声源开启房间反射与混响。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .binauralHead:
            if tabIndex == 0 {
                binauralRenderSimpleCard(reasons: raw, proxy: proxy)
                    .id("studio-top")
            } else {
                headTrackingSimpleCard(reasons: raw)
                    .id("studio-top")
            }
        }
    }

    private var nextSceneCard: some View {
        SettingsCard("Jacket Next", subtitle: "本地文件与 WAV 导出 · Apple HRTF HQ", systemImage: "waveform.path") {
            HStack {
                Button("R9 动态对象") { edit { $0.activateObjectScene() } }
                Button("R10 三路") { edit { $0.activateNextScene() } }
                Button("双音箱") { edit {
                    $0.enabled = true
                    $0.selectLayout(.directStereo)
                    $0.sideAzimuthDeg = 45
                    $0.next.backend = .hrtfHQ
                    $0.roomEnabledAcrossLayouts = false
                } }
                Button("P/A") { edit {
                    $0.enabled = true
                    $0.selectLayout(.adaptive)
                    $0.next.backend = .hrtfHQ
                    if $0.adaptiveAmbientBlend == 0 { $0.adaptiveAmbientBlend = 0.5 }
                } }
                Button("M/S") { edit {
                    $0.enabled = true
                    $0.experiments.nextScene = false
                    $0.selectLayout(.msThree)
                } }
                Spacer()
                Text(draft.enabled ? draft.sceneTitle : "关闭").font(.caption).foregroundStyle(.secondary)
            }
            if draft.usesObjectScene {
                objectControls
            } else if draft.usesNextScene {
                HStack {
                    Text("中置发送上限")
                    Slider(value: binding(\.experiments.nextMix), in: 0...1, step: 0.05)
                    Text(String(format: "%.0f%%", draft.experiments.nextMix*100)).monospacedDigit()
                }
                Text("570–8300 Hz 内按声像分配中置。其余信号保留在左右音箱。外部实时输入使用双音箱。修改后请应用草稿。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            }
        }
    }

    private var objectControls: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("对象发送")
                Slider(value:binding(\.experiments.objectSend),in:0...1,step:0.05)
                Text(String(format:"%.0f%%",draft.experiments.objectSend*100))
            }
            HStack {
                Text("侧向展开")
                Slider(value:binding(\.experiments.objectSpread),in:0...1,step:0.05)
                Text(String(format:"%.0f%%",draft.experiments.objectSpread*100))
            }
            Toggle("R9-online · 交会时递推估计功率",isOn:binding(\.experiments.objectOnline))
            Toggle("R11 实验 · 匿名双源",isOn:binding(\.experiments.anonymousPair))
            Text(draft.experiments.anonymousPair ? "交会前后身份难以分辨时，保留通过检查的左右位置，禁止单独移动。其他不确定成分留在底层。" : "身份不确定的对象留在双声道底层。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if draft.experiments.anonymousPair {
                Toggle("R12 实验 · 跟随双源共同移动",isOn:binding(\.experiments.followPairMotion))
                Text("按各频带的空间分布估计两路声音的共同偏移。线索不足时沿用原轨迹。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Toggle("R12 实验 · 长曲跨场景续接",isOn:binding(\.experiments.continueObjects))
            Text("超过 24 秒时，尝试延续重叠区中可信的独立对象。匿名双源和合组对象不跨场景续接。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("固定头位 · 整曲预渲染，分析期间需要等待。关闭侧向展开可对比单点渲染。外部输入使用双音箱。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    private var nonPASimpleCard: some View {
        SettingsCard("主声分解（当前方案未运行 P/A）", subtitle: "P/A 分解只在「自适应空间增强」方案下运行。", systemImage: "waveform") {
            Text("当前为「\(draft.layout.title)」：声音直接按当前拓扑渲染，不做主声/环境 STFT 分解。需要分离前景主声与环绕环境时，可切换到自适应方案。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("切换到自适应空间增强") { edit { $0.selectLayout(.adaptive) } }
                    .controlSize(.small)
                Spacer()
                Button("去前方布局调整当前方案") { activeMenuBinding.wrappedValue = 2 }
                    .controlSize(.small)
            }
        }
    }

    private var layoutOptions: [SpatialLayout] {
        SpatialLayout.selectableModes
    }

    private func layoutPlainDescription(_ layout: SpatialLayout) -> String {
        switch layout {
        case .adaptive: return "自适应空间增强（推荐 · 分离前景与环境）"
        case .directStereo: return "虚拟双音箱（经典音箱摆位）"
        case .msThree: return draft.usesObjectScene ? "R9 动态对象" : draft.usesNextScene ? "Next R10 · L/C/R" : "M/S 三路（强宽度 · 分频调侧）"
        case .crossfeed: return "独立 Crossfeed（串音柔化 · 非 HRTF）"
        }
    }

    private func layoutAndGeometryCard(reasons raw: [String: String]) -> some View {
        SettingsCard("空间方案与摆位", subtitle: "方案决定整条信号链的拓扑。切换方案会记住你之前为该方案调过的音箱角度。", systemImage: "cube.transparent") {
            VStack(alignment: .leading, spacing: 10) {
                ParamRowScaffold(descriptor: desc("layout"), inactiveReason: effectiveReason("layout", raw: raw)) {
                    Picker("空间方案", selection: Binding(
                        get: { store.draft.layout },
                        set: { value in edit { $0.selectLayout(value) } }
                    )) {
                        ForEach(layoutOptions) { item in
                            Text(layoutPlainDescription(item)).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 440, alignment: .leading)
                }
                .id("param:layout")

                Text(draft.usesObjectScene ? "R9 · 独立对象、多点宽度与立体声底层" : draft.usesNextScene ? "Next R10 · 前方三点声源，保留立体声残差" : draft.layout.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    supportBadge("本地 ✓", color: .green)
                    supportBadge(draft.usesPhase ? "离线导出用 HRTF HQ" : "导出 ✓", color: draft.usesPhase ? .orange : .green)
                    HStack(spacing: 4) {
                        supportBadge("实时输入部分支持", color: .blue)
                        Button { showLiveSupportInfo.toggle() } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showLiveSupportInfo, arrowEdge: .top) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("实时外部输入的限制").font(.headline)
                                Text("外部输入在启动时读取一次空间快照，运行期间修改参数需重启输入生效。实时输入采用前方双音箱（跳过独立中置）与自定义 HRIR 以外的本地拓扑；分解统一使用因果在线公式（忽略离线 modelVersion），采样率转换仅做 ±3000 ppm 时钟伺服 ASRC，不做整曲 FIR 升频、峰值余量或响度衰减。实时外部输入固定使用 HRTF HQ 双耳后端（不支持 PHASE）。")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                            .frame(width: 380, alignment: .leading)
                        }
                    }
                }

                if draft.layout.hasPointSources && customLabel == nil {
                    SpatialStage(settings: draft, custom: customLabel).equatable()
                } else if let customLabel {
                    Text("自定义双耳（\(customLabel)）按左右 ±\(String(format: "%.0f°", draft.sideAzimuthDeg)) 静态卷积，不使用点声源距离模型。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if draft.layout.hasPointSources {
                    DoubleParamRow(
                        descriptor: desc("sideAzimuthDeg"),
                        value: binding(\.sideAzimuthDeg),
                        range: 0...90,
                        step: 1,
                        unit: "°",
                        inactiveReason: effectiveReason("sideAzimuthDeg", raw: raw),
                        highlighted: highlightedKey == "sideAzimuthDeg"
                    )
                    .id("param:sideAzimuthDeg")
                    Text(String(format: "各布局记住的角度：双音箱 %.0f° · M/S %.0f° · 自适应 %.0f°",
                                draft.layoutAzimuths.direct ?? draft.sideAzimuthDeg,
                                draft.layoutAzimuths.msThree ?? draft.sideAzimuthDeg,
                                draft.layoutAzimuths.adaptive ?? draft.sideAzimuthDeg))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if draft.layout.usesCrossfeed {
                    DoubleParamRow(descriptor: desc("naturalCrossfeedDb"), value: binding(\.activeCrossfeedGain), range: -30...0, step: 0.5, unit: "dB", highlighted: highlightedKey == "naturalCrossfeedDb")
                        .id("param:naturalCrossfeedDb")
                    DoubleParamRow(descriptor: desc("naturalDelayMs"), value: binding(\.activeCrossfeedDelay), range: 0...1.2, step: 0.01, unit: "ms", highlighted: highlightedKey == "naturalDelayMs")
                        .id("param:naturalDelayMs")
                    DoubleParamRow(descriptor: desc("naturalCutoffHz"), value: binding(\.activeCrossfeedCutoff), range: 500...8000, step: 50, unit: "Hz", highlighted: highlightedKey == "naturalCutoffHz")
                        .id("param:naturalCutoffHz")
                }
            }
        }
    }

    private func supportBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.11), in: Capsule())
    }

    private func adaptiveDecompositionSimpleCard(reasons raw: [String: String]) -> some View {
        SettingsCard("分解模型与声像保真", subtitle: "主声留在前方音箱；模型决定怎样估计前景声与环境声。", systemImage: "waveform") {
            modelPickerBlock(compact: true)

            if !draft.hasPA {
                SettingsCallout(
                    tone: .warning,
                    text: "总环境发送量当前为 \(String(format: "%.0f%%", draft.adaptiveAmbientBlend * 100))，P/A 分解已被旁路。",
                    actionTitle: "恢复总发送为 0.6",
                    action: { edit { $0.adaptiveAmbientBlend = 0.6; if $0.next.midSend <= 0 && $0.next.sideSend <= 0 { $0.next.midSend = 0.7; $0.next.sideSend = 0.9 } } }
                )
            }

            if draft.canAdjustPAImage {
                DoubleParamRow(
                    descriptor: desc("primaryImagePreservation"),
                    value: binding(\.primaryImagePreservation),
                    range: 0...1,
                    step: 0.01,
                    inactiveReason: effectiveReason("primaryImagePreservation", raw: raw),
                    highlighted: highlightedKey == "primaryImagePreservation"
                )
                .id("param:primaryImagePreservation")
            }
        }
    }

    private func adaptiveSendSimpleCard(reasons raw: [String: String]) -> some View {
        SettingsCard("环境发送与形态", subtitle: "把抽出的环境成分按比例送往侧后或环绕，未送出的部分留在前方。", systemImage: "speaker.wave.3") {
            SettingsCallout(
                tone: .info,
                text: "「送入环境比例」不是增益：前方保留的是「输入 − 送出环境」剩下的部分。共同成分（Mid）比例调高会把更多中央信息送往外围环境（可能削弱人声），调低则人声与主体更集中留在前方。"
            )

            if draft.hasPA {
                DoubleParamRow(
                    descriptor: desc("effectiveMidSend"),
                    value: Binding(get: { store.draft.effectiveAmbientMidSend }, set: { v in edit { $0.setEffectiveAmbientMidSend(v) } }),
                    range: 0...1,
                    step: 0.01,
                    unit: "",
                    extraNote: String(format: "当前有效值 %.0f%%（内部：总发送 × Mid 比）", draft.effectiveAmbientMidSend * 100),
                    highlighted: highlightedKey == "effectiveMidSend"
                )
                .id("param:effectiveMidSend")
                DoubleParamRow(
                    descriptor: desc("effectiveSideSend"),
                    value: Binding(get: { store.draft.effectiveAmbientSideSend }, set: { v in edit { $0.setEffectiveAmbientSideSend(v) } }),
                    range: 0...1,
                    step: 0.01,
                    unit: "",
                    extraNote: String(format: "当前有效值 %.0f%% · 当前总环境发送量 %.0f%%", draft.effectiveAmbientSideSend * 100, draft.adaptiveAmbientBlend * 100),
                    highlighted: highlightedKey == "effectiveSideSend"
                )
                .id("param:effectiveSideSend")
            } else {
                Text("当前 P/A 已旁路（总环境发送为 0），环境发送滑块暂不生效；可到「分解与保护」恢复总发送。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ParamRowScaffold(
                descriptor: desc("next.ambient"),
                inactiveReason: effectiveReason("next.ambient", raw: raw),
                highlighted: highlightedKey == "next.ambient"
            ) {
                Picker("环境形态", selection: binding(\.next.ambient)) {
                    ForEach(mainAmbientChoices, id: \.self) { route in
                        Text(ambientChoiceTitle(route)).tag(route)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 340, alignment: .leading)
            }
            .id("param:next.ambient")

            if simpleKeys(in: draft).contains("next.ambientAngle") {
                DoubleParamRow(descriptor: desc("next.ambientAngle"), value: binding(\.next.ambientAngle), range: 90...165, step: 1, unit: "°", inactiveReason: effectiveReason("next.ambientAngle", raw: raw), highlighted: highlightedKey == "next.ambientAngle")
                    .id("param:next.ambientAngle")
            }
            if simpleKeys(in: draft).contains("next.diffusionAmount") {
                DoubleParamRow(descriptor: desc("next.diffusionAmount"), value: binding(\.next.diffusionAmount), range: 0...1, step: 0.01, inactiveReason: effectiveReason("next.diffusionAmount", raw: raw), highlighted: highlightedKey == "next.diffusionAmount")
                    .id("param:next.diffusionAmount")
            }
        }
    }

    private var mainAmbientChoices: [AmbientRoute] { AmbientRoute.selectableRoutes }

    private func ambientChoiceTitle(_ route: AmbientRoute) -> String {
        switch route {
        case .quad: return "四声道环绕环境床（宽环绕、低梳状）"
        case .points: return "侧后独立点声源（离散侧后包围点位）"
        case .diffuse: return "四向全通扩散（可配合参数声源映射）"
        }
    }

    private func paPlainTitle(_ version: String) -> String {
        switch version {
        case SpatialModelVersion.paramWiener: return "Wiener P2（环境抽取强）"
        case SpatialModelVersion.priorAPES: return "方向先验 APES（干声保真好）"
        case SpatialModelVersion.legacy: return "协方差 v1（均衡基线）"
        case "enhanced": return "稳健 Wiener（宽场与耳谱均衡）"
        case "classic": return "经典 PCA（极速低染色）"
        default: return SpatialModelVersion.title(version)
        }
    }

    private func paProsCons(_ selection: String) -> String {
        if draft.primaryAmbientAlgorithm == .enhanced {
            return "稳健 Wiener（enhanced）：耳谱保真与环绕宽度兼顾，实测在「四声道环绕环境床」外部化组合中拿到最宽的去相关表现（内置 EXT-1 采用）；CPU 开销低于 P2 / APES。"
        }
        if draft.primaryAmbientAlgorithm == .classic {
            return "经典 PCA：最快的分解路线，中央声像保护固定开启，不读取协方差 v1 专属滑块；配合极低环境发送时染色与梳状极低（内置 FID-1 采用）。"
        }
        switch selection {
        case SpatialModelVersion.paramWiener:
            return "环境抽取份额更足、正前方环境串音抑制较好，适合外部化推环境；注意会把更多宽干声送进环境、干声染色偏高，且基础声像保真掩膜固定。"
        case SpatialModelVersion.priorAPES:
            return "真实曲库测试中干声频谱保真与端到端还原较好，适合保真方向；环境抽取相对克制，方向证据弱时会退回协方差估计。"
        default:
            return "均衡基线，支持主声置信保护等保护与实时输入兼容；整体表现均衡可控，环境抽取不如 P2 激进。"
        }
    }

    private func modelPickerBlock(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("分解算法模型")
                    .font(.system(size: 12.5, weight: .medium))
                Text("模型版本")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            Picker("分解算法模型", selection: Binding(
                get: { store.draft.paSelection },
                set: { value in
                    edit { s in
                        if SpatialModelVersion.selectable.contains(value) {
                            s.selectPAModel(value)
                        } else if let alg = PrimaryAmbientAlgorithm(rawValue: value) {
                            s.primaryAmbientAlgorithm = alg
                        }
                    }
                }
            )) {
                Text(paPlainTitle(SpatialModelVersion.legacy)).tag(SpatialModelVersion.legacy)
                Text(paPlainTitle(SpatialModelVersion.paramWiener)).tag(SpatialModelVersion.paramWiener)
                Text(paPlainTitle(SpatialModelVersion.priorAPES)).tag(SpatialModelVersion.priorAPES)
                Text(paPlainTitle("enhanced")).tag("enhanced")
                Text(paPlainTitle("classic")).tag("classic")
                if (!SpatialModelVersion.selectable.contains(draft.paSelection) && draft.primaryAmbientAlgorithm == .covarianceModel)
                    || (draft.primaryAmbientAlgorithm != .covarianceModel && !["enhanced", "classic"].contains(draft.paSelection)) {
                    Text(draft.savedPAModelTitle + "（当前保留）").tag(draft.paSelection)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 360, alignment: .leading)
            Text(paProsCons(draft.paSelection))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func msSimpleCard(reasons raw: [String: String], proxy: ScrollViewProxy) -> some View {
        SettingsCard("M/S 中侧分频调节", subtitle: "Mid 是左右共同成分，Side 是左右差异成分；四段互补分频只改变 Side 能量。", systemImage: "slider.horizontal.3") {
            SideResponsePreview(settings: draft).equatable()
            DoubleParamRow(descriptor: desc("centerGain"), value: binding(\.centerGain), range: 0...2.5, step: 0.01, unit: "×", inactiveReason: effectiveReason("centerGain", raw: raw), highlighted: highlightedKey == "centerGain")
                .id("param:centerGain")
            DoubleParamRow(descriptor: desc("sideGain"), value: binding(\.sideGain), range: 0...3, step: 0.01, unit: "×", inactiveReason: effectiveReason("sideGain", raw: raw), highlighted: highlightedKey == "sideGain")
                .id("param:sideGain")
            ParamRowScaffold(descriptor: desc("bassMonoEnabled"), titleOverride: "低频单声道化（低于分频点的 Side 归零）", inactiveReason: effectiveReason("bassMonoEnabled", raw: raw), controlDisabled: false, inlineInHeader: true, highlighted: highlightedKey == "bassMonoEnabled") {
                Toggle("低频单声道化", isOn: binding(\.bassMonoEnabled)).labelsHidden().toggleStyle(.switch).fixedSize()
            }
            .id("param:bassMonoEnabled")
            DoubleParamRow(descriptor: desc("bassMonoHz"), value: binding(\.bassMonoHz), range: 40...300, step: 1, unit: "Hz", inactiveReason: effectiveReason("bassMonoHz", raw: raw), highlighted: highlightedKey == "bassMonoHz")
                .id("param:bassMonoHz")
            HStack {
                Spacer()
                Button("调整四段 Side 增益与分频点（进阶层）") {
                    setTier(.advanced)
                    setSimpleMenu(1)
                }
                .controlSize(.small)
            }
        }
    }

    private func roomSimpleCard(reasons raw: [String: String]) -> some View {
        SettingsCard("房间空间感与混响", subtitle: "只为前方主声添加房间反射与余韵；环境路由在上方设置。", systemImage: "house.lodge") {
            ParamRowScaffold(descriptor: desc("roomEnabledAcrossLayouts"), titleOverride: "启用房间声学（为前方声源加反射与余韵）", inactiveReason: effectiveReason("roomEnabledAcrossLayouts", raw: raw), controlDisabled: false, inlineInHeader: true, highlighted: highlightedKey == "roomEnabledAcrossLayouts") {
                Toggle("启用房间声学", isOn: binding(\.roomEnabledAcrossLayouts)).labelsHidden().toggleStyle(.switch).fixedSize()
            }
            .id("param:roomEnabledAcrossLayouts")

            if simpleKeys(in: draft).contains("erPreset") {
                ParamRowScaffold(descriptor: desc("erPreset"), inactiveReason: effectiveReason("erPreset", raw: raw), highlighted: highlightedKey == "erPreset") {
                    Picker("房间尺度", selection: binding(\.erPreset)) {
                        ForEach(SpatialReverbPreset.selectableScales) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 280, alignment: .leading)
                }
                .id("param:erPreset")
                DoubleParamRow(descriptor: desc("sideReverbBlend"), value: binding(\.sideReverbBlend), range: 0...1, step: 0.01, inactiveReason: effectiveReason("sideReverbBlend", raw: raw), highlighted: highlightedKey == "sideReverbBlend")
                    .id("param:sideReverbBlend")
            }

            if draft.usesPhase {
                ParamRowScaffold(descriptor: desc("next.lateEnabled"), titleOverride: "启用 PHASE 晚混响", inactiveReason: effectiveReason("next.lateEnabled", raw: raw), controlDisabled: false, inlineInHeader: true, highlighted: highlightedKey == "next.lateEnabled") {
                    Toggle("启用 PHASE 晚混响", isOn: binding(\.next.lateEnabled)).labelsHidden().toggleStyle(.switch).fixedSize()
                }
                .id("param:next.lateEnabled")
            }
        }
    }

    private func binauralRenderSimpleCard(reasons raw: [String: String], proxy: ScrollViewProxy) -> some View {
        SettingsCard("双耳渲染", subtitle: "将虚拟声源转换为左右耳听到的声音", systemImage: "headphones") {
            ParamRowScaffold(descriptor: desc("next.backend"), inactiveReason: effectiveReason("next.backend", raw: raw), highlighted: highlightedKey == "next.backend") {
                Picker("双耳渲染后端", selection: binding(\.next.backend)) {
                    Text("HRTF HQ · Apple 高保真双耳").tag(SpatialBackend.hrtfHQ)
                    if draft.canUsePhase || draft.next.backend == .phase {
                        Text("PHASE · 实时低串音双耳（实验）").tag(SpatialBackend.phase)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 420, alignment: .leading)
            }
            .id("param:next.backend")

            if let customLabel {
                Text("当前使用自定义双耳数据集（\(customLabel)），按静态左右卷积渲染。（自定义 HRIR 激活期间以自定义卷积替代所选渲染后端。）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if draft.usesPhase {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PHASE 实时输出至系统默认输出设备（若声音没进耳机，请确认 macOS 系统输出已切到耳机）。实测耳间串音更低、侧向电平差更大，分离感潜力更好。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("房间映射为 PHASE 自带空间混响（到「空间调校 › 房间声学」调 4 个生效项即可）。支持暂停、继续、跳转与头动追踪；不挂 Jacket 后级限幅，峰值余量由后级 Core Audio 承担。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("注意：离线 WAV 导出与离线探针/体检/曲库评分统一用 HRTF HQ 代理渲染，分数不代表 PHASE 实测；实时外部输入、M/S 三路、Crossfeed 下会自动使用 HRTF HQ。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("HRTF HQ 使用 Apple 空间混音组件高保真双耳渲染；原 Apple Auto 选项离线输出与之逐样本等价，已从常规选择精简。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("偏好更低耳间串音与更强侧向分离取向时，可在上方切换 PHASE 实时后端试听。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("自定义 HRIR / 高级渲染参数（进阶层）") {
                    setTier(.advanced)
                    setSimpleMenu(0)
                }
                .controlSize(.small)
            }
        }
    }

    private func headTrackingSimpleCard(reasons raw: [String: String]) -> some View {
        SettingsCard("头动与听者姿态", subtitle: "转头时保持声源方位稳定；灵敏度控制头动追踪的跟随倍率", systemImage: "person.crop.circle") {
            if draft.layout.usesHeadTracking {
                ParamRowScaffold(descriptor: desc("listeningPose"), inactiveReason: effectiveReason("listeningPose", raw: raw), highlighted: highlightedKey == "listeningPose") {
                    Picker("头动追踪", selection: Binding(
                        get: { currentPose },
                        set: { value in
                            edit { s in
                                s.trackingEnabled = value == .tracking
                                s.manualYawEnabled = value == .manual
                            }
                        }
                    )) {
                        ForEach(StudioListeningPose.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420, alignment: .leading)
                }
                .id("param:listeningPose")

                ParamRowScaffold(descriptor: desc("trackerSource"), inactiveReason: effectiveReason("trackerSource", raw: raw), highlighted: highlightedKey == "trackerSource") {
                    Picker("追踪来源", selection: binding(\.trackerSource)) {
                        ForEach(SpatialTrackerSource.allCases) { source in
                            Text(source.title).tag(source).disabled(source == .system && !AppleCapabilities.headTracking)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 320, alignment: .leading)
                }
                .id("param:trackerSource")

                DoubleParamRow(
                    descriptor: desc("sensitivity"),
                    titleOverride: "头动追踪灵敏度（偏航增益）",
                    value: binding(\.sensitivity),
                    range: 0.2...3,
                    step: 0.05,
                    unit: "×",
                    inactiveReason: effectiveReason("sensitivity", raw: raw),
                    extraNote: "仅在非系统托管的自动追踪（摄像头 / 耳机传感器）开启且未用手动偏航时生效。",
                    highlighted: highlightedKey == "sensitivity"
                )
                .id("param:sensitivity")

                if draft.trackingEnabled && !draft.manualYawEnabled {
                    Text("需要最大限位角、短时预测或 One-Euro 平滑时，把右上角切到「进阶」即可。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if draft.manualYawEnabled || simpleKeys(in: draft).contains("manualYawDeg") {
                    DoubleParamRow(descriptor: desc("manualYawDeg"), value: binding(\.manualYawDeg), range: -180...180, step: 1, unit: "°", inactiveReason: effectiveReason("manualYawDeg", raw: raw), extraNote: "正数表示听者向右转头，世界固定声源的相对方位随之减小。", highlighted: highlightedKey == "manualYawDeg")
                        .id("param:manualYawDeg")
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text("当前空间方案不使用头动追踪（固定双声道布局）。切换到自适应空间增强或虚拟双音箱等方案后，即可启用耳机/摄像头头动追踪与手动偏航。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .id("param:listeningPose")
            }
        }
    }

    private var currentPose: StudioListeningPose {
        draft.manualYawEnabled ? .manual : (draft.trackingEnabled ? .tracking : .fixed)
    }

    private var simpleFooterCard: some View {
        SettingsCard("参考起点与运行状态", systemImage: "wrench.and.screwdriver") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button("载入 P/A 参考配置（±30° / 环境 ±110°）") {
                        var ref = SpatialSettings.adaptiveReference.preservingYawCalibration(from: draft)
                        ref.normalize()
                        store.setDraft(ref, preservingYawCalibration: false)
                    }
                    .controlSize(.small)
                    Button("恢复当前方案默认参数…") { confirmResetDefaults = true }
                        .controlSize(.small)
                    Spacer()
                    Button("去声音主页调宏观旋钮") { navigator.open("home") }
                        .controlSize(.small)
                }
                Text("以上按钮只写入空间草稿（保留你的本机头向校准），点底部「应用更改」后生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                DisclosureGroup("查看当前播放与渲染状态") {
                    StudioLiveStatusBlock(player: playerBox.player)
                    .padding(.top, 6)
                }
                .font(.callout)
            }
        }
    }

    private func desc(_ key: String) -> SpatialParameterDescriptor {
        SpatialDspHierarchy.descriptor(for: key) ?? SpatialParameterDescriptor(
            key: key, title: key, technical: key, stage: .decode, tier: .advanced, plainEffect: ""
        )
    }
}


// MARK: - Advanced & Expert stage cards

extension SpatialStudioView {
    private var repairTrapsCard: some View {
        SettingsCard("草稿一键整理", systemImage: "wrench.and.screwdriver") {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键修复常见配置陷阱（写入草稿）")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("修复总环境发送为 0 导致的 P/A 旁路（恢复总发送与默认 Mid/Side 比）；保持当前峰值余量开关不变（线性输出模式不会被打断）。需点底部「应用更改」生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("一键修复常见陷阱") { repairCommonTrapsInDraft() }
                    .controlSize(.small)
            }
        }
    }

    func repairCommonTrapsInDraft() {
        var next = store.draft
        var pp = player.peakProtection
        SpatialPresetLinter.repairCommonTraps(&next, peakProtection: &pp)
        next.normalize()
        if pp != player.peakProtection { player.peakProtection = pp }
        store.setDraft(next, preservingYawCalibration: true)
        actionMessage = "已按常见陷阱规则整理草稿（未自动应用）。"
    }

    private struct WarningFixAction {
        let title: String
        let handler: () -> Void
    }

    @ViewBuilder
    func menuContent(reports: [SpatialDspStageReport], reasons raw: [String: String], proxy: ScrollViewProxy) -> some View {
        let idx = activeMenuIndex
        let stages = menuItems[idx].stages
        let tabReports = reports.filter { stages.contains($0.stageID) }
        switch tier {
        case .simple:
            simpleTabContent(tabIndex: idx, reasons: raw, proxy: proxy)
        case .advanced, .expert:
            let isExpert = tier == .expert
            if stages.contains(.frontAllocation) && scope == .spatialMain {
                frontLayoutPickerCard(reasons: raw)
            }
            ForEach(tabReports) { report in
                moduleCard(report, reasons: raw, proxy: proxy, isExpert: isExpert)
            }
            if stages.contains(.paDecomposition) {
                repairTrapsCard
            }
        }
    }

    private func frontLayoutPickerCard(reasons raw: [String: String]) -> some View {
        SettingsCard("空间方案与拓扑", subtitle: "方案决定整条信号链拓扑；各方案会记住自己的音箱夹角。", systemImage: "cube.transparent") {
            ParamRowScaffold(descriptor: desc("layout"), inactiveReason: effectiveReason("layout", raw: raw), highlighted: highlightedKey == "layout") {
                Picker("空间方案", selection: Binding(
                    get: { store.draft.layout },
                    set: { value in edit { $0.selectLayout(value) } }
                )) {
                    ForEach(layoutOptions) { item in
                        Text(layoutPlainDescription(item)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 440, alignment: .leading)
            }
            .id("param:layout")
            Text(draft.usesObjectScene ? "R9 · 独立对象、多点宽度与立体声底层" : draft.usesNextScene ? "Next R10 · 前方三点声源，保留立体声残差" : draft.layout.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stageSymbol(_ stage: SpatialDspStageID) -> String {
        switch stage {
        case .paDecomposition: return "waveform"
        case .paRefinement: return "slider.horizontal.3"
        case .ambienceSend: return "arrow.triangle.branch"
        case .frontAllocation: return "dot.radiowaves.left.and.right"
        case .roomAcoustics: return "house.lodge"
        case .binauralRender: return "headphones"
        case .headTracking: return "person.crop.circle"
        default: return "slider.horizontal.3"
        }
    }

    private func moduleCard(_ report: SpatialDspStageReport, reasons raw: [String: String], proxy: ScrollViewProxy, isExpert: Bool) -> some View {
        let stageHighlighted = highlightedStage == report.stageID
        return SettingsCard(report.title, subtitle: report.summary, systemImage: stageSymbol(report.stageID)) {
            HStack(spacing: 8) {
                StageStatePill(state: report.state)
                if !report.liveSupported {
                    Text("实时输入不用")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 3)
                Text(report.flow)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if report.stageID == .paDecomposition && draft.layout == .adaptive {
                modelPickerBlock(compact: true)
                    .id("param:modelVersion")
            }

            if report.stageID == .paDecomposition && draft.layout == .adaptive && draft.enabled && draft.adaptiveAmbientBlend <= 0 {
                SettingsCallout(
                    tone: .warning,
                    text: "总环境发送量为 0，离线 P/A 分解已旁路：本卡分解参数不改变干声。",
                    actionTitle: "恢复总环境发送为 0.6",
                    action: {
                        edit { s in
                            s.adaptiveAmbientBlend = 0.6
                            if s.next.midSend <= 0 && s.next.sideSend <= 0 { s.next.midSend = 0.7; s.next.sideSend = 0.9 }
                        }
                    }
                )
            }

            if report.stageID == .frontAllocation && draft.layout == .adaptive && draft.next.independentCenter && !draft.usesIndependentCenter {
                SettingsCallout(
                    tone: .warning,
                    text: "独立中置偏好已打开但当前未生效：需要协方差 P/A 激活且中置分配比例 > 0。",
                    actionTitle: "恢复双音箱并启用独立中置",
                    action: {
                        edit { s in
                            s.chooseFront(.center)
                            s.next.independentCenter = true
                            if s.next.centerAllocation <= 0 { s.next.centerAllocation = 0.35 }
                        }
                    }
                )
            }

            ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                let fix = warningFix(stage: report.stageID, warning: warning)
                SettingsCallout(
                    tone: .warning,
                    text: warning,
                    actionTitle: fix?.title,
                    action: fix?.handler
                )
            }

            if !report.warnings.isEmpty {
                HStack {
                    Spacer()
                    Button("一键修复常见陷阱（草稿）") { repairCommonTrapsInDraft() }
                        .controlSize(.small)
                }
            }

            let keys = stageKeys(for: report.stageID, isExpert: isExpert)
            if keys.isEmpty {
                Text(emptyStageMessage(for: report.stageID))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(keys, id: \.self) { key in
                        parameterControl(for: key, reasons: raw, proxy: proxy)
                            .id("param:\(key)")
                    }
                }
            }

            stageExtras(stage: report.stageID, reasons: raw, proxy: proxy, isExpert: isExpert)
        }
        .id("stage:\(report.stageID.rawValue)")
        .overlay {
            if stageHighlighted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(JacketTheme.accent, lineWidth: 2)
            }
        }
    }

    private func emptyStageMessage(for stage: SpatialDspStageID) -> String {
        switch stage {
        case .ambienceSend:
            return "当前方案不经过自适应 P/A 环境总线，也没有 M/S 四段或 Crossfeed 参数，立体声直接按所选方案渲染。"
        default:
            return "当前方案在此层级没有需要调整的主参数；如需查看全部内部字段，请切换到「专家」视图。"
        }
    }

    private func warningFix(stage: SpatialDspStageID, warning: String) -> WarningFixAction? {
        if warning.contains("没有任何湿声发送") || warning.contains("无湿声发送") {
            return WarningFixAction(title: "恢复默认房间发送") {
                edit { s in
                    s.roomEnabledAcrossLayouts = true
                    if s.sideReverbBlend <= 0 { s.sideReverbBlend = 0.3 }
                    if s.centerReverbBlend <= 0 { s.centerReverbBlend = 0.08 }
                    s.next.lateEnabled = true
                    if s.lateLevelDb < -28 || s.lateLevelDb > -10 { s.lateLevelDb = -22 }
                }
            }
        }
        if warning.contains("声像保真为 1") || warning.contains("声像保真 = 1") || warning.contains("像保真为 1") {
            return WarningFixAction(title: "将声像保真调至 0.85") {
                edit { $0.primaryImagePreservation = 0.85 }
            }
        }
        if warning.contains("不支持镜像房间") || warning.contains("回落使用 Apple Reverb") || warning.contains("回落为 Apple Reverb") {
            return WarningFixAction(title: "改用 Apple Reverb（草稿）") {
                edit { $0.next.room = .apple }
            }
        }
        if warning.contains("Mid 与 Side") && warning.contains("同时为 0") {
            return WarningFixAction(title: "恢复有效发送 0.5 / 0.6") {
                edit { s in
                    s.setEffectiveAmbientMidSend(0.5)
                    s.setEffectiveAmbientSideSend(0.6)
                }
            }
        }
        return nil
    }

    func stageKeys(for stage: SpatialDspStageID, isExpert: Bool) -> [String] {
        let all = SpatialDspHierarchy.parameterCatalog.filter { $0.stage == stage && $0.key != "modelVersion" }
        let result: [String]
        if isExpert {
            let rank: (SpatialSettingsTier) -> Int = { t in
                switch t {
                case .simple: return 0
                case .advanced: return 1
                case .expert: return 2
                }
            }
            result = all.sorted { a, b in
                let ra = rank(a.tier), rb = rank(b.tier)
                if ra != rb { return ra < rb }
                return (SpatialDspHierarchy.parameterCatalog.firstIndex(where: { $0.key == a.key }) ?? 0)
                    < (SpatialDspHierarchy.parameterCatalog.firstIndex(where: { $0.key == b.key }) ?? 0)
            }.map(\.key)
        } else if stage == .upsampling || stage == .staticLevel {
            result = all.filter { !$0.isGlobalDSP || $0.tier != .expert }.map(\.key)
        } else {
            let keys = all.filter { !$0.isGlobalDSP && $0.tier != .expert }.map(\.key)
            let advancedHiddenLCR: Set<String> = ["next.independentCenter", "next.centerAllocation"]
            result = keys.filter {
                (!advancedHiddenLCR.contains($0) && isKeyRelevantInAdvanced($0) && SpatialDspHierarchy.descriptor(for: $0)?.tier != .expert) || highlightedKey == $0
            }
        }
        guard stage == .roomAcoustics else { return result }
        if draft.usesPhase {
            let phaseRoomKeys: Set<String> = ["roomEnabledAcrossLayouts", "erPreset", "sideReverbBlend", "next.lateEnabled"]
            return result.filter { phaseRoomKeys.contains($0) }
        }
        let appleInapplicable: Set<String> = ["earlyLevelDb", "lateRt60Seconds", "lateDampingHz", "next.fdnEnabled"]
        return result.filter { key in
            if draft.usesAppleRoomControls && appleInapplicable.contains(key) { return false }
            if key == "centerReverbBlend" && draft.layout != .msThree { return false }
            return true
        }
    }

    private func isKeyRelevantInAdvanced(_ key: String) -> Bool {
        let crossfeedKeys: Set<String> = ["naturalCrossfeedDb", "naturalDelayMs", "naturalCutoffHz"]
        let msKeys: Set<String> = [
            "centerGain", "sideGain", "bassMonoEnabled", "bassMonoHz",
            "sideMidGainDb", "sideUpperMidGainDb", "sideHighGainDb"
        ]
        let adaptiveKeys: Set<String> = [
            "effectiveMidSend", "effectiveSideSend", "primaryImagePreservation",
            "primaryStatisticalShrinkage", "next.confidenceProtectionEnabled", "streamingAnalysis",
            "next.ambient", "next.ambientAngle", "next.diffusionAmount"
        ]
        if crossfeedKeys.contains(key) { return draft.layout.usesCrossfeed }
        if msKeys.contains(key) { return draft.layout == .msThree && !draft.usesNextScene }
        if adaptiveKeys.contains(key) { return draft.layout == .adaptive }
        if key == "centerReverbBlend" { return draft.layout == .msThree }
        if key == "listeningPose" || key == "trackingEnabled" || key == "manualYawEnabled" || key == "manualYawDeg" || key == "trackerSource" {
            return draft.layout.usesHeadTracking
        }
        return true
    }

    private func frontLayoutChoices(isExpert: Bool) -> [FrontLayout] {
        var list: [FrontLayout] = isExpert ? FrontLayout.allCases : [.pair]
        if !list.contains(draft.frontLayout) { list.append(draft.frontLayout) }
        return list
    }

    private func frontLayoutChoiceTitle(_ layout: FrontLayout, isExpert: Bool) -> String {
        if layout == .center {
            return "独立中置 L/C/R（纯 DSP 相干中置）"
        }
        return layout.displayTitle
    }

    @ViewBuilder
    func stageExtras(stage: SpatialDspStageID, reasons raw: [String: String], proxy: ScrollViewProxy, isExpert: Bool) -> some View {
        switch stage {
        case .paRefinement:
            Divider()
            startupExtrasContent
        case .ambienceSend:
            if draft.layout == .msThree && !draft.usesNextScene {
                Divider()
                SideResponsePreview(settings: draft).equatable()
            }
        case .frontAllocation:
            if draft.layout.hasPointSources {
                Divider()
                SpatialStage(settings: draft, custom: customLabel).equatable()
            }
            if draft.hasModel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("前方声像分配")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Picker("前方声像分配", selection: Binding(
                            get: { store.draft.frontLayout },
                            set: { choice in edit { s in s.chooseFront(choice) } }
                        )) {
                            ForEach(frontLayoutChoices(isExpert: isExpert), id: \.self) { layout in
                                Text(frontLayoutChoiceTitle(layout, isExpert: isExpert)).tag(layout)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 320, alignment: .trailing)
                    }
                    Text(isExpert
                         ? "选择「独立中置 L/C/R」用纯 DSP 相干方式抽取中央成分放到正前中置，无额外精修开销；中置分配为 0 时自动恢复为 50%。"
                         : "进阶层保留前方双音箱摆位；独立中置 L/C/R 收在专家层（当前已生效时保留显示）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .roomAcoustics:
            roomPreviewExtras
        case .binauralRender:
            HStack {
                Text("个性化空间音频")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(AppleCapabilities.profile ? "已签名授权，系统按个人配置应用" : "当前签名无权限，使用通用渲染")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .headTracking:
            trackingCalibrationExtras
        case .spatialOutput:
            spatialOutputExtras
        default:
            EmptyView()
        }
    }

    private var startupExtrasContent: some View {
        let plan = PlaybackPlan(draft, peakProtection: player.peakProtection, normalization: player.normalizationEnabled)
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent("起播准备策略", value: plan.summary)
                .font(.callout)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("首批完成后开始播放（渐进起播）", isOn: binding(\.progressiveStart))
                    .toggleStyle(.switch)
                    .disabled(plan.progressiveBlockReason != nil)
                if let reason = plan.progressiveBlockReason {
                    Text(reason + "；偏好已保留，满足条件后自动生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if player.spatialSettings.enabled && player.spatialSettings.layout == .adaptive &&
                player.spatialSettings.adaptiveAmbientBlend > 0 && !input.liveInputBusy {
                VStack(alignment: .leading, spacing: 4) {
                    Text("独听当前播放的路径（会话试听，不改预设）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("独听路径", selection: Binding(get: { input.primaryAmbientAudition }, set: { v in playerBox.player.primaryAmbientAudition = v })) {
                        ForEach(PrimaryAmbientAudition.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        }
    }

    @ViewBuilder
    private var roomPreviewExtras: some View {
        if draft.effectiveRoomEnabled {
            Divider()
            if draft.usesPhase {
                Text("PHASE 使用自带空间混响（仅前方点声源挂发送）：预设「\(draft.erPreset.title)」，线性发送 \(Int((draft.sideReverbBlend * 100).rounded()))%（直接作线性发送增益），晚混响\(draft.next.lateEnabled ? "开启" : "关闭")。RT60、高频阻尼、晚混响电平、早反射电平与八向反馈网络参数在 PHASE 下均不读取。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if draft.sideReverbBlend <= 0 {
                    Text("当前房间线性发送量为 0，PHASE 输出为干声。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                if !draft.hasArtificialRoomWetSignal {
                    Text("房间开关已打开，但当前发送量为 0 或混响已关闭，听不到人工湿声。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if draft.usesCalibratedRoom {
                    if let net = draft.earlyNetSendDb {
                        Text(String(format: "早反射净发送电平（不含路径损耗）：%+.2f dB", net))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    EarlyReflectionPreview(settings: draft).equatable()
                    if draft.usesLateRoomStage {
                        RoomDecayPreview(settings: draft).equatable()
                    }
                } else {
                    Text("Apple Reverb 使用系统工厂混响脉冲响应：衰减时间与阻尼由工厂预设决定，实测不单独读取 RT60、阻尼、早反射延迟/电平参数；主要调节工厂预设、房间发送量、Apple 混响开关与混响电平。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var spatialOutputExtras: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if draft.usesPhase {
                Text("PHASE 实时输出直连系统默认输出设备，不经过 Apple Peak Limiter（此开关在 PHASE 下不生效）；空间静态余量与音量通过 PHASE 监听者增益施加。超出 0 dBTP 的数字余量由你的 Core Audio 后级衰减承担。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if customLabel == nil {
                Text("Apple Peak Limiter 使用系统组件自身阈值（不随电平页峰值目标变化）。整曲峰值余量开启时额外检查估算真峰值。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(AppleLimiterInfo.thresholdSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("自定义 HRIR / BRIR 路径在卷积后按电平页目标值做左右联动采样峰值限幅；Apple 渲染仍用 Apple Peak Limiter 自身阈值。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("前级整曲峰值余量：\(player.peakProtection ? "开启" : "关闭") · 天花板 \(String(format: "%.1f", player.ceilingDb)) dBTP")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("前往输出与电平") {
                    navigator.open("output", anchor: "section:levels", tier: nil)
                }
                .controlSize(.small)
            }
        }
    }

    private var customHRIRRow: some View {
        ParamRowScaffold(
            descriptor: desc("customHRIR"),
            highlighted: highlightedKey == "customHRIR"
        ) {
            DisclosureGroup(isExpanded: Binding(
                get: { customHRIRExpanded || highlightedKey == "customHRIR" },
                set: { customHRIRExpanded = $0 }
            ), content: {
                VStack(alignment: .leading, spacing: 10) {
                    if let name = player.referenceHRIRName {
                        LabeledContent("本次会话的双耳数据", value: name)
                        if let customLabel {
                            Label("当前接管双耳渲染：" + customLabel, systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                        } else {
                            Text("已保留数据，当前回退到所选 Apple 后端（原因见下）。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        HStack {
                            Button("清除并返回 Apple 后端") { player.clearReferenceHRIR() }
                                .controlSize(.small)
                            Spacer()
                        }
                    }

                    Button("导入 SOFA 桥接或双音箱 BRIR JSON…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        Task { @MainActor in
                            do {
                                try await player.loadReferenceHRIR(from: url)
                                actionMessage = nil
                            } catch {
                                actionMessage = "HRIR 导入失败：" + error.localizedDescription
                            }
                        }
                    }
                    .controlSize(.small)

                    Divider()

                    if let name = player.referenceHeadphoneName {
                        LabeledContent("本次会话的 HpTF（耳机补偿）", value: name)
                        Button("旁路耳机补偿") { player.clearReferenceHeadphone() }
                            .controlSize(.small)
                    }
                    Button("导入耳机 HpTF 曲线 JSON…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        Task { @MainActor in
                            do {
                                try await player.loadReferenceHeadphone(from: url)
                                actionMessage = nil
                            } catch {
                                actionMessage = "HpTF 导入失败：" + error.localizedDescription
                            }
                        }
                    }
                    .controlSize(.small)

                    if let actionMessage {
                        Text(actionMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }

                    if player.referenceHRIRName != nil {
                        let blockers = player.customRendererBlockers(for: draft)
                        if blockers.isEmpty {
                            Text("自定义双耳当前可生效：固定头位静态卷积，不叠加距离/房间模型，跳过 P/A 与空间余量。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("自定义 HRIR 当前不会生效，将回退 Apple 后端。原因：")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                ForEach(blockers, id: \.self) { reason in
                                    Text("• " + reason)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Button("一键满足自定义 HRIR 条件（草稿）") {
                                edit { s in
                                    s.enabled = true
                                    s.layout = .directStereo
                                    s.roomEnabledAcrossLayouts = false
                                    s.next.backend = .hrtfHQ
                                    s.trackingEnabled = false
                                    s.manualYawEnabled = false
                                }
                            }
                            .controlSize(.small)
                            Text("条件已写入空间草稿，点底部「应用更改」生效。若提示采样率不匹配，请调整升频/输出采样率或重新导出对应采样率的 HRIR。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let expected = input.expectedCustomHRIROutputSampleRate {
                        Text(String(format: "当前输出预期采样率 %.0f Hz（HRIR 采样率需与其一致）", expected))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("仅支持 10 分钟以内本地曲目，不支持实时输入。BRIR 已包含房间，HpTF 只作用于自定义双耳输出。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
                .padding(.horizontal, 2)
            }, label: {
                Text(customLabel.map { "数据集与生效条件（当前：" + $0 + "）" } ?? "数据集导入与生效条件")
                    .font(.callout.weight(.medium))
            })
        }
    }

    @ViewBuilder
    private var trackingCalibrationExtras: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            if draft.trackerSource == .visionCamera && draft.trackingEnabled && !draft.manualYawEnabled {
                HStack {
                    Text("摄像头权限")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(player.spatialCameraAuthorizationText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button("请求摄像头权限") { player.requestSpatialCameraPermission() }
                        .controlSize(.small)
                    Button("打开系统权限设置") { player.openCameraPrivacySettings() }
                        .controlSize(.small)
                    Spacer()
                }
            }

            if draft.trackerSource == .system {
                Text(AppleCapabilities.headTracking
                     ? "Apple 系统托管头追需要兼容 AirPods，由系统管理校准与平滑。"
                     : "当前签名不含自动头追 entitlement，系统头追不会激活，将回退固定正前方。请改用 Core Motion 或摄像头来源。")
                    .font(.caption)
                    .foregroundStyle(AppleCapabilities.headTracking ? Color.secondary : Color.orange)
            }

            HStack(spacing: 10) {
                Button("校准正前方") {
                    let ok = player.calibrateSpatialCenter()
                    store.syncYawCalibration(from: player.spatialSettings)
                    actionMessage = ok ? "已校准当前头位为正前方（直接作用于播放器）" : "校准失败：未取得姿态数据（请确认自动追踪已开启且传感器在运行）"
                }
                .controlSize(.small)
                Button("重置校准") {
                    player.resetSpatialListener()
                    store.syncYawCalibration(from: player.spatialSettings)
                    actionMessage = "已重置校准"
                }
                .controlSize(.small)
                Spacer()
            }

            if draft.trackerSource != .system {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("左右转向映射", value: player.spatialSettings.next.yawOverride(for: draft.trackerSource) == nil ? "自动（传感器坐标）" : "已按本机校准覆盖")
                        .font(.caption)
                    Text("若物理右转仍显示头部向左：先正视屏幕点「校准正前方」，再向右转约 20° 后点下方按钮。本机校准随预设应用保留，曲目切换不会改变它。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("识别当前姿态为右转") {
                            let ok = player.confirmRightTurnDirection()
                            store.syncYawCalibration(from: player.spatialSettings)
                            actionMessage = ok ? "校准成功，已保存此姿态来源的方向" : "未取得有效偏航：请先校准正前方，再向右转至少 12° 后重试。"
                        }
                        .controlSize(.small)
                        .disabled(input.liveInputBusy)
                        Button("恢复自动方向（草稿）") {
                            edit { $0.next.setYawOverride(nil, for: $0.trackerSource) }
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                }
            }

            if dirty {
                Text("校准按钮直接写入当前播放器与本机校准记录（不等草稿应用，撤销草稿也不会撤销校准）；其他未应用参数仍保留在草稿中。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            StudioLiveStatusLabel(player: playerBox.player)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let actionMessage {
                Text(actionMessage)
                    .font(.caption)
                    .foregroundStyle(JacketTheme.accent)
            }
        }
    }
}


// MARK: - Per-key parameter bindings

extension SpatialStudioView {
    private func playerBinding<T>(_ keyPath: ReferenceWritableKeyPath<AudioPlayer, T>) -> Binding<T> {
        Binding(get: { self.player[keyPath: keyPath] }, set: { self.player[keyPath: keyPath] = $0 })
    }

    private func dbl(
        _ key: String,
        raw: [String: String],
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        unit: String? = nil,
        title: String? = nil,
        reason: String?? = nil,
        disabled: Bool? = nil,
        extra: String? = nil,
        fix: (title: String, run: () -> Void)? = nil
    ) -> AnyView {
        AnyView(DoubleParamRow(
            descriptor: desc(key),
            titleOverride: title,
            value: value,
            range: range,
            step: step,
            unit: unit,
            inactiveReason: reason ?? effectiveReason(key, raw: raw),
            extraNote: extra,
            controlDisabled: disabled,
            highlighted: highlightedKey == key,
            fixTitle: fix?.title,
            fixAction: fix?.run
        ))
    }

    private func dblEdit(
        _ key: String,
        raw: [String: String],
        _ keyPath: WritableKeyPath<SpatialSettings, Double>,
        range: ClosedRange<Double>,
        step: Double,
        unit: String? = nil,
        reason: String?? = nil,
        disabled: Bool? = nil,
        extra: String? = nil
    ) -> AnyView {
        dbl(key, raw: raw, value: binding(keyPath), range: range, step: step, unit: unit, reason: reason, disabled: disabled, extra: extra)
    }

    private func tog(
        _ key: String,
        raw: [String: String],
        label: String? = nil,
        value: Binding<Bool>,
        disabled: Bool = false,
        reason: String?? = nil,
        extra: String? = nil
    ) -> AnyView {
        AnyView(ParamRowScaffold(
            descriptor: desc(key),
            titleOverride: label,
            inactiveReason: reason ?? effectiveReason(key, raw: raw),
            extraNote: extra,
            controlDisabled: disabled,
            inlineInHeader: true,
            highlighted: highlightedKey == key
        ) {
            Toggle(label ?? desc(key).title, isOn: value)
                .labelsHidden()
                .toggleStyle(.switch)
                .fixedSize()
        })
    }

    private func roomEnableFix(key: String) -> (title: String, run: () -> Void)? {
        guard draft.layout.supportsRoom, !draft.roomEnabledAcrossLayouts else { return nil }
        let roomKeys: Set<String> = [
            "sideReverbBlend", "centerReverbBlend", "earlyLevelDb",
            "lateLevelDb", "lateRt60Seconds", "lateDampingHz", "erPreset", "next.room"
        ]
        guard roomKeys.contains(key) else { return nil }
        return ("开启房间声学", {
            edit { s in
                s.roomEnabledAcrossLayouts = true
                if s.sideReverbBlend <= 0 && s.centerReverbBlend <= 0 { s.sideReverbBlend = 0.3 }
            }
        })
    }

    private func globalApplyNote(_ prefix: String) -> String {
        "\(prefix)：直接写入播放器设置（不走空间草稿），修改后点下方按钮应用到当前曲目（保留播放进度）。"
    }

    @ViewBuilder
    private func globalApplyButton(_ title: String) -> some View {
        HStack(spacing: 10) {
            Button(title) { player.applyDSPSettingsToCurrentTrack() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!input.hasCurrentTrack || input.liveInputBusy)
            Text(!input.hasCurrentTrack ? "当前无本地曲目，随下次播放生效" : "立即重载当前曲目并保留播放位置")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    func parameterControl(for key: String, reasons raw: [String: String], proxy: ScrollViewProxy) -> AnyView {
        switch key {
        // MARK: L0 Decode
        case "enabled":
            return tog(key, raw: raw, label: "空间音频总开关", value: binding(\.enabled), disabled: false, reason: nil)
        case "layout":
            return AnyView(ParamRowScaffold(descriptor: desc(key), controlDisabled: false, highlighted: highlightedKey == key) {
                Picker("空间方案", selection: Binding(
                    get: { store.draft.layout },
                    set: { v in edit { $0.selectLayout(v) } }
                )) {
                    ForEach(layoutOptions) { item in
                        Text(layoutPlainDescription(item)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 360, alignment: .leading)
            })

        // MARK: L1 SRC (global)
        case "upsampling":
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                tog(key, raw: raw, label: "启用升频", value: playerBinding(\.upsamplingEnabled), disabled: false, reason: nil,
                    extra: globalApplyNote("全局升频开关"))
                globalApplyButton("将升频设置应用到当前曲目")
            })
        case "converter":
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                ParamRowScaffold(descriptor: desc(key), controlDisabled: false, highlighted: highlightedKey == key) {
                    Picker("转换器", selection: playerBinding(\.srcMode)) {
                        ForEach(SRCMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 340, alignment: .leading)
                }
                globalApplyButton("将升频设置应用到当前曲目")
            })
        case "factor":
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                ParamRowScaffold(descriptor: desc(key), inactiveReason: !player.upsamplingEnabled ? "升频开关已关闭。" : nil, controlDisabled: false, highlighted: highlightedKey == key) {
                    Picker("升频倍率", selection: Binding(
                        get: { input.effectiveUpsamplingFactor },
                        set: { player.upsamplingFactor = $0 }
                    )) {
                        Text("2×（88.2 / 96 kHz）").tag(2)
                        Text("4×（176.4 / 192 kHz）").tag(4)
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 280, alignment: .leading)
                }
                globalApplyButton("将升频设置应用到当前曲目")
            })
        case "designSpec":
            let s = player.designSpec
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                ParamRowScaffold(descriptor: desc(key), controlDisabled: false, highlighted: highlightedKey == key) {
                    HStack {
                        Text("\(s.interpolation.rawValue) · \(s.designMethod.shortName) · \(s.phaseResponse.rawValue) · 通带 \(String(format: "%.1f", s.passbandEdgeHz / 1000)) kHz · 阻带 -\(Int(s.stopbandAttenuationDb)) dB")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("前往升频与滤波编辑") {
                            navigator.open("src", anchor: "param:designSpec", tier: nil)
                        }
                        .controlSize(.small)
                    }
                }
                globalApplyButton("将升频设置应用到当前曲目")
            })

        // MARK: L2 Static level (global)
        case "peakProtection":
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                tog(key, raw: raw, label: "整曲峰值余量", value: playerBinding(\.peakProtection), disabled: false, reason: nil,
                    extra: globalApplyNote("全局静态峰值保护（静态衰减不动态压缩）"))
                globalApplyButton("将电平设置应用到当前曲目")
            })
        case "ceilingDb":
            return AnyView(DoubleParamRow(
                descriptor: desc(key),
                value: Binding(get: { player.ceilingDb }, set: { player.ceilingDb = min(-0.1, max(-6, $0)) }),
                range: -6 ... -0.1, step: 0.1, unit: "dB",
                extraNote: globalApplyNote("全局峰值天花板"),
                highlighted: highlightedKey == key
            ))
        case "normalization":
            return AnyView(VStack(alignment: .leading, spacing: 12) {
                tog(key, raw: raw, label: "响度向下归一（不提升安静曲目）", value: playerBinding(\.normalizationEnabled), disabled: false, reason: nil)
                if player.normalizationEnabled {
                    HStack(spacing: 10) {
                        Text("目标响度")
                            .font(.system(size: 12))
                        Slider(value: Binding(
                            get: { player.normalizationTargetLufs },
                            set: { player.normalizationTargetLufs = min(-6, max(-30, $0)) }
                        ), in: -30 ... -6, step: 0.5)
                        Text(String(format: "%.1f LUFS", player.normalizationTargetLufs))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 74, alignment: .trailing)
                    }
                }
                globalApplyButton("将电平设置应用到当前曲目")
            })

        // MARK: L3 P/A decomposition
        case "primaryAmbientAlgorithm":
            return AnyView(ParamRowScaffold(descriptor: desc(key), controlDisabled: false, highlighted: highlightedKey == key) {
                Picker("分解算法族", selection: Binding(
                    get: { store.draft.primaryAmbientAlgorithm },
                    set: { v in edit { $0.primaryAmbientAlgorithm = v } }
                )) {
                    ForEach(PrimaryAmbientAlgorithm.allCases) { alg in
                        Text(alg.title).tag(alg)
                    }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 320, alignment: .leading)
            })
        case "modelVersion":
            return AnyView(VStack(alignment: .leading, spacing: 4) {
                ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), highlighted: highlightedKey == key) {
                    Picker("模型版本", selection: Binding(
                        get: { store.draft.modelVersion },
                        set: { v in edit { $0.selectPAModel(v) } }
                    )) {
                        Text(paPlainTitle(SpatialModelVersion.legacy)).tag(SpatialModelVersion.legacy)
                        Text(paPlainTitle(SpatialModelVersion.paramWiener)).tag(SpatialModelVersion.paramWiener)
                        Text(paPlainTitle(SpatialModelVersion.priorAPES)).tag(SpatialModelVersion.priorAPES)
                        if !SpatialModelVersion.selectable.contains(store.draft.modelVersion) {
                            Text(SpatialModelVersion.title(store.draft.modelVersion) + "（当前保留）").tag(store.draft.modelVersion)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 360, alignment: .leading)
                }
                if draft.primaryAmbientAlgorithm == .covarianceModel {
                    modelPickerProsConsInline
                }
            })
        case "primaryImagePreservation":
            let reason = draft.canAdjustPAImage ? nil : effectiveReason(key, raw: raw)
            return dbl(key, raw: raw, value: binding(\.primaryImagePreservation), range: 0...1, step: 0.01,
                       reason: reason,
                       disabled: reason != nil && !draft.hasModel,
                       extra: draft.effectiveModelVersion == SpatialModelVersion.paramWiener ? "提示：P2 基础掩膜固定，不读取此项。" : nil)
        case "primaryImbalanceConstraint":
            return dblEdit(key, raw: raw, \.primaryImbalanceConstraint, range: 0...1, step: 0.01)
        case "primaryAmbientLearning":
            return dblEdit(key, raw: raw, \.primaryAmbientLearning, range: 0...1, step: 0.01)
        case "primaryStatisticalShrinkage":
            return dblEdit(key, raw: raw, \.primaryStatisticalShrinkage, range: 0...1, step: 0.01)

        // MARK: L4 protection and streaming
        case "next.confidenceProtectionEnabled":
            let nonV1 = draft.hasModel && draft.effectiveModelVersion != SpatialModelVersion.legacy
            return tog(key, raw: raw, value: binding(\.next.confidenceProtectionEnabled), disabled: nonV1,
                       reason: (draft.hasModel && !nonV1) ? nil : effectiveReason(key, raw: raw))
        case "streamingAnalysis":
            let r = effectiveReason(key, raw: raw)
            return tog(key, raw: raw, value: binding(\.streamingAnalysis), disabled: false,
                       reason: r == "流式分块开关未开启。" ? nil : r)

        // MARK: L5 Ambience send
        case "adaptiveAmbientBlend":
            return dbl(key, raw: raw, value: binding(\.adaptiveAmbientBlend), range: 0...1, step: 0.01,
                       disabled: draft.layout == .adaptive ? false : (effectiveReason(key, raw: raw) != nil ? true : false),
                       extra: "调至 0 会旁路 P/A 分解；非零时作为总预算与 Mid/Side 比值相乘得到有效发送。")
        case "effectiveMidSend":
            return dbl(key, raw: raw, value: Binding(
                get: { store.draft.effectiveAmbientMidSend },
                set: { v in edit { $0.setEffectiveAmbientMidSend(v) } }
            ), range: 0...1, step: 0.01, extra: String(format: "估计残余环境中有 %.0f%% 送往环境总线、%.0f%% 留在前方（未参与分解的干声始终完整保留）。", draft.effectiveAmbientMidSend * 100, (1 - draft.effectiveAmbientMidSend) * 100))
        case "effectiveSideSend":
            return dbl(key, raw: raw, value: Binding(
                get: { store.draft.effectiveAmbientSideSend },
                set: { v in edit { $0.setEffectiveAmbientSideSend(v) } }
            ), range: 0...1, step: 0.01, extra: String(format: "送往环境的比例 %.0f%% · 总环境发送量 %.0f%%", draft.effectiveAmbientSideSend * 100, draft.adaptiveAmbientBlend * 100))
        case "next.midSend":
            return dbl(key, raw: raw, value: binding(\.next.midSend), range: 0...1, step: 0.01,
                       title: "Mid 相对发送比（内部比值）",
                       disabled: !draft.hasPA,
                       extra: "高级内部比值（建议改用有效发送滑块）：有效共同成分发送 = 总环境发送量 × 此比值。")
        case "next.sideSend":
            return dbl(key, raw: raw, value: binding(\.next.sideSend), range: 0...1, step: 0.01,
                       title: "Side 相对发送比（内部比值）",
                       disabled: !draft.hasPA,
                       extra: "高级内部比值（建议改用有效发送滑块）：有效差异成分发送 = 总环境发送量 × 此比值。")
        case "next.ambient":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), highlighted: highlightedKey == key) {
                Picker("环境形态", selection: binding(\.next.ambient)) {
                    ForEach(mainAmbientChoices, id: \.self) { route in
                        Text(ambientChoiceTitle(route)).tag(route)
                    }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 340, alignment: .leading)
            })
        case "next.ambientAngle":
            return dblEdit(key, raw: raw, \.next.ambientAngle, range: 90...165, step: 1, unit: "°")
        case "next.diffusionAmount":
            return dblEdit(key, raw: raw, \.next.diffusionAmount, range: 0...1, step: 0.01)
        case "experiments.parametricScene":
            return tog(key, raw: raw, value: binding(\.experiments.parametricScene),
                       disabled: draft.layout == .adaptive ? !draft.canUseParametricScene : false)
        case "bassMonoEnabled":
            return tog(key, raw: raw, value: binding(\.bassMonoEnabled), disabled: false)
        case "bassMonoHz":
            return dblEdit(key, raw: raw, \.bassMonoHz, range: 40...300, step: 1, unit: "Hz")
        case "sideMidCrossoverHz":
            let eff = SpatialPrepConfig(settings: draft).sideMidCrossoverHz
            return dbl(key, raw: raw, value: binding(\.sideMidCrossoverHz), range: 500...8000, step: 10, unit: "Hz",
                       extra: abs(eff - draft.sideMidCrossoverHz) > 0.5 ? String(format: "DSP 内强制递增后的实际分界：%.0f Hz", eff) : nil)
        case "hfSoftenFcHz":
            return dbl(key, raw: raw, value: binding(\.hfSoftenFcHz), range: 1000...18000, step: 50, unit: "Hz",
                       extra: abs(draft.effectiveSideHighCrossoverHz - draft.hfSoftenFcHz) > 0.5 ? String(format: "DSP 内强制递增后的实际分界：%.0f Hz", draft.effectiveSideHighCrossoverHz) : nil)
        case "sideLowGainDb":
            return dblEdit(key, raw: raw, \.sideLowGainDb, range: -18...6, step: 0.5, unit: "dB")
        case "sideMidGainDb":
            return dblEdit(key, raw: raw, \.sideMidGainDb, range: -18...6, step: 0.5, unit: "dB")
        case "sideUpperMidGainDb":
            return dblEdit(key, raw: raw, \.sideUpperMidGainDb, range: -18...6, step: 0.5, unit: "dB")
        case "sideHighGainDb":
            return dblEdit(key, raw: raw, \.sideHighGainDb, range: -18...6, step: 0.5, unit: "dB")
        case "naturalCrossfeedDb":
            return dbl(key, raw: raw, value: binding(\.activeCrossfeedGain), range: -30...0, step: 0.5, unit: "dB")
        case "naturalDelayMs":
            return dbl(key, raw: raw, value: binding(\.activeCrossfeedDelay), range: 0...1.2, step: 0.01, unit: "ms")
        case "naturalCutoffHz":
            return dbl(key, raw: raw, value: binding(\.activeCrossfeedCutoff), range: 500...8000, step: 50, unit: "Hz")

        // MARK: L6 Front allocation & geometry
        case "sideAzimuthDeg":
            return dblEdit(key, raw: raw, \.sideAzimuthDeg, range: 0...90, step: 1, unit: "°")
        case "speakerRadiusMeters":
            return dblEdit(key, raw: raw, \.speakerRadiusMeters, range: 0.3...5, step: 0.05, unit: "m")
        case "sideDistanceFactor":
            return dblEdit(key, raw: raw, \.sideDistanceFactor, range: 0.3...3, step: 0.05, unit: "×")
        case "distanceReferenceMeters":
            return dblEdit(key, raw: raw, \.distanceReferenceMeters, range: 0.2...10, step: 0.1, unit: "m")
        case "distanceRolloffFactor":
            return dblEdit(key, raw: raw, \.distanceRolloffFactor, range: 0...4, step: 0.05)
        case "sideElevationMeters":
            return dblEdit(key, raw: raw, \.sideElevationMeters, range: -1...1, step: 0.05, unit: "m")
        case "centerElevationMeters":
            return dblEdit(key, raw: raw, \.centerElevationMeters, range: -1...1, step: 0.05, unit: "m")
        case "centerDistanceFactor":
            return dblEdit(key, raw: raw, \.centerDistanceFactor, range: 0.3...3, step: 0.05, unit: "×")
        case "next.independentCenter":
            return tog(key, raw: raw, value: Binding(
                get: { store.draft.next.independentCenter },
                set: { v in edit { s in if v { s.chooseFront(.center) } else { s.next.independentCenter = false } } }
            ), disabled: !draft.hasModel,
               reason: draft.hasModel ? (draft.next.independentCenter && !draft.usesIndependentCenter ? "需中置分配比例 > 0。" : nil) : effectiveReason(key, raw: raw),
               extra: "开启后按下方比例抽取稳定中央成分；需协方差 P/A 激活时生效，关闭即恢复双音箱。")
        case "next.centerAllocation":
            return dbl(key, raw: raw, value: binding(\.next.centerAllocation), range: 0...1, step: 0.05,
                       reason: (!draft.usesIndependentCenter && draft.next.independentCenter) ? "独立中置当前未生效（检查中置分配是否大于 0）" : nil,
                       disabled: false)
        case "centerGain":
            return dblEdit(key, raw: raw, \.centerGain, range: 0...2.5, step: 0.01, unit: "×")
        case "sideGain":
            return dblEdit(key, raw: raw, \.sideGain, range: 0...3, step: 0.01, unit: "×")

        // MARK: L7 Room acoustics
        case "roomEnabledAcrossLayouts":
            return tog(key, raw: raw, value: binding(\.roomEnabledAcrossLayouts),
                       disabled: !draft.layout.supportsRoom,
                       reason: draft.layout.supportsRoom ? nil : effectiveReason(key, raw: raw))
        case "next.room":
            return AnyView(ParamRowScaffold(
                descriptor: desc(key),
                inactiveReason: effectiveReason(key, raw: raw),
                extraNote: draft.effectiveRoomEngine != draft.next.room ? "当前布局不支持分频镜像房间，已回退使用 Apple Reverb（偏好保留）。" : nil,
                highlighted: highlightedKey == key
            ) {
                Picker("房间引擎", selection: Binding(
                    get: { store.draft.effectiveRoomEngine },
                    set: { v in edit { $0.next.room = v } }
                )) {
                    Text("Apple Reverb（工厂混响）").tag(RoomEngine.apple)
                    Text("分频镜像 + Jacket 晚混响").tag(RoomEngine.calibrated)
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 340, alignment: .leading)
            })
        case "erPreset":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), extraNote: draft.usesPhase ? "映射为 PHASE 自带空间混响预设（板式映射为中混响室），衰减与阻尼由 PHASE 预设决定。" : nil, highlighted: highlightedKey == key, fixTitle: roomEnableFix(key: key)?.title, fixAction: roomEnableFix(key: key)?.run) {
                Picker("房间尺度", selection: binding(\.erPreset)) {
                    ForEach(SpatialReverbPreset.selectableScales) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 280, alignment: .leading)
            })
        case "sideReverbBlend":
            return dbl(key, raw: raw, value: binding(\.sideReverbBlend), range: 0...1, step: 0.01, extra: draft.usesPhase ? "PHASE 线性房间发送量：0–100% 直接对应线性发送增益（0–1），不受晚混响电平滑块影响。" : nil, fix: roomEnableFix(key: key))
        case "centerReverbBlend":
            return dbl(key, raw: raw, value: binding(\.centerReverbBlend), range: 0...1, step: 0.01, fix: roomEnableFix(key: key))
        case "earlyLevelDb":
            return dbl(key, raw: raw, value: binding(\.earlyLevelDb), range: -60...0, step: 0.5, unit: "dB", fix: roomEnableFix(key: key))
        case "lateLevelDb":
            let lateFix: (title: String, run: () -> Void)? = !draft.next.lateEnabled && draft.effectiveRoomEnabled
                ? ("开启晚混响", { edit { $0.next.lateEnabled = true } })
                : roomEnableFix(key: key)
            return dbl(key, raw: raw, value: binding(\.lateLevelDb), range: -60...0, step: 0.5, unit: "dB", fix: lateFix)
        case "lateRt60Seconds":
            return dbl(key, raw: raw, value: binding(\.lateRt60Seconds), range: 0.1...4, step: 0.05, unit: "s",
                       extra: String(format: "乘当前房间尺度后设计 RT60 ≈ %.2f s", draft.lateRt60Seconds * draft.erPreset.roomScale),
                       fix: roomEnableFix(key: key))
        case "lateDampingHz":
            return dbl(key, raw: raw, value: binding(\.lateDampingHz), range: 800...16000, step: 100, unit: "Hz", fix: roomEnableFix(key: key))
        case "next.lateEnabled":
            return tog(key, raw: raw, label: draft.usesPhase ? "启用 PHASE 晚混响" : (draft.usesAppleRoomControls ? "启用 Apple Reverb" : "晚混响开关"),
                       value: binding(\.next.lateEnabled), disabled: false,
                       extra: draft.usesPhase ? "控制 PHASE 自带晚混响尾音开关；早反射在房间开启且房间发送量大于 0 时送入。" : (draft.usesAppleRoomControls ? "Apple 引擎下此开关控制整个 Apple 工厂湿声阶段。" : nil))
        case "next.fdnEnabled":
            return tog(key, raw: raw, value: binding(\.next.fdnEnabled), disabled: false,
                       extra: draft.next.fdnEnabled
                        ? SpatialSettings.fdnCostDescription(durationSeconds: input.currentTrackDuration, sampleRate: input.currentTrackSampleRate ?? 48_000)
                        : nil)
        // MARK: L8 Binaural render
        case "next.backend":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), highlighted: highlightedKey == key) {
                Picker("双耳渲染后端", selection: binding(\.next.backend)) {
                    Text("HRTF HQ · Apple 高保真双耳").tag(SpatialBackend.hrtfHQ)
                    Text("PHASE · 实时低串音双耳（实验）").tag(SpatialBackend.phase)
                        .disabled(!draft.canUsePhase && draft.next.backend != .phase)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 420, alignment: .leading)
            })
        case "customHRIR":
            return AnyView(customHRIRRow)

        // MARK: L9 Head tracking
        case "listeningPose":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), controlDisabled: !draft.layout.usesHeadTracking, highlighted: highlightedKey == key) {
                Picker("听者姿态模式", selection: Binding(
                    get: { currentPose },
                    set: { value in
                        edit { s in
                            s.trackingEnabled = value == .tracking
                            s.manualYawEnabled = value == .manual
                        }
                    }
                )) {
                    ForEach(StudioListeningPose.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 420, alignment: .leading)
            })
        case "trackerSource":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), controlDisabled: false, highlighted: highlightedKey == key) {
                Picker("姿态来源", selection: binding(\.trackerSource)) {
                    ForEach(SpatialTrackerSource.allCases) { source in
                        Text(source.title).tag(source).disabled(source == .system && !AppleCapabilities.headTracking)
                    }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 340, alignment: .leading)
            })
        case "trackingEnabled":
            return tog(key, raw: raw, value: Binding(
                get: { store.draft.trackingEnabled },
                set: { v in edit { s in s.trackingEnabled = v; if v { s.manualYawEnabled = false } } }
            ), disabled: !draft.layout.usesHeadTracking, reason: draft.layout.usesHeadTracking ? nil : effectiveReason(key, raw: raw))
        case "manualYawEnabled":
            return tog(key, raw: raw, value: Binding(
                get: { store.draft.manualYawEnabled },
                set: { v in edit { s in s.manualYawEnabled = v; if v { s.trackingEnabled = false } } }
            ), disabled: !draft.layout.usesHeadTracking, reason: draft.layout.usesHeadTracking ? nil : effectiveReason(key, raw: raw))
        case "manualYawDeg":
            let yawFix: (title: String, run: () -> Void)? = !draft.manualYawEnabled && draft.layout.usesHeadTracking
                ? ("开启手动偏航", { edit { s in s.manualYawEnabled = true; s.trackingEnabled = false } })
                : nil
            return dbl(key, raw: raw, value: binding(\.manualYawDeg), range: -180...180, step: 1, unit: "°", fix: yawFix)
        case "sensitivity":
            return dblEdit(key, raw: raw, \.sensitivity, range: 0.2...3, step: 0.05, unit: "×")
        case "maxYawDeg":
            return dblEdit(key, raw: raw, \.maxYawDeg, range: 5...120, step: 1, unit: "°")
        case "smoothing":
            return dblEdit(key, raw: raw, \.smoothing, range: 0...1, step: 0.01)
        case "next.predictionMS":
            return dbl(key, raw: raw, value: binding(\.next.predictionMS), range: 0...45, step: 1, unit: "ms",
                       extra: "0 = 关闭短时预测；大于 0 时按角速度外推补偿滤波与传感器延迟（内部最多偏移 ±5°）。")
        case "next.translation":
            return tog(key, raw: raw, value: binding(\.next.translation), disabled: false)
        case "oneEuroMinCutoff":
            return dblEdit(key, raw: raw, \.oneEuroMinCutoff, range: 0.05...10, step: 0.05, unit: "Hz")
        case "oneEuroBeta":
            return dblEdit(key, raw: raw, \.oneEuroBeta, range: 0...2, step: 0.005)
        case "oneEuroDerivativeCutoff":
            return dblEdit(key, raw: raw, \.oneEuroDerivativeCutoff, range: 0.05...10, step: 0.05, unit: "Hz")
        case "pitchSign":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), highlighted: highlightedKey == key) {
                Picker("俯仰方向符号", selection: Binding(
                    get: { store.draft.pitchSign < 0 ? -1.0 : 1.0 },
                    set: { v in edit { $0.pitchSign = v } }
                )) {
                    Text("正常 (+1)").tag(1.0)
                    Text("翻转 (−1)").tag(-1.0)
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 200, alignment: .leading)
            })
        case "rollSign":
            return AnyView(ParamRowScaffold(descriptor: desc(key), inactiveReason: effectiveReason(key, raw: raw), highlighted: highlightedKey == key) {
                Picker("侧倾方向符号", selection: Binding(
                    get: { store.draft.rollSign < 0 ? -1.0 : 1.0 },
                    set: { v in edit { $0.rollSign = v } }
                )) {
                    Text("正常 (+1)").tag(1.0)
                    Text("翻转 (−1)").tag(-1.0)
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 200, alignment: .leading)
            })
        case "experiments.softYawLimit":
            return tog(key, raw: raw, value: binding(\.experiments.softYawLimit), disabled: false, reason: nil)
        case "yawOverride":
            return AnyView(ParamRowScaffold(descriptor: desc(key), extraNote: "按当前姿态来源记忆，属于本机校准；导出预设剔除，应用预设保留。", controlDisabled: false, highlighted: highlightedKey == key) {
                Picker("本机偏航方向校准", selection: Binding(
                    get: { store.draft.next.yawOverride(for: store.draft.trackerSource) ?? 0.0 },
                    set: { v in edit { s in s.next.setYawOverride(v == 0 ? nil : v, for: s.trackerSource) } }
                )) {
                    Text("自动").tag(0.0)
                    Text("传感器负角 → 右转").tag(-1.0)
                    Text("传感器正角 → 右转").tag(1.0)
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 240, alignment: .leading)
            })

        // MARK: L10 Spatial output
        case "outputLimiter":
            return tog(key, raw: raw, value: binding(\.outputLimiter),
                       disabled: !AppleCapabilities.limiter && customLabel == nil && !draft.outputLimiter,
                       reason: draft.outputLimiter ? effectiveReason(key, raw: raw) : nil)
        case "spatialHeadroom":
            let active = player.peakProtection && draft.enabled && !customBinauralActive
            return AnyView(ParamRowScaffold(descriptor: desc(key), controlDisabled: false, highlighted: highlightedKey == key) {
                HStack(spacing: 10) {
                    Text(active ? "已随整曲峰值余量启用（静态保守衰减，位于 HRTF 前，不会提升电平）" : "当前未启用（需开启整曲峰值余量且空间预处理产出总线）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("前往输出与电平") { navigator.open("output", anchor: "section:levels", tier: nil) }
                        .controlSize(.small)
                }
            })

        default:
            return AnyView(Text("参数 \(key) 请切换到专家视图或前往对应页面查看。").font(.caption))
        }
    }

    private var modelPickerProsConsInline: some View {
        Text(paProsCons(draft.paSelection))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.leading, 10)
    }
}

private struct StudioLiveStatusBlock: View {
    @ObservedObject var player: AudioPlayer
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("已应用信号路径", value: player.spatialRenderSummary)
                .font(.caption)
            LabeledContent("运行状态", value: player.spatialStatusText)
                .font(.caption)
            if !player.rendererNote.isEmpty { Text(player.rendererNote).font(.caption).foregroundStyle(.secondary) }
            if !player.guidanceStatus.isEmpty { Text(player.guidanceStatus).font(.caption).foregroundStyle(.secondary) }
            if !player.preparationStage.isEmpty {
                LabeledContent("当前准备任务", value: player.preparationStage).font(.caption)
                if player.preparedFraction > 0 { ProgressView(value: player.preparedFraction) }
            }
        }
    }
}

private struct StudioLiveStatusLabel: View {
    @ObservedObject var player: AudioPlayer
    var body: some View { Text(player.spatialStatusText) }
}
