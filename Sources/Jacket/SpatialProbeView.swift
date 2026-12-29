import AppKit
import Charts
import JacketCore
import SwiftUI
import UniformTypeIdentifiers

enum SpatialProbeTab: String, CaseIterable, Identifiable {
    case checkup = "体检与对比"
    case optimize = "统筹寻优"
    case corpus = "曲库实测"
    case probe = "方向与标定"
    case audit = "链路检查"

    var id: String { rawValue }
}

@MainActor final class SpatialProbeSession: ObservableObject {
    @Published var backend = SpatialBackend.hrtfHQ
    @Published var rate = 48000.0
    @Published var quick = true
    @Published var yaw = 0.0
    @Published var scan: SpatialBasisScanReport?
    @Published var imported = false
    @Published var baseline: SpatialBasisScanReport?
    @Published var grid: SpatialCalibrationReport?
    @Published var tab: SpatialProbeTab
    @Published var probeSubMode = 0
    lazy var corpusBenchModel = LabCorpusViewModel()
    @Published private var messages: [SpatialProbeTab: String] = [:]
    @Published var running = false

    private var task: Task<Void, Never>?
    private var token = UUID()

    init(initialTab: SpatialProbeTab = .checkup) {
        self.tab = initialTab
    }

    var status: String {
        get { messages[tab] ?? "" }
        set { messages[tab] = newValue }
    }

    func stop() {
        token = UUID()
        task?.cancel()
        task = nil
        running = false
        status = "已取消，保留上次结果。"
    }

    func start(_ settings: SpatialSettings, gridMode: Bool, refresh: Bool = false) {
        guard !running else { return }
        let id = UUID()
        token = id
        running = true
        let request = SpatialCalibrationRequest(backend: backend, sampleRate: rate, quick: quick)
        let job = SpatialProbePlan.sweep(base: settings, backend: backend, rate: rate, quick: quick, yaw: yaw)
        status = gridMode ? "正在标定参考布局与房间…" : "正在测量 \(job.requests.count) 个方向…"
        task = Task { [weak self] in
            defer {
                if let self, self.token == id { self.running = false; self.task = nil }
            }
            do {
                if gridMode {
                    let key = SpatialCalibrationReport.contextKey(backend: request.backend, sampleRate: request.sampleRate,
                                                                 osBuild: SpatialBasisProbe.currentOSBuild, quick: request.quick)
                    let cached = refresh ? nil : await Task.detached { SpatialCalibrationStore().load(fingerprint: key) }.value
                    try Task.checkCancellation()
                    let report: SpatialCalibrationReport
                    if let cached { report = cached }
                    else { report = try await AppleWorker.spatialCalibration(SpatialCalibrationJob(request: request)) }
                    try Task.checkCancellation()
                    guard let self, self.token == id else { return }
                    guard report.available, report.contextFingerprint == key else {
                        self.status = report.unavailableReason ?? "标定环境不匹配，已丢弃结果。"
                        return
                    }
                    self.grid = report
                    if report.failedRenders > 0 {
                        self.status = "部分标定失败（\(report.failedRenders) 次），未缓存。详见报告。"
                    } else if cached != nil {
                        self.status = "已加载标定缓存。可点击「重新标定」强制重测。"
                    } else {
                        self.status = "标定完成。"
                        let saved = await Task.detached { () -> Bool in
                            do { try SpatialCalibrationStore().save(report); return true } catch { return false }
                        }.value
                        if self.token == id && !saved { self.status = "标定完成，缓存写入失败。" }
                    }
                } else {
                    var combined = job
                    let controls = job.requests.first.map { SpatialProbePlan.yawControls(for: $0) } ?? []
                    combined.requests += controls
                    var result = try await AppleWorker.spatialBasis(combined)
                    if !controls.isEmpty {
                        result.yawControls = result.samples.filter { $0.request.yawDeg == 0 }
                        result.yawControlErrors = result.errors.filter { $0.request.yawDeg == 0 }
                        result.samples.removeAll { $0.request.yawDeg == 0 }
                        result.errors.removeAll { $0.request.yawDeg == 0 }
                    }
                    try Task.checkCancellation()
                    guard let self, self.token == id else { return }
                    if !result.samples.isEmpty || self.scan == nil {
                        self.scan = result
                        self.imported = false
                    } else {
                        self.status = result.unavailableReason ?? ("未获得有效方向，保留上次结果。" + (result.errors.first?.message ?? ""))
                        return
                    }
                    self.status = result.unavailableReason ?? "已测得 \(result.samples.count) / \(job.requests.count) 个方向。"
                }
            } catch {
                guard let self, self.token == id else { return }
                self.status = "测量未完成，保留上次结果。\(error.localizedDescription)"
            }
        }
    }

    func readScan() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 2_097_153) ?? Data()
            let report = try SpatialBasisScanReport.readSweep(data)
            scan = report
            imported = true
            status = "已读取 \(report.samples.count) 个测点，未更改设置。"
        } catch {
            status = "读取失败，请选择本版导出的方向扫描 JSON（最多 2 MB）。"
        }
    }

    func export<T: Encodable>(_ report: T, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Jacket-\(name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(report).write(to: url, options: .atomic)
            status = "已导出 \(url.lastPathComponent)"
        } catch {
            status = "导出失败，\(error.localizedDescription)"
        }
    }

    deinit { task?.cancel() }
}

private enum ProbeAxis: String, CaseIterable {
    case level = "耳间电平差", delay = "耳间时差", correlation = "IACC", gain = "双耳增益"
    var unit: String {
        switch self {
        case .level, .gain: return "dB"
        case .delay: return "µs"
        case .correlation: return ""
        }
    }
    func value(_ row: SpatialBasisSample) -> Double? {
        switch self {
        case .level: return row.ildDb
        case .delay: return row.itdMicroseconds
        case .correlation: return row.iacc
        case .gain: return row.spectrum?.gainDb
        }
    }
}

struct SpatialProbeView: View {
    @ObservedObject var session: SpatialProbeSession
    var settings: SpatialSettings
    var apply: (SpatialExternalizationPoint) -> Void
    var onGoSpatial: (() -> Void)? = nil

    @ViewState private var axis = ProbeAxis.level
    @ViewState private var selection: Double? = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("测量子模式", selection: $session.probeSubMode) {
                    Text("方向扫描").tag(0)
                    Text("声场与房间标定").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(session.running)

                conditionsCard
                if session.probeSubMode == 0 {
                    directionResultsSection
                } else {
                    gridResultsSection
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .tint(JacketTheme.accent)
    }

    private var conditionsCard: some View {
        SettingsCard("离线测量条件", subtitle: "仅测量 Apple 渲染器的数字输出，不播放声音、不占用耳机、不开启摄像头。无法测出耳机频响或个性化 HRTF 加载状态。", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("测量后端").font(.system(size: 12.5)).frame(width: 76, alignment: .leading)
                    Picker("测量后端", selection: $session.backend) {
                        Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                        Text("Apple Auto").tag(SpatialBackend.automatic)
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 200, alignment: .leading)
                    Spacer()
                }
                HStack(spacing: 12) {
                    Text("采样率").font(.system(size: 12.5)).frame(width: 76, alignment: .leading)
                    Picker("采样率", selection: $session.rate) {
                        ForEach(SpatialProbePlan.rates, id: \.self) { r in
                            Text(String(format: "%g kHz", r / 1000)).tag(r)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 200, alignment: .leading)
                    Spacer()
                }
                HStack(spacing: 12) {
                    Text("测量密度").font(.system(size: 12.5)).frame(width: 76, alignment: .leading)
                    Picker("密度", selection: $session.quick) {
                        Text("快速 · 15°").tag(true)
                        Text("精细 · 5°").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 260, alignment: .leading)
                    Spacer()
                }
            }
            .disabled(session.running)

            if session.probeSubMode == 0 {
                Divider()
                HStack(spacing: 10) {
                    Text("模拟头向").font(.system(size: 12.5)).frame(width: 76, alignment: .leading)
                    Slider(value: $session.yaw, in: -60...60, step: 5)
                    Text(String(format: "%+.0f°", session.yaw))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 46, alignment: .trailing)
                    Button("回正") { session.yaw = 0 }
                        .controlSize(.small)
                }
                .disabled(session.running)
                Text(String(format: "测量对象：当前空间草稿的几何参数（无需先应用）· 水平 %.2f m · 高度 %.2f m · 右转为正。测量时隔离分解、房间和限幅。",
                            settings.speakerRadiusMeters * settings.sideDistanceFactor, settings.sideElevationMeters))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("扫描方向") { session.start(settings, gridMode: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!AppleCapabilities.spatialMixer || session.running)
                    Button("打开扫描…") { session.readScan() }
                        .disabled(session.running)
                    Spacer()
                    cancelButton
                }
            } else {
                Divider()
                Text("固定头向 0°，使用标准布局。比较声像分配、环境去相关和 Apple 混响。不会自动改变播放参数。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button("载入或运行标定") { session.start(settings, gridMode: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.running || !AppleCapabilities.spatialMixer)
                    Button("重新标定") { session.start(settings, gridMode: true, refresh: true) }
                        .disabled(session.running || !AppleCapabilities.spatialMixer)
                    Spacer()
                    cancelButton
                }
            }

            if !session.status.isEmpty {
                Text(session.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !AppleCapabilities.spatialMixer {
                SettingsCallout(
                    tone: .warning,
                    text: session.probeSubMode == 0 ? "Spatial Mixer 当前不可用，无法新扫描；仍可点「打开扫描…」载入已有扫描 JSON。" : "Spatial Mixer 当前不可用，无法运行房间与布局标定。"
                )
            }
        }
    }

    @ViewBuilder
    private var cancelButton: some View {
        if session.running {
            ProgressView().controlSize(.small)
            Button("取消") { session.stop() }
        }
    }

    private func matches(_ grid: SpatialCalibrationReport) -> Bool {
        session.backend.rawValue == grid.backendRaw && session.rate == grid.sampleRate && session.quick == grid.quick
    }

    private func legend(_ sample: SpatialBasisSample) -> String {
        let c = sample.context
        return String(format: "%@ · %g kHz · 头向 %+.0f° · 水平 %.2f m · 高度 %.2f m · 参考 %.2f m · 衰减 %.2f",
                      c.rendererLabel, c.sampleRate / 1000, c.yawDeg, c.speakerRadiusMeters * c.sideDistanceFactor,
                      c.sideElevationMeters, c.distanceReferenceMeters, c.distanceRolloffFactor)
    }

    private func dip(_ value: (hz: Double, depth: Double)?) -> String {
        value.map { String(format: "%.1f kHz / %.1f dB", $0.hz / 1000, $0.depth) } ?? "—"
    }

    private func us(_ x: Double?) -> String { x.map { String(format: "%+.1f µs", $0) } ?? "—" }

    @ViewBuilder
    private var directionResultsSection: some View {
        SettingsCard("双耳响应曲线", subtitle: "点按或拖动图表查看测点；设为对照后改变头向/后端/几何再扫一次，可叠加橙色虚线对照。", systemImage: "waveform.path") {
            if let scan = session.scan {
                if !scan.samples.isEmpty {
                    if let first = scan.samples.first {
                        Text((session.imported ? "文件  " : "实测  ") + legend(first) + " · " + scan.osBuild)
                            .font(.caption)
                            .foregroundStyle(JacketTheme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                        if let reference = session.baseline?.samples.first {
                            Text("对照  " + legend(reference) + " · " + reference.context.osBuild)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Picker("纵轴", selection: $axis) {
                        ForEach(ProbeAxis.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    let selected = scan.samples.min {
                        abs($0.request.azimuthDeg - (selection ?? 0)) < abs($1.request.azimuthDeg - (selection ?? 0))
                    } ?? scan.samples[0]
                    ProbePlot(
                        samples: scan.samples,
                        baseline: session.baseline?.samples ?? [],
                        axis: axis,
                        selected: selected.request.azimuthDeg,
                        cursor: $selection
                    )

                    HStack(spacing: 14) {
                        Text(String(format: "方位 %+.1f°", selected.request.azimuthDeg)).bold()
                        Text(String(format: "ILD %+.2f dB", selected.ildDb))
                        Text("ITD " + us(selected.itdMicroseconds))
                        Text(String(format: "IACC %.3f", selected.iacc))
                        if let old = session.baseline?.samples.first(where: { $0.request.azimuthDeg == selected.request.azimuthDeg }),
                           let a = axis.value(selected), let b = axis.value(old) {
                            Text(String(format: "Δ %+.3f %@", a - b, axis.unit)).foregroundStyle(.orange)
                        }
                    }
                    .monospacedDigit()
                    .font(.system(size: 12))
                    .textSelection(.enabled)

                    Text("ILD 为左减右，ITD 正值表示右耳较晚。首达时差 " + us(selected.spectrum?.thresholdITDUs) + "；缺失时差以 — 表示。实线/圆点为当前扫描，橙色虚线为对照扫描。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let corr = selected.itdMicroseconds, let onset = selected.spectrum?.thresholdITDUs {
                        Text(String(format: "互相关与首达法的时差估计相差 %.1f µs", abs(corr - onset)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let spectrum = selected.spectrum {
                        DisclosureGroup("选中方向的双耳频响 · 1/6 倍频程") {
                            VStack(alignment: .leading, spacing: 8) {
                                ProbeSpectrumPlot(data: spectrum)
                                Text("高频局部凹陷（粗估）  左 " + dip(spectrum.trebleDip(left: true)) + "  ·  右 " + dip(spectrum.trebleDip(left: false)))
                                    .font(.caption)
                                    .textSelection(.enabled)
                                Text("左耳 / 右耳相对输入脉冲的增益。四段 ILD（200 / 500 / 1250 / 3150 / 8000 Hz 分界）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(spectrum.bandIldDb.map { String(format: "%+.2f dB", $0) }.joined(separator: "   ·   "))
                                    .font(.system(size: 11, design: .monospaced))
                            }
                            .padding(.top, 8)
                        }
                    }

                    if let controls = scan.yawControls {
                        DisclosureGroup("模拟转头 · 与静止声源对照") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("比较转头后的读数与静止时「声源方位 − 头向」的读数（同一相对方位表）。差值越接近零，方向变换越一致；未经过摄像头追踪。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach([-30.0, 0, 30], id: \.self) { angle in
                                    let relative = angle - firstYaw(scan)
                                    let label = String(format: "声源 %+.0f° ↔ 静态 %+.0f°", angle, relative)
                                    if let a = scan.samples.first(where: { $0.request.azimuthDeg == angle }),
                                       let b = controls.first(where: { $0.request.azimuthDeg == relative }) {
                                        let dt = a.itdMicroseconds.flatMap { x in b.itdMicroseconds.map { x - $0 } }
                                        LabeledContent(label, value: "ΔITD " + us(dt) + String(format: " · ΔILD %+.2f dB · ΔIACC %+.3f", a.ildDb - b.ildDb, a.iacc - b.iacc))
                                            .font(.caption)
                                    } else {
                                        LabeledContent(label, value: "缺少测点")
                                            .font(.caption)
                                    }
                                }
                                Text("提示：上方展开对照表使用「同一相对方位角」比较；曲线上的橙色虚线对照来自「设为对照」的基准扫描，若两次扫描头向不同，则它代表同一世界方位/各自头向下的旧测量。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.top, 8)
                        }
                    }
                }

                if !scan.errors.isEmpty {
                    DisclosureGroup("未测得的方向（\(scan.errors.count)）") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(scan.errors.indices, id: \.self) { i in
                                Text("\(Int(scan.errors[i].request.azimuthDeg))° · " + scan.errors[i].message)
                                    .font(.caption)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.callout)
                }

                HStack(spacing: 10) {
                    Button("设为对照") { session.baseline = scan }
                        .disabled(scan.samples.isEmpty)
                    if session.baseline != nil {
                        Button("清除对照") { session.baseline = nil }
                    }
                    Spacer()
                    Button("导出扫描 JSON…") { session.export(scan, name: "Directions") }
                }
            } else {
                SettingsCallout(
                    tone: .info,
                    text: "还没有方向扫描结果。点击上方「扫描方向」测量当前草稿几何下的双耳响应，或点「打开扫描…」载入已有 JSON（打开报告不要求 Spatial Mixer 可用）。"
                )
            }
        }
    }

    private func firstYaw(_ scan: SpatialBasisScanReport) -> Double {
        scan.samples.first?.request.yawDeg ?? 0
    }

    private func writeBlockerReason(_ grid: SpatialCalibrationReport) -> String? {
        if !matches(grid) { return "测量条件已改变：请将上方后端/采样率/密度改回标定条件并重新标定" }
        if grid.failedRenders > 0 { return "标定存在 \(grid.failedRenders) 次失败渲染，为保护听感已停用写入" }
        if session.running { return "正在测量中，请等待完成或取消后写入" }
        if !settings.enabled { return "当前空间草稿的总开关关闭：请先开启空间音频" }
        if settings.usesPhase { return "PHASE 不支持按此标定写入：请在空间调校把后端改为 HRTF HQ 或 Apple Auto" }
        if settings.effectiveBackend.rawValue != grid.backendRaw { return "草稿渲染后端与标定后端不一致：请在空间调校切换渲染后端（或按当前后端重新标定）" }
        if ![SpatialLayout.directStereo, .adaptive].contains(settings.layout) { return "标定参数写入仅适用于「虚拟双音箱」或「自适应空间增强」布局" }
        return nil
    }

    @ViewBuilder
    private var gridResultsSection: some View {
        SettingsCard("参考布局与房间标定", subtitle: "写入动作只替换空间草稿中的几何、距离与 Apple 混响相关字段，不自动应用、不改动电平与升频。", systemImage: "square.grid.3x3") {
            if let grid = session.grid {
                if !matches(grid) {
                    SettingsCallout(tone: .warning, text: "测量条件已改变，下方保留上次标定结果。请恢复条件或重新标定后再写入草稿。")
                }
                Text("\(grid.backendRaw) · \(Int(grid.sampleRate)) Hz · \(grid.quick ? "快速" : "精细") · \(grid.directionBasis.count) 个方向 · \(grid.externalizationPoints.count) 组房间")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                DisclosureGroup("声像分配 · ILD 等效方位偏差") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("仅统计前方曲线中具有唯一匹配的目标。匹配数不足时不宜横向排名。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(grid.panningSummaries.indices, id: \.self) { i in
                            let row = grid.panningSummaries[i]
                            LabeledContent(row.scheme + " ±\(Int(row.baseAngleDeg))°",
                                           value: String(format: "平均 %.1f° · 最大 %.1f° · %d/%d",
                                                         row.meanAbsAzimuthErrorDeg, row.maxAbsAzimuthErrorDeg, row.matchedTargets, row.totalTargets))
                                .font(.caption)
                        }
                        if let p = grid.frontPannerComparison {
                            Text(String(format: "五方向 · 原分配 / 参数化 · 等效偏差 %.1f° / %.1f° · 梳状残差 %.2f / %.2f dB",
                                        p.legacyMeanAbsErrorDeg, p.parametricMeanAbsErrorDeg, p.legacyMeanCombDb, p.parametricMeanCombDb))
                                .font(.caption)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.callout)

                DisclosureGroup("环境去相关 · 双耳输出 IACC") {
                    ProbeAmbiencePlot(rows: grid.decorrelation)
                        .padding(.top, 8)
                }
                .font(.callout)

                Divider()
                Text("推荐外部化参数组")
                    .font(.system(size: 12.5, weight: .semibold))

                if grid.failedRenders > 0 {
                    Text("标定不完整，已停用参数写入。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                let blocker = writeBlockerReason(grid)
                ForEach(grid.recommendedExternalization.indices, id: \.self) { i in
                    let row = grid.recommendedExternalization[i]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.presetLabel)
                                    .fontWeight(.medium)
                                    .font(.callout)
                                Text(String(format: "窗口 DRR %.1f dB · C80 %.1f dB · RT60 %@ · 晚场 IACC %.2f",
                                            row.drrDb, row.c80Db, row.rt60Seconds.map { String(format: "%.2f s", $0) } ?? "—", row.lateIaccMid))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("写入草稿") { apply(row) }
                                .controlSize(.small)
                                .disabled(blocker != nil)
                            Button("写入并去调校") {
                                apply(row)
                                onGoSpatial?()
                            }
                            .controlSize(.small)
                            .disabled(blocker != nil)
                        }
                        if let blocker {
                            HStack(spacing: 8) {
                                Text("暂不可写入：" + blocker)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                Spacer()
                                if let onGoSpatial {
                                    Button("去空间调校修改") { onGoSpatial() }
                                        .controlSize(.mini)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                }

                Text("写入会采用参考布局的 ±30°、同高、距离及 Apple 混响参数，并自动归一化空间草稿。写入后回到空间草稿，点击底部「应用更改」才改变播放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button("导出标定 JSON…") { session.export(grid, name: "Calibration") }
                        .disabled(session.running)
                        .controlSize(.small)
                    Spacer()
                }

                DisclosureGroup("测量说明与异常") {
                    Text(grid.notes.joined(separator: "\n"))
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                .font(.callout)
            } else {
                SettingsCallout(
                    tone: .info,
                    text: "尚未载入标定结果。点击上方「载入或运行标定」会优先复用本机同条件缓存；需要重测时点击「重新标定」。完成后可在这里比较声像偏差、去相关曲线与房间 DRR/C80/RT60，并把推荐值写入草稿。"
                )
            }
        }
    }
}

private struct ProbePlot: View {
    let samples: [SpatialBasisSample]
    let baseline: [SpatialBasisSample]
    let axis: ProbeAxis
    let selected: Double
    @Binding var cursor: Double?

    private struct Point: Identifiable {
        let id: Int
        let x: Double
        let y: Double
        let segment: String
        let reference: Bool
    }

    private func points(_ source: [SpatialBasisSample], reference: Bool) -> [Point] {
        var result: [Point] = []
        var group = 0
        for (i, row) in source.enumerated() {
            guard let value = axis.value(row) else { group += 1; continue }
            let x = row.request.azimuthDeg
            if i > 0 && (source[i - 1].request.route != row.request.route || x - source[i - 1].request.azimuthDeg > 16) {
                group += 1
            }
            result.append(Point(id: reference ? -i - 1 : i, x: x, y: value, segment: "\(reference)-\(group)", reference: reference))
        }
        return result
    }

    var body: some View {
        let values = points(baseline, reference: true) + points(samples, reference: false)
        Chart {
            RuleMark(y: .value("零", 0)).foregroundStyle(Color.secondary.opacity(0.35))
            RuleMark(x: .value("所选方位", selected)).foregroundStyle(Color.secondary.opacity(0.6))
            ForEach(values) { p in
                LineMark(x: .value("方位", p.x), y: .value("值", p.y), series: .value("分段", p.segment))
                    .foregroundStyle(p.reference ? Color.orange : Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, dash: p.reference ? [4, 3] : []))
                PointMark(x: .value("方位", p.x), y: .value("值", p.y))
                    .symbolSize(p.x == selected ? 45 : 10)
                    .foregroundStyle(p.reference ? Color.orange : Color.accentColor)
            }
        }
        .chartXSelection(value: Binding(get: { cursor }, set: { if let x = $0 { cursor = x } }))
        .chartXAxisLabel("方位角 (°)")
        .chartYAxisLabel(axis.unit)
        .frame(height: 210)
        .padding(.vertical, 6)
        .accessibilityLabel(axis.rawValue + "随方位角变化")
    }
}

private struct ProbeSpectrumPlot: View {
    let data: ProbeSpectrum

    var body: some View {
        Chart {
            ForEach(data.centersHz.indices, id: \.self) { i in
                LineMark(x: .value("Hz", data.centersHz[i]), y: .value("增益", data.leftDb[i]))
                    .foregroundStyle(by: .value("耳", "左耳"))
                LineMark(x: .value("Hz", data.centersHz[i]), y: .value("增益", data.rightDb[i]))
                    .foregroundStyle(by: .value("耳", "右耳"))
            }
        }
        .chartXScale(type: .log)
        .chartXAxis { AxisMarks(values: [250.0, 500, 1000, 2000, 4000, 8000, 16000]) }
        .chartYAxisLabel("dB")
        .chartXAxisLabel("Hz")
        .frame(height: 190)
    }
}

private struct ProbeAmbiencePlot: View {
    let rows: [SpatialDecorrelationRow]

    private func name(_ row: SpatialDecorrelationRow) -> String {
        switch row.route {
        case "bed": return "环境床"
        case "points2": return "双点 ±\(Int(row.angleDeg))°"
        case "diffuse4Parametric": return "四向参数化"
        default: return "四向传统"
        }
    }

    @ViewState private var band = -1

    var body: some View {
        Picker("频带", selection: $band) {
            Text("全频").tag(-1)
            ForEach(0..<6, id: \.self) { i in Text("\(250 << i) Hz").tag(i) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 180, alignment: .leading)

        Chart {
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i]
                let y = row.outputIaccByBand.indices.contains(band) ? row.outputIaccByBand[band] : row.fullBandIacc
                LineMark(x: .value("输入相关系数", row.targetGammaIn), y: .value("IACC", y))
                    .foregroundStyle(by: .value("路径", name(row)))
                    .symbol(by: .value("路径", name(row)))
            }
        }
        .chartYScale(domain: 0...1)
        .chartXAxisLabel("输入目标相关系数")
        .chartYAxisLabel("输出 IACC")
        .frame(height: 220)
    }
}
