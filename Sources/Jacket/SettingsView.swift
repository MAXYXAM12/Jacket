import AppKit
import JacketCore
import SwiftUI

let jacketSettingsPageKey = "jacket.settings.page"

struct SettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    @AppStorage(jacketSettingsPageKey) private var rawPage: String = "home"

    var initialResponse: FilterResponseMeasurement?
    var snapshotHeight: CGFloat?
    var snapshotWidth: CGFloat?
    var initialAnchor: String?
    var initialTier: SpatialSettingsTier?
    var initialQuery: String?
    var initialDraft: SpatialSettings?
    var fixtureLabReport: SpatialLabReport?

    @StateObject private var draftStore: SpatialDraftStore
    @StateObject private var probeSession: SpatialProbeSession
    @StateObject private var labModel: SpatialLabViewModel

    @ViewState private var query: String
    @ViewState private var pendingAnchor: NavAnchorRequest?
    @ViewState private var startupAnchor: NavAnchorRequest?
    @FocusState private var searchFocused: Bool

    init(
        initialResponse: FilterResponseMeasurement? = nil,
        snapshotHeight: CGFloat? = nil,
        snapshotWidth: CGFloat? = nil,
        initialAnchor: String? = nil,
        initialTier: SpatialSettingsTier? = nil,
        initialQuery: String? = nil,
        initialDraft: SpatialSettings? = nil,
        fixtureLabReport: SpatialLabReport? = nil
    ) {
        self.initialResponse = initialResponse
        self.snapshotHeight = snapshotHeight
        self.snapshotWidth = snapshotWidth
        self.initialAnchor = initialAnchor
        self.initialTier = initialTier
        self.initialQuery = initialQuery
        self.initialDraft = initialDraft
        self.fixtureLabReport = fixtureLabReport

        _draftStore = StateObject(wrappedValue: SpatialDraftStore(initialDraft: initialDraft))
        let initialLabTab = Self.initialLabTab(for: initialAnchor)
        _probeSession = StateObject(wrappedValue: SpatialProbeSession(initialTab: initialLabTab ?? .checkup))
        _labModel = StateObject(wrappedValue: SpatialLabViewModel(fixtureReport: fixtureLabReport))
        _query = ViewState(initialValue: initialQuery ?? "")
        _pendingAnchor = ViewState(initialValue: nil)
        if initialAnchor != nil || initialTier != nil {
            _startupAnchor = ViewState(initialValue: NavAnchorRequest(anchor: initialAnchor, tier: initialTier))
        } else {
            _startupAnchor = ViewState(initialValue: nil)
        }
    }

    private static func initialLabTab(for anchor: String?) -> SpatialProbeTab? {
        guard let anchor else { return nil }
        switch anchor {
        case "lab:checkup": return .checkup
        case "lab:optimize": return .optimize
        case "lab:probe", "lab:direction", "lab:grid", "lab:calibration": return .probe
        case "lab:audit": return .audit
        default: return nil
        }
    }

    private var currentPageID: String {
        SettingsNavItem.canonicalPageID(rawPage)
    }

    private var current: SettingsNavItem {
        SettingsNavItem.all.first { $0.id == currentPageID } ?? SettingsNavItem.all[0]
    }

    private var draftDirty: Bool {
        draftStore.isSynced && draftStore.draft != player.spatialSettings
    }

    private var effectiveNavRequest: NavAnchorRequest? {
        pendingAnchor ?? startupAnchor
    }

    private var searchHits: [SettingsSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return SettingsSearchEngine.search(trimmed)
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func selectPage(_ pageID: String, anchor: String? = nil, tier: SpatialSettingsTier? = nil) {
        let canonical = SettingsNavItem.canonicalPageID(pageID)
        startupAnchor = nil
        if anchor != nil || tier != nil {
            pendingAnchor = NavAnchorRequest(anchor: anchor, tier: tier)
        } else {
            pendingAnchor = nil
        }
        rawPage = canonical
        if pageID == "lab" && anchor == nil {
            probeSession.tab = .checkup
        }
    }

    private func openHit(_ hit: SettingsSearchHit) {
        let canonical = SettingsNavItem.canonicalPageID(hit.pageID)
        startupAnchor = nil
        if hit.anchor != nil || hit.tier != nil {
            pendingAnchor = NavAnchorRequest(anchor: hit.anchor, tier: hit.tier)
        } else {
            pendingAnchor = nil
            if canonical == "lab" { probeSession.tab = .checkup }
        }
        rawPage = canonical
        query = ""
        searchFocused = false
    }

    var body: some View {
        let idealHeight = min(780, max(560, (NSScreen.main?.visibleFrame.height ?? 860) - 90))
        HStack(spacing: 0) {
            sidebar
                .frame(width: 200)
                .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            VStack(spacing: 0) {
                topBar
                Divider()
                detailArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if draftDirty || currentPageID == "spatial" || currentPageID == "binaural" {
                    Divider()
                    draftBar
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .modifier(SettingsWindowFrameModifier(snapshotHeight: snapshotHeight, snapshotWidth: snapshotWidth, idealHeight: idealHeight))
        .background(SettingsWindowResizeEnforcer(enabled: snapshotHeight == nil))
        .environment(\.isSettingsSnapshot, snapshotHeight != nil)
        .tint(JacketTheme.accent)
        .onAppear {
            draftStore.sync(from: player)
            migrateLegacyPageIfNeeded()
            SelfTestTickBridge.shared.onFire = { [weak player] in player?.objectWillChange.send() }
        }
        .onChange(of: player.spatialSettings) { _, newValue in
            draftStore.syncExternal(newValue)
        }
        .onChange(of: rawPage) { _, newValue in
            let canonical = SettingsNavItem.canonicalPageID(newValue)
            if canonical != newValue { rawPage = canonical }
        }
    }

    private func migrateLegacyPageIfNeeded() {
        let stored = rawPage
        let canonical = SettingsNavItem.canonicalPageID(stored)
        if stored != canonical {
            rawPage = canonical
            if pendingAnchor == nil, startupAnchor == nil,
               let defaultAnchor = SettingsNavItem.defaultAnchor(forLegacyID: stored) {
                startupAnchor = NavAnchorRequest(anchor: defaultAnchor, tier: nil)
            }
        }
    }

    private var playerBox: SettingsPlayerBox { SettingsPlayerBox(player) }
    private var reactiveInput: SettingsPlayerReactive { SettingsPlayerReactive.make(from: player, draft: draftStore.draft) }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

            if isSearching {
                searchResultsList
            } else {
                normalNavList
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField("搜索功能或参数…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($searchFocused)
                .onSubmit {
                    if let first = searchHits.first { openHit(first) }
                }
                .onExitCommand {
                    if isSearching {
                        query = ""
                    } else {
                        searchFocused = false
                    }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索（Esc）")
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(searchFocused ? JacketTheme.accent.opacity(0.7) : Color.primary.opacity(0.1), lineWidth: searchFocused ? 1.5 : 1)
        }
    }

    private var searchResultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("搜索结果 (\(searchHits.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !searchHits.isEmpty {
                        Text("↩ 打开第一项")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

                if searchHits.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("没有匹配的设置")
                            .font(.callout.weight(.medium))
                        Text("试试搜索「扩散」「P2」「限幅」「yaw」或听感词汇。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                } else {
                    ForEach(Array(searchHits.enumerated()), id: \.element.id) { index, hit in
                        Button {
                            openHit(hit)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: hit.isParameter ? "slider.horizontal.3" : "arrow.right.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(hit.isParameter ? JacketTheme.accent : Color.secondary)
                                    .frame(width: 14)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                    Text(hit.breadcrumb)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 2)
                                if index == 0 {
                                    Text("↩")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 6))
                            .background(
                                index == 0 ? JacketTheme.accent.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .help("\(hit.breadcrumb) › \(hit.title)")
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
        }
    }

    private var normalNavList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsNavItem.groups, id: \.self) { group in
                    let items = SettingsNavItem.all.filter { $0.group == group }
                    if !items.isEmpty {
                        Text(group)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.top, 10)
                            .padding(.bottom, 3)
                        ForEach(items) { item in
                            navRow(item)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func navRow(_ item: SettingsNavItem) -> some View {
        let selected = currentPageID == item.id
        let showDraftDot = draftDirty && (item.id == "spatial" || item.id == "binaural" || item.id == "presets")
        let showSpinner = item.id == "lab" && (probeSession.running || labModel.running)
        return Button {
            query = ""
            selectPage(item.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? JacketTheme.accent : Color.secondary)
                    .frame(width: 18, alignment: .center)
                Text(item.name)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if showSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                } else if showDraftDot {
                    Circle()
                        .fill(JacketTheme.accent)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? JacketTheme.accent.opacity(0.13) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .handCursor()
        .help(item.summary + (showDraftDot ? "（有未应用的空间草稿）" : ""))
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(current.name)
                    .font(.system(size: 17, weight: .semibold))
                Text(current.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            if currentPageID == "spatial" {
                Button {
                    selectPage("lab", anchor: "lab:checkup", tier: nil)
                } label: {
                    Label("打开探针与评测", systemImage: "scope")
                        .font(.system(size: 12))
                }
                .controlSize(.small)
            } else if currentPageID == "lab" {
                Button {
                    selectPage("spatial", anchor: nil, tier: nil)
                } label: {
                    Label("空间调校", systemImage: "cube.transparent")
                        .font(.system(size: 12))
                }
                .controlSize(.small)
            }

            if draftDirty && currentPageID != "spatial" && currentPageID != "binaural" {
                Button {
                    selectPage("spatial", anchor: "tier:simple", tier: .simple)
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Color.white.opacity(0.9)).frame(width: 5, height: 5)
                        Text("查看未应用草稿")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailArea: some View {
        if !draftStore.isSynced {
            ProgressView("正在读取音频参数…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch currentPageID {
            case "home":
                SoundHomeView(store: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput).equatable()
            case "spatial":
                SpatialStudioView(store: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput, scope: .spatialMain).equatable()
            case "binaural":
                SpatialStudioView(store: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput, scope: .binauralHead).equatable()
            case "lab":
                SpatialLabCenterView(probe: probeSession, lab: labModel, draftStore: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput).equatable()
            case "presets":
                ListeningPresetView(store: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput).equatable()
            case "live":
                VStack(spacing: 0) {
                    liveInputBanner
                    Divider()
                    LiveInputView(session: player.liveInput, draftPending: draftDirty)
                }
            case "output", "src", "status", "appearance", "about":
                BasicSettingsView(
                    initialResponse: initialResponse,
                    snapshotHeight: snapshotHeight,
                    panel: currentPageID,
                    navRequest: effectiveNavRequest,
                    navigator: navigator
                )
                .id(currentPageID)
            default:
                SoundHomeView(store: draftStore, navRequest: effectiveNavRequest, navigator: navigator, playerBox: playerBox, input: reactiveInput).equatable()
            }
        }
    }

    private var liveInputBanner: some View {
        SettingsCallout(
            tone: .info,
            text: "实时输入在启动时读取一次空间快照：强制关闭 NMF/WPE 精修、独立中置/五方向、乐器辅助、多分辨率与 PHASE（回退 HRTF HQ）；P/A 统一使用因果在线 v1 公式，仅做 ±3000 ppm 时钟伺服 ASRC，不做整曲升频/峰值余量。运行中修改参数需重启输入生效。"
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var navigator: SettingsNavigator {
        SettingsNavigator(go: { pageID, anchor, tier in
            selectPage(pageID, anchor: anchor, tier: tier)
        })
    }

    // MARK: - Draft bar

    private var draftBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(draftDirty ? JacketTheme.accent : Color.green)
                        .frame(width: 7, height: 7)
                    Text(draftDirty ? "有未应用的空间更改" : "空间设置已应用")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(draftDirty ? JacketTheme.accent : Color.primary)
                    if draftStore.draft.enabled {
                        Text(draftStore.draft.layout.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(draftHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("撤销") { draftStore.revert(from: player) }
                .disabled(!draftDirty)
            Button("应用更改") { draftStore.apply(to: player) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!draftDirty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var draftHint: String {
        var parts: [String] = []
        if draftDirty {
            switch player.changeForDraft(draftStore.draft) {
            case .live:
                parts.append(player.currentTrack == nil ? "实时参数：已保存，下次播放曲目时生效" : "实时参数：应用后立即生效，不重算音频")
            case .graph:
                parts.append(player.currentTrack == nil ? "渲染图调整：已保存，下次播放曲目时生效" : "渲染图调整：复用已准备音频，只重连渲染器")
            case .audio:
                parts.append(player.currentTrack == nil ? "保存设置，下次播放曲目时生效" : "需要重新准备当前曲目（保留播放位置与暂停状态）")
            }
        } else {
            parts.append("本地播放正在使用当前参数")
        }
        if player.liveInput.busy {
            parts.append("外部输入运行中：应用后需重启输入才会使用新参数")
        }
        return parts.joined(separator: " · ")
    }
}

private struct SettingsWindowFrameModifier: ViewModifier {
    let snapshotHeight: CGFloat?
    let snapshotWidth: CGFloat?
    let idealHeight: CGFloat

    func body(content: Content) -> some View {
        if let snapshotHeight {
            content.frame(width: snapshotWidth ?? 980, height: snapshotHeight)
        } else {
            content.frame(
                minWidth: 880,
                idealWidth: snapshotWidth ?? 1120,
                maxWidth: .infinity,
                minHeight: 540,
                idealHeight: idealHeight,
                maxHeight: .infinity
            )
        }
    }
}
