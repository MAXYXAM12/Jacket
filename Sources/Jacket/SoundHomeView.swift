import JacketCore
import SwiftUI

enum HomeGoalKind: String, CaseIterable, Identifiable {
    case external, bypass, fidelity, immersive
    var id: String { rawValue }

    var title: String {
        switch self {
        case .bypass: return "原声直通"
        case .external: return "宽场外部化"
        case .fidelity: return "保真还原"
        case .immersive: return "沉浸包围"
        }
    }

    var symbol: String {
        switch self {
        case .bypass: return "waveform"
        case .external: return "scope"
        case .fidelity: return "hifispeaker.2"
        case .immersive: return "speaker.wave.3.fill"
        }
    }

    var detail: String {
        switch self {
        case .bypass: return "关闭空间处理，输出原始立体声。适合核对录音本来面目。"
        case .external: return "声场探出头外、主体依然清晰，适合流行、器乐与日常聆听。"
        case .fidelity: return "最大限度保留原始音色与声像，仅做克制的双耳空间还原。"
        case .immersive: return "更强侧后包围与房间余韵，适合现场、影视与氛围感录音。"
        }
    }

    var color: Color {
        switch self {
        case .bypass: return .secondary
        case .external: return .blue
        case .fidelity: return .purple
        case .immersive: return .teal
        }
    }
}

enum SpatialGoalQuickApply {
    private static func goalPreset(for kind: HomeGoalKind) -> ListeningPreset? {
        switch kind {
        case .bypass:
            return nil
        case .external:
            return bundledPreset(prefix: "EXT-1", fallbackCategory: "外部化")
        case .fidelity:
            return bundledPreset(prefix: "FID-1", fallbackCategory: "保真")
        case .immersive:
            return bundledPreset(prefix: "EXT-2", fallbackCategory: "外部化")
        }
    }

    @MainActor
    static func targetSpatial(for kind: HomeGoalKind, player: AudioPlayer) -> SpatialSettings {
        if kind != .bypass, let preset = goalPreset(for: kind) {
            return preset.spatial.preservingYawCalibration(from: player.spatialSettings)
        }
        switch kind {
        case .bypass:
            var s = player.spatialSettings
            s.enabled = false
            s.normalize()
            return s
        case .external:
            var s = SpatialSettings.adaptiveReference.preservingYawCalibration(from: player.spatialSettings)
            s.enabled = true
            s.selectLayout(.adaptive)
            s.selectPAModel(SpatialModelVersion.legacy)
            s.next.backend = .hrtfHQ
            s.sideAzimuthDeg = 32
            s.layoutAzimuths.set(32, for: .adaptive)
            s.next.ambient = .diffuse
            s.next.ambientAngle = 118
            s.next.diffusionAmount = 0.75
            s.adaptiveAmbientBlend = 0.65
            s.next.midSend = 0.72
            s.next.sideSend = 0.9
            s.primaryImagePreservation = 0.5
            s.roomEnabledAcrossLayouts = false
            s.normalize()
            return s
        case .fidelity:
            var s = SpatialSettings.adaptiveReference.preservingYawCalibration(from: player.spatialSettings)
            s.enabled = true
            s.selectLayout(.adaptive)
            s.selectPAModel(SpatialModelVersion.legacy)
            s.next.backend = .hrtfHQ
            s.sideAzimuthDeg = 30
            s.layoutAzimuths.set(30, for: .adaptive)
            s.adaptiveAmbientBlend = 0.32
            s.next.midSend = 0.7
            s.next.sideSend = 0.75
            s.primaryImagePreservation = 0.78
            s.roomEnabledAcrossLayouts = false
            s.outputLimiter = false
            s.normalize()
            return s
        case .immersive:
            var s = SpatialSettings.adaptiveReference.preservingYawCalibration(from: player.spatialSettings)
            s.enabled = true
            s.selectLayout(.adaptive)
            s.selectPAModel(SpatialModelVersion.legacy)
            s.next.backend = .hrtfHQ
            s.sideAzimuthDeg = 32
            s.layoutAzimuths.set(32, for: .adaptive)
            s.adaptiveAmbientBlend = 0.82
            s.next.midSend = 0.8
            s.next.sideSend = 1.0
            s.next.ambient = .points
            s.next.ambientAngle = 122
            s.next.diffusionAmount = 0.85
            s.primaryImagePreservation = 0.32
            s.roomEnabledAcrossLayouts = true
            s.next.room = .apple
            s.erPreset = .mediumRoom
            s.sideReverbBlend = 0.32
            s.centerReverbBlend = 0.12
            s.next.lateEnabled = true
            s.lateLevelDb = -24
            s.earlyLevelDb = -20
            s.outputLimiter = false
            s.normalize()
            return s
        }
    }

    private static func bundledPreset(prefix: String, fallbackCategory: String?) -> ListeningPreset? {
        let items = BundledPresets.load()
        if let exact = items.first(where: { $0.preset.name.uppercased().hasPrefix(prefix) }) {
            return exact.preset
        }
        if let fallbackCategory {
            return items.first(where: { $0.category == fallbackCategory })?.preset
        }
        return nil
    }

    @MainActor
    static func apply(_ kind: HomeGoalKind, to player: AudioPlayer, draftStore: SpatialDraftStore) {
        if kind != .bypass, let preset = goalPreset(for: kind), (try? player.applyListeningPreset(preset)) != nil {
            draftStore.revert(from: player)
            return
        }
        let target = targetSpatial(for: kind, player: player)
        player.updateSpatialSettings { $0 = target }
        draftStore.revert(from: player)
    }
}

struct SoundHomeView: View, Equatable {
    @ObservedObject var store: SpatialDraftStore
    var navRequest: NavAnchorRequest? = nil
    var navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive
    private var player: AudioPlayer { playerBox.player }

    static func == (lhs: SoundHomeView, rhs: SoundHomeView) -> Bool {
        lhs.store === rhs.store && lhs.input == rhs.input && lhs.navRequest == rhs.navRequest
    }

    @ViewState private var chainSource = 0
    @ViewState private var highlightedID: String?
    @ViewState private var anchorTask: Task<Void, Never>?

    private var draftDirty: Bool { store.draft != player.spatialSettings }

    private var inspectSettings: SpatialSettings {
        chainSource == 0 ? store.draft : player.spatialSettings
    }

    var body: some View {
        let s = inspectSettings
        let reports = SpatialDspHierarchy.inspect(
            settings: s,
            peakProtection: player.peakProtection,
            normalization: player.normalizationEnabled,
            ceilingDb: player.ceilingDb,
            upsampling: player.upsamplingEnabled,
            factor: player.upsamplingFactor,
            srcMode: player.srcMode,
            customBinauralActive: player.customRendererLabel(for: s) != nil,
            liveInput: false
        )
        let checks = SpatialPresetLinter.check(
            store.draft,
            peakProtection: player.peakProtection,
            normalization: player.normalizationEnabled,
            ceilingDb: player.ceilingDb,
            upsampling: player.upsamplingEnabled,
            factor: player.upsamplingFactor,
            srcMode: player.srcMode,
            customBinauralActive: player.customRendererLabel(for: store.draft) != nil
        )
        let issues = checks.filter { $0.severity == .warning || $0.severity == .error }

        ScrollViewReader { proxy in
            ScrollView {
                SettingsLazyStack(alignment: .leading, spacing: 14) {
                    goalsCard
                    macroCard
                    chainCard(reports: reports)
                    healthStrip(issues: issues, checks: checks)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { applyAnchor(navRequest, proxy: proxy) }
            .onChange(of: navRequest?.id) { _, _ in applyAnchor(navRequest, proxy: proxy) }
        }
        .tint(JacketTheme.accent)
    }

    private func applyAnchor(_ request: NavAnchorRequest?, proxy: ScrollViewProxy) {
        guard let anchor = request?.anchor else { return }
        let target: String
        if anchor.hasPrefix("macro:") {
            let raw = String(anchor.dropFirst(6))
            guard SpatialMacroKey.allCases.contains(where: { $0.rawValue == raw }) else { return }
            target = "macro:" + raw
        } else if anchor.hasPrefix("goal:") {
            let raw = String(anchor.dropFirst(5))
            if HomeGoalKind(rawValue: raw) != nil {
                target = "goal:" + raw
            } else if raw == "externalization" {
                target = "goal:external"
            } else if raw == "balanced" {
                target = "section:goals"
            } else {
                return
            }
        } else if anchor == "section:chain" {
            target = anchor
        } else {
            return
        }
        highlightedID = target
        proxy.scrollTo(target, anchor: .top)
        anchorTask?.cancel()
        anchorTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            proxy.scrollTo(target, anchor: .top)
            try? await Task.sleep(for: .seconds(3.4))
            guard !Task.isCancelled else { return }
            if highlightedID == target { highlightedID = nil }
        }
    }

    private var goalsCard: some View {
        SettingsCard("你想让声音变成什么样？", subtitle: "点击「启用此目标」立即应用到当前播放并同步空间草稿；升频与电平保护沿用本机设置，本机头向校准保持不变。", systemImage: "sparkles") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(HomeGoalKind.allCases) { kind in
                    goalCard(kind)
                }
            }
            .id("section:goals")
        }
    }

    private func goalCard(_ kind: HomeGoalKind) -> some View {
        let target = SpatialGoalQuickApply.targetSpatial(for: kind, player: player)
        let active = target.withoutYawCalibration() == player.spatialSettings.withoutYawCalibration()
        let highlightID = "goal:" + kind.rawValue
        let highlighted = highlightedID == highlightID || highlightedID == "section:goals"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(kind.color)
                    .frame(width: 30, height: 30)
                    .background(kind.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Text(kind.title)
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 4)
                if active {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("当前已启用")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()
                }
            }
            Text(kind.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 32, alignment: .topLeading)
            HStack {
                Spacer()
                Button(active ? "重新应用此目标" : "启用此目标") {
                    SpatialGoalQuickApply.apply(kind, to: player, draftStore: store)
                }
                .buttonStyle(.borderedProminent)
                .tint(active ? Color.secondary : JacketTheme.accent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(active ? kind.color.opacity(0.07) : Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(highlighted ? JacketTheme.accent : (active ? kind.color.opacity(0.4) : Color.primary.opacity(0.08)), lineWidth: highlighted ? 2 : 1)
        }
        .id(highlightID)
    }

    private var macroCard: some View {
        SettingsCard("宏观听感调节", subtitle: "不用记参数名，按听感拖动；每个旋钮只在你当前方案真正消费的环节上生效。调整先进入空间草稿。", systemImage: "dial.medium") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(SpatialMacroKey.allCases, id: \.self) { key in
                    macroRow(key)
                }
            }
            HStack(spacing: 10) {
                Button("应用到当前聆听") { store.apply(to: player) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!draftDirty)
                Button("恢复当前方案默认") {
                    store.setDraft(store.draft.restoringModeDefaults(), preservingYawCalibration: false)
                }
                Spacer()
                Text(draftDirty ? "已修改草稿，点击应用后生效" : "当前显示为已应用参数")
                    .font(.caption)
                    .foregroundStyle(draftDirty ? JacketTheme.accent : Color.secondary)
            }
            .padding(.top, 4)
        }
    }

    private func macroRow(_ key: SpatialMacroKey) -> some View {
        let state = SpatialMacroControls.state(key, in: store.draft)
        let highlightID = "macro:" + key.rawValue
        let highlighted = highlightedID == highlightID
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(key.title)
                        .font(.system(size: 13, weight: .medium))
                    Text(key.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.0f%%", state.value * 100))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(state.isActive ? JacketTheme.accent : Color.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
            Slider(
                value: Binding(
                    get: { SpatialMacroControls.state(key, in: store.draft).value },
                    set: { value in store.edit { s in SpatialMacroControls.apply(key, value: value, to: &s) } }
                ),
                in: 0...1,
                step: 0.01
            )
            .labelsHidden()
            .disabled(!state.isActive)
            .opacity(state.isActive ? 1 : 0.45)
            if let reason = state.inactiveReason, !state.isActive {
                Text("暂不可用：" + reason)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text(state.affectsText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(highlighted ? JacketTheme.accent.opacity(0.11) : Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(highlighted ? JacketTheme.accent : Color.clear, lineWidth: 1.4)
        }
        .id(highlightID)
    }

    private func chainCard(reports: [SpatialDspStageReport]) -> some View {
        SettingsCard(
            "当前生效链路",
            subtitle: "11 个处理层级从上到下依次执行。点击任意层级可跳到空间调校中查看它的参数、警告与旁路原因。",
            systemImage: "point.3.connected.trianglepath.dotted"
        ) {
            HStack {
                Text(chainSource == 0
                     ? (draftDirty ? "查看：空间草稿链路（含未应用更改）" : "查看：空间草稿链路（当前与已应用一致）")
                     : "查看：当前已应用生效链路")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("链路来源", selection: $chainSource) {
                    Text(draftDirty ? "草稿（未应用）" : "草稿").tag(0)
                    Text("已应用").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(reports.enumerated()), id: \.element.stageID) { index, report in
                    Button {
                        switch report.stageID {
                        case .binauralRender, .headTracking:
                            navigator.open("binaural", anchor: "stage:\(report.stageID.rawValue)", tier: .advanced)
                        case .upsampling:
                            navigator.open("src")
                        case .staticLevel, .spatialOutput:
                            navigator.open("output", anchor: "section:levels")
                        case .decode:
                            navigator.open("spatial", anchor: "param:layout", tier: .simple)
                        default:
                            navigator.open("spatial", anchor: "stage:\(report.stageID.rawValue)", tier: .advanced)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 2) {
                                Circle()
                                    .fill(stageStateColor(report.state))
                                    .frame(width: 9, height: 9)
                                    .padding(.top, 4)
                                if index < reports.count - 1 {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.12))
                                        .frame(width: 1.5, height: report.warnings.isEmpty ? 24 : 38)
                                }
                            }
                            .frame(width: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(report.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(stageStateLabel(report.state))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(stageStateColor(report.state))
                                    Spacer(minLength: 4)
                                }
                                Text(report.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(report.warnings.prefix(2), id: \.self) { warning in
                                    Text("注意：" + warning)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 4)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("打开 \(report.title) 对应设置")
                }
            }
            .padding(.top, 2)
        }
        .id("section:chain")
    }

    private func healthStrip(issues: [SpatialStaticCheck], checks: [SpatialStaticCheck]) -> some View {
        Group {
            if !issues.isEmpty {
                SettingsCallout(
                    tone: issues.contains(where: { $0.severity == .error }) ? .error : .warning,
                    text: "草稿静态检查发现 \(issues.count) 项需要注意：\n" + issues.prefix(3).map {
                        "• \($0.title)" + ($0.suggestion.isEmpty ? "" : " —— \($0.suggestion)")
                    }.joined(separator: "\n"),
                    actionTitle: "一键修复（草稿）",
                    action: {
                        store.edit { next in
                            var s = next
                            var pp = player.peakProtection
                            SpatialPresetLinter.repairCommonTraps(&s, peakProtection: &pp)
                            if pp != player.peakProtection { player.peakProtection = pp }
                            s.normalize()
                            next = s
                        }
                    },
                    secondaryTitle: "去体检详情",
                    secondaryAction: {
                        navigator.open("lab", anchor: "lab:checkup", tier: nil)
                    }
                )
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("草稿静态参数检查通过：未发现旁路陷阱、强制覆盖或互斥冲突。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(checks.count) 项检查")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.green.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
