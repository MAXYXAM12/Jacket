import AppKit
import SwiftUI
import UniformTypeIdentifiers
@_spi(Validation) import JacketCore

struct ListeningPresetView: View, Equatable {
    private var player: AudioPlayer { playerBox.player }
    @AppStorage("jacket.presets.v1") private var data = Data()
    @ObservedObject var store: SpatialDraftStore
    var navRequest: NavAnchorRequest? = nil
    var navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive

    static func == (lhs: ListeningPresetView, rhs: ListeningPresetView) -> Bool {
        lhs.store === rhs.store && lhs.input == rhs.input && lhs.navRequest == rhs.navRequest
    }

    @ViewState private var presets: [ListeningPreset] = []
    @ViewState private var name = ""
    @ViewState private var message = ""
    @ViewState private var failure: String?
    @ViewState private var deleting: ListeningPreset?
    @ViewState private var applying: ListeningPreset?
    @ViewState private var readFailure = false
    @ViewState private var confirmingReset = false
    @ViewState private var bundledItems: [BundledPresetItem] = []

    private var draftDirty: Bool { store.draft != player.spatialSettings }
    private var liveBusy: Bool { input.liveInputBusy || input.liveInputAwaitingCleanup }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SettingsLazyStack(alignment: .leading, spacing: 14) {
                    newPresetCard
                    if draftDirty {
                        draftConflictBanner
                    }
                    if liveBusy {
                        SettingsCallout(tone: .info, text: "外部输入正在运行或正在释放采集 Tap。为避免重连冲突，请停止外部输入后再「应用」整组预设；「载入草稿」和导入导出不受影响。")
                    }
                    builtinSection
                    myLibrarySection
                        .id("preset:library")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                reloadLibrary()
                bundledItems = BundledPresets.load()
                handleAnchor(navRequest, proxy: proxy)
            }
            .onChange(of: data) { _, _ in
                reloadLibraryFromData()
            }
            .onChange(of: navRequest?.id) { _, _ in
                handleAnchor(navRequest, proxy: proxy)
            }
        }
        .tint(JacketTheme.accent)
        .confirmationDialog("重置本机预设库？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("先备份，再重置", role: .destructive) {
                perform { try recover(with: [], message: "已备份原始数据并重置预设库") }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会清空预设列表，不会更改目前生效的音频设置。取消或备份失败时，原数据保持不变。")
        }
        .alert("预设操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .confirmationDialog("删除预设？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { p in
            Button("删除“" + p.name + "”", role: .destructive) {
                perform { try storeLibrary(presets.filter { $0.id != p.id }); message = "已删除 " + p.name }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("应用预设？", isPresented: Binding(get: { applying != nil }, set: { if !$0 { applying = nil } }), presenting: applying) { p in
            Button("应用“" + p.name + "”") {
                perform {
                    try player.applyListeningPreset(p)
                    store.revert(from: player)
                    message = "已应用 " + p.name
                }
            }
            Button("取消", role: .cancel) {}
        } message: { p in
            PresetApplyDialogContent(preset: p, player: player)
        }
    }

    private func handleAnchor(_ request: NavAnchorRequest?, proxy: ScrollViewProxy) {
        guard let anchor = request?.anchor else { return }
        switch anchor {
        case "preset:builtin", "section:builtin":
            proxy.scrollTo("preset:builtin", anchor: .top)
        case "preset:library", "section:library":
            proxy.scrollTo("preset:library", anchor: .top)
        default:
            break
        }
    }

    private var newPresetCard: some View {
        SettingsCard("保存与导入", subtitle: "预设保存空间、房间、头动、升频滤波和电平参数；设备选择、固定 96 kHz、硬件音量、独占和外部输入来源保持本机设置，本机偏航校准也会被保留。", systemImage: "bookmark") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("预设名称，例如 夜间观影", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { save() }
                    Button("保存当前参数") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(readFailure || trimmedName.isEmpty)
                }
                HStack(spacing: 10) {
                    if draftDirty {
                        Button("把当前空间草稿另存为预设") { save(fromDraft: true) }
                            .controlSize(.small)
                            .disabled(readFailure || trimmedName.isEmpty)
                        Text("「保存当前参数」保存已应用值；此按钮把草稿空间参数打包保存。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("已应用信号路径：" + player.spatialSettings.signalPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Button(readFailure ? "导入 JSON 并重建…" : "导入 JSON…", action: importFile)
                    Text("导入只加入列表，同名自动编号，不会改变当前播放。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    private var draftConflictBanner: some View {
        SettingsCallout(
            tone: .warning,
            text: "当前空间草稿有未应用更改。为避免草稿与已应用预设混淆，直接「应用」预设已暂时锁定（你仍可先「撤销草稿」一键解锁，或使用「载入草稿」把预设放进草稿里继续修改）。",
            actionTitle: "撤销草稿（恢复已应用）",
            action: { store.revert(from: player) },
            secondaryTitle: "去空间调校处理草稿",
            secondaryAction: { navigator.open("spatial", anchor: "tier:simple", tier: .simple) }
        )
    }

    private var builtinSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("内置精选预设")
                        .font(.system(size: 15, weight: .semibold))
                    Text("评测与统筹寻优流程产出的推荐搭配；应用前会显示与当前设置的差异和安全提醒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("重新扫描") {
                    bundledItems = BundledPresets.load(refresh: true)
                }
                .controlSize(.small)
                Button("一键导入全部到库") {
                    importAllBuiltins()
                }
                .controlSize(.small)
                .disabled(bundledItems.isEmpty || readFailure)
            }
            .padding(.top, 4)
            .id("preset:builtin")

            if bundledItems.isEmpty {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("未找到随包内置预设目录；可点击下方「导入 JSON…」导入仓库 Presets 或 Resources/Presets 目录中的预设文件。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button("打开 JSON 导入") { importFile() }
                                .controlSize(.small)
                            Button("重新扫描") { bundledItems = BundledPresets.load(refresh: true) }
                                .controlSize(.small)
                            Spacer()
                        }
                    }
                }
            } else {
                if let dir = BundledPresets.lastSourceDirectory {
                    Text("来源目录：\(dir.path)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ForEach(bundledItems) { item in
                    presetCard(
                        preset: item.preset,
                        badge: item.category,
                        tag: item.tag,
                        description: item.shortDescription,
                        inLibraryAlready: presets.contains(where: { $0.name.localizedCaseInsensitiveCompare(item.preset.name) == .orderedSame }),
                        onCopyToLibrary: { copyBuiltin(item.preset) },
                        onDelete: nil
                    )
                }
            }
        }
    }

    private var myLibrarySection: some View {
        SettingsCard("我的预设", subtitle: "保存在本机用户设置中，与内置预设互不影响。", systemImage: "square.stack") {
            VStack(alignment: .leading, spacing: 10) {
                if readFailure {
                    SettingsCallout(
                        tone: .error,
                        text: "预设库无法读取。原始数据仍在 UserDefaults 中；为保护你的搭配，导入重建或清空前必须先成功写出一份原始备份（备份文件会逐字节校验）。"
                    )
                    HStack(spacing: 10) {
                        Button("导出原始库备份…") {
                            perform { if try writeRawBackup(data) { message = "原始数据已备份到所选文件" } }
                        }
                        .controlSize(.small)
                        Button("重置预设库…", role: .destructive) { confirmingReset = true }
                            .controlSize(.small)
                        Spacer()
                    }
                } else if presets.isEmpty {
                    Text("还没有保存过我的预设。在上方输入名称点「保存当前参数」，或从内置预设点「复制到我的预设库」，或「导入 JSON…」。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                } else {
                    ForEach(presets) { item in
                        presetCard(
                            preset: item,
                            badge: nil,
                            tag: nil,
                            description: nil,
                            inLibraryAlready: true,
                            onCopyToLibrary: nil,
                            onDelete: { deleting = item }
                        )
                    }
                }
            }
        }
    }

    private func presetCard(
        preset: ListeningPreset,
        badge: String?,
        tag: String?,
        description: String?,
        inLibraryAlready: Bool,
        onCopyToLibrary: (() -> Void)?,
        onDelete: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(badgeColor(badge))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(badgeColor(badge).opacity(0.12), in: Capsule())
                }
                Text(preset.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if let tag {
                    Text(tag)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
                Spacer(minLength: 4)
                if inLibraryAlready && badge != nil {
                    Text("已在库中")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }

            if let description {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(presetSummaryLine(preset))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("分解：\(preset.spatial.effectivePAModelTitle)  ·  房间：\(preset.spatial.roomLabel)  ·  前方半角：\(Int(preset.spatial.sideAzimuthDeg))°")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("应用…") { applying = preset }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(liveBusy || draftDirty)
                Button("载入草稿") {
                    store.loadFromPreset(preset, player: player)
                    navigator.open("spatial", anchor: "tier:simple", tier: .simple)
                }
                .controlSize(.small)
                .help("载入到空间草稿并打开空间调校预览（不会自动应用）")
                if let onCopyToLibrary {
                    Button("复制到我的预设库", action: onCopyToLibrary)
                        .controlSize(.small)
                        .disabled(readFailure)
                }
                Button("导出 JSON…") { export(preset) }
                    .controlSize(.small)
                Spacer(minLength: 4)
                if let onDelete {
                    Button("删除", role: .destructive, action: onDelete)
                        .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: badge == nil ? .windowBackgroundColor : .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private func badgeColor(_ badge: String) -> Color {
        switch badge {
        case "外部化": return .blue
        case "保真": return .purple
        case "中心结像": return .teal
        case "影音沉浸": return .orange
        case "极限外化": return .indigo
        default: return .teal
        }
    }

    // MARK: - Storage & safety recovery

    private func reloadLibrary() {
        let result = PresetLibraryIO.read()
        presets = result.presets
        readFailure = result.readFailure
    }

    private func reloadLibraryFromData() {
        let onDisk = PresetLibraryIO.currentData()
        if onDisk == data {
            reloadLibrary()
            return
        }
        guard !data.isEmpty else { presets = []; readFailure = false; return }
        do {
            presets = try JSONDecoder().decode([ListeningPreset].self, from: data).map { try $0.validated() }
            readFailure = false
        } catch {
            presets = []
            readFailure = true
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { failure = error.localizedDescription }
    }

    private func storeLibrary(_ new: [ListeningPreset]) throws {
        let encoded = try JSONEncoder().encode(new)
        data = encoded
        presets = new
        readFailure = false
    }

    private func save(fromDraft: Bool = false) {
        guard !readFailure else { return }
        perform {
            var p = player.listeningPreset(name: name)
            if fromDraft {
                p.spatial = store.draft.withoutYawCalibration()
            }
            let validated = try p.validated()
            guard !presets.contains(where: { $0.name.localizedCaseInsensitiveCompare(validated.name) == .orderedSame }) else {
                failure = "已有同名预设，请换一个名称。"
                return
            }
            try storeLibrary([validated] + presets)
            name = ""
            message = "已保存 " + validated.name
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let bytes = try file.read(upToCount: ListeningPreset.fileLimit + 1) ?? Data()
            let p = try ListeningPreset.imported(bytes, existing: presets)
            if readFailure {
                try recover(with: [p], message: "已备份原始数据并导入 " + p.name)
            } else {
                try storeLibrary([p] + presets)
                message = "已导入 " + p.name
            }
        }
    }

    private func copyBuiltin(_ preset: ListeningPreset) {
        perform {
            guard !readFailure else { return }
            let unique = PresetLibraryIO.uniqueName(preset.name, existing: presets)
            let copy = try renamedPreset(preset, to: unique).validated()
            try storeLibrary([copy] + presets)
            message = "已复制到「我的预设库」：" + copy.name
        }
    }

    private func importAllBuiltins() {
        perform {
            guard !readFailure else { return }
            let merged = presets
            var added: [ListeningPreset] = []
            for item in bundledItems {
                let exists = (merged + added).contains { $0.name.localizedCaseInsensitiveCompare(item.preset.name) == .orderedSame }
                guard !exists else { continue }
                added.append(try item.preset.validated())
            }
            guard !added.isEmpty else {
                message = "内置预设已全部在库中，无需重复导入。"
                return
            }
            try storeLibrary(added + merged)
            message = "已导入 \(added.count) 个内置预设到「我的预设库」（同名项已跳过）。"
        }
    }

    private func writeRawBackup(_ original: Data) throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Jacket-Preset-Library-Backup.bin"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        try original.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == original else { throw CocoaError(.fileWriteUnknown) }
        return true
    }

    private func recover(with replacement: [ListeningPreset], message newMessage: String) throws {
        guard readFailure, let encoded = try ListeningPreset.recoveredLibrary(
            original: data, replacement: replacement, backup: writeRawBackup
        ) else { return }
        data = encoded
        presets = replacement
        readFailure = false
        message = newMessage
    }

    private func export(_ item: ListeningPreset) {
        if exportListeningPresetJSON(item, onError: { failure = $0 }) {
            message = "已导出 " + item.name
        }
    }
}
