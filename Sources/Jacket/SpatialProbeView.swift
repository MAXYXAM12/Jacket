import AppKit
import Charts
import JacketCore
import SwiftUI
import UniformTypeIdentifiers

enum SpatialProbeTab: String, CaseIterable {
    case direction = "方向扫描", grid = "声场与房间标定", audit = "链路检查"
}

/// Kept by the settings window, outside the tab's identity. Leaving the tab
/// therefore doesn't discard the reference when adjusting speaker geometry.
@MainActor final class SpatialProbeSession: ObservableObject {
    @Published var backend = SpatialBackend.hrtfHQ
    @Published var rate = 48000.0
    @Published var quick = true
    @Published var yaw = 0.0
    @Published var scan: SpatialBasisScanReport?
    @Published var imported = false
    @Published var baseline: SpatialBasisScanReport?
    @Published var grid: SpatialCalibrationReport?
    @Published var tab = SpatialProbeTab.direction
    @Published private var messages: [SpatialProbeTab:String] = [:]
    var status: String {
        get { messages[tab] ?? "" }
        set { messages[tab] = newValue }
    }
    @Published var running = false
    private var task: Task<Void, Never>?
    private var token = UUID()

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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 2_097_153) ?? Data()
            let report = try SpatialBasisScanReport.readSweep(data)
            scan = report
            imported = true
            status = "已读取 \(report.samples.count) 个测点，未更改设置。"
        } catch { status = "读取失败，请选择本版导出的方向扫描 JSON（最多 2 MB）。" }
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
        } catch { status = "导出失败，\(error.localizedDescription)" }
    }

    deinit { task?.cancel() }
}

private enum ProbeAxis: String, CaseIterable {
    case level = "耳间电平差", delay = "耳间时差", correlation = "IACC", gain = "双耳增益"
    var unit: String {
        switch self { case .level, .gain: return "dB"; case .delay: return "µs"; case .correlation: return "" }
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
    let settings: SpatialSettings
    let apply: (SpatialExternalizationPoint) -> Void
    @ViewState private var axis = ProbeAxis.level
    @ViewState private var selection: Double? = 0

    var body: some View {
        Section {
            HStack {
                Picker("测量后端", selection: $session.backend) {
                    Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                    Text("Apple Auto").tag(SpatialBackend.automatic)
                }
                Picker("采样率", selection: $session.rate) {
                    ForEach(SpatialProbePlan.rates, id: \.self) { r in
                        Text(String(format: "%g kHz", r/1000)).tag(r)
                    }
                }
                Picker("密度", selection: $session.quick) {
                    Text("快速 · 15°").tag(true)
                    Text("精细 · 5°").tag(false)
                }
            }.disabled(session.running)
            if session.tab == .direction {
                HStack {
                    Text("模拟头向")
                    Slider(value:$session.yaw, in:-60...60, step:5)
                    Text(String(format:"%+.0f°",session.yaw)).monospacedDigit().frame(width:50)
                    Button("回正") { session.yaw = 0 }
                }.disabled(session.running)
                Text(String(format:"草稿几何 · 水平 %.2f m · 高度 %.2f m · 右转为正。测量时隔离分解、房间和限幅。",
                            settings.speakerRadiusMeters * settings.sideDistanceFactor, settings.sideElevationMeters))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("扫描方向") { session.start(settings,gridMode:false) }.buttonStyle(.borderedProminent)
                        .disabled(!AppleCapabilities.spatialMixer || session.running)
                    Button("打开扫描…") { session.readScan() }.disabled(session.running)
                    Spacer()
                    cancelButton
                }
            } else {
                Text("固定头向 0°，使用标准布局。比较声像分配、环境去相关和 Apple 混响。不会自动改变播放参数。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("载入或运行标定") { session.start(settings,gridMode:true) }
                        .buttonStyle(.borderedProminent).disabled(session.running || !AppleCapabilities.spatialMixer)
                    Button("重新标定") { session.start(settings, gridMode:true, refresh:true) }
                        .disabled(session.running || !AppleCapabilities.spatialMixer)
                    Spacer()
                    cancelButton
                }
            }
            if !session.status.isEmpty {
                Text(session.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !AppleCapabilities.spatialMixer {
                Label(session.tab == .direction ? "Spatial Mixer 不可用。仍可打开已有扫描。" : "Spatial Mixer 不可用，无法运行标定。",systemImage:"info.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
        } header: { Label("离线测量条件",systemImage:"slider.horizontal.3") }
        footer: { Text("仅测量 Apple 渲染器的数字输出，不播放声音。无法测出耳机频响、主观头外感或个性化 HRTF 加载状态。") }
        if session.tab == .direction {
            Section {
                if let scan = session.scan {
                    if !scan.samples.isEmpty { directionResult(scan) }
                    if !scan.errors.isEmpty {
                        DisclosureGroup("未测得的方向（\(scan.errors.count)）") {
                            ForEach(scan.errors.indices, id: \.self) { i in
                                Text("\(Int(scan.errors[i].request.azimuthDeg))° · " + scan.errors[i].message)
                            }
                        }
                    }
                    HStack {
                        Button("设为对照") { session.baseline = scan }.disabled(scan.samples.isEmpty)
                        if session.baseline != nil { Button("清除对照") { session.baseline = nil } }
                        Spacer()
                        Button("导出扫描 JSON…") { session.export(scan, name: "Directions") }
                    }
                } else {
                    Label("先扫描或打开一份方向报告，设为对照后再改变头向、后端或几何。",systemImage:"chart.xyaxis.line")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } header: { Label("双耳响应",systemImage:"waveform.path") }
        } else if let grid = session.grid {
            Section {
                if !matches(grid) {
                    Text("测量条件已改变，下方保留上次结果。请重新标定后再写入草稿。")
                        .font(.callout).foregroundStyle(.orange)
                }
                gridResult(grid)
                Button("导出标定 JSON…") { session.export(grid,name:"Calibration") }
                    .disabled(session.running)
            } header: { Label("参考布局与房间",systemImage:"square.grid.3x3") }
        }
    }

    private func matches(_ grid: SpatialCalibrationReport) -> Bool {
        session.backend.rawValue == grid.backendRaw && session.rate == grid.sampleRate && session.quick == grid.quick
    }

    @ViewBuilder private var cancelButton: some View {
        if session.running {
            ProgressView().controlSize(.small)
            Button("取消") { session.stop() }
        }
    }

    private func legend(_ sample: SpatialBasisSample) -> String {
        let c = sample.context
        return String(format:"%@ · %g kHz · 头向 %+.0f° · 水平 %.2f m · 高度 %.2f m · 参考 %.2f m · 衰减 %.2f",
                      c.rendererLabel, c.sampleRate/1000, c.yawDeg, c.speakerRadiusMeters*c.sideDistanceFactor,
                      c.sideElevationMeters, c.distanceReferenceMeters, c.distanceRolloffFactor)
    }

    @ViewBuilder private func directionResult(_ scan: SpatialBasisScanReport) -> some View {
        if let first = scan.samples.first {
            Text((session.imported ? "文件  " : "实测  ") + legend(first) + " · " + scan.osBuild).font(.caption).foregroundStyle(Color.accentColor)
            if let reference = session.baseline?.samples.first {
                Text("对照  " + legend(reference) + " · " + reference.context.osBuild).font(.caption).foregroundStyle(.orange)
            }
            Picker("纵轴", selection: $axis) {
                ForEach(ProbeAxis.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            let selected = scan.samples.min { abs($0.request.azimuthDeg-(selection ?? 0)) < abs($1.request.azimuthDeg-(selection ?? 0)) } ?? first
            ProbePlot(samples: scan.samples, baseline: session.baseline?.samples ?? [], axis: axis,
                      selected: selected.request.azimuthDeg, cursor: $selection)
            HStack {
                Text(String(format: "方位 %+.1f°", selected.request.azimuthDeg)).bold()
                Text(String(format: "ILD %+.2f dB", selected.ildDb))
                Text("ITD " + us(selected.itdMicroseconds))
                Text(String(format:"IACC %.3f",selected.iacc))
                if let old = session.baseline?.samples.first(where: { $0.request.azimuthDeg == selected.request.azimuthDeg }),
                   let a = axis.value(selected), let b = axis.value(old) {
                    Text(String(format:"Δ %+.3f %@",a-b,axis.unit)).foregroundStyle(.orange)
                }
            }.monospacedDigit().font(.callout).textSelection(.enabled)
            Text("点按或拖动查看测点。ILD 为左减右，ITD 正值表示右耳较晚。首达时差 " + us(selected.spectrum?.thresholdITDUs) + "。缺失时差以 — 表示。")
                .font(.caption).foregroundStyle(.secondary)
            if let corr = selected.itdMicroseconds, let onset = selected.spectrum?.thresholdITDUs {
                Text(String(format:"互相关与首达法的时差估计相差 %.1f µs",abs(corr-onset))).font(.caption).foregroundStyle(.secondary)
            }
            if let spectrum = selected.spectrum {
                DisclosureGroup("选中方向的双耳频响 · 1/6 倍频程") {
                    ProbeSpectrumPlot(data: spectrum)
                    Text("高频局部凹陷（粗估）  左 " + dip(spectrum.trebleDip(left: true)) + "  ·  右 " + dip(spectrum.trebleDip(left: false)))
                        .font(.caption).textSelection(.enabled)
                    Text("左耳 / 右耳相对输入脉冲的增益。四段 ILD（200 / 500 / 1250 / 3150 / 8000 Hz 分界）")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(spectrum.bandIldDb.map { String(format:"%+.2f dB",$0) }.joined(separator:"   ·   ")).monospacedDigit()
                }
            }
            if let controls = scan.yawControls {
                DisclosureGroup("模拟转头 · 与静止声源对照") {
                    Text("比较转头后的读数与静止时「声源方位 − 头向」的读数。差值越接近零，方向变换越一致。未经过摄像头追踪。").font(.caption)
                    ForEach([-30.0, 0, 30], id: \.self) { angle in
                        let relative = angle - first.request.yawDeg
                        let label = String(format:"声源 %+.0f° ↔ 静态 %+.0f°", angle, relative)
                        if let a = scan.samples.first(where: { $0.request.azimuthDeg == angle }),
                           let b = controls.first(where: { $0.request.azimuthDeg == relative }) {
                            let dt = a.itdMicroseconds.flatMap { x in b.itdMicroseconds.map { x - $0 } }
                            LabeledContent(label, value: "ΔITD " + us(dt) + String(format:" · ΔILD %+.2f dB · ΔIACC %+.3f",a.ildDb-b.ildDb,a.iacc-b.iacc))
                        } else { LabeledContent(label, value:"缺少测点") }
                    }
                }
            }
        }
    }
    private func dip(_ value: (hz: Double, depth: Double)?) -> String {
        value.map { String(format:"%.1f kHz / %.1f dB",$0.hz/1000,$0.depth) } ?? "—"
    }
    private func us(_ x: Double?) -> String { x.map { String(format:"%+.1f µs",$0) } ?? "—" }

    @ViewBuilder private func gridResult(_ grid: SpatialCalibrationReport) -> some View {
        Text("\(grid.backendRaw) · \(Int(grid.sampleRate)) Hz · \(grid.quick ? "快速" : "精细") · \(grid.directionBasis.count) 个方向 · \(grid.externalizationPoints.count) 组房间")
            .font(.caption).foregroundStyle(.secondary)
        DisclosureGroup("声像分配 · ILD 等效方位偏差") {
            Text("仅统计前方曲线中具有唯一匹配的目标。匹配数不足时不宜横向排名。").font(.caption)
            ForEach(grid.panningSummaries.indices, id: \.self) { i in
                let row = grid.panningSummaries[i]
                LabeledContent(row.scheme + " ±\(Int(row.baseAngleDeg))°",
                    value: String(format:"平均 %.1f° · 最大 %.1f° · %d/%d",row.meanAbsAzimuthErrorDeg,row.maxAbsAzimuthErrorDeg,row.matchedTargets,row.totalTargets))
            }
            if let p = grid.frontPannerComparison {
                Text(String(format:"五方向 · 原分配 / 参数化 · 等效偏差 %.1f° / %.1f° · 梳状残差 %.2f / %.2f dB",
                            p.legacyMeanAbsErrorDeg,p.parametricMeanAbsErrorDeg,p.legacyMeanCombDb,p.parametricMeanCombDb))
            }
        }
        DisclosureGroup("环境去相关 · 双耳输出 IACC") {
            ProbeAmbiencePlot(rows: grid.decorrelation)
        }
        if grid.failedRenders > 0 {
            Text("标定不完整，已停用参数写入。").foregroundStyle(.orange)
        }
        ForEach(grid.recommendedExternalization.indices, id: \.self) { i in
            let row = grid.recommendedExternalization[i]
            HStack {
                VStack(alignment: .leading) {
                    Text(row.presetLabel).fontWeight(.medium)
                    Text(String(format:"窗口 DRR %.1f dB · C80 %.1f dB · RT60 %@ · 晚场 IACC %.2f",
                        row.drrDb, row.c80Db, row.rt60Seconds.map { String(format:"%.2f s",$0) } ?? "—", row.lateIaccMid)).font(.caption)
                }
                Spacer()
                Button("写入草稿") { apply(row) }
                    .disabled(!matches(grid) || grid.failedRenders > 0 || session.running || !settings.enabled || settings.usesPhase || settings.effectiveBackend.rawValue != grid.backendRaw || ![SpatialLayout.directStereo, .adaptive].contains(settings.layout))
            }
        }
        Text("写入会采用参考布局的 ±30°、同高、距离及 Apple 混响参数。请先启用空间音频，选择与标定一致的 Apple 后端和虚拟双音箱或自适应布局。写入后会返回草稿，点击应用才改变播放。")
            .font(.caption).foregroundStyle(.secondary)
        DisclosureGroup("测量说明与异常") {
            Text(grid.notes.joined(separator:"\n")).font(.caption).textSelection(.enabled)
        }
    }
}

private struct ProbePlot: View {
    let samples: [SpatialBasisSample]
    let baseline: [SpatialBasisSample]
    let axis: ProbeAxis
    let selected: Double
    @Binding var cursor: Double?

    // Separate series at missing estimates. Do not join unrelated rear and front routes.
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
            if i > 0 && (source[i-1].request.route != row.request.route || x-source[i-1].request.azimuthDeg > 16) {
                group += 1
            }
            result.append(Point(id: reference ? -i-1 : i, x: x, y: value, segment:"\(reference)-\(group)", reference: reference))
        }
        return result
    }
    var body: some View {
        let values = points(baseline,reference:true) + points(samples,reference:false)
        Chart {
            RuleMark(y: .value("零", 0)).foregroundStyle(Color.secondary.opacity(0.35))
            RuleMark(x: .value("所选方位", selected)).foregroundStyle(Color.secondary.opacity(0.6))
            ForEach(values) { p in
                LineMark(x: .value("方位",p.x), y: .value("值",p.y),series:.value("分段",p.segment))
                    .foregroundStyle(p.reference ? Color.orange : Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, dash: p.reference ? [4,3] : []))
                PointMark(x: .value("方位",p.x), y: .value("值",p.y))
                    .symbolSize(p.x == selected ? 45 : 10)
                    .foregroundStyle(p.reference ? Color.orange : Color.accentColor)
            }
        }
        .chartXSelection(value: Binding(get: { cursor }, set: { if let x = $0 { cursor = x } }))
        .chartXAxisLabel("方位角 (°)")
        .chartYAxisLabel(axis.unit)
        .frame(height: 196)
        .padding(.vertical,6)
        .accessibilityLabel(axis.rawValue + "随方位角变化")
    }
}

private struct ProbeSpectrumPlot: View {
    let data: ProbeSpectrum
    var body: some View {
        Chart {
            ForEach(data.centersHz.indices, id: \.self) { i in
                LineMark(x: .value("Hz",data.centersHz[i]), y: .value("增益",data.leftDb[i]))
                    .foregroundStyle(by: .value("耳","左耳"))
                LineMark(x: .value("Hz",data.centersHz[i]), y: .value("增益",data.rightDb[i]))
                    .foregroundStyle(by: .value("耳","右耳"))
            }
        }
        .chartXScale(type:.log)
        .chartXAxis { AxisMarks(values: [250.0,500,1000,2000,4000,8000,16000]) }
        .chartYAxisLabel("dB")
        .chartXAxisLabel("Hz")
        .frame(height: 185)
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
        Chart {
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i]
                let y = row.outputIaccByBand.indices.contains(band) ? row.outputIaccByBand[band] : row.fullBandIacc
                LineMark(x: .value("输入相关系数",row.targetGammaIn), y: .value("IACC",y))
                    .foregroundStyle(by: .value("路径",name(row)))
                    .symbol(by:.value("路径",name(row)))
            }
        }
        .chartYScale(domain: 0...1)
        .chartXAxisLabel("输入目标相关系数")
        .chartYAxisLabel("输出 IACC")
        .frame(height: 215)
    }
}
