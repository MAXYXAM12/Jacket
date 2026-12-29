import AppKit
import JacketCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SpatialLabViewModel: ObservableObject {
    @Published var running = false
    @Published var progress: SpatialLabProgress?
    @Published var report: SpatialLabReport?
    @Published var scoreReport: SpatialLabReport?
    @Published var optimizationReport: SpatialLabReport?
    @Published var activeMode: SpatialLabMode = .scoreOnly
    @Published var errorText: String?
    @Published var statusMessage: String?
    @Published var selectedCandidateIDs: Set<String> = []
    @Published var inspectedCandidateIDs: [String] = []
    @Published var focusedCandidateID: String?

    private var task: Task<Void, Never>?
    private var runToken = UUID()

    init(fixtureReport: SpatialLabReport? = nil) {
        if let fixtureReport {
            report = fixtureReport
            scoreReport = fixtureReport
            optimizationReport = fixtureReport
            let sorted = fixtureReport.scoredCandidates.sorted {
                $0.scores.score(for: fixtureReport.goal) > $1.scores.score(for: fixtureReport.goal)
            }
            inspectedCandidateIDs = Array(sorted.prefix(3).map(\.id))
            selectedCandidateIDs = Set(inspectedCandidateIDs)
            focusedCandidateID = sorted.first?.id
        }
    }

    func run(job: SpatialLabJob, timeout: Double = 2400) {
        task?.cancel()
        let token = UUID()
        runToken = token
        running = true
        errorText = nil
        statusMessage = nil
        activeMode = job.mode
        progress = SpatialLabProgress(
            stage: "starting",
            stageTitle: job.mode == .scoreOnly ? "正在启动体检工作进程" : "正在启动统筹寻优工作进程",
            completed: 0,
            total: job.mode == .scoreOnly ? job.candidates.count : 0,
            currentBestScore: nil,
            message: "正在准备隔离离线渲染环境…"
        )
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await AppleWorker.runSpatialLab(job: job, timeout: timeout) { p in
                    Task { @MainActor in
                        guard self.runToken == token else { return }
                        self.progress = p
                    }
                }
                try Task.checkCancellation()
                guard self.runToken == token else { return }
                self.applyResult(result)
                self.running = false
                self.task = nil
            } catch is CancellationError {
                guard self.runToken == token else { return }
                self.running = false
                self.statusMessage = "已取消（保留上次结果）"
                self.task = nil
            } catch {
                guard self.runToken == token else { return }
                self.running = false
                self.errorText = Self.friendlyError(error)
                self.task = nil
            }
        }
    }

    func cancel() {
        runToken = UUID()
        task?.cancel()
        task = nil
        running = false
        statusMessage = "已取消（保留上次结果），全部子进程已停止。"
    }

    func loadReport(_ newReport: SpatialLabReport) {
        applyResult(newReport)
        statusMessage = "已载入报告（\(newReport.createdAt)）。"
        errorText = nil
    }

    private func applyResult(_ result: SpatialLabReport) {
        report = result
        if result.mode == .scoreOnly || !result.scoredCandidates.isEmpty {
            scoreReport = result
            let sorted = result.scoredCandidates.sorted { a, b in
                if a.scores.safetyGatePassed != b.scores.safetyGatePassed { return a.scores.safetyGatePassed }
                return a.scores.score(for: result.goal) > b.scores.score(for: result.goal)
            }
            if let top = sorted.first {
                focusedCandidateID = top.id
            }
            inspectedCandidateIDs = Array(sorted.prefix(3).map(\.id))
            selectedCandidateIDs = Set(inspectedCandidateIDs)
        }
        if result.optimization != nil {
            optimizationReport = result
        }
        statusMessage = "任务完成。"
    }

    private static func friendlyError(_ error: Error) -> String {
        let desc = String(describing: error)
        if desc.contains("missing") {
            return "未找到可执行的 JacketAnalyzer 子进程。请确认它与 Jacket 主程序位于同一目录（正式包内位于 Contents/MacOS）。"
        }
        if desc.contains("timeout") {
            return "任务运行超时，已自动终止整个工作进程组。可改用「快速」预算或减少候选数量后重试。"
        }
        if desc.contains("failed") {
            return "分析子进程异常退出（\(desc)）。请确认 JacketAnalyzer 为与当前版本匹配的构建（包含 probe-lab 命令）。"
        }
        return "任务未完成：\(error.localizedDescription)（\(desc)）"
    }

    deinit { task?.cancel() }
}

// MARK: - Fixture data for offscreen snapshots

enum SpatialLabFixtures {
    private static func metrics(
        spectrumError: Double, comb: Double, notch: Double, slope: Double, treble: Double,
        crestLoss: Double, trim: Double, sdr: Double, aToP: Double, pToA: Double,
        earlyIacc: Double, lateIacc: Double, ildSpan: Double, azErr: Double, focus: Double,
        wrap: Double, cild: Double, drr: Double?, c80: Double?, rt60: Double?,
        peak: Double, monoLoss: Double, ratio: Double
    ) -> SpatialMetricVector {
        var m = SpatialMetricVector()
        m.spectrumErrorDb = spectrumError
        m.spectrumP90ErrorDb = spectrumError * 1.35
        m.spectrumMaxErrorDb = spectrumError * 2.2
        m.combResidualDb = comb
        m.deepestNotchDb = notch
        m.slopeErrorDbPerOct = slope
        m.trebleChangeDb = treble
        m.transientCrestLossDb = crestLoss
        m.absLoudnessTrimDb = trim
        m.meanSdrDb = sdr
        m.primarySdrDb = sdr + 1.2
        m.ambientSdrDb = sdr - 0.8
        m.ambientIntoPrimaryDb = aToP
        m.primaryIntoAmbientDb = pToA
        m.dsrDb = -8.4
        m.ambientToFrontLeakDb = aToP + 1.5
        m.dryToAmbientLeakDb = -26.0
        m.paClosureMaxAbs = 0.00002
        m.stereoIsolationDb = 27.4
        m.earlyIacc = earlyIacc
        m.lateIacc = lateIacc
        m.frontIldSpanDb = ildSpan
        m.azimuthErrorDeg = azErr
        m.imagingFocusRatio = focus
        m.wrapAroundFraction = wrap
        m.centerIldAbsDb = cild
        m.drrDb = drr
        m.c80Db = c80
        m.rt60Seconds = rt60
        m.truePeakDbTP = peak
        m.monoLossDb = monoLoss
        m.nonfiniteSamples = 0
        m.processingRatio = ratio
        return m
    }

    static func makeReport(player: AudioPlayer? = nil) -> SpatialLabReport {
        var s1 = SpatialSettings.adaptiveReference
        s1.selectPAModel(SpatialModelVersion.legacy)
        s1.next.backend = .hrtfHQ
        s1.sideAzimuthDeg = 32
        s1.next.ambient = .multiband
        s1.next.ambientAngle = 118
        s1.adaptiveAmbientBlend = 0.68
        s1.setEffectiveAmbientMidSend(0.42)
        s1.setEffectiveAmbientSideSend(0.62)
        s1.primaryImagePreservation = 0.45
        s1.normalize()

        var s2 = SpatialSettings.adaptiveReference
        s2.selectPAModel(SpatialModelVersion.legacy)
        s2.next.backend = .hrtfHQ
        s2.sideAzimuthDeg = 28
        s2.adaptiveAmbientBlend = 0.26
        s2.primaryImagePreservation = 0.78
        s2.stabilizeCenter = true
        s2.roomEnabledAcrossLayouts = false
        s2.normalize()

        var s3 = SpatialSettings.adaptiveReference
        s3.selectPAModel(SpatialModelVersion.paramWiener)
        s3.next.ambient = .multiband
        s3.next.ambientAngle = 126
        s3.next.diffusionAmount = 0.88
        s3.adaptiveAmbientBlend = 0.85
        s3.primaryImagePreservation = 0.35
        s3.next.covarianceStrength = 0.25
        s3.normalize()

        var s4 = SpatialSettings.adaptiveReference
        s4.next.ambient = .points
        s4.adaptiveAmbientBlend = 0.95
        s4.roomEnabledAcrossLayouts = true
        s4.sideReverbBlend = 0.55
        s4.lateLevelDb = -14
        s4.outputLimiter = false
        s4.normalize()

        func candidate(_ id: String, _ label: String, _ s: SpatialSettings, _ m: SpatialMetricVector, notes: [String]) -> SpatialEvaluatedCandidate {
            let checks = SpatialPresetLinter.check(s, peakProtection: true, ceilingDb: -1.0, upsampling: true, factor: 2, srcMode: .jacket)
            let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: true, staticChecks: checks)
            return SpatialEvaluatedCandidate(
                id: id, label: label, settings: s, preset: nil, metrics: m, scores: scores,
                staticChecks: checks, dspSummary: s.signalPath, notes: notes
            )
        }

        let c1 = candidate(
            "fixture-ext1", "EXT-1 均衡外部化（样例）", s1,
            metrics(spectrumError: 1.05, comb: 1.7, notch: 5.5, slope: 0.32, treble: -0.6, crestLoss: 0.3, trim: 1.4,
                    sdr: 13.4, aToP: -23.8, pToA: -26.5, earlyIacc: 0.42, lateIacc: 0.22, ildSpan: 21.8, azErr: 4.1,
                    focus: 0.72, wrap: 0.74, cild: 0.6, drr: 9.8, c80: 2.6, rt60: 1.12, peak: -1.8, monoLoss: -0.6, ratio: 0.19),
            notes: ["开发集得分 89.6 → 留出集得分 88.2（落差 −1.4，未见明显过拟合）"]
        )
        let c2 = candidate(
            "fixture-fid1", "FID-1 高保真还原（样例）", s2,
            metrics(spectrumError: 0.42, comb: 0.8, notch: 3.2, slope: 0.11, treble: -0.2, crestLoss: 0.1, trim: 0.5,
                    sdr: 15.8, aToP: -29.5, pToA: -31.2, earlyIacc: 0.71, lateIacc: 0.46, ildSpan: 24.6, azErr: 2.3,
                    focus: 0.86, wrap: 0.38, cild: 0.3, drr: 14.2, c80: 4.8, rt60: 0.65, peak: -2.4, monoLoss: -0.2, ratio: 0.12),
            notes: ["开发集得分 90.1 → 留出集得分 89.4（落差 −0.7，稳定）"]
        )
        let c3 = candidate(
            "fixture-p2", "Wiener P2 · 宽场扩散（样例）", s3,
            metrics(spectrumError: 2.15, comb: 3.1, notch: 8.4, slope: 0.58, treble: -1.6, crestLoss: 0.8, trim: 2.2,
                    sdr: 12.1, aToP: -19.8, pToA: -22.4, earlyIacc: 0.34, lateIacc: 0.16, ildSpan: 19.4, azErr: 6.8,
                    focus: 0.58, wrap: 0.84, cild: 1.4, drr: 7.6, c80: 1.2, rt60: 1.28, peak: -1.1, monoLoss: -1.2, ratio: 0.27),
            notes: ["开发集得分 86.0 → 留出集得分 82.7（落差 −3.3，宽扩散参数对曲目敏感）"]
        )
        let c4 = candidate(
            "fixture-unsafe", "严重反相抵消对照（安全门未过 · 演示）", s4,
            metrics(spectrumError: 3.8, comb: 5.2, notch: 11.0, slope: 0.9, treble: -2.8, crestLoss: 1.6, trim: 3.4,
                    sdr: 8.4, aToP: -14.2, pToA: -16.8, earlyIacc: 0.51, lateIacc: 0.28, ildSpan: 14.2, azErr: 11.4,
                    focus: 0.35, wrap: 0.66, cild: 2.8, drr: 4.2, c80: -2.1, rt60: 1.95, peak: 1.65, monoLoss: -24.0, ratio: 0.21),
            notes: ["单声道折叠损失 −24 dB（反相抵消风险）触发安全门；真峰超 0 dBTP 不再单独作为门禁。"]
        )

        let baseline = candidate(
            "fixture-base", "基准：当前自适应参考", SpatialSettings.adaptiveReference,
            metrics(spectrumError: 1.6, comb: 2.4, notch: 7.2, slope: 0.44, treble: -1.1, crestLoss: 0.5, trim: 1.8,
                    sdr: 11.6, aToP: -19.0, pToA: -22.0, earlyIacc: 0.49, lateIacc: 0.31, ildSpan: 19.8, azErr: 6.2,
                    focus: 0.63, wrap: 0.55, cild: 0.9, drr: 8.4, c80: 2.0, rt60: 1.0, peak: -1.6, monoLoss: -0.8, ratio: 0.16),
            notes: []
        )

        let opt = SpatialOptimizationResult(
            goal: .externalization,
            weights: .preset(for: .externalization),
            baseline: baseline,
            baselineCandidates: [baseline],
            finalists: [c1, c3, c2],
            devTop: [c1, c3],
            allScored: [c1, c2, c3, c4],
            heldOutConfirmed: true,
            stage1EvaluatedCount: 72,
            stage2EvaluatedCount: 18,
            elapsedSeconds: 54.2,
            usedAppleBinaural: true,
            spatialMixerAvailable: AppleCapabilities.spatialMixer,
            environmentSummary: "本机 · 48 kHz · HRTF HQ · 离线多素材与留出种子评估",
            methodNotes: [
                "阶段 1 在开发集（种子 101 / 202 / 303）上用纯 CPU 前级分解与协方差指标粗筛 72 个候选，排除低于基准明显阈值的组合。",
                "阶段 2 对前 18 名做 Apple 双耳离线渲染复评，按目标权重计算听感维度分与安全门。",
                "冻结 Top 候选后，在未参与调参的留出素材与新角度上重新测量；下表所有展示分数均为留出集结果，开发集分数不参与最终排名。",
                "下方分数与标签为界面预览样例数据，真实任务结果由 JacketAnalyzer 子进程计算生成。"
            ]
        )

        return SpatialLabReport(
            mode: .scoreOnly,
            goal: .externalization,
            osBuild: SpatialBasisProbe.currentOSBuild,
            spatialMixerAvailable: AppleCapabilities.spatialMixer,
            sampleRate: 48_000,
            backendRaw: "HRTF HQ",
            scoredCandidates: [c1, c2, c3, c4],
            optimization: opt,
            notes: ["当前显示的是用于界面预览的内置样例报告；点击「开始数字域体检」可运行真实离线测量。"]
        )
    }
}

// MARK: - Shared dialog content & progress banner

struct PresetApplyDialogContent: View {
    let preset: ListeningPreset
    let player: AudioPlayer

    var body: some View {
        let cmp = preset.comparison(with: player.spatialSettings, peakProtection: player.peakProtection)
        VStack(alignment: .leading, spacing: 6) {
            Text(presetSummaryLine(preset))
            Text(preset.spatial.signalPath)
            if preset.spatial.enabled && preset.spatial.trackingEnabled && !preset.spatial.manualYawEnabled {
                Text("包含头动追踪设置，可能启用摄像头或耳机传感器。")
            }
            if !cmp.summaryLines.isEmpty {
                Text("相对当前空间设置的关键差异：\n" + cmp.summaryLines.joined(separator: "\n"))
            }
            ForEach(cmp.safetyWarnings, id: \.self) { warning in
                Text("⚠︎ " + warning).foregroundStyle(.orange)
            }
            Text("完整预设还会应用其中的升频/滤波与电平设置（保持本机设备、独占、硬件音量与本机偏航校准不变）。若空间草稿有未应用改动，应用成功后草稿会同步为已应用值。")
                .foregroundStyle(.secondary)
        }
    }
}

struct LabProgressBanner: View {
    let lab: SpatialLabViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if lab.running {
                    ProgressView().controlSize(.small)
                }
                Text(lab.progress?.stageTitle ?? (lab.running ? "正在运行…" : "最近一次进度"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if lab.running {
                    Text(lab.activeMode == .scoreOnly ? "体检任务" : "寻优任务")
                        .font(.caption)
                        .foregroundStyle(JacketTheme.accent)
                    Button("取消任务") { lab.cancel() }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                }
            }

            if let p = lab.progress {
                if p.total > 0 {
                    ProgressView(value: Double(min(p.completed, p.total)), total: Double(max(1, p.total)))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                HStack(spacing: 14) {
                    if p.total > 0 {
                        Text("进度 \(p.completed) / \(p.total)")
                            .font(.caption.monospacedDigit())
                    } else {
                        Text("阶段 \(p.stage)")
                            .font(.caption)
                    }
                    if let best = p.currentBestScore {
                        Text(String(format: "当前最佳 %.1f", best))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    }
                    Spacer()
                }
                if !p.message.isEmpty {
                    Text(p.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let status = lab.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("任务在独立 JacketAnalyzer 进程组运行：不出声、不占耳机、不开摄像头。切换设置标签不会中断；点「取消」会立即停止整个工作进程组并保留上次结果。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(lab.running ? JacketTheme.accent.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

struct LabMetricItem {
    let label: String
    let hint: String
    let higherBetter: Bool
    let directional: Bool
    let num: (SpatialMetricVector) -> Double?
    let format: (Double) -> String

    init(_ label: String, hint: String, higherBetter: Bool, directional: Bool = true, num: @escaping (SpatialMetricVector) -> Double?, format: @escaping (Double) -> String) {
        self.label = label
        self.hint = hint
        self.higherBetter = higherBetter
        self.directional = directional
        self.num = num
        self.format = format
    }

    func text(_ m: SpatialMetricVector) -> String {
        num(m).map(format) ?? "—"
    }
}

enum LabMetricCatalog {
    static let scoreRows: [(label: String, value: (SpatialScoreCard) -> Double)] = [
        ("外部化", { $0.externalization }),
        ("结像定位", { $0.imaging }),
        ("分离纯净", { $0.separation }),
        ("音色保真", { $0.timbre }),
        ("空间稳定", { $0.stability }),
        ("电平安全", { $0.safety })
    ]

    static let groups: [(title: String, items: [LabMetricItem])] = [
        ("音色保真类", [
            LabMetricItem("等响频响误差", hint: "dB · ↓", higherBetter: false, num: { $0.spectrumErrorDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("P90 频响误差", hint: "dB · ↓", higherBetter: false, num: { $0.spectrumP90ErrorDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("最大频响误差", hint: "dB · ↓", higherBetter: false, num: { $0.spectrumMaxErrorDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("梳状滤波残差", hint: "dB · ↓", higherBetter: false, num: { $0.combResidualDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("最深谱谷深度", hint: "dB · ↓越浅越好", higherBetter: false, num: { $0.deepestNotchDb }, format: { String(format: "%.1f dB", $0) }),
            LabMetricItem("频谱斜率偏移", hint: "dB/oct · ↓绝对值", higherBetter: false, num: { $0.slopeErrorDbPerOct }, format: { String(format: "%.2f", $0) }),
            LabMetricItem("高频能量变化", hint: "dB · 接近 0", higherBetter: false, directional: false, num: { $0.trebleChangeDb }, format: { String(format: "%+.2f dB", $0) }),
            LabMetricItem("瞬态峰均损失", hint: "dB · ↓", higherBetter: false, num: { $0.transientCrestLossDb }, format: { String(format: "%.2f dB", $0) })
        ]),
        ("P/A 分离类", [
            LabMetricItem("平均 SI-SDR（增益对齐）", hint: "dB · ↑", higherBetter: true, num: { $0.meanSiSdrDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("平均 SDR（原始波形）", hint: "dB · ↑", higherBetter: true, num: { $0.meanSdrDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("主声 SDR", hint: "dB · ↑", higherBetter: true, num: { $0.primarySdrDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("环境 SDR", hint: "dB · ↑", higherBetter: true, num: { $0.ambientSdrDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("环境漏入主声", hint: "dB · ↓越负越好", higherBetter: false, num: { $0.ambientIntoPrimaryDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("主声漏入环境", hint: "dB · ↓越负越好", higherBetter: false, num: { $0.primaryIntoAmbientDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("前后直达/环境比 DSR", hint: "dB · 参考", higherBetter: false, directional: false, num: { $0.dsrDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("立体声隔离度", hint: "dB · ↑", higherBetter: true, num: { $0.stereoIsolationDb }, format: { String(format: "%.1f dB", $0) }),
            LabMetricItem("P/A 重构闭合误差", hint: "线性 · ↓接近 0", higherBetter: false, num: { $0.paClosureMaxAbs }, format: { String(format: "%.1e", $0) })
        ]),
        ("空间与外部化类", [
            LabMetricItem("早场双耳相关 IACC", hint: "0–1 · ↓更宽", higherBetter: false, num: { $0.earlyIacc }, format: { String(format: "%.3f", $0) }),
            LabMetricItem("晚场双耳相关 IACC", hint: "0–1 · ↓更外化", higherBetter: false, num: { $0.lateIacc }, format: { String(format: "%.3f", $0) }),
            LabMetricItem("前方 ILD 摆幅", hint: "dB · ↑", higherBetter: true, num: { $0.frontIldSpanDb }, format: { String(format: "%.1f dB", $0) }),
            LabMetricItem("方位定位误差", hint: "° · ↓", higherBetter: false, num: { $0.azimuthErrorDeg }, format: { String(format: "%.1f°", $0) }),
            LabMetricItem("声像聚焦比", hint: "0–1 · ↑", higherBetter: true, num: { $0.imagingFocusRatio }, format: { String(format: "%.3f", $0) }),
            LabMetricItem("环绕包裹比例", hint: "0–1 · ↑", higherBetter: true, num: { $0.wrapAroundFraction }, format: { String(format: "%.1f%%", $0 * 100) }),
            LabMetricItem("中置 ILD 偏差", hint: "dB · ↓", higherBetter: false, num: { $0.centerIldAbsDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("房间 DRR", hint: "dB · 参考 ~10", higherBetter: false, directional: false, num: { $0.drrDb }, format: { String(format: "%.1f dB", $0) }),
            LabMetricItem("房间清晰度 C80", hint: "dB · 参考", higherBetter: false, directional: false, num: { $0.c80Db }, format: { String(format: "%.1f dB", $0) }),
            LabMetricItem("房间 RT60", hint: "s · 参考", higherBetter: false, directional: false, num: { $0.rt60Seconds }, format: { String(format: "%.2f s", $0) })
        ]),
        ("电平与鲁棒类", [
            LabMetricItem("双耳输出真峰（参考）", hint: "dBTP · 仅参考，后级 Core Audio 衰减兜底", higherBetter: false, num: { $0.truePeakDbTP }, format: { String(format: "%.2f dBTP", $0) }),
            LabMetricItem("单声道相关兼容度", hint: "dB=10log10(1+ρ) · ↑越接近 +3 越同相，负值大=反相抵消", higherBetter: true, num: { $0.monoLossDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("等响需衰减补偿", hint: "dB · ↓", higherBetter: false, num: { $0.absLoudnessTrimDb }, format: { String(format: "%.2f dB", $0) }),
            LabMetricItem("非有限采样数", hint: "个 · ↓须为 0", higherBetter: false, num: { Double($0.nonfiniteSamples) }, format: { String(format: "%.0f", $0) }),
            LabMetricItem("离线渲染耗时比", hint: "实时倍率 · ↓更快", higherBetter: false, num: { $0.processingRatio }, format: { String(format: "%.3f", $0) })
        ])
    ]
}


// MARK: - Lab center container

struct SpatialLabCenterView: View, Equatable {
    @ObservedObject var probe: SpatialProbeSession
    @ObservedObject var lab: SpatialLabViewModel
    @ObservedObject var draftStore: SpatialDraftStore
    var navRequest: NavAnchorRequest? = nil
    var navigator: SettingsNavigator = SettingsNavigator(go: { _, _, _ in })
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive

    static func == (lhs: SpatialLabCenterView, rhs: SpatialLabCenterView) -> Bool {
        lhs.probe === rhs.probe && lhs.lab === rhs.lab && lhs.draftStore === rhs.draftStore && lhs.input == rhs.input && lhs.navRequest == rhs.navRequest
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("探针与评测功能", selection: $probe.tab) {
                ForEach(SpatialProbeTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 10)
            Divider()

            switch probe.tab {
            case .checkup:
                LabCheckupView(lab: lab, draftStore: draftStore, navigator: navigator, playerBox: playerBox, input: input).equatable()
            case .optimize:
                LabOptimizeView(lab: lab, draftStore: draftStore, navigator: navigator, playerBox: playerBox, input: input).equatable()
            case .probe:
                SpatialProbeView(
                    session: probe,
                    settings: draftStore.draft,
                    apply: { row in applyExternalization(row) },
                    onGoSpatial: { navigator.open("spatial", anchor: "tier:simple", tier: .simple) }
                )
            case .audit:
                LabAuditView(draftStore: draftStore, navigator: navigator, playerBox: playerBox, input: input).equatable()
            case .corpus:
                LabCorpusBenchmarkView(model: probe.corpusBenchModel, draftStore: draftStore).equatable()
            }
        }
        .tint(JacketTheme.accent)
        .onAppear { applyAnchor(navRequest) }
        .onChange(of: navRequest?.id) { _, _ in applyAnchor(navRequest) }
    }

    private func applyAnchor(_ request: NavAnchorRequest?) {
        guard let anchor = request?.anchor else { return }
        switch anchor {
        case "lab:checkup", "lab:score":
            probe.tab = .checkup
        case "lab:optimize", "lab:search":
            probe.tab = .optimize
        case "lab:probe", "lab:direction":
            probe.tab = .probe
            probe.probeSubMode = 0
        case "lab:grid", "lab:calibration", "lab:room", "probe:grid":
            probe.tab = .probe
            probe.probeSubMode = 1
        case "lab:audit":
            probe.tab = .audit
        case "lab:corpus", "lab:library":
            probe.tab = .corpus
        default:
            break
        }
    }

    private func applyExternalization(_ row: SpatialExternalizationPoint) {
        draftStore.edit { s in
            s.sideAzimuthDeg = 30
            s.layoutAzimuths.set(30, for: s.layout)
            s.sideDistanceFactor = 1
            s.sideElevationMeters = 0
            s.speakerRadiusMeters = 1.2 * row.distanceFactor
            s.distanceReferenceMeters = row.referenceDistanceMeters
            s.distanceRolloffFactor = row.rolloffFactor
            s.roomEnabledAcrossLayouts = true
            s.next.room = .apple
            s.next.lateEnabled = true
            if let preset = SpatialReverbPreset(rawValue: row.reverbPresetRaw) { s.erPreset = preset }
            s.lateLevelDb = row.reverbLevelDb
            s.sideReverbBlend = row.sideReverbSend
            s.centerReverbBlend = row.sideReverbSend
        }
        probe.status = "已将「\(row.presetLabel)」写入空间草稿，确认后点底部「应用更改」生效。"
    }
}

// MARK: - Tab 1: Checkup & comparison

private struct LabCheckupView: View, Equatable {
    @ObservedObject var lab: SpatialLabViewModel
    @ObservedObject var draftStore: SpatialDraftStore
    var navigator: SettingsNavigator
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive
    private var player: AudioPlayer { playerBox.player }
    static func == (lhs: LabCheckupView, rhs: LabCheckupView) -> Bool { lhs.lab === rhs.lab && lhs.draftStore === rhs.draftStore && lhs.input == rhs.input }

    @ViewState private var includeDraft = true
    @ViewState private var includeApplied = true
    @ViewState private var bundledItems: [BundledPresetItem] = []
    @ViewState private var bundledSelected: Set<String> = []
    @ViewState private var includeLibrary = false
    @ViewState private var libraryPresets: [ListeningPreset] = []
    @ViewState private var librarySelected: Set<UUID> = []

    @ViewState private var goal: SpatialLabGoal = .balanced
    @ViewState private var backend: SpatialBackend = .hrtfHQ
    @ViewState private var sampleRate: Double = 48_000
    @ViewState private var allowAppleBinaural = AppleCapabilities.spatialMixer

    @ViewState private var feedbackText: String?
    @ViewState private var feedbackIsError = false
    @ViewState private var didLoadLists = false

    private var currentReport: SpatialLabReport? {
        lab.scoreReport ?? (lab.report?.mode == .scoreOnly ? lab.report : nil)
    }

    private func sortedCandidates(_ report: SpatialLabReport) -> [SpatialEvaluatedCandidate] {
        report.scoredCandidates.sorted { a, b in
            if a.scores.safetyGatePassed != b.scores.safetyGatePassed { return a.scores.safetyGatePassed }
            return a.scores.score(for: report.goal) > b.scores.score(for: report.goal)
        }
    }

    private var candidateInputs: [SpatialCandidateInput] {
        var raw: [SpatialCandidateInput] = []
        if includeDraft {
            raw.append(SpatialCandidateInput(label: "当前空间草稿", settings: draftStore.draft))
        }
        if includeApplied {
            raw.append(SpatialCandidateInput(label: "当前已应用", settings: player.spatialSettings))
        }
        for item in bundledItems where bundledSelected.contains(item.id) {
            raw.append(SpatialCandidateInput(label: item.preset.name, settings: item.preset.spatial, preset: item.preset))
        }
        if includeLibrary {
            for p in libraryPresets where librarySelected.contains(p.id) {
                raw.append(SpatialCandidateInput(label: p.name, settings: p.spatial, preset: p))
            }
        }
        var deduped: [SpatialCandidateInput] = []
        for c in raw where !deduped.contains(where: { $0.settings == c.settings }) {
            deduped.append(c)
        }
        return deduped
    }

    var body: some View {
        ScrollView {
            SettingsLazyStack(alignment: .leading, spacing: 14) {
                selectorCard
                optionsCard
                runCard
                if lab.running || lab.progress != nil || lab.statusMessage != nil {
                    LabProgressBanner(lab: lab)
                }
                if let errorText = lab.errorText {
                    SettingsCallout(tone: .error, text: errorText)
                }
                staticLintCard
                if let feedbackText {
                    SettingsCallout(tone: feedbackIsError ? .error : .success, text: feedbackText)
                }
                if let report = currentReport, !report.scoredCandidates.isEmpty {
                    resultsSections(report)
                } else if !lab.running {
                    SettingsCallout(
                        tone: .info,
                        text: "还没有数字域体检结果。勾选上方候选并点击「开始数字域体检」，即可得到按听感维度拆解的评分、安全门检查与并排原始指标表。"
                    )
                }
                boundaryFooter
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear(perform: loadListsIfNeeded)
    }

    private func loadListsIfNeeded() {
        guard !didLoadLists else { return }
        didLoadLists = true
        bundledItems = BundledPresets.load()
        bundledSelected = Set(bundledItems.prefix(4).map(\.id))
        let read = PresetLibraryIO.read()
        libraryPresets = read.presets
        librarySelected = Set(read.presets.prefix(2).map(\.id))
    }

    private var selectorCard: some View {
        SettingsCard("选择要检验的配置", subtitle: "可混合选择当前草稿、已应用设置、内置精选预设与我的预设库；完全相同的参数组合会自动去重，避免重复渲染。", systemImage: "checklist") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("当前空间草稿（未应用部分也参与测量）", isOn: $includeDraft)
                    .toggleStyle(.checkbox)
                HStack {
                    Toggle("当前已应用设置", isOn: $includeApplied)
                        .toggleStyle(.checkbox)
                    if draftStore.draft == player.spatialSettings {
                        Text("（与当前草稿相同）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()
                HStack {
                    Text("内置精选预设").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button("全选内置") { bundledSelected = Set(bundledItems.map(\.id)) }
                        .controlSize(.small)
                        .disabled(bundledItems.isEmpty)
                    Button("清空选择") { bundledSelected.removeAll() }
                        .controlSize(.small)
                        .disabled(bundledSelected.isEmpty)
                }
                if bundledItems.isEmpty {
                    Text("未找到随包或仓库 Resources/Presets 目录中的内置预设文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(bundledItems) { item in
                            Toggle(isOn: Binding(
                                get: { bundledSelected.contains(item.id) },
                                set: { on in
                                    if on { bundledSelected.insert(item.id) } else { bundledSelected.remove(item.id) }
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Text(item.preset.name).font(.system(size: 12))
                                    Text(item.category)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(item.category == "外部化" ? Color.blue : (item.category == "保真" ? Color.purple : Color.secondary))
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.leading, 8)
                }

                if !libraryPresets.isEmpty {
                    Divider()
                    Toggle("包含「我的预设库」选中项", isOn: $includeLibrary)
                        .toggleStyle(.checkbox)
                    if includeLibrary {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(libraryPresets) { item in
                                Toggle(item.name, isOn: Binding(
                                    get: { librarySelected.contains(item.id) },
                                    set: { on in
                                        if on { librarySelected.insert(item.id) } else { librarySelected.remove(item.id) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12))
                            }
                        }
                        .padding(.leading, 8)
                    }
                }

                HStack {
                    Spacer()
                    Text("当前已去重选中 \(candidateInputs.count) 个配置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var optionsCard: some View {
        SettingsCard("测量视角与渲染选项", systemImage: "gearshape.2") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("目标视角（决定排行榜总分公式）")
                        .font(.system(size: 12.5, weight: .medium))
                    Picker("目标视角", selection: $goal) {
                        ForEach(SpatialLabGoal.allCases, id: \.self) { g in
                            Text(g.title).tag(g)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    Text(goal.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text("渲染后端").font(.system(size: 12.5))
                        Picker("渲染后端", selection: $backend) {
                            Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                            if backend == .automatic { Text("Apple Auto（与 HRTF HQ 等价）").tag(SpatialBackend.automatic) }
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 130, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        Text("采样率").font(.system(size: 12.5))
                        Picker("采样率", selection: $sampleRate) {
                            Text("44.1 kHz").tag(44_100.0)
                            Text("48 kHz").tag(48_000.0)
                            Text("96 kHz").tag(96_000.0)
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 120, alignment: .leading)
                    }
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 4) {
                    LabeledSwitchRow(title: "启用 Apple 双耳离线渲染", caption: "关闭则只评前级分解与模型指标，速度更快", isOn: $allowAppleBinaural)
                        .disabled(!AppleCapabilities.spatialMixer && !allowAppleBinaural)
                    if !AppleCapabilities.spatialMixer {
                        Text("当前环境 Spatial Mixer 不可用：体检将只使用纯 CPU 前级分解与解析模型指标。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text("开启后对每个候选运行真实 Apple 双耳脉冲渲染再打分，区分度最高；关闭时更快，适合快速初筛。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var runCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    let inputs = candidateInputs
                    guard !inputs.isEmpty else { return }
                    let job = SpatialLabJob(
                        mode: .scoreOnly,
                        candidates: inputs,
                        goal: goal,
                        sampleRate: sampleRate,
                        backend: backend,
                        allowAppleBinaural: allowAppleBinaural,
                        optimization: nil
                    )
                    lab.run(job: job, timeout: 2400)
                } label: {
                    Label("开始数字域体检（\(candidateInputs.count) 个配置）", systemImage: "stethoscope")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(lab.running || candidateInputs.isEmpty)

                if lab.running {
                    Button("取消") { lab.cancel() }
                        .controlSize(.large)
                }
                Spacer()
            }
            Text("预计约 10–60 秒（随候选数与双耳渲染开关变化）。全程离线数字渲染，不出声、不占耳机、不开摄像头；切换标签不会中断任务。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var staticLintCard: some View {
        let s = draftStore.draft
        let checks = SpatialPresetLinter.check(
            s,
            peakProtection: player.peakProtection,
            normalization: player.normalizationEnabled,
            ceilingDb: player.ceilingDb,
            upsampling: player.upsamplingEnabled,
            factor: player.upsamplingFactor,
            srcMode: player.srcMode,
            customBinauralActive: player.customRendererLabel(for: s) != nil
        )
        let order: (SpatialCheckSeverity) -> Int = { sev in
            switch sev {
            case .error: return 0
            case .warning: return 1
            case .info: return 2
            case .pass: return 3
            }
        }
        let sorted = checks.sorted { order($0.severity) < order($1.severity) }
        let warnCount = checks.filter { $0.severity == .warning || $0.severity == .error }.count

        return SettingsCard(
            "空间草稿静态体检（即时 · 零渲染）",
            subtitle: warnCount == 0 ? "未发现阻断或警告级陷阱；以下为生效范围提示。" : "发现 \(warnCount) 项警告/错误配置陷阱，建议在写入寻优前处理。",
            systemImage: "checkmark.shield"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sorted, id: \.id) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: lintIcon(item.severity))
                            .foregroundStyle(lintColor(item.severity))
                            .font(.system(size: 13))
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 12, weight: .semibold))
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !item.suggestion.isEmpty {
                                Text("建议：" + item.suggestion)
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button("一键修复常见陷阱（写入草稿）") {
                        var next = draftStore.draft
                        var pp = player.peakProtection
                        SpatialPresetLinter.repairCommonTraps(&next, peakProtection: &pp)
                        next.normalize()
                        if pp != player.peakProtection { player.peakProtection = pp }
                        draftStore.setDraft(next, preservingYawCalibration: true)
                        feedbackIsError = false
                        feedbackText = "已把静态修复写入空间草稿（尚未应用，点底部「应用更改」生效）。"
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    private func lintIcon(_ sev: SpatialCheckSeverity) -> String {
        switch sev {
        case .pass: return "checkmark.seal.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func lintColor(_ sev: SpatialCheckSeverity) -> Color {
        switch sev {
        case .pass: return .green
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }

    @ViewBuilder
    private func resultsSections(_ report: SpatialLabReport) -> some View {
        let sorted = sortedCandidates(report)

        SettingsCard("体检结果概览", systemImage: "list.number") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(report.goal.title)
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("\(String(format: "%g", report.sampleRate / 1000)) kHz · \(report.backendRaw)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("完成时间 \(report.createdAt) · Spatial Mixer \(report.spatialMixerAvailable ? "可用" : "不可用") · 共 \(sorted.count) 个评分候选")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !report.notes.isEmpty {
                    Text(report.notes.joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button("导出体检报告 JSON…") {
                        let ok = exportEncodableJSON(report, fileName: "Jacket-Spatial-Checkup.json") { msg in
                            feedbackIsError = true
                            feedbackText = msg
                        }
                        if ok {
                            feedbackIsError = false
                            feedbackText = "体检报告 JSON 已导出。"
                        }
                    }
                    .controlSize(.small)
                    Button("将报告载入对照") {
                        loadReportFromDisk()
                    }
                    .controlSize(.small)
                    .help("打开一份之前导出的体检报告 JSON 文件，载入排行榜与对比视图")
                    Spacer()
                }
            }
        }

        SettingsCard("排行榜", subtitle: "按「\(report.goal.title)」公式计算总分降序；未通过安全门的候选排在最后且总分显示为 0。点击左侧方框加入并排对比（最多 4 个）。", systemImage: "trophy") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(sorted.enumerated()), id: \.element.id) { index, c in
                    leaderboardRow(c, rank: index + 1, goal: report.goal)
                }
            }
        }

        let inspected = lab.inspectedCandidateIDs.compactMap { id in sorted.first(where: { $0.id == id }) }
        if !inspected.isEmpty {
            comparisonCard(candidates: inspected, goal: report.goal)
        }

        if let focused = focusedCandidate(in: sorted, report: report) {
            detailCard(focused, goal: report.goal)
        }
    }

    private func focusedCandidate(in sorted: [SpatialEvaluatedCandidate], report: SpatialLabReport) -> SpatialEvaluatedCandidate? {
        if let id = lab.focusedCandidateID, let match = sorted.first(where: { $0.id == id }) { return match }
        return sorted.first
    }

    private func toggleInspect(_ id: String) {
        if let idx = lab.inspectedCandidateIDs.firstIndex(of: id) {
            lab.inspectedCandidateIDs.remove(at: idx)
        } else {
            if lab.inspectedCandidateIDs.count >= 4 {
                lab.inspectedCandidateIDs.removeFirst()
            }
            lab.inspectedCandidateIDs.append(id)
        }
        lab.selectedCandidateIDs = Set(lab.inspectedCandidateIDs)
    }

    private func loadReportFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(SpatialLabReport.self, from: data)
            lab.loadReport(decoded)
            feedbackIsError = false
            feedbackText = "已载入报告并更新排行榜与对比（含候选 \(decoded.scoredCandidates.count) 个，寻优结果 \(decoded.optimization == nil ? "无" : "有" )）。"
        } catch {
            feedbackIsError = true
            feedbackText = "载入报告失败：\(error.localizedDescription)"
        }
    }

    private func leaderboardRow(_ c: SpatialEvaluatedCandidate, rank: Int, goal: SpatialLabGoal) -> some View {
        let inspected = lab.inspectedCandidateIDs.contains(c.id)
        let focused = lab.focusedCandidateID == c.id
        let score = c.scores.score(for: goal)
        let gateOK = c.scores.safetyGatePassed
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button { toggleInspect(c.id) } label: {
                    Image(systemName: inspected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 15))
                        .foregroundStyle(inspected ? JacketTheme.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("加入 / 移出并排对比")

                Text("#\(rank)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .leading)

                Button {
                    lab.focusedCandidateID = c.id
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(c.dspSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.1f", score))
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .foregroundStyle(gateOK ? JacketTheme.accent : Color.red)
                    if !gateOK {
                        Text("安全门未通过")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                    } else {
                        Text("综合总分")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 6) {
                MiniScoreChip(label: "外部化", value: c.scores.externalization)
                MiniScoreChip(label: "结像", value: c.scores.imaging)
                MiniScoreChip(label: "分离", value: c.scores.separation)
                MiniScoreChip(label: "保真", value: c.scores.timbre)
                MiniScoreChip(label: "稳定", value: c.scores.stability)
            }

            if !gateOK {
                Text("安全门拦截原因：" + c.scores.gateFailures.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("查看详情") { lab.focusedCandidateID = c.id }
                    .controlSize(.small)
                Button("写入空间草稿") {
                    draftStore.setDraft(c.settings)
                    feedbackIsError = false
                    feedbackText = "已将「\(c.label)」写入空间草稿（尚未应用），点底部「应用更改」即可试听。"
                }
                .controlSize(.small)
                Spacer()
                if inspected {
                    Text("已加入下方对比")
                        .font(.caption2)
                        .foregroundStyle(JacketTheme.accent)
                }
            }
        }
        .padding(12)
        .background(focused ? JacketTheme.accent.opacity(0.06) : Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(focused ? JacketTheme.accent : (inspected ? JacketTheme.accent.opacity(0.35) : Color.primary.opacity(0.08)), lineWidth: focused ? 1.6 : 1)
        }
    }

    private func comparisonCard(candidates: [SpatialEvaluatedCandidate], goal: SpatialLabGoal) -> some View {
        SettingsCard("并排指标对比（\(candidates.count)/4）", subtitle: "「↑ / ↓」为数值方向提示；在单向指标上，绿色加粗值表示本组对比中的较优项。总分行按当前报告目标公式显示。", systemImage: "tablecells") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("指标")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(candidates) { c in
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(c.label)
                                .font(.caption.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                            Text(c.scores.safetyGatePassed ? String(format: "总分 %.1f", c.scores.score(for: goal)) : "安全门未通过")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(c.scores.safetyGatePassed ? Color.primary : Color.red)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                ForEach(LabMetricCatalog.scoreRows.indices, id: \.self) { idx in
                    let spec = LabMetricCatalog.scoreRows[idx]
                    GridRow {
                        Text(spec.label + " ↑")
                            .font(.caption)
                        ForEach(candidates) { c in
                            Text(String(format: "%.1f", spec.value(c.scores)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                    }
                }

                ForEach(LabMetricCatalog.groups.indices, id: \.self) { gIdx in
                    let group = LabMetricCatalog.groups[gIdx]
                    GridRow {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(JacketTheme.accent)
                            .padding(.top, 6)
                            .gridCellColumns(1 + candidates.count)
                    }
                    ForEach(group.items.indices, id: \.self) { iIdx in
                        let item = group.items[iIdx]
                        let values = candidates.map { item.num($0.metrics) }
                        let numeric = values.compactMap { $0 }
                        let best: Double? = {
                            guard item.directional, numeric.count >= 2 else { return nil }
                            let hi = numeric.max() ?? 0, lo = numeric.min() ?? 0
                            guard hi - lo > 1e-9 else { return nil }
                            return item.higherBetter ? hi : lo
                        }()
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label).font(.caption)
                                Text(item.hint).font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                            ForEach(candidates.indices, id: \.self) { ci in
                                let isBest = best != nil && values[ci] == best
                                Text(item.text(candidates[ci].metrics))
                                    .font(.caption.monospacedDigit())
                                    .fontWeight(isBest ? .bold : .regular)
                                    .foregroundStyle(isBest ? Color.green : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detailCard(_ c: SpatialEvaluatedCandidate, goal: SpatialLabGoal) -> some View {
        let nonPassStatic = c.staticChecks.filter { $0.severity != .pass }
        return SettingsCard("候选详情 · \(c.label)", systemImage: "chart.bar.doc.horizontal") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.dspSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("当前目标「\(goal.title)」总分：" + String(format: "%.1f", c.scores.score(for: goal)) + "（加权公式按目标权重计算）")
                            .font(.caption.weight(.medium))
                    }
                    Spacer(minLength: 8)
                    if c.scores.safetyGatePassed {
                        Label("安全门通过", systemImage: "checkmark.shield.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Label("安全门未通过", systemImage: "xmark.octagon.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }

                if !c.scores.gateFailures.isEmpty {
                    SettingsCallout(tone: .error, text: "安全门未通过原因：\n• " + c.scores.gateFailures.joined(separator: "\n• "))
                }
                if !c.scores.warnings.isEmpty {
                    SettingsCallout(tone: .warning, text: "听感与电平提醒：\n• " + c.scores.warnings.joined(separator: "\n• "))
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 12) {
                    ScoreDimensionBar(label: "外部化", value: c.scores.externalization, color: .teal,
                                      caption: "晚场去相关（IACC↓）、环绕包裹线索与房间直达混响比")
                    ScoreDimensionBar(label: "结像定位", value: c.scores.imaging, color: .blue,
                                      caption: "声源方位误差↓、中置 ILD 稳定与声像聚焦比")
                    ScoreDimensionBar(label: "分离纯净", value: c.scores.separation, color: .purple,
                                      caption: "增益对齐 SI-SDR↑ 与双向串音泄漏控制（不含发送量加权）")
                    ScoreDimensionBar(label: "音色保真", value: c.scores.timbre, color: .indigo,
                                      caption: "等响频响偏差↓、梳状残差、谱谷与高频偏移约束")
                    ScoreDimensionBar(label: "空间稳定", value: c.scores.stability, color: .green,
                                      caption: "单声道折叠抵消风险与整体电平偏移控制")
                    ScoreDimensionBar(label: "运行安全门", value: c.scores.safety, color: .orange,
                                      caption: "非有限采样、P/A 闭合、单声道反相与静态 .error 门（真峰仅参考）")
                }

                if !c.scores.summaryLines.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(c.scores.summaryLines, id: \.self) { line in
                            Label(line, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !nonPassStatic.isEmpty {
                    DisclosureGroup("该配置的静态参数检查（\(nonPassStatic.count) 条非纯通过项）") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(nonPassStatic, id: \.id) { chk in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(chk.title).font(.caption.weight(.semibold))
                                    Text(chk.detail).font(.caption).foregroundStyle(.secondary)
                                    if !chk.suggestion.isEmpty { Text(chk.suggestion).font(.caption2).foregroundStyle(.blue) }
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption)
                }

                DisclosureGroup("查看原始测量数据") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(LabMetricCatalog.groups.indices, id: \.self) { gi in
                            let group = LabMetricCatalog.groups[gi]
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(JacketTheme.accent)
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 6) {
                                    ForEach(group.items.indices, id: \.self) { ii in
                                        let item = group.items[ii]
                                        HStack {
                                            Text(item.label).font(.caption2).foregroundStyle(.secondary)
                                            Spacer(minLength: 4)
                                            Text(item.text(c.metrics)).font(.caption2.monospacedDigit())
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.callout)

                if !c.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(c.notes, id: \.self) { note in
                            Text("• " + note).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button("载入到空间草稿") {
                        draftStore.setDraft(c.settings)
                        feedbackIsError = false
                        feedbackText = "已将「\(c.label)」载入空间草稿（尚未应用）。"
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("作为预设保存到我的预设库") {
                        do {
                            let preset = try makeCandidatePreset(c, label: c.label, player: player)
                            let savedName = try PresetLibraryIO.saveIntoLibrary(preset)
                            feedbackIsError = false
                            feedbackText = "已保存到我的预设库：「\(savedName)」。可在「参数预设」页查看。"
                        } catch {
                            feedbackIsError = true
                            feedbackText = "保存预设失败：\(error.localizedDescription)"
                        }
                    }
                    .controlSize(.small)
                    Button("导出 JSON 预设…") {
                        do {
                            let preset = try makeCandidatePreset(c, label: c.label, player: player)
                            if exportListeningPresetJSON(preset, onError: { msg in
                                feedbackIsError = true
                                feedbackText = "导出失败：" + msg
                            }) {
                                feedbackIsError = false
                                feedbackText = "已导出预设「\(preset.name)」。"
                            }
                        } catch {
                            feedbackIsError = true
                            feedbackText = "预设校验失败：" + error.localizedDescription
                        }
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    private var boundaryFooter: some View {
        SettingsCallout(
            tone: .info,
            text: "测量边界：测量对象为本机 Apple 双耳渲染器的数字输出与确定性合成素材。它可比较参数间的相对优劣与信号安全边界，不包含个人 HRTF 差异、耳机频响、佩戴泄漏与主观偏好；重要搭配请用「导出 WAV」或应用后做等响试听。"
        )
    }
}


// MARK: - Tab 2: Optimization

private struct LabOptimizeView: View, Equatable {
    @ObservedObject var lab: SpatialLabViewModel
    @ObservedObject var draftStore: SpatialDraftStore
    var navigator: SettingsNavigator
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive
    private var player: AudioPlayer { playerBox.player }
    static func == (lhs: LabOptimizeView, rhs: LabOptimizeView) -> Bool { lhs.lab === rhs.lab && lhs.draftStore === rhs.draftStore && lhs.input == rhs.input }

    @ViewState private var goal: SpatialLabGoal = .externalization
    @ViewState private var customWeights = SpatialScoreWeights.preset(for: .externalization)
    @ViewState private var weightsEdited = false
    @ViewState private var showCustomWeights = false
    @ViewState private var budget: SpatialSearchBudget = .fast
    @ViewState private var backend: SpatialBackend = .hrtfHQ
    @ViewState private var sampleRate: Double = 48_000
    @ViewState private var lockLayout = false
    @ViewState private var allowedLayouts: [SpatialLayout] = [.adaptive]
    @ViewState private var includeRefinement = false
    @ViewState private var optimizeSrc = false
    @ViewState private var srcEdited = false
    @ViewState private var allowAppleBinaural = AppleCapabilities.spatialMixer

    @ViewState private var feedbackText: String?
    @ViewState private var feedbackIsError = false
    @ViewState private var presetToApply: ListeningPreset? = nil

    private let searchableLayouts: [SpatialLayout] = [.adaptive, .directStereo, .msThree, .crossfeed, .ambienceBed]

    private func shortLayoutTitle(_ layout: SpatialLayout) -> String {
        switch layout {
        case .adaptive: return "自适应空间增强"
        case .directStereo: return "虚拟双音箱"
        case .msThree: return "M/S 三路"
        case .crossfeed: return "独立 Crossfeed"
        case .ambienceBed: return "立体声环境床"
        default: return layout.title
        }
    }

    private func scoreOf(_ c: SpatialEvaluatedCandidate, weights: SpatialScoreWeights) -> Double {
        c.scores.weightedScore(weights: weights)
    }

    private func sortedFinalists(_ opt: SpatialOptimizationResult) -> [SpatialEvaluatedCandidate] {
        opt.finalists.sorted { a, b in
            if a.scores.safetyGatePassed != b.scores.safetyGatePassed { return a.scores.safetyGatePassed }
            return scoreOf(a, weights: opt.weights) > scoreOf(b, weights: opt.weights)
        }
    }

    var body: some View {
        ScrollView {
            SettingsLazyStack(alignment: .leading, spacing: 14) {
                methodOverviewCard
                goalAndWeightsCard
                scopeAndBudgetCard
                runSection

                if lab.running || lab.progress != nil || lab.statusMessage != nil {
                    LabProgressBanner(lab: lab)
                }
                if let errorText = lab.errorText {
                    SettingsCallout(tone: .error, text: errorText)
                }
                if let feedbackText {
                    SettingsCallout(
                        tone: feedbackIsError ? .error : .success,
                        text: feedbackText,
                        actionTitle: feedbackText.contains("已写入空间草稿") ? "去空间调校查看草稿" : nil,
                        action: feedbackText.contains("已写入空间草稿") ? { navigator.open("spatial", anchor: "tier:simple", tier: .simple) } : nil
                    )
                }

                if let report = lab.optimizationReport, let opt = report.optimization {
                    resultsSections(report: report, opt: opt)
                } else if !lab.running {
                    SettingsCallout(
                        tone: .info,
                        text: "还没有寻优结果。选择目标方向与搜索预算后点击「开始统筹寻优」，流程会自动组合模型与参数、做留出集验证，并把每个最终候选相对基准改了哪些字段逐行列出。"
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onChange(of: goal) { _, newGoal in
            if !weightsEdited { customWeights = .preset(for: newGoal) }
            if !srcEdited { optimizeSrc = newGoal == .fidelity }
        }
        .confirmationDialog(
            "应用此完整预设？",
            isPresented: Binding(get: { presetToApply != nil }, set: { if !$0 { presetToApply = nil } }),
            presenting: presetToApply
        ) { p in
            Button("应用完整预设") { applyFullPreset(p) }
            Button("取消", role: .cancel) {}
        } message: { p in
            PresetApplyDialogContent(preset: p, player: player)
        }
    }

    private var methodOverviewCard: some View {
        SettingsCard("统筹寻优如何工作", subtitle: "不是瞎拧旋钮：先按物理约束排除无效组合，再按目标多阶段打分，最后只用未参与调参的素材与角度验收。", systemImage: "point.3.filled.connected.trianglepath.dotted") {
            HStack(alignment: .top, spacing: 10) {
                stepBlock("1", "组合候选", "按目标组合模型与参数，排除当前布局/后端下不生效的旋钮")
                stepBlock("2", "多阶段筛选", "开发素材上粗筛 → 精修与 Apple 双耳离线复评 → 按权重打分")
                stepBlock("3", "留出集验证", "冻结候选后，用未参与调参的素材与角度做独立验证")
            }
        }
    }

    private func stepBlock(_ num: String, _ title: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(num)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(JacketTheme.accent, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(desc).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private var goalAndWeightsCard: some View {
        SettingsCard("目标方向与评分权重", systemImage: "scope") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("目标方向", selection: $goal) {
                    ForEach(SpatialLabGoal.allCases, id: \.self) { g in
                        Text(g.title).tag(g)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text(goal.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup("自定义目标权重（高级）", isExpanded: $showCustomWeights) {
                    VStack(alignment: .leading, spacing: 8) {
                        weightSlider("结像", get: { customWeights.imaging }, set: { customWeights.imaging = $0 })
                        weightSlider("外部化", get: { customWeights.externalization }, set: { customWeights.externalization = $0 })
                        weightSlider("分离", get: { customWeights.separation }, set: { customWeights.separation = $0 })
                        weightSlider("音色保真", get: { customWeights.timbre }, set: { customWeights.timbre = $0 })
                        weightSlider("稳定", get: { customWeights.stability }, set: { customWeights.stability = $0 })

                        let w = customWeights.normalized()
                        HStack {
                            Text(String(format: "归一化后占比：结像 %.0f%% · 外部化 %.0f%% · 分离 %.0f%% · 音色 %.0f%% · 稳定 %.0f%%",
                                        w.imaging * 100, w.externalization * 100, w.separation * 100, w.timbre * 100, w.stability * 100))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("恢复目标预设权重") {
                                customWeights = .preset(for: goal)
                                weightsEdited = false
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.callout)
            }
        }
    }

    private func weightSlider(_ title: String, get: @escaping () -> Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12)).frame(width: 62, alignment: .leading)
            Slider(value: Binding(get: get, set: { v in weightsEdited = true; set(v) }), in: 0...1, step: 0.01)
            Text(String(format: "%.2f", get()))
                .font(.system(size: 11.5, design: .monospaced))
                .frame(width: 36, alignment: .trailing)
        }
    }

    private var scopeAndBudgetCard: some View {
        SettingsCard("搜索预算、后端与范围", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("搜索预算").font(.system(size: 12.5, weight: .medium))
                    Picker("搜索预算", selection: $budget) {
                        Text("快速").tag(SpatialSearchBudget.fast)
                        Text("标准").tag(SpatialSearchBudget.standard)
                        Text("深入").tag(SpatialSearchBudget.deep)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    Text(budget.title + " · 超时保护 " + (budget == .deep ? "60 分钟" : "30 分钟") + "，可随时手动取消。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text("后端").font(.system(size: 12.5))
                        Picker("后端", selection: $backend) {
                            Text("HRTF HQ").tag(SpatialBackend.hrtfHQ)
                            if backend == .automatic { Text("Apple Auto（与 HRTF HQ 等价）").tag(SpatialBackend.automatic) }
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 130, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        Text("采样率").font(.system(size: 12.5))
                        Picker("采样率", selection: $sampleRate) {
                            Text("44.1 kHz").tag(44_100.0)
                            Text("48 kHz").tag(48_000.0)
                            Text("96 kHz").tag(96_000.0)
                        }
                        .labelsHidden().pickerStyle(.menu).frame(width: 120, alignment: .leading)
                    }
                    Spacer()
                }

                Divider()

                LabeledSwitchRow(title: "锁定当前草稿的空间布局", caption: "开启后不切换 layout，仅在当前布局内寻优", isOn: $lockLayout)
                if lockLayout {
                    Text("只在当前草稿布局「\(draftStore.draft.layout.title)」内寻优。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("允许搜索的布局（可多选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                            ForEach(searchableLayouts, id: \.self) { layout in
                                let selected = allowedLayouts.contains(layout)
                                Button {
                                    if selected {
                                        allowedLayouts.removeAll { $0 == layout }
                                    } else {
                                        allowedLayouts.append(layout)
                                        allowedLayouts.sort { a, b in
                                            (searchableLayouts.firstIndex(of: a) ?? 0) < (searchableLayouts.firstIndex(of: b) ?? 0)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11))
                                        Text(shortLayoutTitle(layout))
                                            .font(.system(size: 11.5, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? JacketTheme.accent : Color.primary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? JacketTheme.accent.opacity(0.10) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(selected ? JacketTheme.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if allowedLayouts.isEmpty {
                            Text("请至少勾选一个允许搜索的布局，或开启「锁定当前草稿的空间布局」。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                LabeledSwitchRow(title: "允许探索 NMF 精修（实验）", caption: "开启后额外评估 NMF（含跨窗连续）实验候选（准备耗时明显增加）", isOn: $includeRefinement)

                VStack(alignment: .leading, spacing: 4) {
                    LabeledSwitchRow(title: "同时优选升频与滤波规格（SRC）", isOn: Binding(
                        get: { optimizeSrc },
                        set: { optimizeSrc = $0; srcEdited = true }
                    ))
                    Text("寻优挑出的升频/滤波规格保存在候选的完整预设中：「写入空间草稿」只改空间参数；「导出预设 JSON / 应用完整预设」会带上寻优的滤波规格。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    LabeledSwitchRow(title: "启用 Apple 双耳离线渲染复评", isOn: $allowAppleBinaural)
                        .disabled(!AppleCapabilities.spatialMixer)
                    if !AppleCapabilities.spatialMixer {
                        SettingsCallout(
                            tone: .info,
                            text: "当前环境 Spatial Mixer 不可用：寻优将只使用纯 CPU 前级分解与解析模型指标（仍可运行搜索与留出验证，但不包含真实双耳图复评）。"
                        )
                    }
                }

                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("起点与对照")
                        .font(.system(size: 12, weight: .semibold))
                    Text("以当前空间草稿为基准起点（\(draftStore.draft.enabled ? draftStore.draft.layout.title : "空间已关闭")），同时把「当前已应用设置」纳入对照候选。寻优过程不会改动播放器当前设置。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var runSection: some View {
        HStack(spacing: 12) {
            Button {
                let effectiveLayouts = lockLayout ? [draftStore.draft.layout] : allowedLayouts
                guard lockLayout || !effectiveLayouts.isEmpty else { return }
                var baselines: [SpatialCandidateInput] = []
                if player.spatialSettings != draftStore.draft {
                    baselines.append(SpatialCandidateInput(label: "当前已应用", settings: player.spatialSettings))
                }
                let request = SpatialOptimizationRequest(
                    goal: goal,
                    weights: customWeights.normalized(),
                    budget: budget,
                    sampleRate: sampleRate,
                    backend: backend,
                    lockLayout: lockLayout,
                    allowedLayouts: effectiveLayouts.isEmpty ? [draftStore.draft.layout] : effectiveLayouts,
                    baseSettings: draftStore.draft,
                    baselineCandidates: baselines,
                    optimizeSrc: optimizeSrc,
                    includeRefinement: includeRefinement,
                    allowAppleBinaural: allowAppleBinaural
                )
                let job = SpatialLabJob(
                    mode: .optimize,
                    candidates: [],
                    goal: goal,
                    sampleRate: sampleRate,
                    backend: backend,
                    allowAppleBinaural: allowAppleBinaural,
                    optimization: request
                )
                lab.run(job: job, timeout: budget == .deep ? 3600 : 1800)
            } label: {
                Label("开始统筹寻优", systemImage: "sparkles.rectangle.stack")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(lab.running || (!lockLayout && allowedLayouts.isEmpty))

            if lab.running {
                Button("取消") { lab.cancel() }
                    .controlSize(.large)
            }
            Text("应用结果前不会改动当前声音")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    @ViewBuilder
    private func resultsSections(report: SpatialLabReport, opt: SpatialOptimizationResult) -> some View {
        let finalists = sortedFinalists(opt)
        let baselineScore: Double? = opt.baseline.map { scoreOf($0, weights: opt.weights) }

        SettingsCard("统筹寻优结果", systemImage: "checkmark.seal") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if opt.heldOutConfirmed {
                        Label("通过留出集验证", systemImage: "checkmark.seal.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Label("留出集未超越基准（已如实呈现）", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Text(String(format: "耗时 %.1f s", opt.elapsedSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("初筛 \(opt.stage1EvaluatedCount) 组 · 复评 \(opt.stage2EvaluatedCount) 组 · \(opt.environmentSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(opt.usedAppleBinaural
                     ? "已做真实 Apple 双耳离线复评（候选总分按本次自定义/目标归一化权重加权）"
                     : "使用纯 CPU 前级与模型指标（未做双耳图复评）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(opt.usedAppleBinaural ? Color.green : Color.orange)

                if let base = opt.baseline {
                    VStack(alignment: .leading, spacing: 4) {
                        Divider().padding(.vertical, 2)
                        HStack {
                            Text("基准起点：" + base.label).font(.callout.weight(.semibold))
                            Spacer()
                            Text("基准总分 " + String(format: "%.1f", scoreOf(base, weights: opt.weights)))
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(String(format: "频响误差 %.2f dB · 晚场 IACC %.3f · 平均 SI-SDR %.1f dB · 真峰(参考) %.2f dBTP · %@",
                                    base.metrics.spectrumErrorDb, base.metrics.lateIacc, base.metrics.meanSiSdrDb != 0 ? base.metrics.meanSiSdrDb : base.metrics.meanSdrDb, base.metrics.truePeakDbTP,
                                    base.scores.safetyGatePassed ? "安全门通过" : "安全门未通过"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !opt.baselineCandidates.isEmpty {
                    DisclosureGroup("其余对照基准（\(opt.baselineCandidates.count)）") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(opt.baselineCandidates) { b in
                                LabeledContent(b.label, value: String(format: "%.1f", scoreOf(b, weights: opt.weights)))
                                    .font(.caption)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption)
                }

                HStack(spacing: 8) {
                    Button("导出完整寻优报告 JSON…") {
                        if exportEncodableJSON(report, fileName: "Jacket-Spatial-Optimization.json", onError: { msg in
                            feedbackIsError = true
                            feedbackText = "导出失败：" + msg
                        }) {
                            feedbackIsError = false
                            feedbackText = "完整寻优报告已导出。"
                        }
                    }
                    .controlSize(.small)
                    Button("导出 Top1 预设 JSON…") {
                        if let top = finalists.first {
                            exportCandidatePreset(top)
                        }
                    }
                    .controlSize(.small)
                    .disabled(finalists.isEmpty)
                    Spacer()
                }
            }
        }

        SettingsCard("最终候选（按留出集表现排序）", subtitle: "共 \(finalists.count) 名入围候选。开发集表现仅用于筛选，下表总分均为按本次权重在未参与调参的留出集上复评的结果。", systemImage: "medal") {
            VStack(alignment: .leading, spacing: 12) {
                if finalists.isEmpty {
                    Text("本次预算未产生入围最终候选，请查看方法说明并尝试放宽布局范围或提高预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(finalists.enumerated()), id: \.element.id) { index, c in
                    finalistCard(c, rank: index + 1, opt: opt, baselineScore: baselineScore, baselineSettings: opt.baseline?.settings ?? draftStore.draft)
                }
            }
        }

        DisclosureGroup("方法说明与验证边界") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(opt.methodNotes.enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Text("测量对象为本机 Apple 双耳渲染器的数字输出与确定性合成素材，可比较参数间的相对优劣与安全边界，不包含个人 HRTF 差异、耳机频响、佩戴泄漏与主观偏好。重要搭配请在应用后做等响盲听，或用「导出 WAV」验证。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
        }
        .font(.callout)

        if !opt.devTop.isEmpty {
            DisclosureGroup("开发集初筛 Top 列表（仅供诊断，非最终排名）") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(opt.devTop) { c in
                        LabeledContent(c.label, value: String(format: "开发集 %.1f", scoreOf(c, weights: opt.weights)))
                            .font(.caption)
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
    }

    private func finalistCard(_ c: SpatialEvaluatedCandidate, rank: Int, opt: SpatialOptimizationResult, baselineScore: Double?, baselineSettings: SpatialSettings) -> some View {
        let score = scoreOf(c, weights: opt.weights)
        let gateOK = c.scores.safetyGatePassed
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle().fill(rank == 1 ? Color.orange.opacity(0.18) : Color.primary.opacity(0.06))
                    if rank == 1 {
                        Image(systemName: "crown.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    } else {
                        Text("\(rank)").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text(c.label).font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(c.dspSummary).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.1f", score))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(gateOK ? JacketTheme.accent : Color.red)
                    if let baselineScore, gateOK {
                        let delta = score - baselineScore
                        Text(String(format: "相对基准 %+.1f", delta))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(delta >= 0 ? Color.green : Color.red)
                    } else if !gateOK {
                        Text("安全门未通过")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                    }
                }
            }

            HStack(spacing: 6) {
                MiniScoreChip(label: "外部化", value: c.scores.externalization)
                MiniScoreChip(label: "结像", value: c.scores.imaging)
                MiniScoreChip(label: "分离", value: c.scores.separation)
                MiniScoreChip(label: "保真", value: c.scores.timbre)
                MiniScoreChip(label: "稳定", value: c.scores.stability)
            }

            if !gateOK {
                SettingsCallout(tone: .error, text: "安全门未通过：" + c.scores.gateFailures.joined(separator: "；") + "。建议仅用于诊断，不要直接应用。")
            }

            if !c.scores.summaryLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(c.scores.summaryLines, id: \.self) { line in
                        Label(line, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            if !c.notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(c.notes, id: \.self) { note in
                        Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            DisclosureGroup("参数与指标对比基准") {
                VStack(alignment: .leading, spacing: 10) {
                    let diffs = settingsDiffRows(baselineSettings, c.settings)
                    if diffs.isEmpty {
                        Text("与基准空间参数完全一致。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("相对基准共改变 \(diffs.count) 个字段：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                            GridRow {
                                Text("项目").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                Text("基准").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                Text("当前候选").font(.caption2.weight(.semibold)).foregroundStyle(JacketTheme.accent)
                            }
                            ForEach(diffs.indices, id: \.self) { i in
                                let row = diffs[i]
                                GridRow {
                                    Text(row.field).font(.caption2)
                                    Text(row.base).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(row.cand).font(.caption2.weight(.medium).monospacedDigit())
                                }
                            }
                        }
                    }

                    Divider()

                    let baseMetrics = opt.baseline?.metrics ?? SpatialMetricVector()
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                        GridRow {
                            Text("关键实测指标").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            Text("基准").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            Text("当前候选").font(.caption2.weight(.semibold)).foregroundStyle(JacketTheme.accent)
                        }
                        GridRow {
                            Text("外部化得分").font(.caption2)
                            Text(String(format: "%.1f", opt.baseline?.scores.externalization ?? 0)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(String(format: "%.1f", c.scores.externalization)).font(.caption2.weight(.medium).monospacedDigit())
                        }
                        GridRow {
                            Text("晚场 IACC ↓").font(.caption2)
                            Text(String(format: "%.3f", baseMetrics.lateIacc)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(String(format: "%.3f", c.metrics.lateIacc)).font(.caption2.weight(.medium).monospacedDigit())
                        }
                        GridRow {
                            Text("频响误差 ↓").font(.caption2)
                            Text(String(format: "%.2f dB", baseMetrics.spectrumErrorDb)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(String(format: "%.2f dB", c.metrics.spectrumErrorDb)).font(.caption2.weight(.medium).monospacedDigit())
                        }
                        GridRow {
                            Text("平均 SDR ↑").font(.caption2)
                            Text(String(format: "%.1f dB", baseMetrics.meanSdrDb)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(String(format: "%.1f dB", c.metrics.meanSdrDb)).font(.caption2.weight(.medium).monospacedDigit())
                        }
                        GridRow {
                            Text("双耳真峰(参考)").font(.caption2)
                            Text(String(format: "%.2f dBTP", baseMetrics.truePeakDbTP)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(String(format: "%.2f dBTP", c.metrics.truePeakDbTP)).font(.caption2.weight(.medium).monospacedDigit())
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption)

            HStack(spacing: 8) {
                Button("写入空间草稿") {
                    draftStore.setDraft(c.settings)
                    feedbackIsError = false
                    feedbackText = "已写入空间草稿（候选「\(c.label)」），尚未应用到播放；确认后点底部「应用更改」生效。"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("存入我的预设库") {
                    do {
                        let p = try makeCandidatePreset(c, label: c.label, player: player)
                        let saved = try PresetLibraryIO.saveIntoLibrary(p)
                        feedbackIsError = false
                        feedbackText = "已保存到我的预设库：「\(saved)」（未改变当前播放）。"
                    } catch {
                        feedbackIsError = true
                        feedbackText = "保存预设失败：" + error.localizedDescription
                    }
                }
                .controlSize(.small)
                Button("导出预设 JSON…") {
                    exportCandidatePreset(c)
                }
                .controlSize(.small)
                Button("应用此完整预设…") {
                    prepareFullApply(c)
                }
                .controlSize(.small)
                Spacer()
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(rank == 1 && gateOK ? JacketTheme.accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: rank == 1 ? 1.4 : 1)
        }
    }

    private func exportCandidatePreset(_ c: SpatialEvaluatedCandidate) {
        do {
            let preset = try makeCandidatePreset(c, label: c.label, player: player)
            if exportListeningPresetJSON(preset, onError: { msg in
                feedbackIsError = true
                feedbackText = "导出失败：" + msg
            }) {
                feedbackIsError = false
                feedbackText = "已导出预设 JSON：「\(preset.name)」（包含寻优的滤波与电平规格）。"
            }
        } catch {
            feedbackIsError = true
            feedbackText = "预设校验失败：" + error.localizedDescription
        }
    }

    private func prepareFullApply(_ c: SpatialEvaluatedCandidate) {
        do {
            let p = try makeCandidatePreset(c, label: c.label, player: player)
            presetToApply = p
        } catch {
            feedbackIsError = true
            feedbackText = "预设校验失败，无法应用：" + error.localizedDescription
        }
    }

    private func applyFullPreset(_ p: ListeningPreset) {
        do {
            try player.applyListeningPreset(p)
            draftStore.revert(from: player)
            feedbackIsError = false
            feedbackText = "已应用完整预设「\(p.name)」，空间草稿已同步为已应用值。"
        } catch {
            feedbackIsError = true
            feedbackText = "应用失败：" + error.localizedDescription
        }
    }

    private func settingsDiffRows(_ base: SpatialSettings, _ cand: SpatialSettings) -> [(field: String, base: String, cand: String)] {
        var rows: [(String, String, String)] = []
        func add(_ name: String, _ a: String, _ b: String) {
            if a != b { rows.append((name, a, b)) }
        }
        let pct: (Double) -> String = { String(format: "%.0f%%", $0 * 100) }
        let onoff: (Bool) -> String = { $0 ? "开" : "关" }
        let deg: (Double) -> String = { String(format: "%.0f°", $0) }
        let db: (Double) -> String = { String(format: "%+.1f dB", $0) }

        add("空间总开关", onoff(base.enabled), onoff(cand.enabled))
        add("布局方案", base.layout.title, cand.layout.title)
        add("分解算法族", base.primaryAmbientAlgorithm.title, cand.primaryAmbientAlgorithm.title)
        add("模型版本", base.savedPAModelTitle, cand.savedPAModelTitle)
        add("双耳后端", base.effectiveBackend.rawValue, cand.effectiveBackend.rawValue)
        add("总环境发送量", pct(base.adaptiveAmbientBlend), pct(cand.adaptiveAmbientBlend))
        add("有效 Mid 发送", pct(base.effectiveAmbientMidSend), pct(cand.effectiveAmbientMidSend))
        add("有效 Side 发送", pct(base.effectiveAmbientSideSend), pct(cand.effectiveAmbientSideSend))
        add("声像保真", pct(base.primaryImagePreservation), pct(cand.primaryImagePreservation))
        add("起音保护", pct(base.primaryTransientProtection), pct(cand.primaryTransientProtection))
        add("低频保护", pct(base.primaryBassProtection), pct(cand.primaryBassProtection))
        add("稳定中央声像", onoff(base.stabilizeCenter), onoff(cand.stabilizeCenter))
        add("方向聚焦", pct(base.directionalFocus), pct(cand.directionalFocus))
        add("残差精修模式", base.next.refinement.label, cand.next.refinement.label)
        add("多分辨率分析", onoff(base.next.multiResolution), onoff(cand.next.multiResolution))
        add("主声置信保护", onoff(base.next.confidenceProtectionEnabled), onoff(cand.next.confidenceProtectionEnabled))
        add("乐器活动引导", onoff(base.next.understand), onoff(cand.next.understand))
        add("环境形态", base.effectiveAmbient.rawValue, cand.effectiveAmbient.rawValue)
        add("侧后环境角", deg(base.next.ambientAngle), deg(cand.next.ambientAngle))
        add("扩散强度", pct(base.next.diffusionAmount), pct(cand.next.diffusionAmount))
        add("目标协方差", pct(base.next.covarianceStrength), pct(cand.next.covarianceStrength))
        add("分频发送去相关", onoff(base.next.directionalSendCovarianceEnabled), onoff(cand.next.directionalSendCovarianceEnabled))
        add("五方向前方", onoff(base.next.fiveDirections), onoff(cand.next.fiveDirections))
        add("独立中置", onoff(base.next.independentCenter), onoff(cand.next.independentCenter))
        add("中置分配比例", pct(base.next.centerAllocation), pct(cand.next.centerAllocation))
        add("Mid 总电平", String(format: "%.2f×", base.centerGain), String(format: "%.2f×", cand.centerGain))
        add("Side 总电平", String(format: "%.2f×", base.sideGain), String(format: "%.2f×", cand.sideGain))
        add("低频单声道化", onoff(base.bassMonoEnabled), onoff(cand.bassMonoEnabled))
        add("低频分频点", String(format: "%.0f Hz", base.bassMonoHz), String(format: "%.0f Hz", cand.bassMonoHz))
        add("低中频 Side 增益", db(base.sideMidGainDb), db(cand.sideMidGainDb))
        add("高中频 Side 增益", db(base.sideUpperMidGainDb), db(cand.sideUpperMidGainDb))
        add("高频 Side 增益", db(base.sideHighGainDb), db(cand.sideHighGainDb))
        add("前方音箱半角", deg(base.sideAzimuthDeg), deg(cand.sideAzimuthDeg))
        add("声源基准半径", String(format: "%.2f m", base.speakerRadiusMeters), String(format: "%.2f m", cand.speakerRadiusMeters))
        add("侧源距离倍数", String(format: "%.2f×", base.sideDistanceFactor), String(format: "%.2f×", cand.sideDistanceFactor))
        add("距离滚降系数", String(format: "%.2f", base.distanceRolloffFactor), String(format: "%.2f", cand.distanceRolloffFactor))
        add("房间声学开关", onoff(base.effectiveRoomEnabled), onoff(cand.effectiveRoomEnabled))
        add("房间引擎", base.effectiveRoomEngine.rawValue, cand.effectiveRoomEngine.rawValue)
        add("房间尺度", base.erPreset.title, cand.erPreset.title)
        add("Side 房间发送", pct(base.sideReverbBlend), pct(cand.sideReverbBlend))
        add("Mid 房间发送", pct(base.centerReverbBlend), pct(cand.centerReverbBlend))
        add("早反射电平", db(base.earlyLevelDb), db(cand.earlyLevelDb))
        add("晚混响电平", db(base.lateLevelDb), db(cand.lateLevelDb))
        add("基础 RT60", String(format: "%.2f s", base.lateRt60Seconds), String(format: "%.2f s", cand.lateRt60Seconds))
        add("晚混响阻尼", String(format: "%.0f Hz", base.lateDampingHz), String(format: "%.0f Hz", cand.lateDampingHz))
        add("晚混响开关", onoff(base.next.lateEnabled), onoff(cand.next.lateEnabled))
        add("八向 FDN", onoff(base.next.fdnEnabled), onoff(cand.next.fdnEnabled))
        add("二阶反射", onoff(base.next.extraReflections), onoff(cand.next.extraReflections))
        add("微时差错位", onoff(base.next.staggeredReflections), onoff(cand.next.staggeredReflections))
        add("早晚联动预算", onoff(base.next.jointRoomBudget), onoff(cand.next.jointRoomBudget))
        add("双耳后级限幅", onoff(base.outputLimiter), onoff(cand.outputLimiter))
        add("Crossfeed 电平", db(base.activeCrossfeedGain), db(cand.activeCrossfeedGain))
        add("Crossfeed 延迟", String(format: "%.2f ms", base.activeCrossfeedDelay), String(format: "%.2f ms", cand.activeCrossfeedDelay))
        add("头动姿态", base.manualYawEnabled ? "手动" : (base.trackingEnabled ? "自动追踪" : "固定正前"),
            cand.manualYawEnabled ? "手动" : (cand.trackingEnabled ? "自动追踪" : "固定正前"))
        return rows
    }
}

// MARK: - Tab 4: Chain audit

private struct LabAuditView: View, Equatable {
    @ObservedObject var draftStore: SpatialDraftStore
    var navigator: SettingsNavigator
    var playerBox: SettingsPlayerBox
    var input: SettingsPlayerReactive
    private var player: AudioPlayer { playerBox.player }
    static func == (lhs: LabAuditView, rhs: LabAuditView) -> Bool { lhs.draftStore === rhs.draftStore && lhs.input == rhs.input }

    @ViewState private var measuringAudit = false
    @ViewState private var audit: SpatialAudit?
    @ViewState private var auditSnapshot: SpatialSettings?
    @ViewState private var auditMessage: String?
    @ViewState private var measuringApple = false
    @ViewState private var measurements = ""
    @ViewState private var expandedPlanes = false

    var body: some View {
        ScrollView {
            SettingsLazyStack(alignment: .leading, spacing: 14) {
                hierarchySummaryCard
                preBinauralAuditCard
                appleImpulseCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var hierarchySummaryCard: some View {
        let s = draftStore.draft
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
        let visible = reports.filter { $0.state != .bypassed || !$0.warnings.isEmpty }
        return SettingsCard("当前草稿生效层级摘要", subtitle: "基于当前空间草稿（无需先应用）实时推导的 DSP 层级状态。", systemImage: "point.3.connected.trianglepath.dotted") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(visible) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Circle().fill(stageStateColor(r.state)).frame(width: 7, height: 7)
                            Text(r.code).font(.caption2.monospaced()).foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
                            Text(r.title).font(.caption.weight(.semibold))
                            Text(stageStateLabel(r.state)).font(.caption2).foregroundStyle(stageStateColor(r.state))
                            Spacer()
                        }
                        Text(r.summary).font(.caption).foregroundStyle(.secondary).padding(.leading, 39).fixedSize(horizontal: false, vertical: true)
                        ForEach(r.warnings.prefix(2), id: \.self) { w in
                            Text("注意：" + w).font(.caption).foregroundStyle(.orange).padding(.leading, 39).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("在空间调校中查看") {
                        navigator.open("spatial", anchor: "tier:advanced", tier: .advanced)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var preBinauralAuditCard: some View {
        let s = draftStore.draft
        let isStale = audit != nil && auditSnapshot != nil && auditSnapshot != s
        return SettingsCard("双耳渲染前 · P/A 与房间能量快照", subtitle: "用 48 kHz 确定性合成测试信号（约 2 秒）运行真实空间预处理，在双耳 HRTF 渲染之前抽样各平面能量与相关性。直接测当前草稿，不读曲库、不出声。", systemImage: "waveform.path") {
            VStack(alignment: .leading, spacing: 10) {
                if s.hasPA {
                    Text("当前草稿 · " + s.activeAnalysisStages.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("分析 P/A 与房间发送") { runAudit(snapshot: s) }
                            .buttonStyle(.borderedProminent)
                            .disabled(measuringAudit)
                        if measuringAudit {
                            ProgressView().controlSize(.small)
                        }
                        if let audit {
                            Button("导出诊断 JSON") {
                                exportEncodableJSON(audit, fileName: "Jacket-Signal-Report.json") { msg in
                                    auditMessage = msg
                                }
                            }
                            .disabled(measuringAudit)
                        }
                        Spacer()
                    }
                    if let auditMessage {
                        Text(auditMessage).font(.caption).foregroundStyle(.orange)
                    }
                    if let audit {
                        if isStale {
                            SettingsCallout(tone: .warning, text: "草稿自上次分析后已修改，下方保留上次快照结果；请重新点击「分析 P/A 与房间发送」。")
                        }
                        Text(audit.path).font(.caption.weight(.medium)).textSelection(.enabled)
                        Text(audit.scope).font(.caption2).foregroundStyle(.secondary)
                        if s.usesFiveDirections {
                            FiveDirectionChart(energy: audit.fiveDirectionEnergy)
                        }
                        Text(String(format: "前级折叠/五路重构最大偏差：%.2e", audit.foldError))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        if audit.residualRetention.contains(where: { $0 != nil }) {
                            Text("置信保护后保留的候选环境能量")
                                .font(.caption.weight(.medium))
                            ForEach(0..<3, id: \.self) { i in
                                if let fraction = audit.residualRetention[i] {
                                    HStack(spacing: 10) {
                                        Text("\(audit.bandsHz[i])–\(audit.bandsHz[i + 1]) Hz")
                                            .font(.caption)
                                            .frame(width: 108, alignment: .leading)
                                        ProgressView(value: min(1, max(0, fraction)))
                                        Text(fraction, format: .percent.precision(.fractionLength(1)))
                                            .font(.caption.monospacedDigit())
                                            .frame(width: 48, alignment: .trailing)
                                    }
                                }
                            }
                        }

                        DisclosureGroup("分阶段能量与相关性明细（SignalProbe）", isExpanded: $expandedPlanes) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(audit.planes.indices, id: \.self) { pi in
                                    let plane = audit.planes[pi]
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(plane.plane).font(.caption.weight(.semibold))
                                            Spacer()
                                            Text("\(plane.frames) 帧 · \(Int(plane.sampleRate / 1000)) kHz · 声道相关 \(plane.stereoCorrelation.map { String(format: "%.3f", $0) } ?? "—")")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                        ForEach(plane.channels.indices, id: \.self) { ci in
                                            let ch = plane.channels[ci]
                                            HStack(spacing: 10) {
                                                Text("声道 \(ci + 1)").font(.caption2).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                                                Text(String(format: "均方电平 %.1f dBFS", 10 * log10(max(1e-20, ch.meanSquare))))
                                                    .font(.caption2.monospacedDigit())
                                                Spacer()
                                                Text(String(format: "峰值 %.1f dBFS", 20 * log10(max(1e-10, ch.peak))))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .padding(8)
                                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                                }
                            }
                            .padding(.top, 8)
                        }
                        .font(.callout)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("P/A 能量快照需要同时满足：开启空间音频 + 自适应空间增强布局 + 总环境发送量 > 0。")
                            .font(.callout)
                        VStack(alignment: .leading, spacing: 2) {
                            if !s.enabled { Text("• 当前空间音频总开关处于关闭状态").font(.caption).foregroundStyle(.orange) }
                            if s.layout != .adaptive { Text("• 当前布局为「\(s.layout.title)」，不是自适应空间增强").font(.caption).foregroundStyle(.orange) }
                            if s.adaptiveAmbientBlend <= 0 { Text("• 当前总环境发送量为 0").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                    HStack(spacing: 10) {
                        Button("在草稿中开启自适应参考") {
                            var ref = SpatialSettings.adaptiveReference.preservingYawCalibration(from: s)
                            ref.normalize()
                            draftStore.setDraft(ref, preservingYawCalibration: false)
                            auditMessage = "已在草稿中载入自适应参考配置；点上方按钮即可分析，或先到底部应用。"
                        }
                        .controlSize(.small)
                        Button("去空间调校手动调整") {
                            navigator.open("spatial", anchor: "stage:paDecomposition", tier: .advanced)
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                    if let auditMessage {
                        Text(auditMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func runAudit(snapshot: SpatialSettings) {
        auditMessage = nil
        measuringAudit = true
        Task {
            let report = await Task.detached(priority: .utility) { try? SpatialAudit.run(snapshot) }.value
            guard !Task.isCancelled else { measuringAudit = false; return }
            guard draftStore.draft == snapshot else {
                measuringAudit = false
                audit = nil
                auditSnapshot = nil
                auditMessage = "分析期间草稿被修改，已丢弃过期结果；请重新点击分析。"
                return
            }
            audit = report
            auditSnapshot = snapshot
            measuringAudit = false
            if report == nil {
                auditMessage = "分析未完成：请确认自适应空间增强已开启且总环境发送量大于 0。"
            }
        }
    }

    private var appleImpulseCard: some View {
        SettingsCard("双耳渲染后 · Apple 标准脉冲测试", subtitle: "调用隔离子进程在 Apple Spatial Mixer 上渲染标准测试脉冲，检查各方位 ITD/ILD 与组件可用性。", systemImage: "chart.xyaxis.line") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button("运行 Apple 标准脉冲测试") {
                        measuringApple = true
                        Task {
                            measurements = await AppleWorker.measure()
                            measuringApple = false
                        }
                    }
                    .disabled(measuringApple || !AppleCapabilities.spatialMixer)
                    if measuringApple { ProgressView().controlSize(.small) }
                    Text(AppleCapabilities.spatialMixer ? "固定参数 · 不播放声音" : "Spatial Mixer 不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !measurements.isEmpty {
                        Button("复制结果") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(measurements, forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
                if !measurements.isEmpty {
                    ScrollView([.horizontal, .vertical]) {
                        Text(measurements)
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 240)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
                if draftStore.draft.canUsePhase && !draftStore.draft.usesPhase {
                    Text("提示：镜像反射房间还可按声源测量能量时间曲线（ETC）与分频带 IACC，详见空间调校 L7 房间声学预览。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct FiveDirectionChart: View {
    let energy: [Double]

    var body: some View {
        let sum = max(1e-20, energy.reduce(0, +))
        VStack(alignment: .leading, spacing: 6) {
            Text("前方五路相对能量 · 双耳渲染前").font(.caption.weight(.medium))
            ForEach(0..<min(5, energy.count), id: \.self) { index in
                HStack(spacing: 10) {
                    Text(["左", "左中", "中", "右中", "右"][index])
                        .font(.caption)
                        .frame(width: 36, alignment: .leading)
                    ProgressView(value: max(0, min(1, energy[index] / sum)))
                    Text(energy[index] / sum, format: .percent.precision(.fractionLength(1)))
                        .font(.caption.monospacedDigit())
                        .frame(width: 48, alignment: .trailing)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }
}
