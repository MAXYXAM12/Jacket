import AppKit
import Foundation
import JacketCore
import SwiftUI

struct LabCorpusModuleOption: Identifiable {
    let id: String
    let title: String
    let detail: String

    init(_ id: String, _ title: String, _ detail: String) {
        self.id = id; self.title = title; self.detail = detail
    }
}

@MainActor
final class LabCorpusViewModel: ObservableObject {
    @Published var roots: [String] = SpatialCorpusRunner.defaultMusicRoots()
    @Published var sizeMode = 1 // 0 快速, 1 标准, 2 深度
    @Published var modelKey = "v1" // 精修/环境路由/前方结构基准模型
    @Published var selectedModules: Set<String> = ["paModel", "refine", "layout", "ambientRoute", "frontStructure", "roomEngine", "presetsLinear"]
    @Published var sceneCountPerStage = 36
    @Published var parallelWorkers = 4
    @Published var includeHeldout = true

    @Published var running = false
    @Published var progress: Double = 0
    @Published var statusText = "尚未运行。所有音乐只在本地读取与计算，不会上传或修改原曲。"
    @Published var errorText: String?
    @Published var noticeText: String?

    @Published var stageTags: [String] = []
    @Published var stageTitles: [String: String] = [:]
    @Published var selectedStageTag = ""
    @Published var sortBy = "X" // F, X, cost, sep
    @Published var devAggs: [String: [SpatialCorpusAggregate]] = [:]
    @Published var holdAggs: [String: [SpatialCorpusAggregate]] = [:]
    @Published var paretoByStage: [String: Set<String>] = [:]

    private var devRaw: [String: [SpatialSceneEvalRecord]] = [:]
    private var task: Task<Void, Never>?

    static let moduleOptions: [LabCorpusModuleOption] = [
        LabCorpusModuleOption("paModel", "分解模型与算法族", "协方差 v1 / Wiener P2 / APES / 后验 v2 / 稳健 Wiener / 经典 PCA / 不分解对照"),
        LabCorpusModuleOption("refine", "残差精修", "无精修 / NMF / WPE / WPE+持续保护 / NMF+WPE / 跨窗连续"),
        LabCorpusModuleOption("layout", "声场布局", "自适应 P/A、虚拟双音箱、M/S 三路、环境床、Crossfeed、自然音箱"),
        LabCorpusModuleOption("ambientRoute", "环境路由", "点声源 / 环境床 / 四声道床 / 四向扩散 / 分频扩散及协方差去相关"),
        LabCorpusModuleOption("frontStructure", "前方结构（LCR / 五方向）", "双音箱对照、五方向、LCR 25%–100% 各档（含 NMF 同成本对照）"),
        LabCorpusModuleOption("roomEngine", "房间引擎", "关房间、Jacket、Apple Reverb、镜像+Apple、分频镜像及各预算组合"),
        LabCorpusModuleOption("roomScales", "房间尺度", "6 档尺度在 Jacket 与 Apple Reverb 上的实测对比"),
        LabCorpusModuleOption("presetsLinear", "内置预设（线性模式）", "关闭静态峰值余量与限幅后，对比内置预设与参考底床的真实表现")
    ]

    var sizeSummary: String {
        switch sizeMode {
        case 0: return "预扫约 450 首 → 开发集 48 首 / 留出集 24 首"
        case 1: return "预扫约 950 首 → 开发集 84 首 / 留出集 56 首"
        default: return "全库扫描 → 开发集 108 首 / 留出集 72 首"
        }
    }

    func toggleModule(_ id: String) {
        guard !running else { return }
        if selectedModules.contains(id) { selectedModules.remove(id) } else { selectedModules.insert(id) }
    }

    func addMusicFolder() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加曲库目录"
        if panel.runModal() == .OK {
            for url in panel.urls where !roots.contains(url.path) {
                roots.append(url.path)
            }
        }
    }

    func removeRoot(_ path: String) {
        guard !running, roots.count > 1 else { return }
        roots.removeAll { $0 == path }
    }

    func cancel() {
        guard running else { return }
        task?.cancel()
        statusText = "正在取消并终止全部评测子进程…"
    }

    func selectStage(_ tag: String) {
        selectedStageTag = tag
        if !stageTags.contains(tag), let first = stageTags.first { selectedStageTag = first }
    }

    func sortedAggregates(for tag: String) -> [SpatialCorpusAggregate] {
        let list = devAggs[tag] ?? []
        switch sortBy {
        case "F": return list.sorted { $0.meanF > $1.meanF }
        case "cost": return list.sorted { $0.costXRT < $1.costXRT }
        case "sep": return list.sorted { $0.meanSeparationScore > $1.meanSeparationScore }
        default: return list.sorted { $0.meanX > $1.meanX }
        }
    }

    func conditionLines(for tag: String) -> [String] {
        guard let rows = devRaw[tag], !rows.isEmpty else { return [] }
        let ordered = sortedAggregates(for: tag).prefix(5).map { $0.candidateID }
        let names = Dictionary(uniqueKeysWithValues: sortedAggregates(for: tag).map { ($0.candidateID, $0.label) })
        func bucket(_ r: SpatialSceneEvalRecord) -> String {
            switch r.sceneKind {
            case "directMaster": return "原曲直测"
            case "dryOnly": return "纯干声刺激"
            case "ambientOnly": return "纯环境刺激"
            default:
                if r.parMeasuredDb < 2 { return "混音·湿场 PAR<2dB" }
                if r.parMeasuredDb < 6 { return "混音·中等 PAR 2–6dB" }
                return "混音·偏干 PAR≥6dB"
            }
        }
        let buckets = ["原曲直测", "纯干声刺激", "纯环境刺激", "混音·湿场 PAR<2dB", "混音·中等 PAR 2–6dB", "混音·偏干 PAR≥6dB"]
        var lines: [String] = []
        for b in buckets {
            var parts: [String] = []
            for cid in ordered {
                let sub = rows.filter { $0.candidateID == cid && bucket($0) == b }
                guard !sub.isEmpty else { continue }
                let mx = sub.map { SpatialCorpusScorecard.score($0).x }.reduce(0, +) / Double(sub.count)
                let short = String((names[cid] ?? cid).prefix(14))
                parts.append("\(short)=\(String(format: "%.1f", mx))(n\(sub.count))")
            }
            if !parts.isEmpty { lines.append("\(b)：X 均值 → " + parts.joined(separator: " · ")) }
        }
        return lines
    }

    func start() {
        guard !running else { return }
        guard !roots.isEmpty else { errorText = "请至少保留一个本地曲库目录。"; return }
        guard !selectedModules.isEmpty else { errorText = "请至少勾选一个测试阶段模块。"; return }
        running = true
        errorText = nil
        noticeText = nil
        progress = 0
        task = Task { [weak self] in
            guard let self else { return }
            await self.performRun()
        }
    }

    private func performRun() async {
        defer {
            running = false
            task = nil
        }
        do {
            let fm = FileManager.default
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            let cacheDirURL = caches.appendingPathComponent("Jacket/CorpusSegments", isDirectory: true)
            try fm.createDirectory(at: cacheDirURL, withIntermediateDirectories: true)
            let runID = UUID().uuidString
            let manifestURL = fm.temporaryDirectory.appendingPathComponent("jacket-corpus-manifest-\(runID).json")
            defer { try? fm.removeItem(at: manifestURL) }

            let devN: Int, holdN: Int, scanN: Int
            switch sizeMode {
            case 0: devN = 48; holdN = 24; scanN = 450
            case 1: devN = 84; holdN = 56; scanN = 950
            default: devN = 108; holdN = 72; scanN = 2100
            }
            let useHold = includeHeldout && holdN > 0
            statusText = "正在扫描本地曲库、分层随机抽样并解码缓存片段…"
            progress = 0.02
            let req = SpatialCorpusPrepareRequest(
                roots: roots, cacheDir: cacheDirURL.path, candidateScanCount: scanN,
                devCount: devN, heldoutCount: useHold ? holdN : 0, segmentSeconds: 26.0,
                seed: UInt64(Date().timeIntervalSince1970 * 1000) & 0xFFFF_FFFF_FFFF, minDurationSeconds: 55
            )
            let manifest = try await SpatialCorpusRunner.runPrepare(request: req, manifestURL: manifestURL, timeout: 1800)
            let devSet = Set(manifest.devIDs)
            let holdSet = Set(manifest.heldoutIDs)
            let devIndices = manifest.entries.indices.filter { devSet.contains(manifest.entries[$0].id) }
            let holdIndices = manifest.entries.indices.filter { holdSet.contains(manifest.entries[$0].id) }
            guard devIndices.count >= 4 else {
                throw SpatialCorpusRunner.RunnerError.nonZeroExit(-1, "有效曲目样本不足（仅 \(devIndices.count) 首），请检查目录或添加其他音乐目录。")
            }

            let presetDir = BundledPresets.candidateDirectories().first?.path
            let mKey = modelKey
            var plans: [(tag: String, title: String, catalogKey: String, minB: Double, maxB: Double)] = []
            let order = ["paModel", "refine", "layout", "ambientRoute", "frontStructure", "roomEngine", "roomScales", "presetsLinear"]
            for m in order where selectedModules.contains(m) {
                switch m {
                case "paModel": plans.append(("paModel", "分解模型与算法族", "paModel", 12, 18))
                case "refine": plans.append(("refine-\(mKey)", "残差精修（\(mKey.uppercased())）", "refine:\(mKey)", 18, 22))
                case "layout": plans.append(("layout", "声场布局", "layout", 12, 18))
                case "ambientRoute": plans.append(("ambientRoute-\(mKey)", "环境路由（\(mKey.uppercased())）", "ambientRoute:\(mKey)", 12, 18))
                case "frontStructure": plans.append(("frontStructure-\(mKey)", "前方结构 LCR/五方向（\(mKey.uppercased())）", "frontStructure:\(mKey)", 16, 20))
                case "roomEngine": plans.append(("roomEngine", "房间引擎", "roomEngine", 12, 18))
                case "roomScales": plans.append(("roomScales", "房间尺度", "roomScales", 12, 18))
                case "presetsLinear": plans.append(("presetsLinear", "内置预设（线性模式）", "presetsLinear", 12, 18))
                default: break
                }
            }

            let scCount = max(8, sceneCountPerStage)
            let holdScCount = max(12, Int(Double(scCount) * 0.6))
            let stageTotal = Double(max(1, plans.count))
            var completedStages = 0.0

            for plan in plans {
                try Task.checkCancellation()
                let cands = SpatialStageCatalog.stageCandidates(for: plan.catalogKey, presetDir: presetDir)
                guard !cands.isEmpty else { continue }
                let baseProgress = 0.05 + 0.95 * (completedStages / stageTotal)
                let span = 0.95 / stageTotal

                statusText = "正在评测「\(plan.title)」开发集（\(scCount) 个随机场景 × \(cands.count) 候选）…"
                let devSuite = SpatialCorpusSuiteSpec(name: "uiDev", seed: 20270101, sceneCount: scCount,
                                                     minBodySeconds: plan.minB, maxBodySeconds: plan.maxB, allowedEntryIndices: devIndices)
                let devJob = SpatialCorpusJob(entries: manifest.entries, cacheDir: cacheDirURL.path, suite: devSuite,
                                              candidates: cands, shardIndex: 0, shardCount: max(2, min(8, parallelWorkers)))
                let stageSpanDev = useHold ? span * 0.65 : span
                let devRecs = try await SpatialCorpusRunner.runBench(job: devJob, parallelWorkers: parallelWorkers) { [weak self] frac, msg in
                    Task { @MainActor [weak self] in
                        guard let self, self.running else { return }
                        self.progress = min(0.99, baseProgress + frac * stageSpanDev)
                        self.statusText = "「\(plan.title)」开发集：" + msg
                    }
                }

                var holdAggsLocal: [SpatialCorpusAggregate] = []
                if useHold && !holdIndices.isEmpty {
                    statusText = "正在评测「\(plan.title)」留出集（不同歌曲 + 不同随机场景）…"
                    let holdSuite = SpatialCorpusSuiteSpec(name: "uiHold", seed: 20270199, sceneCount: holdScCount,
                                                          minBodySeconds: plan.minB, maxBodySeconds: plan.maxB, allowedEntryIndices: holdIndices)
                    let holdJob = SpatialCorpusJob(entries: manifest.entries, cacheDir: cacheDirURL.path, suite: holdSuite,
                                                   candidates: cands, shardIndex: 0, shardCount: max(2, min(8, parallelWorkers)))
                    holdAggsLocal = SpatialCorpusScorecard.aggregate(try await SpatialCorpusRunner.runBench(job: holdJob, parallelWorkers: parallelWorkers) { [weak self] frac, msg in
                        Task { @MainActor [weak self] in
                            guard let self, self.running else { return }
                            self.progress = min(0.995, baseProgress + stageSpanDev + frac * (span - stageSpanDev))
                            self.statusText = "「\(plan.title)」留出集：" + msg
                        }
                    })
                }

                let dAggs = SpatialCorpusScorecard.aggregate(devRecs)
                devAggs[plan.tag] = dAggs
                holdAggs[plan.tag] = holdAggsLocal
                paretoByStage[plan.tag] = SpatialCorpusScorecard.paretoNonDominatedIDs(dAggs)
                stageTitles[plan.tag] = plan.title
                devRaw[plan.tag] = devRecs
                if !stageTags.contains(plan.tag) { stageTags.append(plan.tag) }
                if selectedStageTag.isEmpty || !stageTags.contains(selectedStageTag) { selectedStageTag = plan.tag }
                completedStages += 1
                progress = 0.05 + 0.95 * (completedStages / stageTotal)
            }
            progress = 1.0
            statusText = "全部完成：\(stageTags.count) 个阶段模块，开发集 \(devIndices.count) 首曲目" + (useHold ? "，留出集 \(holdIndices.count) 首完全不同曲目" : "") + "。子进程均已退出。"
            noticeText = "提示：F/X 为基于 HRTF 参考与相位鲁棒指标的相对评测分；数字外部化指标不能替代耳机实际听感。点「应用到草稿试听」后确认底部「应用更改」即可实听对比。"
        } catch is CancellationError {
            statusText = "已取消。所有曲库评测子进程均已终止，原曲未做任何修改。"
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            statusText = "评测中断（子进程已清理）。"
        }
    }
}

struct LabCorpusBenchmarkView: View, Equatable {
    @ObservedObject var model: LabCorpusViewModel
    var draftStore: SpatialDraftStore

    static func == (lhs: LabCorpusBenchmarkView, rhs: LabCorpusBenchmarkView) -> Bool {
        lhs.model === rhs.model && lhs.draftStore === rhs.draftStore
    }

    @ViewState private var expandedCandID: String?
    @ViewState private var appliedNotice: String?

    var body: some View {
        ScrollView {
            SettingsLazyStack(alignment: .leading, spacing: 14) {
                introCard
                sourceAndScaleCard
                moduleCard
                runControlCard
                if let errorText = model.errorText {
                    SettingsCallout(tone: .error, text: errorText)
                }
                if let notice = model.noticeText, !model.running {
                    SettingsCallout(tone: .success, text: notice)
                }
                if let appliedNotice {
                    SettingsCallout(tone: .info, text: appliedNotice)
                }
                if !model.stageTags.isEmpty {
                    resultsCard
                } else if !model.running {
                    SettingsCallout(
                        tone: .info,
                        text: "运行后会逐阶段展示开发集与留出集（不同歌曲、不同随机场景）上的 F/X 多目标分、Pareto 非支配候选和分条件表现。真峰超 0 dBTP 不作为拦截条件，由 Core Audio 后级衰减承担。"
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var introCard: some View {
        SettingsCard("曲库随机全链路实测", subtitle: "从你的真实歌曲随机抽样，跨环节（分解、布局/LCR、环境路由、房间）做控制变量与淘汰评估", systemImage: "music.note.list") {
            VStack(alignment: .leading, spacing: 6) {
                Text("与内置合成探针的区别：本模式直接解码你本机曲库的歌曲，随机抽取片段、声源数量（1–3 个）、声源角度（含近距离声源对）、干湿比（PAR）、房间 RT60/预延迟/高频阻尼与部分相关环境噪声，并生成干净 HRTF 参考。每个候选都跑完整 SpatialPreprocessor + SpatialRenderer（HRTF HQ）离线链路，不只是看分解器 SDR。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("安全门仅检查非有限采样、P/A 闭合误差、静态 .error 冲突与单声道反相抵消（monoFold < −18 dB）；真峰值仅作参考展示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var sourceAndScaleCard: some View {
        SettingsCard("曲库目录与抽样规模", systemImage: "folder.badge.gearshape") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.roots, id: \.self) { r in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(r).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("移除") { model.removeRoot(r) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.running || model.roots.count <= 1)
                    }
                }
                HStack(spacing: 10) {
                    Button("添加曲库目录…") { model.addMusicFolder() }
                        .buttonStyle(.bordered)
                        .disabled(model.running)
                    Text(model.sizeSummary).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    Text("抽样规模").font(.system(size: 12.5, weight: .medium))
                    Picker("抽样规模", selection: $model.sizeMode) {
                        Text("快速").tag(0)
                        Text("标准").tag(1)
                        Text("深度（全库）").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    .disabled(model.running)
                }
                Toggle("同时进行留出集复核（不同歌曲 + 不同随机场景，检验是否只对特定曲目有效）", isOn: $model.includeHeldout)
                    .disabled(model.running)
                    .font(.system(size: 12.5))
            }
        }
    }

    private var moduleCard: some View {
        SettingsCard("测试阶段与基准模型", subtitle: "每个阶段内部共享同一批随机场景（严格配对比较），只改本阶段被测选项", systemImage: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Text("精修 / 环境路由 / 前方结构的基准分解模型").font(.system(size: 12.5))
                    Picker("基准模型", selection: $model.modelKey) {
                        Text("协方差 v1").tag("v1")
                        Text("Wiener P2").tag("p2")
                        Text("方向 APES").tag("apes")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 300)
                    .disabled(model.running)
                }
                ForEach(LabCorpusViewModel.moduleOptions, id: \.id) { opt in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { model.selectedModules.contains(opt.id) },
                            set: { _ in model.toggleModule(opt.id) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(model.running)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(opt.title).font(.system(size: 12.5, weight: .medium))
                            Text(opt.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: 24) {
                    HStack {
                        Text("每阶段随机场景数").font(.system(size: 12))
                        Stepper(value: $model.sceneCountPerStage, in: 12...96, step: 4) {
                            Text("\(model.sceneCountPerStage)").monospacedDigit()
                        }
                        .disabled(model.running)
                    }
                    HStack {
                        Text("并行子进程数").font(.system(size: 12))
                        Stepper(value: $model.parallelWorkers, in: 1...8, step: 1) {
                            Text("\(model.parallelWorkers)").monospacedDigit()
                        }
                        .disabled(model.running)
                    }
                }
            }
        }
    }

    private var runControlCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if model.running {
                    Button("取消并终止子进程") { model.cancel() }
                        .buttonStyle(.bordered)
                } else {
                    Button("开始曲库随机全链路实测") { model.start() }
                        .buttonStyle(.borderedProminent)
                }
                if model.running {
                    ProgressView(value: model.progress)
                        .frame(maxWidth: 320)
                    Text(String(format: "%.0f%%", model.progress * 100)).font(.caption.monospacedDigit())
                }
            }
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var resultsCard: some View {
        SettingsCard("实测结果（按阶段查看）", subtitle: "F = 贴近干净参考的物理保真分；X = 外部化分（宽度/去相关 + 环境/主声分离 + 中央结像保真约束）", systemImage: "chart.bar.xaxis") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("阶段", selection: Binding(
                        get: { model.selectedStageTag },
                        set: { model.selectStage($0) }
                    )) {
                        ForEach(model.stageTags, id: \.self) { tag in
                            Text(model.stageTitles[tag] ?? tag).tag(tag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 300)

                    Picker("排序", selection: $model.sortBy) {
                        Text("按外部化 X").tag("X")
                        Text("按保真 F").tag("F")
                        Text("按分离子项").tag("sep")
                        Text("按耗时（快优先）").tag("cost")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 170)
                    Spacer()
                }

                let holdMap = Dictionary(uniqueKeysWithValues: (model.holdAggs[model.selectedStageTag] ?? []).map { ($0.candidateID, $0) })
                let pareto = model.paretoByStage[model.selectedStageTag] ?? []
                let hasHold = !(model.holdAggs[model.selectedStageTag] ?? []).isEmpty

                HStack(spacing: 6) {
                    Text("候选（★ = 开发集 F/X 平均 Pareto 非支配）").frame(maxWidth: .infinity, alignment: .leading)
                    Text("F").frame(width: 52, alignment: .trailing)
                    Text("X").frame(width: 52, alignment: .trailing)
                    if hasHold {
                        Text("留出F").frame(width: 52, alignment: .trailing)
                        Text("留出X").frame(width: 52, alignment: .trailing)
                    }
                    Text("xRT").frame(width: 46, alignment: .trailing)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

                ForEach(model.sortedAggregates(for: model.selectedStageTag)) { a in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            HStack(spacing: 4) {
                                if pareto.contains(a.candidateID) { Text("★").foregroundStyle(.orange) }
                                Text(a.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                if a.safetyRate < 0.999 {
                                    Text("安全门未过").font(.caption2).foregroundStyle(.red)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "%.1f", a.meanF)).frame(width: 52, alignment: .trailing).monospacedDigit()
                            Text(String(format: "%.1f", a.meanX)).frame(width: 52, alignment: .trailing).monospacedDigit()
                            if hasHold {
                                Text(holdMap[a.candidateID].map { String(format: "%.1f", $0.meanF) } ?? "-").frame(width: 52, alignment: .trailing).monospacedDigit()
                                Text(holdMap[a.candidateID].map { String(format: "%.1f", $0.meanX) } ?? "-").frame(width: 52, alignment: .trailing).monospacedDigit()
                            }
                            Text(String(format: "%.3f", a.costXRT)).frame(width: 46, alignment: .trailing).monospacedDigit().font(.caption2)
                        }
                        .font(.caption)

                        if expandedCandID == a.candidateID {
                            detailBlock(a)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        expandedCandID = expandedCandID == a.candidateID ? nil : a.candidateID
                    }
                }

                let cond = model.conditionLines(for: model.selectedStageTag)
                if !cond.isEmpty {
                    Divider()
                    Text("分场景条件表现（前 5 名候选的 X 均值，检验是否只在特定干湿比或刺激类型下占优）")
                        .font(.caption.weight(.medium))
                    ForEach(cond, id: \.self) { line in
                        Text(line).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func detailBlock(_ a: SpatialCorpusAggregate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "耳频谱形状误差 %.2f dB · 总频谱形状误差 %.2f dB · ILD 谱误差 %.2f dB · 梳状毛刺 %.2f dB · IACC %.3f（参考差 %+.3f）",
                        a.earSpecErrDb, a.specShapeErrDb, a.ildSpecErrDb, a.combRippleDb, a.iaccOut, a.iaccDelta))
            Text(String(format: "中央 Mid 保真 SNR %.2f dB · 房间 IR DRR %.1f / C80 %.1f / 晚场 IACC %.3f · 前级耗时比 %.3f",
                        a.midFidelitySnrDb, a.irDrrDb, a.irC80Db, a.irLateIacc, a.prepXRT))
            Text(String(format: "分解器 P 的 SI-SDR %.2f dB · LSR A→P %.2f / P→A %.2f dB · 纯干→环境 %+.1f dB · 纯环境→前方 %+.1f dB",
                        a.pSiSdrDb, a.lsrAPDb, a.lsrPADb, a.dryToAmbDb, a.ambToFrontDb))
            HStack {
                Spacer()
                Button("将此候选应用到空间草稿（保留 yaw 校准）") {
                    if let settings = findSettings(stageTag: model.selectedStageTag, candidateID: a.candidateID) {
                        draftStore.setDraft(settings, preservingYawCalibration: true)
                        appliedNotice = "已将「\(a.label)」写入空间草稿（保留你的头位校准）。确认底部「应用更改」后即可在当前歌曲试听对比。"
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func findSettings(stageTag: String, candidateID: String) -> SpatialSettings? {
        // Rebuild matching catalog settings deterministically from module tag mapping.
        let m = model.modelKey
        let key: String
        if stageTag.hasPrefix("paModel") { key = "paModel" }
        else if stageTag.hasPrefix("refine-") { key = "refine:\(m)" }
        else if stageTag == "layout" { key = "layout" }
        else if stageTag.hasPrefix("ambientRoute-") { key = "ambientRoute:\(m)" }
        else if stageTag.hasPrefix("frontStructure-") { key = "frontStructure:\(m)" }
        else if stageTag == "roomEngine" { key = "roomEngine" }
        else if stageTag == "roomScales" { key = "roomScales" }
        else { key = "presetsLinear" }
        let presetDir = BundledPresets.candidateDirectories().first?.path
        return SpatialStageCatalog.stageCandidates(for: key, presetDir: presetDir).first { $0.id == candidateID }?.settings
    }
}
